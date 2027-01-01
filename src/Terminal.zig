const std = @import("std");
const vx = @import("vaxis");
const grid = @import("grid.zig");
const Context = @import("Context.zig");
const Terminal = @This();

const Input = union(enum) {
    key_press: vx.Key,
    paste: []const u8,
    clipboard: vx.clipboard.Contents,
    mouse: vx.Mouse,
    winsize: vx.Winsize,
    wake,

    fn deinit(self: Input, gpa: std.mem.Allocator) void {
        switch (self) {
            .paste => |text| gpa.free(text),
            .clipboard => |contents| contents.deinit(gpa),
            else => {},
        }
    }
};
const InputQueue = @FieldType(vx.Loop(Input), "queue");

pub const Signal = union(enum) {
    input: Context.Event,
    key: vx.Key,
    resize,
    wake,
};

gpa: std.mem.Allocator,
io: std.Io,
buffer: [4096]u8,
tty: vx.Tty,
driver: vx.Vaxis,
loop: vx.Loop(Input),
target: grid.Framebuffer,
last_paste: ?Input,
lookahead: ?Input,
redraw: bool,

/// The input task and resize handler both require stable addresses.
pub fn init(process: std.process.Init) !*Terminal {
    const gpa = process.gpa;
    const self = try gpa.create(Terminal);
    errdefer gpa.destroy(self);
    self.gpa = gpa;
    self.redraw = true;
    self.last_paste = null;
    self.lookahead = null;
    self.io = process.io;
    self.tty = try vx.Tty.init(self.io, &self.buffer);
    errdefer self.tty.deinit();
    self.driver = try vx.init(self.io, gpa, process.environ_map, .{});
    errdefer self.driver.deinit(gpa, self.tty.writer());
    self.loop = vx.Loop(Input).init(self.io, &self.tty, &self.driver);
    try self.loop.installResizeHandler();
    errdefer self.loop.uninstallResizeHandler();
    try self.driver.enterAltScreen(self.tty.writer());
    try enableModifiedKeys(&self.driver, self.tty.writer());
    try self.driver.resize(gpa, self.tty.writer(), try self.tty.getWinsize());
    try self.driver.setMouseMode(self.tty.writer(), true);
    self.driver.setPasteAllocator(gpa);
    try self.driver.setBracketedPaste(self.tty.writer(), true);
    self.target = grid.Framebuffer.initBorrowed(gpa, self.driver.screen);
    errdefer self.target.deinit();
    try self.loop.start();
    return self;
}

/// Close the event queue before joining producers that might be blocked
/// posting into a full queue. The terminal must outlive those producers.
pub fn stop(self: *Terminal) void {
    self.loop.uninstallResizeHandler();
    self.loop.stop();
}

pub fn deinit(self: *Terminal) void {
    self.stop();
    if (self.last_paste) |event| event.deinit(self.gpa);
    if (self.lookahead) |event| event.deinit(self.gpa);
    while (self.loop.tryEvent() catch null) |event| event.deinit(self.gpa);
    self.target.deinit();
    self.driver.deinit(self.gpa, self.tty.writer());
    self.tty.deinit();
    self.gpa.destroy(self);
}

/// Borrow for a single frame. Only the terminal may resize or destroy it.
pub fn framebuffer(self: *Terminal) *grid.Framebuffer {
    return &self.target;
}

/// Send OSC 52. The terminal decides whether to allow clipboard writes.
pub fn copyToClipboard(self: *Terminal, bytes: []const u8) !void {
    try self.driver.copyToSystemClipboard(self.tty.writer(), .{ .text = bytes }, null);
}

/// Internal only. Both backends request plain text from the regular clipboard.
pub fn clipboardText(contents: vx.clipboard.Contents) ?[]const u8 {
    if (contents.location != .clipboard) return null;
    for (contents.items) |item| {
        if (vx.clipboard.isPlainText(item.mime)) return item.data;
    }
    return null;
}

pub fn requestPaste(self: *Terminal) !void {
    try self.driver.requestSystemClipboard(self.tty.writer(), .text);
}

pub fn present(self: *Terminal) !void {
    try self.driver.render(self.tty.writer());
}

/// Wake a blocked UI thread. Returns error.Closed during shutdown.
pub fn wake(self: *Terminal) !void {
    try self.loop.postEvent(.wake);
}

