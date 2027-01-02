const std = @import("std");
const tui = @import("slimtui");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const std_options: std.Options = .{ .log_level = .warn };

const History = struct {
    const capacity = 4096;
    const max_line = 8192;
    const Line = std.ArrayList(u8);

    rows: [capacity]Line = @splat(.empty),
    first: usize = 0,
    count: usize = 0,
    dropped: usize = 0,
    new_line: bool = true,

    fn deinit(self: *History, gpa: Allocator) void {
        for (&self.rows) |*row| row.deinit(gpa);
    }

    fn line(self: *const History, i: usize) []const u8 {
        return std.mem.trimEnd(u8, self.rows[(self.first + i) % capacity].items, "\r");
    }

    // Keep an unfinished final row so a later read can complete it.
    fn append(self: *History, gpa: Allocator, data: []const u8) !void {
        var rest = data;
        while (rest.len > 0) {
            if (self.new_line) {
                if (self.count == capacity) {
                    self.first = (self.first + 1) % capacity;
                    self.dropped += 1;
                } else self.count += 1;
                self.rows[(self.first + self.count - 1) % capacity].clearRetainingCapacity();
            }
            const row = &self.rows[(self.first + self.count - 1) % capacity];
            const n = std.mem.findScalar(u8, rest, '\n') orelse rest.len;
            try row.appendSlice(gpa, rest[0..@min(n, max_line - row.items.len)]);
            self.new_line = n < rest.len;
            rest = rest[n + @as(usize, @intFromBool(self.new_line)) ..];
        }
    }

    fn sample(self: *History, gpa: Allocator) !void {
        const n = self.dropped + self.count + 1;
        const messages = [_][]const u8{
            "\x1b[32m INFO\x1b[0m  api       GET /projects             200",
            "\x1b[36mDEBUG\x1b[0m  cache     hit  ·  project index",
            "\x1b[32m INFO\x1b[0m  worker    indexing src/main.zig",
            "\x1b[1;93m WARN\x1b[0m  db        slow query  ·  \x1b[38;5;215m310 ms\x1b[0m",
            "\x1b[32m INFO\x1b[0m  api       GET /status               200",
            "\x1b[36mDEBUG\x1b[0m  queue     waiting for work",
            "\x1b[1;97;41mERROR\x1b[0m  worker    upstream timeout  ·  retrying",
            "\x1b[32m INFO\x1b[0m  worker    \x1b[38;2;80;210;160mretry succeeded\x1b[0m",
        };
        var buf: [160]u8 = undefined;
        try self.append(gpa, try std.fmt.bufPrint(&buf, "\x1b[2m{d:0>6}\x1b[0m  {s}\n", .{ n, messages[(n - 1) % messages.len] }));
    }
};

const Viewer = struct {
    history: History = .{},
    text_builder: tui.TextBuilder = .empty,
    scroll: tui.Viewport = .{},
    follow: bool = true,
    offset: u64 = 0,
    last_drop: usize = 0,

    fn deinit(self: *Viewer, gpa: Allocator) void {
        self.text_builder.deinit(gpa);
        self.history.deinit(gpa);
    }

    fn updateFile(self: *Viewer, gpa: Allocator, io: Io, file: Io.File) !void {
        const size = (try file.stat(io)).size;
        const limit = 1024 * 1024;
        if (size < self.offset or size - self.offset > limit) {
            self.history.deinit(gpa);
            self.history = .{};
            self.scroll = .{};
            self.last_drop = 0;
            self.offset = size -| limit;
        }
        var buf: [16384]u8 = undefined;
        while (self.offset < size) {
            const n = try file.readPositionalAll(io, buf[0..@min(buf.len, size - self.offset)], self.offset);
            if (n == 0) break;
            try self.history.append(gpa, buf[0..n]);
            self.offset += n;
        }
    }

    fn draw(self: *Viewer, gpa: Allocator, ctx: *tui.Context, name: []const u8) !void {
        const h = &self.history;
        self.scroll.discard(h.dropped - self.last_drop);
        self.last_drop = h.dropped;
        if (ctx.shortcut(.escape)) ctx.requestQuit();
        const toggled = ctx.checkbox("Follow", &self.follow);
        ctx.sameLine();
        ctx.textFmt("  {s}", .{name});
        const area = ctx.contentRect().insetRows(1, 1);
        const range = ctx.viewport(area, &self.scroll, h.count, .{
            .keyboard = true,
            .follow = self.follow,
            .to_end = toggled and self.follow,
        });
        if (area.height == 0) return;
        for (range.start..range.end, 0..) |index, i| {
            try self.text_builder.setAnsi(gpa, h.line(index));
            ctx.line(area, i, self.text_builder.view(), .{});
        }
        if (h.count == 0) ctx.line(area, 0, "Waiting for log output…", .{ .dim = true });
        const live = self.follow and self.scroll.atEnd();
        const status = if (live) "LIVE" else if (self.follow) "PAUSED" else "MANUAL";
        var buf: [160]u8 = undefined;
        const footer = std.fmt.bufPrint(&buf, " {s}  {d}/{d}   ↑↓ PgUp/PgDn   Home/End   Space Follow   Esc Quit", .{
            status, h.dropped + range.end, h.dropped + h.count,
        }) catch unreachable;
        ctx.line(ctx.contentRect().lastRow(), 0, footer, .{
            .fg = .{ .index = 0 },
            .bg = .{ .index = if (live) 6 else 3 },
            .bold = true,
        });
    }
};

