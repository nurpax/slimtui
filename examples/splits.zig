const std = @import("std");
const tui = @import("slimtui");

pub const std_options: std.Options = .{ .log_level = .warn };

const boxes = [_]tui.BoxStyle{ .single, .heavy, .double, .ascii };
const Demo = struct {
    box: usize = 0,

    fn draw(self: *Demo, ctx: *tui.Context) void {
        if (ctx.shortcut(.char('q')) or ctx.shortcut(.escape)) ctx.requestQuit();
        if (ctx.shortcut(.char('b'))) self.box = (self.box + 1) % boxes.len;
        if (ctx.shortcut(.left)) ctx.moveDivider(.x, -2);
        if (ctx.shortcut(.right)) ctx.moveDivider(.x, 2);
        if (ctx.shortcut(.up)) ctx.moveDivider(.y, -1);
        if (ctx.shortcut(.down)) ctx.moveDivider(.y, 1);

        // Stack two rows, each with its own independently draggable divider.
        ctx.style.divider_box = boxes[self.box];
        ctx.style.divider.fg = .{ .index = 117 };
        const rows = ctx.split("rows", .{ .axis = .y, .height = -1, .min_first = 2, .min_second = 2 });
        const top = ctx.split("top", .{ .axis = .x, .area = rows.first, .min_first = 8, .min_second = 8 });
        const bottom = ctx.split("bottom", .{ .axis = .x, .area = rows.second, .min_first = 8, .min_second = 8 });

        // A resize can hide the focused pane and clear focus.
        // Give pane A focus when it returns.
        if (ctx.focusedId() == null) ctx.focusNextItem(.always);
        pane(ctx, "A", top.first);
        pane(ctx, "B", top.second);
        pane(ctx, "C", bottom.first);
        pane(ctx, "D", bottom.second);
        ctx.line(ctx.contentRect().lastRow(), 0, " Tab/click focus   Arrows resize   Drag dividers   b style   q quit", .{
            .fg = .{ .index = 255 },
            .bg = .{ .index = 24 },
        });
    }

    fn pane(ctx: *tui.Context, name: []const u8, area: tui.Rect) void {
        const focused = ctx.focusRegion(name, area);
        const style: tui.CellStyle = if (focused)
            .{ .fg = .{ .index = 16 }, .bg = .{ .index = 117 }, .bold = true }
        else
            .{ .fg = .{ .index = 252 }, .bg = .{ .index = 238 } };
        var buf: [48]u8 = undefined;
        const label = std.fmt.bufPrint(&buf, " {s}   {d} × {d}", .{ name, area.width, area.height }) catch unreachable;
        ctx.line(area, 0, label, style);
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

test "arrow movement preserves focus and separates aligned junctions" {
    const t = std.testing;
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 41, 12);
    defer fb.deinit();
    var demo: Demo = .{};
    const steps = [_]struct { event: ?tui.Event, pane: []const u8, x: i32, y: i32 }{
        .{ .event = null, .pane = "A", .x = 20, .y = 5 },
        .{ .event = .press(.right), .pane = "A", .x = 22, .y = 5 },
        .{ .event = .press(.left), .pane = "A", .x = 20, .y = 5 },
        .{ .event = .press(.down), .pane = "A", .x = 20, .y = 6 },
        .{ .event = .press(.up), .pane = "A", .x = 20, .y = 5 },
        .{ .event = .press(.tab), .pane = "B", .x = 20, .y = 5 },
        .{ .event = .press(.right), .pane = "B", .x = 22, .y = 5 },
        .{ .event = .press(.left), .pane = "B", .x = 20, .y = 5 },
    };
    for (steps) |step| {
        var events: []const tui.Event = if (step.event) |e| &.{e} else &.{};
        while (true) {
            ctx.beginFrame(.{ .size = fb.size(), .events = events });
            demo.draw(&ctx);
            try ctx.endFrame(&fb);
            if (!ctx.framePending()) break;
            events = &.{};
        }
        try t.expectEqual(ctx.getId(.{ .str = step.pane }), ctx.focusedId().?);
        try t.expectEqualStrings(if (step.x == 20) "┼" else "┬", fb.cell(20, step.y).?.char.grapheme);
        if (step.x != 20) try t.expectEqualStrings("┴", fb.cell(step.x, step.y).?.char.grapheme);
    }
}