pub fn now(self: *Terminal) u64 {
    return @intCast(std.Io.Timestamp.now(self.io, .awake).toNanoseconds());
}

/// UI thread only. Skip the next wait after changing state between frames.
/// From a worker thread use wake() instead.
pub fn requestRedraw(self: *Terminal) void {
    self.redraw = true;
}

/// Begin a frame on first paint, queued input, redraw, resize or wake.
/// Returns false on quit or when Ctrl+C triggers `ctx.quit_on_ctrl_c`. The caller ends and presents each frame.
/// Use wait() directly for custom key and wake handling.
pub fn nextFrame(self: *Terminal, ctx: *Context) !bool {
    return beginNext(self, ctx);
}

fn beginNext(terminal: anytype, ctx: *Context) !bool {
    if (ctx.quitRequested()) return false;
    var bytes: [4]u8 = undefined;
    var events: [1]Context.Event = undefined;
    var count: usize = 0;
    if (!terminal.redraw and !ctx.hasPendingInput()) {
        // Drain ready terminal events before the single follow-up draw.
        const deadline = if (ctx.framePending()) @as(?u64, 0) else ctx.nextWake();
        while (true) {
            events[0] = switch (try terminal.waitUntil(deadline) orelse break) {
                .resize, .wake => break,
                .input => |event| event,
                .key => |key| blk: {
                    if (key.matches('c', .{ .ctrl = true })) {
                        if (ctx.quit_on_ctrl_c) return false;
                        break :blk .press(.ctrl('c'));
                    }
                    break :blk textEvent(key, &bytes) orelse continue;
                },
            };
            count = 1;
            break;
        }
    }
    terminal.redraw = false;
    const fb = terminal.framebuffer();
    ctx.beginFrame(.{
        .clipboard = Context.Clipboard.init(terminal),
        .size = fb.size(),
        .events = events[0..count],
        .now = terminal.now(),
        .width_method = fb.screen.width_method,
    });
    return true;
}

/// Wait for a meaningful transition. The caller draws once before waiting.
/// Paste bytes remain valid until the next wait or teardown.
pub fn wait(self: *Terminal) !Signal {
    return (try self.waitUntil(null)).?;
}

/// Return null at an absolute deadline on the terminal's monotonic clock.
/// A zero deadline drains only ready input. Null waits indefinitely.
pub fn waitUntil(self: *Terminal, deadline: ?u64) !?Signal {
    if (self.last_paste) |event| event.deinit(self.gpa);
    self.last_paste = null;
    while (true) switch (try self.nextInput(deadline) orelse return null) {
        .winsize => |s| {
            // Vaxis can replace its screen before a terminal write fails.
            defer self.target.screen = self.driver.screen;
            try self.driver.resize(self.gpa, self.tty.writer(), s);
            return .resize;
        },
        .wake => return .wake,
        .paste => |text| {
            self.last_paste = .{ .paste = text };
            return .{ .input = .{ .paste = text } };
        },
        .clipboard => |contents| {
            const text = clipboardText(contents) orelse {
                contents.deinit(self.gpa);
                continue;
            };
            self.last_paste = .{ .clipboard = contents };
            return .{ .input = .{ .paste = text } };
        },
        .key_press => |key| return keySignal(key),
        .mouse => |m| {
            var signal = mouseSignal(m) orelse continue;
            if (signal.input == .wheel) {
                // Only drain ready reports. Keep the first different event raw
                // so a resize or paste takes effect on its own turn.
                while (try self.loop.tryEvent()) |next| {
                    if (next != .mouse or !extendWheel(&signal.input, next.mouse)) {
                        self.lookahead = next;
                        break;
                    }
                }
            }
            return signal;
        },
    };
}

fn nextInput(self: *Terminal, deadline: ?u64) !?Input {
    if (self.lookahead) |event| {
        self.lookahead = null;
        return event;
    }
    return readUntil(self.io, &self.loop, deadline);
}

/// Request only Kitty's disambiguation flag. Ordinary text stays UTF-8.
/// Vaxis.resetState pops this mode before leaving the alternate screen.
pub fn enableModifiedKeys(driver: *vx.Vaxis, writer: *std.Io.Writer) !void {
    try writer.print(vx.ctlseqs.csi_u_push, .{1});
    driver.state.kitty_keyboard = true;
}

