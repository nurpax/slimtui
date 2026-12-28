const std = @import("std");
const tui = @import("slimtui");
const Counter = @import("counter.zig").Counter;

test "replay changes step, increments twice, decrements and quits before next input" {
    const gpa = std.testing.allocator;
    var ctx: tui.Context = .init(gpa);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(gpa, 32, 5);
    defer fb.deinit();
    var app: Counter = .{};
    const events = [_]tui.Event{
        .press(.space), .press(.tab),   .press(.enter), .press(.enter),
        .press(.tab),   .press(.enter), .press(.tab),   .press(.enter),
        .press(.tab),
    };
    for (0..events.len + 1) |i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (i == 0) &events else &.{} });
        app.draw(&ctx);
        try ctx.endFrame(&fb);
        if (i == 4) {
            const row = try fb.rowText(gpa, 3);
            defer gpa.free(row);
            try std.testing.expect(std.mem.startsWith(u8, row, "Value: 20"));
            try std.testing.expectEqual(ctx.getId(.{ .str = "Increment" }), ctx.focusedId().?);
        }
        if (!ctx.framePending()) break;
    }
    try std.testing.expectEqual(10, app.value);
    try std.testing.expect(app.step_by_ten and ctx.quitRequested());
    try std.testing.expect(ctx.hasPendingInput());
}

test "arrows move spatially without wrapping or activating controls" {
    const gpa = std.testing.allocator;
    var ctx: tui.Context = .init(gpa);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(gpa, 32, 5);
    defer fb.deinit();
    var app: Counter = .{};
    const events = [_]tui.Event{ .press(.up), .press(.down), .press(.right), .press(.right), .press(.left), .press(.right), .press(.down), .press(.down), .press(.up) };
    const positions = [_][2]i32{ .{ 0, 1 }, .{ 0, 1 }, .{ 0, 2 }, .{ 14, 2 }, .{ 14, 2 }, .{ 0, 2 }, .{ 14, 2 }, .{ 0, 4 }, .{ 0, 4 }, .{ 0, 2 } };
    for (positions, 0..) |pos, i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (i == 0) &events else &.{} });
        app.draw(&ctx);
        try ctx.endFrame(&fb);
        const style = fb.cell(pos[0], pos[1]).?.style;
        try std.testing.expectEqual(4, style.bg.index);
        try std.testing.expectEqual(15, style.fg.index);
        try std.testing.expect(fb.cell(if (pos[0] == 0 and pos[1] == 2) 14 else 0, 2).?.style.bg == .default);
    }
    try std.testing.expect(app.value == 0 and !app.step_by_ten and !ctx.quitRequested());
}