// The worker observes size only. All reads and UI state stay on the main thread.
const Watch = struct {
    io: Io,
    terminal: *tui.Terminal,
    file: Io.File,
    stopped: std.atomic.Value(bool) = .init(false),

    fn run(self: *Watch, initial: u64) void {
        var previous = initial;
        while (!self.stopped.load(.acquire)) {
            Io.sleep(self.io, .fromMilliseconds(250), .real) catch return;
            const stat = self.file.stat(self.io) catch {
                self.terminal.wake() catch {};
                return;
            };
            if (previous == stat.size) continue;
            previous = stat.size;
            self.terminal.wake() catch return;
        }
    }
};

pub fn main(process: std.process.Init) !void {
    const args = try process.minimal.args.toSlice(process.arena.allocator());
    const io = process.io;
    const gpa = process.gpa;
    if (args.len > 2) return error.ExpectedOneLogPath;
    const file = if (args.len == 2) blk: {
        const cwd = Io.Dir.cwd();
        if ((try cwd.statFile(io, args[1], .{})).kind != .file) return error.ExpectedRegularFile;
        break :blk try cwd.openFile(io, args[1], .{ .allow_directory = false });
    } else null;
    defer if (file) |f| f.close(io);
    var app: Viewer = .{};
    defer app.deinit(gpa);
    if (file) |f| {
        try app.updateFile(gpa, io, f);
    } else {
        for (0..100) |_| try app.history.sample(gpa);
    }
    const terminal = try tui.Terminal.init(process);
    defer terminal.deinit();
    var ctx: tui.Context = .init(gpa);
    defer ctx.deinit();
    var watch: Watch = undefined;
    const worker = if (file) |f| blk: {
        watch = .{ .io = io, .terminal = terminal, .file = f };
        break :blk try std.Thread.spawn(.{}, Watch.run, .{ &watch, app.offset });
    } else null;
    defer if (worker) |thread| {
        watch.stopped.store(true, .release);
        terminal.stop();
        thread.join();
    };
    const interval = 250 * std.time.ns_per_ms;
    var next_sample = terminal.now() + interval;
    while (try terminal.nextFrame(&ctx)) {
        const fb = terminal.framebuffer();
        if (file) |f| {
            try app.updateFile(gpa, io, f);
        } else {
            if (ctx.now >= next_sample) {
                try app.history.sample(gpa);
                next_sample = ctx.now + interval;
            }
            ctx.wakeAt(next_sample);
        }
        try app.draw(gpa, &ctx, if (file != null) args[1] else "Log viewer  /  demo");
        try ctx.endFrame(fb);
        try terminal.present();
    }
}

const t = std.testing;

fn frame(app: *Viewer, ctx: *tui.Context, fb: *tui.Framebuffer, events: []const tui.Event) !void {
    try ctx.replay(fb, app, drawTest, .{ .events = events });
}

fn drawTest(app: *Viewer, ctx: *tui.Context) !void {
    try app.draw(t.allocator, ctx, "test");
}