// Shared with the host-driven terminal. These functions never read from the TTY.
pub fn keySignal(key: vx.Key) Signal {
    const mods = key.mods;
    const named: ?Context.Key = switch (key.codepoint) {
        vx.Key.tab => .tab,
        vx.Key.enter => .enter,
        vx.Key.escape => .escape,
        vx.Key.backspace => .backspace,
        vx.Key.space => .space,
        vx.Key.insert => .insert,
        vx.Key.delete => .delete,
        vx.Key.left => .left,
        vx.Key.right => .right,
        vx.Key.up => .up,
        vx.Key.down => .down,
        vx.Key.page_up => .page_up,
        vx.Key.page_down => .page_down,
        vx.Key.home => .home,
        vx.Key.end => .end,
        vx.Key.f1...vx.Key.f12 => @fromBackingInt(@backingInt(Context.Key.f1) + (key.codepoint - vx.Key.f1)),
        else => null,
    };
    // Preserve the text generated by the layout, including shifted punctuation.
    // Keep Ctrl+C raw until the runner can check the context's quit policy.
    if (named == null and ((!mods.ctrl and !mods.alt and !mods.super and !mods.hyper and !mods.meta) or
        key.matches('c', .{ .ctrl = true }))) return .{ .key = key };
    if (named == null and (key.codepoint > 0x10ffff or (key.codepoint >= 0xe000 and key.codepoint <= 0xf8ff)))
        return .{ .key = key };
    return .{ .input = .press(.modified(named orelse .char(key.codepoint), .{
        .shift = mods.shift,
        .alt = mods.alt,
        .ctrl = mods.ctrl,
        .super = mods.super,
        .hyper = mods.hyper,
        .meta = mods.meta,
    })) };
}

fn wheelDelta(button: vx.Mouse.Button) i32 {
    return switch (button) {
        .wheel_up => -1,
        .wheel_down => 1,
        else => 0,
    };
}

/// Terminals can report several lines for one physical wheel notch.
pub fn extendWheel(event: *Context.Event, next: vx.Mouse) bool {
    const wheel = &event.wheel;
    if (next.col != wheel.pos.x or next.row != wheel.pos.y) return false;
    const delta = wheelDelta(next.button);
    if (delta == 0 or (delta < 0) != (wheel.lines < 0)) return false;
    wheel.lines += delta;
    return true;
}

pub fn mouseSignal(m: vx.Mouse) ?Signal {
    const p = grid.Point{ .x = m.col, .y = m.row };
    const delta = wheelDelta(m.button);
    if (delta != 0) return .{ .input = .{ .wheel = .{ .pos = p, .lines = delta } } };
    if (m.button == .right) return switch (m.type) {
        .press => .{ .input = .{ .right_down = p } },
        .release => .{ .input = .{ .right_up = p } },
        else => null,
    };
    if (m.button != .left) return null;
    switch (m.type) {
        .press => return .{ .input = .{ .mouse_down = p } },
        .drag => return .{ .input = .{ .mouse_drag = p } },
        .release => return .{ .input = .{ .mouse_up = p } },
        else => return null,
    }
}

// Only the UI thread removes events. Canceling a readiness wait can never
// consume a racing keystroke or lose ownership of a paste buffer.
fn pollInput(io: std.Io, loop: *vx.Loop(Input), ready: *std.Io.Event) !void {
    defer ready.set(io);
    try loop.pollEvent();
}

fn readUntil(io: std.Io, loop: *vx.Loop(Input), deadline: ?u64) !?Input {
    const end = deadline orelse return try loop.nextEvent();
    if (try loop.tryEvent()) |event| return event;
    if (end <= std.Io.Timestamp.now(io, .awake).toNanoseconds()) return null;

    // Vaxis exposes a cancellable readiness wait but no timed pop.
    var ready: std.Io.Event = .unset;
    var poll = try io.concurrent(pollInput, .{ io, loop, &ready });
    ready.waitTimeout(io, .{ .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(end) } }) catch |err| {
        _ = poll.cancel(io) catch {};
        if (err == error.Timeout) return null;
        return err;
    };
    try poll.await(io);
    return try loop.tryEvent();
}

