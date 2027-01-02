// A stable-address terminal session for hosts that supply bytes, time and size.
// No Tty.init, process signal handlers, blocking I/O or Vaxis input tasks.
const std = @import("std");
const vx = @import("vaxis");
const grid = @import("grid.zig");
const Context = @import("Context.zig");
const Terminal = @import("Terminal.zig");
const HostedTerminal = @This();

gpa: std.mem.Allocator,
scratch: std.heap.ArenaAllocator,
runtime: std.Io.Threaded = .init_single_threaded,
env: std.process.Environ.Map,
driver: vx.Vaxis = undefined,
target: grid.Framebuffer = undefined,
parser: vx.Parser = undefined,
input: std.ArrayList(u8) = .empty,
escape_deadline: ?u64 = null,
output: std.Io.Writer.Allocating,
owns_screen: bool,
setup_pending: bool = true,
preserve_len: usize = 0,

pub fn init(self: *HostedTerminal, gpa: std.mem.Allocator) !void {
    return self.initWithOptions(gpa, .{});
}

pub const Options = struct {
    /// Set to false when the host already owns the alternate screen.
    alternate_screen: bool = true,
};

pub fn initWithOptions(self: *HostedTerminal, gpa: std.mem.Allocator, options: Options) !void {
    self.* = .{
        .owns_screen = options.alternate_screen,
        .gpa = gpa,
        .scratch = std.heap.ArenaAllocator.init(gpa),
        .env = std.process.Environ.Map.init(gpa),
        .output = std.Io.Writer.Allocating.init(gpa),
    };
    errdefer self.output.deinit();
    errdefer self.env.deinit();
    self.driver = try vx.init(self.runtime.io(), gpa, &self.env, .{});
    const w = &self.output.writer;
    errdefer self.driver.deinit(gpa, w);
    self.initParser();
    if (self.owns_screen) {
        try self.driver.enterAltScreen(w);
    } else {
        // Use absolute cursor positioning on the host's existing screen.
        self.driver.state.alt_screen = true;
    }
    try Terminal.enableModifiedKeys(&self.driver, w);
    try self.driver.setMouseMode(w, true);
    self.driver.setPasteAllocator(gpa);
    try self.driver.setBracketedPaste(w, true);
    self.preserve_len = self.output.written().len;
    self.target = grid.Framebuffer.initBorrowed(gpa, self.driver.screen);
}

fn initParser(self: *HostedTerminal) void {
    self.parser = .{ .cursor_position_requests = &self.driver.cursor_position_requests };
}

pub fn deinit(self: *HostedTerminal) void {
    self.scratch.deinit();
    self.parser.deinit();
    self.input.deinit(self.gpa);
    self.target.deinit();
    self.driver.deinit(self.gpa, &self.output.writer);
    self.output.deinit();
    self.env.deinit();
}

/// Encode into the host output stream now. A later resize may replace a
/// pending clear, but must keep clipboard writes until the host drains them.
pub fn copyToClipboard(self: *HostedTerminal, bytes: []const u8) !void {
    try self.driver.copyToSystemClipboard(&self.output.writer, .{ .text = bytes }, null);
    self.preserve_len = self.output.written().len;
}

pub fn requestPaste(self: *HostedTerminal) !void {
    try self.driver.requestSystemClipboard(&self.output.writer, .text);
    self.preserve_len = self.output.written().len;
}

pub fn begin(self: *HostedTerminal, ctx: *Context, w: i32, h: i32, now: u64, bytes: []const u8) !void {
    if (w <= 0 or h <= 0 or ctx.in_frame) return error.InvalidFrame;
    if (w != self.target.screen.width or h != self.target.screen.height) {
        const size = grid.winsize(w, h) catch return error.InvalidFrame;
        // Only the most recent unpresented clear/resize is needed.
        self.output.writer.end = self.preserve_len;
        // Vaxis can replace its screen before an output write fails.
        defer self.target.screen = self.driver.screen;
        try self.driver.resize(self.gpa, &self.output.writer, size);
    }

    const events = try self.decodeInput(ctx, now, bytes);
    ctx.beginFrame(.{
        .clipboard = Context.Clipboard.init(self),
        .size = self.target.size(),
        .events = events,
        .now = now,
        .width_method = self.target.screen.width_method,
    });
    if (self.escape_deadline) |deadline| ctx.wakeAt(deadline);
}