test "scroll before append, return to follow, disable and re-enable" {
    var app: Viewer = .{};
    defer app.deinit(t.allocator);
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 48, 5);
    defer fb.deinit();
    try app.history.append(t.allocator, "0\n1\n2\n3\n4\n");
    try frame(&app, &ctx, &fb, &.{});
    try t.expectEqual(2, app.scroll.top);
    try app.history.append(t.allocator, "5\n6\n");
    try frame(&app, &ctx, &fb, &.{.press(.up)});
    try t.expectEqual(1, app.scroll.top);
    try app.history.append(t.allocator, "7\n");
    try frame(&app, &ctx, &fb, &.{});
    try t.expectEqualStrings("1", fb.cell(0, 1).?.char.grapheme);
    try t.expect(!app.scroll.atEnd());
    try frame(&app, &ctx, &fb, &.{.press(.page_down)});
    try t.expectEqual(4, app.scroll.top);
    try app.history.append(t.allocator, "8\n");
    try frame(&app, &ctx, &fb, &.{.press(.down)});
    try t.expectEqual(6, app.scroll.top);
    try frame(&app, &ctx, &fb, &.{.press(.space)});
    try app.history.append(t.allocator, "9\n");
    try frame(&app, &ctx, &fb, &.{});
    try t.expect(!app.follow and app.scroll.top == 6);
    try frame(&app, &ctx, &fb, &.{.press(.space)});
    try t.expect(app.follow and app.scroll.top == 7);
    try frame(&app, &ctx, &fb, &.{.{ .wheel = .{ .pos = .{ .x = 0, .y = 1 }, .lines = -3 } }});
    try t.expectEqual(4, app.scroll.top);
    try fb.resize(1, 1);
    try frame(&app, &ctx, &fb, &.{});
    try fb.resize(36, 6);
    try frame(&app, &ctx, &fb, &.{});
    try t.expectEqual(4, app.scroll.top);
    try frame(&app, &ctx, &fb, &.{.press(.end)});
    try t.expectEqual(6, app.scroll.top);
    try frame(&app, &ctx, &fb, &.{.press(.escape)});
    try t.expect(ctx.quitRequested());
}

test "file reads join unfinished UTF-8 lines and restart on truncation" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.createFile(t.io, "output", .{ .read = true });
    defer file.close(t.io);
    var app: Viewer = .{};
    defer app.deinit(t.allocator);
    try file.writePositionalAll(t.io, "a\r\n\xe7", 0);
    try app.updateFile(t.allocator, t.io, file);
    try t.expectEqualStrings("a", app.history.line(0));
    try file.writePositionalAll(t.io, "\x8c\xab\n\n", 4);
    try app.updateFile(t.allocator, t.io, file);
    try t.expectEqual(3, app.history.count);
    try t.expectEqualStrings("猫", app.history.line(1));
    try t.expectEqualStrings("", app.history.line(2));
    try file.setLength(t.io, 1);
    try app.updateFile(t.allocator, t.io, file);
    try t.expectEqual(1, app.history.count);
    try t.expectEqualStrings("a", app.history.line(0));
}

test "history bounds long lines and anchors retained rows when wrapping" {
    var app: Viewer = .{};
    defer app.deinit(t.allocator);
    const h = &app.history;
    const long: [History.max_line + 20]u8 = @splat('a');
    try h.append(t.allocator, &long);
    try h.append(t.allocator, "\nkeep\n");
    try t.expectEqual(History.max_line, h.line(0).len);
    for (2..History.capacity) |_| try h.append(t.allocator, "b\n");
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 20, 6);
    defer fb.deinit();
    try frame(&app, &ctx, &fb, &.{});
    try frame(&app, &ctx, &fb, &.{.press(.home)});
    try frame(&app, &ctx, &fb, &.{.press(.down)});
    try h.append(t.allocator, "tail\n");
    try frame(&app, &ctx, &fb, &.{});
    try t.expectEqual(History.capacity, h.count);
    try t.expectEqualStrings("keep", h.line(app.scroll.top));
    try t.expectEqualStrings("tail", h.line(h.count - 1));
}

test "rendered rows survive reuse of the text builder" {
    var app: Viewer = .{};
    defer app.deinit(t.allocator);
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 24, 5);
    defer fb.deinit();

    try app.history.append(t.allocator, "\x1b[31mred\nplain\n\x1b[32mgreen\n");
    try frame(&app, &ctx, &fb, &.{});
    try t.expectEqualStrings("r", fb.cell(0, 1).?.char.grapheme);
    try t.expectEqual(1, fb.cell(0, 1).?.style.fg.index);
    try t.expectEqualStrings("p", fb.cell(0, 2).?.char.grapheme);
    try t.expectEqualStrings("g", fb.cell(0, 3).?.char.grapheme);
    try t.expectEqual(2, fb.cell(0, 3).?.style.fg.index);
}