/// Convert a printable, otherwise unhandled key. Copy the result before waiting again.
pub fn textEvent(key: vx.Key, bytes: *[4]u8) ?Context.Event {
    if (key.mods.ctrl or key.mods.alt or key.mods.super or key.mods.hyper or key.mods.meta) return null;
    const text = key.text orelse blk: {
        if (key.codepoint < 32 or (key.codepoint >= 0xe000 and key.codepoint <= 0xf8ff)) return null;
        const cp = if (key.mods.shift) key.shifted_codepoint orelse key.codepoint else key.codepoint;
        const n = std.unicode.utf8Encode(cp, bytes) catch return null;
        break :blk bytes[0..n];
    };
    return .{ .text = text };
}

test "next frame waits only when idle and copies printable keys" {
    const t = std.testing;
    const Fake = struct {
        redraw: bool = true,
        signals: []const Signal,
        fb: *grid.Framebuffer,
        copies: usize = 0,

        pub fn copyToClipboard(self: *@This(), bytes: []const u8) !void {
            try std.testing.expectEqualStrings("file:42", bytes);
            self.copies += 1;
        }

        fn framebuffer(self: *@This()) *grid.Framebuffer {
            return self.fb;
        }

        fn now(_: *@This()) u64 {
            return 42;
        }

        fn waitUntil(self: *@This(), deadline: ?u64) !?Signal {
            if (deadline != null and deadline.? <= self.now()) return null;
            if (self.signals.len == 0) return error.UnexpectedWait;
            const signal = self.signals[0];
            self.signals = self.signals[1..];
            return signal;
        }
    };
    var fb: grid.Framebuffer = try .init(t.allocator, 30, 2);
    defer fb.deinit();
    var ctx: Context = .init(t.allocator);
    defer ctx.deinit();
    var terminal = Fake{ .fb = &fb, .signals = &.{} };
    try t.expect(try beginNext(&terminal, &ctx));
    try ctx.copyToClipboardFmt("file:{d}", .{42});
    try t.expectEqual(1, terminal.copies);
    _ = ctx.inputText("Query", "");
    try ctx.endFrame(&fb);

    terminal.signals = &.{
        .{ .key = .{ .codepoint = '猫' } },
        .wake,
        .resize,
        .{ .key = .{ .codepoint = '/', .shifted_codepoint = '?', .mods = .{ .shift = true } } },
        keySignal(.{ .codepoint = 'g', .mods = .{ .ctrl = true } }),
        keySignal(.{ .codepoint = 'c', .mods = .{ .ctrl = true } }),
        keySignal(.{ .codepoint = 'c', .mods = .{ .ctrl = true } }),
    };
    try t.expect(try beginNext(&terminal, &ctx));
    try t.expectEqualStrings("猫", ctx.inputText("Query", "").value);
    try ctx.endFrame(&fb);
    terminal.redraw = true;
    try t.expect(try beginNext(&terminal, &ctx));
    try ctx.endFrame(&fb);
    try t.expectEqual(6, terminal.signals.len);
    for (0..2) |_| {
        try t.expect(try beginNext(&terminal, &ctx));
        try ctx.endFrame(&fb);
    }
    ctx.quit_on_ctrl_c = false;
    for ([_]Context.Key{ .char('?'), .ctrl('g'), .ctrl('c') }) |key| {
        try t.expect(try beginNext(&terminal, &ctx));
        try t.expect(ctx.shortcut(key));
        try ctx.endFrame(&fb);
        try t.expect(ctx.framePending());
        try t.expect(try beginNext(&terminal, &ctx));
        try t.expect(!ctx.shortcut(key));
        try ctx.endFrame(&fb);
        try t.expect(!ctx.framePending());
    }
    ctx.quit_on_ctrl_c = true;
    try t.expect(!try beginNext(&terminal, &ctx));
    ctx.requestQuit();
    try t.expect(!try beginNext(&terminal, &ctx));
}

