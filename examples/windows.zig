// A small settings panel and a live, horizontally scrollable preview.
const std = @import("std");
const tui = @import("slimtui");
pub const std_options: std.Options = .{ .log_level = .warn };

const Demo = struct {
    border: bool = true,
    numbers: bool = true,
    bold: bool = false,
    horizontal: bool = true,
    show_bars: bool = true,
    enabled: [32]bool = @splat(true),

    fn draw(self: *Demo, ctx: *tui.Context) void {
        if (ctx.shortcut(.char('q')) or ctx.shortcut(.escape)) ctx.requestQuit();
        if (ctx.shortcut(.char('1'))) _ = ctx.focusWindow("settings");
        if (ctx.shortcut(.char('2'))) _ = ctx.focusWindow("preview");

        const panes = ctx.split("main", .{ .height = -1, .initial_cells = 28, .resize = .keep_first, .min_first = 12, .min_second = 8 });
        if (ctx.beginChild("settings", .{ .area = panes.first, .border = true })) {
            defer ctx.endChild();
            ctx.text("Preview options");
            _ = ctx.checkbox("Border", &self.border);
            _ = ctx.checkbox("Line numbers", &self.numbers);
            _ = ctx.checkbox("Bold", &self.bold);
            _ = ctx.checkbox("Horizontal scroll", &self.horizontal);
            _ = ctx.checkbox("Show scrollbars", &self.show_bars);
            ctx.text("Visible rows");
            var label: [24]u8 = undefined;
            for (&self.enabled, 1..) |*enabled, i| {
                _ = ctx.checkbox(std.fmt.bufPrint(&label, "Row {d}", .{i}) catch unreachable, enabled);
            }
        }

        const bars: tui.Scrollbar = if (self.show_bars) .auto else .never;
        if (ctx.beginChild("preview", .{
            .area = panes.second,
            .focusable = true,
            .border = self.border,
            .scroll_x = self.horizontal,
            .scrollbar_x = bars,
            .scrollbar_y = bars,
        })) {
            defer ctx.endChild();
            const style = ctx.style.text;
            defer ctx.style.text = style;
            ctx.style.text.bold = self.bold;
            var buf: [16]u8 = undefined;
            for (self.enabled, 1..) |enabled, i| {
                if (!enabled) continue;
                if (self.numbers) {
                    ctx.style.text.fg = .{ .index = 117 };
                    ctx.text(std.fmt.bufPrint(&buf, "{d:2} ", .{i}) catch unreachable);
                    ctx.sameLine();
                }
                ctx.style.text.fg = .{ .index = @intCast(65 + i) };
                ctx.text("The quick brown fox jumps over the lazy dog.");
            }
        }
        const keys = if (ctx.isChildFocused("preview")) " Arrows pan  PgUp/PgDn scroll " else " Up/Down select  Space toggle ";
        const bar = ctx.contentRect().lastRow();
        ctx.line(bar, 0, " 1 Settings  2 Preview  q Quit ", .{ .bg = .{ .index = 24 } });
        if (bar.width >= 64) ctx.lineRight(bar.splitAtColumn(32)[1], 0, keys, .{ .bg = .{ .index = 24 } });
    }
};

pub fn main(process: std.process.Init) !void {
    const terminal = try tui.Terminal.init(process);
    defer terminal.deinit();
    var ctx: tui.Context = .init(process.gpa);
    defer ctx.deinit();
    var demo: Demo = .{};
    while (try terminal.nextFrame(&ctx)) {
        demo.draw(&ctx);
        try ctx.endFrame(terminal.framebuffer());
        try terminal.present();
    }
}

test "switching windows restores the checkbox and scrolls the preview independently" {
    const t = std.testing;
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 55, 10);
    defer fb.deinit();
    var demo: Demo = .{};
    var saved: ?tui.Id = null;
    for ([_]?tui.Event{ null, .press(.down), .press(.char('2')), .press(.end), .press(.right), .press(.char('1')), .press(.space) }, 0..) |event, i| {
        var input: []const tui.Event = if (event) |e| &.{e} else &.{};
        for (0..5) |_| {
            ctx.beginFrame(.{ .size = fb.size(), .events = input });
            demo.draw(&ctx);
            try ctx.endFrame(&fb);
            try t.expectEqual(0, ctx.idConflicts().len);
            if (!ctx.framePending()) break;
            input = &.{};
        } else return error.Unsettled;
        if (i == 1) saved = ctx.focusedId();
        if (i == 3 or i == 4) {
            try t.expect(ctx.isChildFocused("preview"));
            const row = try fb.rowText(t.allocator, 6);
            defer t.allocator.free(row);
            try t.expect(std.mem.find(u8, row, if (i == 3) "32  The" else "2  The") != null);
        }
        if (i == 5) try t.expectEqual(saved, ctx.focusedId());
    }
    try t.expect(!demo.numbers);
}
