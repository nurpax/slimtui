const std = @import("std");
const tui = @import("slimtui");

pub const std_options: std.Options = .{ .log_level = .warn };

const lines = [_][]const u8{
    "apple pie",
    "pear tart",
    "apple crumble",
    "lemon tart",
    "apple cake",
};

const Find = struct {
    query: tui.FixedTextBuffer(256) = .{},
    selected: ?usize = null,

    fn draw(self: *Find, ctx: *tui.Context) void {
        const result = ctx.inputTextInto("Find", self.query.view(), .{ .width = 24 });
        if (result.changed) self.selected = null;
        const query = self.query.slice();
        const next = ctx.buttonEx("Find Next", .{ .shortcut = .enter });
        ctx.sameLine();
        if (ctx.buttonEx("Quit", .{ .shortcut = .escape })) ctx.requestQuit();

        if (result.submitted or next) {
            const start = if (self.selected) |index| index + 1 else 0;
            for (0..lines.len) |offset| {
                const index = (start + offset) % lines.len;
                if (std.mem.indexOf(u8, lines[index], query) != null) {
                    self.selected = index;
                    break;
                }
            }
        }
        _ = ctx.reserve(.{});
        var matches: usize = 0;
        for (lines, 0..) |line, index| {
            if (std.mem.indexOf(u8, line, query) == null) continue;
            matches += 1;
            ctx.textFmt("{s} {s}", .{ if (self.selected == index) ">" else " ", line });
        }
        if (matches == 0) ctx.text("No matches");
        ctx.textFmt("Matches: {d}", .{matches});
        ctx.text("Enter: next   Tab: focus   Esc: quit");
    }
};

pub fn main(process: std.process.Init) !void {
    const terminal = try tui.Terminal.init(process);
    defer terminal.deinit();
    var ctx: tui.Context = .init(process.gpa);
    defer ctx.deinit();
    var app: Find = .{};
    while (try terminal.nextFrame(&ctx)) {
        app.draw(&ctx);
        try ctx.endFrame(terminal.framebuffer());
        try terminal.present();
    }
}