test "terminal deadline wait times out and leaves racing events in the queue" {
    const t = std.testing;
    const io = t.io;
    var loop: vx.Loop(Input) = undefined;
    loop.queue = InputQueue.init(io);
    try t.expect(try readUntil(io, &loop, 0) == null);
    const start: u64 = @intCast(std.Io.Timestamp.now(io, .awake).toNanoseconds());
    try t.expect(try readUntil(io, &loop, start + std.time.ns_per_ms) == null);
    try loop.postEvent(.wake);
    try t.expect((try readUntil(io, &loop, 0)).? == .wake);
    const Poster = struct {
        fn run(q: *vx.Loop(Input)) !void {
            try std.Io.sleep(t.io, .fromMilliseconds(2), .awake);
            try q.postEvent(.wake);
        }
    };
    var poster = try io.concurrent(Poster.run, .{&loop});
    defer _ = poster.cancel(io) catch {};
    try t.expect((try readUntil(io, &loop, start + 2 * std.time.ns_per_s)).? == .wake);
}

test "terminal drains only matching ready wheel reports and retains the next input" {
    const t = std.testing;
    var term: Terminal = undefined;
    term.io = t.io;
    term.loop.queue = InputQueue.init(t.io);
    term.gpa = t.allocator;
    term.last_paste = null;
    term.lookahead = null;
    var mouse: vx.Mouse = .{ .col = 5, .row = 3, .type = .press, .button = .wheel_down, .mods = .{} };
    for (0..3) |_| try term.loop.postEvent(.{ .mouse = mouse });
    mouse.col += 1;
    try term.loop.postEvent(.{ .mouse = mouse });
    mouse.button = .wheel_up;
    try term.loop.postEvent(.{ .mouse = mouse });
    try term.loop.postEvent(.{ .paste = try t.allocator.dupe(u8, "paste") });
    try term.loop.postEvent(.{ .mouse = mouse });
    try term.loop.postEvent(.wake);
    try t.expectEqual(3, (try term.waitUntil(0)).?.input.wheel.lines);
    const moved = (try term.waitUntil(0)).?.input.wheel;
    try t.expectEqual(6, moved.pos.x);
    try t.expectEqual(1, moved.lines);
    try t.expectEqual(-1, (try term.waitUntil(0)).?.input.wheel.lines);
    try t.expectEqualStrings("paste", (try term.waitUntil(0)).?.input.paste);
    try t.expectEqual(-1, (try term.waitUntil(0)).?.input.wheel.lines);
    try t.expect((try term.waitUntil(0)).? == .wake);
    try t.expect(try term.waitUntil(0) == null);
}

test "clipboard replies cross the 1024-byte read boundary without losing the next key" {
    const t = std.testing;
    var term: Terminal = undefined;
    term.io = t.io;
    term.loop.queue = InputQueue.init(t.io);
    term.gpa = t.allocator;
    term.last_paste = null;
    term.lookahead = null;
    var parser: vx.Parser = .{};
    defer parser.deinit();

    const text: [4096]u8 = @splat('a');
    var encoded: [std.base64.standard.Encoder.calcSize(text.len)]u8 = undefined;
    for ([_]usize{ 759, 760, 4096 }) |size| {
        const payload = std.base64.standard.Encoder.encode(&encoded, text[0..size]);
        for ([_][]const u8{ "\x1b\\", "\x07" }) |end| {
            const reply = try std.fmt.allocPrint(t.allocator, "\x1b]52;c;{s}{s}z", .{ payload, end });
            defer t.allocator.free(reply);
            // Stop the first batch after ESC (or BEL). A pending ESC stays
            // in the read buffer until the rest of the terminator arrives.
            var offset: usize = 0;
            for ([_]usize{ reply.len - end.len, reply.len }) |limit| {
                while (offset < limit) {
                    const chunk = reply[offset..@min(offset + 1024, limit)];
                    const result = try parser.parse(chunk, t.allocator);
                    if (result.n == 0) {
                        try t.expectEqualStrings("\x1b", chunk);
                        break;
                    }
                    offset += result.n;
                    if (result.event) |event| switch (event) {
                        .clipboard => |contents| try term.loop.postEvent(.{ .clipboard = contents }),
                        .key_press => |key| try term.loop.postEvent(.{ .key_press = key }),
                        else => return error.UnexpectedEvent,
                    };
                }
            }
            try t.expectEqualStrings(text[0..size], (try term.waitUntil(0)).?.input.paste);
            try t.expectEqual('z', (try term.waitUntil(0)).?.key.codepoint);
            try t.expect(try term.waitUntil(0) == null);
        }
    }
}