// The returned events and their text live until the next decodeInput.
// beginFrame copies them into the context's own input queue.
fn decodeInput(self: *HostedTerminal, ctx: *Context, now: u64, bytes: []const u8) ![]const Context.Event {
    _ = self.scratch.reset(.retain_capacity);
    const arena = self.scratch.allocator();
    var events: std.ArrayList(Context.Event) = .empty;
    try self.input.appendSlice(self.gpa, bytes);
    var rest = self.input.items;
    var pending_wheel: ?Context.Event = null;
    while (try self.nextEvent(&rest, now)) |event| {
        defer switch (event) {
            .paste => |text| self.gpa.free(text),
            .clipboard => |contents| contents.deinit(self.gpa),
            .clipboard_types => |types| types.deinit(self.gpa),
            else => {},
        };

        // Flush before filtering input: even ignored motion ends a wheel run.
        if (pending_wheel) |*wheel| {
            if (event == .mouse and Terminal.extendWheel(wheel, event.mouse)) continue;
            try events.append(arena, wheel.*);
            pending_wheel = null;
        }

        const signal = switch (event) {
            .key_press => |key| Terminal.keySignal(key),
            .mouse => |mouse| Terminal.mouseSignal(mouse) orelse continue,
            .paste, .clipboard => {
                const text = if (event == .paste) event.paste else Terminal.clipboardText(event.clipboard) orelse continue;
                try events.append(arena, .{ .paste = try arena.dupe(u8, text) });
                continue;
            },
            else => continue,
        };
        switch (signal) {
            .input => |e| {
                if (e == .wheel) pending_wheel = e else try events.append(arena, e);
            },
            .key => |key| {
                if (key.matches('c', .{ .ctrl = true })) {
                    if (ctx.quit_on_ctrl_c) {
                        ctx.requestQuit();
                        break;
                    }
                    try events.append(arena, .press(.ctrl('c')));
                    continue;
                }
                var buf: [4]u8 = undefined;
                if (Terminal.textEvent(key, &buf)) |e| {
                    // Key text can point at the parser's reusable scratch space.
                    try events.append(arena, .{ .text = try arena.dupe(u8, e.text) });
                }
            },
            else => unreachable,
        }
    }
    if (pending_wheel) |wheel| try events.append(arena, wheel);
    // Vaxis buffers split OSCs separately. Clipboard replies use its paste limit.
    const limit = 64 * 1024;
    const oversized_osc = if (self.parser.osc) |osc|
        osc.bytes.items.len > limit and !std.mem.startsWith(u8, osc.bytes.items, "\x1b]52;")
    else
        false;
    if (rest.len > limit or oversized_osc) {
        self.parser.deinit();
        self.initParser();
        // Drop the rejected sequence so the next read starts with fresh input.
        self.input.clearAndFree(self.gpa);
        self.escape_deadline = null;
        return error.SequenceTooLong;
    }
    std.mem.copyForwards(u8, self.input.items[0..rest.len], rest);
    self.input.shrinkRetainingCapacity(rest.len);
    return events.items;
}

// Leave incomplete sequences in rest for the next read.
fn nextEvent(self: *HostedTerminal, rest: *[]u8, now: u64) !?vx.Event {
    while (rest.*.len > 0) {
        const bytes = rest.*;
        // Give a split CSI/SS3 prefix one short grace period. A paste has its
        // own delimiter handling and must never produce an Escape key.
        if (bytes.len == 1 and bytes[0] == 0x1b and self.parser.paste == null and self.parser.osc == null) {
            const deadline = self.escape_deadline orelse now +| 25 * std.time.ns_per_ms;
            if (now < deadline) {
                self.escape_deadline = deadline;
                break;
            }
        }
        self.escape_deadline = null;
        const result = self.parser.parse(bytes, self.gpa) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => {
                // Like Loop, discard a malformed batch without retrying it.
                rest.* = &.{};
                break;
            },
        };
        if (result.n == 0) break;
        rest.* = bytes[result.n..];
        const event = result.event orelse continue;
        if (event == .mouse) return .{ .mouse = self.driver.translateMouse(event.mouse) };
        return event;
    }
    return null;
}

/// Borrow until the next session operation. The host copies before draining.
pub fn outputBytes(self: *HostedTerminal, reset: bool) ![]const u8 {
    if (!reset and self.target.screen.width == 0) return error.NoFrame;
    if (reset) {
        // A failed first draw never sent setup. Do not pop the host’s keyboard mode.
        if (self.setup_pending) return "";
        // The host may quit while a previous frame is still draining.
        // Send any subsequent clipboard writes before leaving the terminal.
        self.output.writer.end = self.preserve_len;
        if (self.owns_screen) {
            try self.driver.resetState(&self.output.writer);
        } else {
            // Vaxis resetState also clears the screen and returns to the shell.
            // Undo only the modes enabled by this session.
            const w = &self.output.writer;
            try w.writeAll(vx.ctlseqs.show_cursor ++ vx.ctlseqs.sgr_reset);
            if (self.driver.state.kitty_keyboard) {
                try w.writeAll(vx.ctlseqs.csi_u_pop);
                self.driver.state.kitty_keyboard = false;
            }
            try self.driver.setMouseMode(w, false);
            try self.driver.setBracketedPaste(w, false);
        }
    } else {
        try self.driver.render(&self.output.writer);
    }
    const data = self.output.written();
    self.output.clearRetainingCapacity();
    self.setup_pending = false;
    self.preserve_len = 0;
    return data;
}
