const std = @import("std");
const t = std.testing;
const ui = @import("root.zig");
const grid = @import("grid.zig");
const a = t.allocator;

fn expectRow(fb: *const ui.Framebuffer, row: i32, expected: []const u8) !void {
    const actual = try fb.rowText(a, row);
    defer a.free(actual);
    try t.expectEqualStrings(expected, actual);
}

test "screen, capture and resize own independent UTF-8 bytes" {
    var fb: ui.Framebuffer = try .init(a, 6, 1);
    defer fb.deinit();
    fb.paint(.{ .x = 1, .y = 0 }, "猫é", .{ .bold = true });
    try expectRow(&fb, 0, " 猫é  ");
    try t.expectEqual(0, fb.cell(2, 0).?.char.width);
    var saved = try fb.capture(a);
    defer saved.deinit();
    try fb.resize(1, 1);
    try expectRow(&saved, 0, " 猫é  ");
    try t.expect(saved.cell(1, 0).?.style.bold);
    try expectRow(&fb, 0, " ");
    try t.expectError(error.InvalidRow, fb.rowText(a, 1));
}

test "borrowed framebuffer leaves screen lifetime and resize to the caller" {
    var screen: @import("vaxis").Screen = try .init(a, try grid.winsize(4, 1));
    defer screen.deinit(a);
    {
        var fb = ui.Framebuffer.initBorrowed(a, screen);
        defer fb.deinit();
        fb.paint(.{ .x = 0, .y = 0 }, "live", .{});
        try t.expectError(error.BorrowedScreen, fb.resize(8, 2));
        try expectRow(&fb, 0, "live");
        try t.expectEqualStrings("l", screen.buf[0].char.grapheme);
    }
    screen.clear();
    screen.writeCell(0, 0, .{ .char = .{ .grapheme = "x", .width = 1 } });
    try t.expectEqualStrings("x", screen.buf[0].char.grapheme);
}

test "wide glyphs leave no halves or stale neighbors" {
    var fb: ui.Framebuffer = try .init(a, 4, 1);
    defer fb.deinit();
    fb.paint(.{ .x = 0, .y = 0 }, "abcd", .{ .bg = .{ .index = 4 }, .bold = true });
    fb.paint(.{ .x = -1, .y = 0 }, "猫ab猫", .{});
    try expectRow(&fb, 0, " ab ");
    for (fb.screen.buf) |c| {
        try t.expectEqual(4, c.style.bg.index);
        try t.expect(!c.style.bold);
    }
    fb.paint(.{ .x = 0, .y = 0 }, "猫猫", .{});
    fb.paint(.{ .x = 1, .y = 0 }, "xy", .{ .bg = .default });
    try expectRow(&fb, 0, " xy ");
    try t.expect(fb.cell(1, 0).?.style.bg == .default);
}

test "invalid bytes and control codes render safely" {
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const text = grid.copyText(arena.allocator(), "a\xffb\x1bc");
    try t.expectEqualStrings("a�b�c", text);
    try t.expectEqual(5, grid.width(text, .unicode));
}

test "focus wraps, click requires matching release, input is ordered" {
    var fb: ui.Framebuffer = try .init(a, 16, 2);
    defer fb.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var checked = false;
    var clicks: usize = 0;
    const left = ui.Point{ .x = 1, .y = 0 };
    const right = ui.Point{ .x = 10, .y = 0 };
    const events = [_]ui.Event{ .press(.space), .press(.tab), .press(.enter), .press(.enter), .press(.tab), .press(.shift(.tab)), .{ .mouse_down = left }, .{ .mouse_up = right }, .{ .mouse_down = right }, .{ .mouse_up = right } };
    for (0..2 * events.len + 1) |frame| {
        const i = (frame + 1) / 2;
        ctx.beginFrame(.{ .size = fb.size(), .events = if (i == 0) &events else &.{} });
        _ = ctx.checkbox("X", &checked);
        ctx.sameLine();
        if (ctx.button("Y")) clicks += 1;
        try ctx.endFrame(&fb);
        try t.expectEqual(i != 0, checked);
        try t.expectEqual(i < events.len, ctx.hasPendingInput());
        if (i == 5) try t.expect(fb.cell(0, 0).?.style.bold);
        if (i == 6) try t.expect(fb.cell(6, 0).?.style.bold);
        if (i == 7) try t.expect(fb.cell(0, 0).?.style.ul_style == .single);
    }
    try t.expectEqual(3, clicks);
    try expectRow(&fb, 0, "[x] X [ Y ]     ");
}

test "label copies, ID scopes, literal labels and first duplicate wins" {
    var fb: ui.Framebuffer = try .init(a, 16, 5);
    defer fb.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    for (0..2) |frame| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (frame == 1) &.{.press(.enter)} else &.{} });
        try t.expectEqual(0, ctx.idConflicts().len);
        const first_id = ctx.getId(.{ .str = "Go##x" });
        var buf = "Go##x".*;
        try t.expectEqual(frame == 1, ctx.button(&buf));
        buf[0] = 'X';
        try t.expect(!ctx.button("Go##x"));
        try t.expect(!ctx.button("Go##y"));
        ctx.pushId(.{ .int = 1 });
        try t.expect(first_id != ctx.getId(.{ .str = "Go##x" }));
        try t.expect(!ctx.button("Go##x"));
        ctx.popId();
        try t.expect(!ctx.buttonEx("A##B", .{ .id = .{ .int = 1 } }));
        try ctx.endFrame(&fb);
        try t.expectEqual(1, ctx.idConflicts().len);
        const conflict = ctx.idConflicts()[0];
        try t.expectEqual(first_id, conflict.id);
        try t.expectEqual(0, conflict.first.y);
        try t.expectEqual(1, conflict.duplicate.y);
        try expectRow(&fb, 0, "[ Go ]          ");
        try expectRow(&fb, 4, "[ A##B ]        ");
    }
}

test "temporary formatted labels survive arena growth and frame reuse" {
    var fb: ui.Framebuffer = try .init(a, 10, 2);
    defer fb.deinit();
    {
        var ctx: ui.Context = .init(a);
        defer ctx.deinit();
        ctx.beginFrame(.{ .size = fb.size(), .now = 42 });
        try t.expectEqual(42, ctx.now);
        var buf: [16]u8 = undefined;
        for (0..300) |i| {
            const prev = ctx.style.text;
            defer ctx.style.text = prev;
            ctx.style.text.bold = i == 0;
            ctx.text(try std.fmt.bufPrint(&buf, "n={d}", .{i}));
        }
        try ctx.endFrame(&fb);
        ctx.beginFrame(.{ .size = fb.size() });
        ctx.textFmt("new {d}", .{5});
        try expectRow(&fb, 1, "n=1       ");
        try t.expect(fb.cell(0, 0).?.style.bold);
        try t.expect(!fb.cell(0, 1).?.style.bold);
        ctx.popId();
        try t.expectError(error.UnbalancedScope, ctx.endFrame(&fb));
    }
    try expectRow(&fb, 0, "n=0       ");
}

test "extra, wrong and missing scope close preserve last output and recover" {
    var fb: ui.Framebuffer = try .init(a, 8, 1);
    defer fb.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    const id = ctx.getId(.{ .str = "OK" });
    for (0..3) |case| {
        ctx.beginFrame(.{ .size = fb.size() });
        _ = ctx.button("OK");
        try ctx.endFrame(&fb);
        ctx.beginFrame(.{ .size = fb.size() });
        ctx.text("broken");
        switch (case) {
            0 => ctx.popId(),
            1 => {
                ctx.pushId(.{ .int = 23 });
                ctx.endDisabled();
                ctx.popId();
            },
            else => ctx.beginDisabled(true),
        }
        try t.expectError(error.UnbalancedScope, ctx.endFrame(&fb));
        const e = ctx.scope_error.?;
        switch (case) {
            0 => try t.expect(e.open == null and e.closing == .id),
            1 => try t.expect(e.open == .id and e.closing == .disabled),
            else => try t.expect(e.open == .disabled and e.closing == null),
        }
        try expectRow(&fb, 0, "[ OK ]  ");
        try t.expect(fb.cell(0, 0).?.style.bold);
        ctx.beginFrame(.{ .size = fb.size(), .events = &.{.press(.enter)} });
        try t.expect(ctx.scope_error == null);
        try t.expectEqual(id, ctx.getId(.{ .str = "OK" }));
        try t.expect(ctx.button("OK"));
        try ctx.endFrame(&fb);
    }
}

test "keyboard follows stable IDs across reordering and drops removed activations" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 12, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const key: ui.Context.Options = .{ .id = .{ .int = 7 } };
    _ = ctx.buttonEx("first", key);
    _ = ctx.button("other");
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{ .press(.enter), .press(.enter) } });
    try t.expect(!ctx.button("other"));
    try t.expect(ctx.buttonEx("renamed", key));
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size() });
    try t.expect(!ctx.button("other"));
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size() });
    try t.expect(!ctx.buttonEx("first", key));
    try ctx.endFrame(&fb);
}

test "mismatched target and zero-size surface" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 0, 0);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    ctx.text("clipped");
    try ctx.endFrame(&fb);
    try t.expect(fb.cell(0, 0) == null);
    ctx.beginFrame(.{ .size = fb.size() });
    try fb.resize(2, 1);
    try t.expectError(error.SizeMismatch, ctx.endFrame(&fb));
    ctx.beginFrame(.{ .size = fb.size() });
    ctx.text("ok");
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "ok");
}

test "disabling clears focus and keeps the gap in traversal order" {
    for ([_]ui.Event{ .press(.tab), .press(.shift(.tab)) }) |direction| {
        var ctx: ui.Context = .init(a);
        defer ctx.deinit();
        var fb: ui.Framebuffer = try .init(a, 12, 3);
        defer fb.deinit();
        const events = [_]ui.Event{ .press(.tab), .press(.enter), direction };
        for ([_]usize{ 0, 1, 1, 2, 2, 3 }) |frame| {
            ctx.beginFrame(.{ .size = fb.size(), .events = if (frame == 0) &events else &.{} });
            try t.expect(!ctx.button("Open"));
            ctx.beginDisabled(frame >= 2);
            ctx.beginDisabled(false);
            try t.expect(!ctx.button("Save"));
            ctx.endDisabled();
            ctx.endDisabled();
            try t.expect(!ctx.button("Close"));
            try ctx.endFrame(&fb);
            if (frame == 2) {
                try t.expect(ctx.focusedId() == null);
                try t.expect(fb.cell(0, 1).?.style.dim);
            }
        }
        try t.expectEqual(ctx.getId(.{ .str = if (direction.is(.tab)) "Close" else "Open" }), ctx.focusedId().?);
    }
}

test "direct drawing and widgets share order without advancing layout" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 6, 1);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const draw = ctx.drawList();
    draw.text(0, 0, "123456", .{ .bg = .{ .index = 4 } });
    ctx.text("ABC");
    var label = "hi".*;
    draw.text(1, 0, &label, .{ .bold = true });
    label[0] = 'x';
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "Ahi456");
    try t.expectEqual(4, fb.cell(1, 0).?.style.bg.index);
    try t.expect(fb.cell(1, 0).?.style.bold);
}

test "live width policy also controls layout, clipping and multi-cell replacement" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 9, 1);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size(), .width_method = .wcwidth });
    ctx.text("👩‍🚀");
    ctx.sameLine();
    _ = ctx.button("");
    try ctx.endFrame(&fb);
    try t.expectEqual(4, fb.cell(0, 0).?.char.width);
    try t.expectEqualStrings("[", fb.cell(5, 0).?.char.grapheme);
    fb.paint(.{ .x = 3, .y = 0 }, "!", .{});
    try expectRow(&fb, 0, "   ! [  ]");
}

test "disabled input stays inactive on re-enable and removal during drag cancels release" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 16, 1);
    defer fb.deinit();
    const p = ui.Point{ .x = 2, .y = 0 };
    const events = [_]ui.Event{ .{ .mouse_down = p }, .press(.enter), .{ .mouse_up = p }, .press(.enter) };
    for (0..2 * events.len + 1) |frame| {
        const i = (frame + 1) / 2;
        ctx.beginFrame(.{ .size = fb.size(), .events = if (i == 0) &events else &.{} });
        ctx.beginDisabled(i == 2);
        try t.expect(!ctx.button("Save"));
        ctx.endDisabled();
        try ctx.endFrame(&fb);
        if (i >= 2) try t.expect(ctx.focusedId() == null);
    }
}

test "find owns edits and one Enter before either submission order" {
    for ([_]bool{ false, true }) |button_first| {
        var ctx: ui.Context = .init(a);
        defer ctx.deinit();
        var fb: ui.Framebuffer = try .init(a, 32, 2);
        defer fb.deinit();
        var source = "foo".*;
        const batch = [_]ui.Event{ .{ .text = &source }, .press(.backspace), .{ .text = "r" }, .press(.enter), .press(.enter) };
        ctx.beginFrame(.{ .size = fb.size(), .events = &batch });
        @memset(&source, 'X');
        _ = ctx.inputText("Find", "");
        _ = ctx.buttonEx("Find Next", .{ .shortcut = .enter });
        try ctx.endFrame(&fb);
        const focus = ctx.focusedId();
        for (0..3) |i| {
            ctx.beginFrame(.{ .size = fb.size() });
            if (button_first) try t.expect(!ctx.buttonEx("Find Next", .{ .shortcut = .enter }));
            const r = ctx.inputText("Find", if (i == 0) "" else "for");
            try t.expectEqual(i != 1, ctx.hadInput());
            if (!button_first) try t.expect(!ctx.buttonEx("Find Next", .{ .shortcut = .enter }));
            try ctx.endFrame(&fb);
            try t.expectEqualStrings("for", r.value);
            try t.expect(r.submitted == (i != 1) and r.changed == (i == 0));
            try t.expectEqual(focus, ctx.focusedId());
            try t.expectEqual(i < 2, ctx.hasPendingInput());
        }
    }
}

test "short fields edit whole graphemes and refuse oversized insertions" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 7, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputText("##id", "");
    try ctx.endFrame(&fb);
    const events = [_]ui.Event{ .press(.left), .press(.backspace), .{ .text = "猫" }, .{ .text = "too long" } };
    ctx.beginFrame(.{ .size = fb.size(), .events = &events });
    const r = ctx.inputTextEx("##id", "aéb", .{ .max_bytes = 5 });
    _ = ctx.inputText("Other", "independent");
    try ctx.endFrame(&fb);
    try t.expectEqualStrings("a猫b", r.value);
    try t.expect(r.changed and !r.submitted);
    try expectRow(&fb, 0, "a猫b   ");
    try t.expectEqual(117, fb.cell(3, 0).?.style.bg.index);
}

test "paste never submits, Escape passes through and missing field drops Enter" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 32, 2);
    defer fb.deinit();
    const events = [_]ui.Event{ .{ .paste = "build\r\nrelease\n" }, .press(.escape), .press(.enter), .press(.enter) };
    ctx.beginFrame(.{ .size = fb.size(), .events = &events });
    _ = ctx.inputText("Find", "");
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size() });
    const r = ctx.inputText("Find", "");
    try t.expectEqualStrings("build release", r.value);
    try t.expect(!r.submitted);
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputText("Find", "build release");
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size() });
    try t.expect(ctx.buttonEx("Cancel", .{ .shortcut = .escape }));
    try t.expect(!ctx.shortcut(.escape));
    try t.expect(!ctx.inputText("Find", "build release").submitted);
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputText("Find", "build release");
    try ctx.endFrame(&fb);
    for ([_]bool{ false, false, true }) |expected| {
        ctx.beginFrame(.{ .size = fb.size() });
        try t.expectEqual(expected, ctx.buttonEx("Next", .{ .shortcut = .enter }));
        try ctx.endFrame(&fb);
    }
}

test "find keeps the caret in view across wide graphemes and narrow resizes" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 6, 1);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputText("##id", "ab猫c");
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "ab猫c ");
    try t.expectEqual(117, fb.cell(5, 0).?.style.bg.index);

    ctx.beginFrame(.{ .size = fb.size(), .events = &.{.press(.home)} });
    _ = ctx.inputText("##id", "ab猫c");
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "ab猫c ");
    try t.expectEqual(117, fb.cell(0, 0).?.style.bg.index);

    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputText("##id", "ab猫c");
    try ctx.endFrame(&fb);
    try fb.resize(2, 1);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{.press(.end)} });
    _ = ctx.inputText("##id", "ab猫c");
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "c ");
    try t.expectEqual(117, fb.cell(1, 0).?.style.bg.index);
}

test "disabled field cannot edit, submit or pass its pending Enter to another action" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 32, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputText("Find", "");
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{ .{ .text = "a" }, .press(.enter) } });
    try t.expect(!ctx.buttonEx("Find Next", .{ .shortcut = .enter }));
    ctx.beginDisabled(true);
    const result = ctx.inputText("Find", "");
    ctx.endDisabled();
    try ctx.endFrame(&fb);
    try t.expect(!result.submitted and !result.changed and ctx.focusedId() == null);
}

const rows = [_]ui.ListRow{
    .init(.{ .int = 1 }, "a##b", .{}),
    .init(.{ .int = 2 }, "second", .{}),
    .init(.{ .int = 3 }, "third", .{}),
    .init(.{ .int = 4 }, "fourth", .{}),
    .init(.{ .int = 5 }, "fifth", .{}),
    .init(.{ .int = 6 }, "sixth", .{}),
};

fn listFrame(ctx: *ui.Context, fb: *ui.Framebuffer, items: []const ui.ListRow, selected: ?usize, events: []const ui.Event, ms: u64) !ui.ListResult {
    const result = try drawListFrame(ctx, fb, items, selected, events, ms);
    if (ctx.framePending()) _ = try drawListFrame(ctx, fb, items, result.selected, &.{}, ms);
    return result;
}

fn drawListFrame(ctx: *ui.Context, fb: *ui.Framebuffer, items: []const ui.ListRow, selected: ?usize, events: []const ui.Event, ms: u64) !ui.ListResult {
    ctx.beginFrame(.{ .size = fb.size(), .events = events, .now = ms * std.time.ns_per_ms });
    const pane = ctx.split("pane", .{ .resize = .keep_first, .initial_cells = 10, .min_first = 5, .min_second = 5, .height = -1 });
    const result = ctx.list("list", pane.first, items, selected, .{ .header = "Files" });
    _ = ctx.button("Open");
    try ctx.endFrame(fb);
    return result;
}

test "list navigation reveals rows, wheel preserves selection, Enter submits once" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 5);
    defer fb.deinit();
    var result = try listFrame(&ctx, &fb, &rows, 0, &.{}, 0);
    try expectRow(&fb, 1, "> a##b    │         ");
    const focus = ctx.focusedId();
    result = try listFrame(&ctx, &fb, &rows, result.selected, &.{.press(.end)}, 1);
    try t.expectEqual(5, result.selected.?);
    try t.expectEqual(3, result.top);
    try expectRow(&fb, 3, "> sixth   │         ");
    result = try listFrame(&ctx, &fb, &rows, result.selected, &.{.{ .wheel = .{ .pos = .{ .x = 2, .y = 2 }, .lines = -3 } }}, 2);
    try t.expectEqual(0, result.top);
    try t.expectEqual(5, result.selected.?);
    result = try listFrame(&ctx, &fb, &rows, result.selected, &.{}, 3);
    try t.expectEqual(0, result.top);
    result = try listFrame(&ctx, &fb, &rows, result.selected, &.{.press(.up)}, 4);
    try t.expectEqual(4, result.selected.?);
    try t.expectEqual(2, result.top);
    result = try listFrame(&ctx, &fb, &rows, result.selected, &.{.press(.enter)}, 5);
    try t.expect(result.submitted and result.selected.? == 4);
    try t.expectEqual(focus, ctx.focusedId());
    result = try listFrame(&ctx, &fb, &rows, result.selected, &.{.press(.page_up)}, 6);
    try t.expect(!result.submitted and result.selected.? == 1);
}

test "list Enter follows the selected key across reorder and rejects a replacement" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 5);
    defer fb.deinit();
    const reordered = [_]ui.ListRow{ rows[1], rows[0] };
    _ = try listFrame(&ctx, &fb, rows[0..2], 0, &.{}, 0);
    try t.expect((try listFrame(&ctx, &fb, &reordered, 1, &.{.press(.enter)}, 1)).submitted);
    // Same position and caption, different key.
    const replacement = [_]ui.ListRow{ rows[1], .init(rows[2].id, "a##b", .{}) };
    const stale = try listFrame(&ctx, &fb, &replacement, 1, &.{.press(.enter)}, 2);
    try t.expect(!stale.submitted and stale.selected == 1);
    try t.expect((try listFrame(&ctx, &fb, &replacement, 1, &.{.press(.enter)}, 3)).submitted);
}

test "list Enter requires a selection in both frames" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 5);
    defer fb.deinit();
    _ = try listFrame(&ctx, &fb, &rows, 0, &.{}, 0);
    try t.expect(!(try listFrame(&ctx, &fb, &.{}, null, &.{.press(.enter)}, 1)).submitted);
    try t.expect(!(try listFrame(&ctx, &fb, &rows, 0, &.{.press(.enter)}, 2)).submitted);
}

test "empty list keeps one visible tab stop and no selection" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 5);
    defer fb.deinit();
    _ = try listFrame(&ctx, &fb, &rows, 2, &.{}, 0);
    const id = ctx.focusedId();
    const result = try listFrame(&ctx, &fb, &.{}, 2, &.{.press(.down)}, 1);
    try t.expect(result.selected == null);
    try t.expectEqual(id, ctx.focusedId());
    try t.expectEqual(6, fb.cell(0, 0).?.style.bg.index);
    try expectRow(&fb, 1, "          │         ");
    try t.expect(!(try listFrame(&ctx, &fb, &.{}, null, &.{.press(.enter)}, 2)).submitted);
    _ = try listFrame(&ctx, &fb, &.{}, null, &.{.press(.tab)}, 3);
    try t.expectEqual(ctx.getId(.{ .str = "Open" }), ctx.focusedId().?);
    _ = try listFrame(&ctx, &fb, &rows, null, &.{.press(.shift(.tab))}, 4);
    try t.expectEqual(id, ctx.focusedId());
}

test "row clicks require a stable key, double click submits and expiry resets" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 5);
    defer fb.deinit();
    const p: ui.Point = .{ .x = 2, .y = 2 };
    _ = try listFrame(&ctx, &fb, &rows, 0, &.{}, 0);
    _ = try listFrame(&ctx, &fb, &rows, 0, &.{.{ .mouse_down = p }}, 1);
    const stale = try listFrame(&ctx, &fb, rows[1..], 0, &.{.{ .mouse_up = p }}, 2);
    try t.expect(stale.selected.? == 0 and !stale.submitted);
    for ([_]u64{ 10, 610, 700 }, [_]bool{ false, false, true }) |ms, submit| {
        _ = try listFrame(&ctx, &fb, &rows, 0, &.{.{ .mouse_down = p }}, ms);
        const result = try listFrame(&ctx, &fb, &rows, 0, &.{.{ .mouse_up = p }}, ms + 1);
        try t.expectEqual(1, result.selected.?);
        try t.expectEqual(submit, result.submitted);
    }
}

test "sidebar drag leaves focus alone and restores preferred size after resize" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 5);
    defer fb.deinit();
    _ = try listFrame(&ctx, &fb, &rows, 0, &.{}, 0);
    const id = ctx.focusedId();
    _ = try listFrame(&ctx, &fb, &rows, 0, &.{.{ .mouse_down = .{ .x = 10, .y = 2 } }}, 1);
    _ = try listFrame(&ctx, &fb, &rows, 0, &.{.{ .mouse_drag = .{ .x = 60, .y = 9 } }}, 2);
    try t.expectEqualStrings("│", fb.cell(14, 1).?.char.grapheme);
    _ = try listFrame(&ctx, &fb, &rows, 0, &.{.{ .mouse_up = .{ .x = 12, .y = 1 } }}, 3);
    for ([_]i32{ 13, 4, 25 }) |w| {
        try fb.resize(w, 5);
        _ = try listFrame(&ctx, &fb, &rows, 0, &.{}, 4);
        if (w == 13) try t.expectEqualStrings("│", fb.cell(7, 1).?.char.grapheme);
    }
    try t.expectEqualStrings("│", fb.cell(12, 1).?.char.grapheme);
    try t.expectEqual(id, ctx.focusedId());
}

test "focus next overrides startup highlighting once and expires on a disabled target" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 32, 4);
    defer fb.deinit();
    for (0..3) |i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (i == 1) &.{.press(.tab)} else &.{} });
        _ = ctx.inputText("Filter", "");
        ctx.focusNextItem(.once);
        _ = ctx.button("Open");
        ctx.focusNextItem(.always);
        ctx.beginDisabled(true);
        _ = ctx.button("Disabled");
        ctx.endDisabled();
        _ = ctx.button("Close");
        try ctx.endFrame(&fb);
        try t.expectEqual(ctx.getId(.{ .str = if (i == 0) "Open" else "Close" }), ctx.focusedId().?);
        try t.expect(fb.cell(0, 0).?.style.bg == .default);
        try t.expectEqual(235, fb.cell(7, 0).?.style.bg.index);
    }
}

test "Down shortcut wins in either order and default movement resumes immediately" {
    for ([_]bool{ true, false }) |first| {
        var ctx: ui.Context = .init(a);
        defer ctx.deinit();
        var fb: ui.Framebuffer = try .init(a, 32, 3);
        defer fb.deinit();
        const query = ctx.getId(.{ .str = "Query" });
        const next = ctx.getId(.{ .str = "Next" });
        for ([_]usize{ 0, 1, 1, 2, 2, 3 }) |i| {
            ctx.beginFrame(.{ .size = fb.size(), .events = if (ctx.framePending()) &.{} else switch (i) {
                0 => &.{},
                3 => &.{.press(.up)},
                else => &.{.press(.down)},
            } });
            if (i == 1 and first) try t.expectEqual(ctx.hadInput(), ctx.shortcut(.down));
            _ = ctx.inputText("Query", "abcdef");
            try t.expect(!ctx.button("Next"));
            if (i == 1) {
                if (!first) try t.expectEqual(ctx.hadInput(), ctx.shortcut(.down));
                try t.expect(!ctx.shortcut(.down));
            }
            try ctx.endFrame(&fb);
            try t.expectEqual(if (i == 2) next else query, ctx.focusedId().?);
            try t.expect(fb.cell(0, 0).?.style.bg == .default);
            const base = if (i == 2) ctx.style.input else ctx.style.input_focused;
            const start = if (i == 3) ctx.style.input_selection else base;
            const end = if (i < 2) ctx.style.input_caret else base;
            try t.expectEqual(start.bg.?, fb.cell(6, 0).?.style.bg);
            try t.expectEqual(end.bg.?, fb.cell(12, 0).?.style.bg);
            try t.expectEqual(i == 2, fb.cell(0, 1).?.style.bg != .default);
        }
    }
}

test "arrow shortcuts respect list ownership and stay available at a spatial edge" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 24, 5);
    defer fb.deinit();
    _ = try listFrame(&ctx, &fb, &rows, 0, &.{}, 0);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{.press(.down)} });
    try t.expect(!ctx.shortcut(.down));
    const list = ctx.list("list", .{ .x = 0, .y = 0, .width = 15, .height = 4 }, &rows, 0, .{ .header = "Files" });
    try t.expectEqual(1, list.selected.?);
    try t.expect(!ctx.shortcut(.down));
    try ctx.endFrame(&fb);
    _ = try listFrame(&ctx, &fb, &rows, list.selected, &.{}, 0);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{.press(.right)} });
    try t.expect(ctx.shortcut(.right));
    try ctx.endFrame(&fb);
}

test "clipped shortcut can claim an arrow but disabled and duplicate buttons cannot" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 12, 2);
    defer fb.deinit();
    for (0..2) |i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (i == 0) &.{} else &.{.press(.down)} });
        _ = ctx.button("Here");
        _ = ctx.button("Below");
        ctx.beginDisabled(true);
        try t.expect(!ctx.buttonEx("Disabled", .{ .shortcut = .down }));
        ctx.endDisabled();
        try t.expect(!ctx.buttonEx("Here", .{ .shortcut = .down }));
        try t.expectEqual(i == 1, ctx.buttonEx("Clipped", .{ .shortcut = .down }));
        try ctx.endFrame(&fb);
        try t.expectEqual(ctx.getId(.{ .str = "Here" }), ctx.focusedId().?);
    }
}

test "late arrow shortcut keeps long field viewport and focus requests override fallback" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 12, 3);
    defer fb.deinit();
    for ([_]usize{ 0, 1, 1, 2, 3, 4 }) |i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (ctx.framePending() or i == 0 or i == 3) &.{} else &.{.press(.down)} });
        _ = ctx.inputTextEx("Q", "abcdef", .{ .width = 4 });
        ctx.beginDisabled(i == 2);
        _ = ctx.button("Next");
        ctx.endDisabled();
        if (i == 4) ctx.focusNextItem(.always);
        _ = ctx.button("Last");
        if (i == 1) try t.expectEqual(ctx.hadInput(), ctx.shortcut(.down));
        try ctx.endFrame(&fb);
        if (i == 4) {
            try expectRow(&fb, 0, "Q abcd      ");
            try t.expectEqual(ctx.getId(.{ .str = "Last" }), ctx.focusedId().?);
        } else {
            try expectRow(&fb, 0, "Q def       ");
            try t.expectEqual(ctx.getId(.{ .str = "Q" }), ctx.focusedId().?);
        }
    }
}

test "fixed text storage handles overlapping slices, full buffers and reuse" {
    var query: ui.FixedTextBuffer(4) = .{};
    try t.expectEqualStrings("", query.slice());
    try query.set("a猫");
    try t.expectError(error.NoSpaceLeft, query.set("a猫b"));
    try t.expectEqualStrings("a猫", query.slice());
    try query.set(query.slice()[1..]);
    try t.expectEqualStrings("猫", query.slice());
    query.clear();
    try t.expectEqualStrings("", query.slice());
    try query.set("next");
    try t.expectEqualStrings("next", query.view().slice());
}

test "fixed input refuses whole insertions and handles Enter and edits at capacity" {
    var query: ui.FixedTextBuffer(5) = .{};
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 2);
    defer fb.deinit();
    const events = [_]ui.Event{
        .{ .paste = "a\t猫\r\n" },
        .press(.enter),
        .{ .text = "!" },
        .{ .paste = "more" },
        .press(.enter),
        .press(.backspace),
        .{ .text = "é" },
    };
    ctx.beginFrame(.{ .size = fb.size(), .events = &events });
    _ = ctx.inputTextInto("Find", query.view(), .{});
    try ctx.endFrame(&fb);
    for (0..5) |i| {
        ctx.beginFrame(.{ .size = fb.size() });
        const edit = ctx.inputTextInto("Find", query.view(), .{});
        try ctx.endFrame(&fb);
        try t.expectEqual(i == 0 or i == 4, edit.changed);
        try t.expectEqual(i == 0 or i == 2, edit.submitted);
        try t.expectEqualStrings(if (i == 4) "a é" else "a 猫", query.slice());
    }
}

test "raw text view bounds sanitization and borrows only during the call" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 13, 3);
    defer fb.deinit();
    var bytes = [_]u8{ 0xff, 'a', 0x09, 'b', '!' };
    var len: usize = 4;
    const raw: ui.TextBufferView = .{ .bytes = bytes[0..4], .len = &len };
    var tiny: ui.FixedTextBuffer(1) = .{};
    try tiny.set("\t");
    var room: ui.FixedTextBuffer(3) = .{};
    try room.set("\t");
    ctx.beginFrame(.{ .size = fb.size() });
    const result = ctx.inputTextInto("##raw", raw, .{ .width = 5, .id = .{ .int = 12 } });
    try t.expect(result.changed and !result.submitted);
    try t.expectEqualStrings("?a?b", raw.slice());
    try t.expectEqual(@as(u8, '!'), bytes[4]);
    try raw.set("next");
    _ = ctx.inputTextInto("tiny", tiny.view(), .{});
    _ = ctx.inputTextInto("room", room.view(), .{});
    try ctx.endFrame(&fb);
    try t.expectEqualStrings("?", tiny.slice());
    try t.expectEqualStrings("�", room.slice());
    try expectRow(&fb, 0, "##raw ?a?b   ");
}

test "zero capacity still accepts submission and rejects text" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 12, 1);
    defer fb.deinit();
    var empty: ui.FixedTextBuffer(0) = .{};
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputTextInto("Find", empty.view(), .{});
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{ .{ .text = "猫" }, .press(.enter) } });
    const result = ctx.inputTextInto("Find", empty.view(), .{});
    try ctx.endFrame(&fb);
    try t.expect(result.submitted and !result.changed);
    try t.expectEqualStrings("", empty.slice());
}

test "last item ID follows submission independently of focus, visibility and scopes" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 2);
    defer fb.deinit();
    try t.expect(ctx.getItemId() == null);
    ctx.beginFrame(.{ .size = fb.size() });
    var query: ui.FixedTextBuffer(8) = .{};
    _ = ctx.inputTextInto("Find", query.view(), .{ .id = .{ .int = 19 } });
    const field_id = ctx.getItemId().?;
    try t.expectEqual(ctx.getId(.{ .int = 19 }), field_id);
    ctx.pushId(.{ .str = "scope" });
    try t.expectEqual(field_id, ctx.getItemId().?);
    ctx.beginDisabled(true);
    _ = ctx.button("Open##disabled");
    ctx.endDisabled();
    const disabled = ctx.getId(.{ .str = "Open##disabled" });
    ctx.popId();
    try t.expectEqual(disabled, ctx.getItemId().?);
    var checked = false;
    _ = ctx.checkbox("Clipped", &checked);
    const clipped = ctx.getId(.{ .str = "Clipped" });
    try t.expectEqual(clipped, ctx.getItemId().?);
    try t.expectEqual(field_id, ctx.focusedId().?);
    ctx.sameLine();
    ctx.drawList().text(0, 0, "x", .{});
    try t.expectEqual(clipped, ctx.getItemId().?);
    ctx.textFmt("Count {d}", .{2});
    try t.expect(ctx.getItemId() == null);
    _ = ctx.button("Last");
    try ctx.endFrame(&fb);
    try t.expect(ctx.getItemId() == null);
    ctx.beginFrame(.{ .size = fb.size() });
    try t.expect(ctx.getItemId() == null);
    _ = ctx.button("Discard");
    ctx.abortFrame();
    try t.expect(ctx.getItemId() == null);
}

test "split and list expose their own IDs regardless of row count" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 40, 6);
    defer fb.deinit();
    for ([_]usize{ rows.len, 0 }) |count| {
        ctx.beginFrame(.{ .size = fb.size() });
        const split = ctx.split("browser", .{});
        try t.expectEqual(ctx.getId(.{ .str = "browser" }), ctx.getItemId().?);
        ctx.pushId(.{ .str = "/tmp" });
        const files = ctx.getId(.{ .str = "files" });
        _ = ctx.list("files", split.first, rows[0..count], null, .{ .header = "Files" });
        ctx.popId();
        try t.expectEqual(files, ctx.getItemId().?);
        try ctx.endFrame(&fb);
    }
}

test "ANSI rows allow SGR colors and sanitize controls without splitting graphemes" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 8, 3);
    defer fb.deinit();
    const area: ui.Rect = .{ .x = 0, .y = 0, .width = 8, .height = 3 };
    ctx.beginFrame(.{ .size = fb.size() });
    var colored = try ui.Text.fromAnsi(a, "\x1b[1;91;44mA\x1b[38;5;201;48;2;1;2;3mB\x1b[0mC\x1b[2J\x1b]52;c;secret\x07D\x1bPjunk\x1b\\E");
    defer colored.deinit(a);
    ctx.line(area, 0, colored, .{ .fg = .{ .index = 2 } });
    var combined = try ui.Text.fromAnsi(a, "e\x1b[3;38;2;4;5;6;48;5;123ḿXYZ123猫");
    defer combined.deinit(a);
    ctx.line(area, 1, combined, .{});
    var invalid = try ui.Text.fromAnsi(a, "\x1b[31;999mOK\x1b[38;2;1m!\x1b[123");
    defer invalid.deinit(a);
    ctx.line(area, 2, invalid, .{});
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "ABCDE   ");
    try expectRow(&fb, 1, "éXYZ123 ");
    try expectRow(&fb, 2, "OK!     ");
    const first = fb.cell(0, 0).?.style;
    try t.expect(first.bold and first.fg.index == 9 and first.bg.index == 4);
    const second = fb.cell(1, 0).?.style;
    try t.expect(second.fg.index == 201);
    try t.expectEqualSlices(u8, &.{ 1, 2, 3 }, &second.bg.rgb);
    try t.expect(!fb.cell(2, 0).?.style.bold and fb.cell(2, 0).?.style.fg.index == 2);
    try t.expect(!fb.cell(0, 1).?.style.italic);
    const x = fb.cell(1, 1).?.style;
    try t.expect(x.italic and x.bg.index == 123);
    try t.expectEqualSlices(u8, &.{ 4, 5, 6 }, &x.fg.rgb);
    try t.expect(fb.cell(0, 2).?.style.fg == .default);
}

test "a wheel step that reaches the inner edge stays there, the next chains" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 16, 5);
    defer fb.deinit();
    var inner: ui.Viewport = .{};
    var outer: ui.Viewport = .{};
    const area: ui.Rect = .{ .x = 0, .y = 0, .width = 16, .height = 5 };
    for ([_]i32{ 0, 3, 0, 3, 0, -1 }, 0..) |delta, i| {
        const wheel: ui.Event = .{ .wheel = .{ .pos = .{ .x = 1, .y = 1 }, .lines = delta } };
        ctx.beginFrame(.{ .size = fb.size(), .events = if (delta == 0) &.{} else &.{wheel} });
        _ = ctx.viewport(area, &inner, 7, .{});
        _ = ctx.viewport(area, &outer, 18, .{});
        try t.expectEqual(delta != 0, ctx.hadInput());
        try ctx.endFrame(&fb);
        try t.expectEqual(([_]usize{ 0, 2, 2, 2, 2, 1 })[i], inner.top);
        try t.expectEqual(([_]usize{ 0, 0, 0, 3, 3, 3 })[i], outer.top);
    }
}

test "right alignment keeps the filename suffix intact across wide and combining graphemes" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 6, 3);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const area: ui.Rect = .{ .x = 0, .y = 0, .width = 6, .height = 3 };
    ctx.lineRight(area, 0, "猫.zig", .{});
    ctx.lineRight(area, 1, ui.rich(&.{
        .{ .text = "dir/猫" },
        .{ .text = "é.zig", .italic = true },
    }), .{});
    ctx.lineRight(area, 2, "a\tb", .{});
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "猫.zig");
    try expectRow(&fb, 1, " é.zig");
    try t.expect(!fb.cell(0, 1).?.style.italic);
    try t.expect(fb.cell(1, 1).?.style.italic);
    try expectRow(&fb, 2, "   a�b");
}

test "horizontal clipping preserves syntax colors, gutters and whole graphemes" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 6, 3);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const area: ui.Rect = .{ .x = 1, .y = 0, .width = 5, .height = 3 };
    ctx.text("+");
    const style: ui.CellStyle = .{ .bg = .{ .index = 22 } };
    var panned = try ui.Text.fromAnsi(a, "a\x1b[31m猫b\x1b[32mcdefg");
    defer panned.deinit(a);
    try t.expect(ctx.lineFromColumn(area, 0, panned, style, 2));
    try t.expect(!ctx.lineFromColumn(area, 1, "éhello", style, 1));
    try t.expect(!ctx.lineFromColumn(area, 2, "short", style, 40));
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "+ bcde");
    try expectRow(&fb, 1, " hello");
    try expectRow(&fb, 2, "      ");
    try t.expectEqual(1, fb.cell(2, 0).?.style.fg.index);
    try t.expectEqual(2, fb.cell(3, 0).?.style.fg.index);
    try t.expectEqual(22, fb.cell(1, 0).?.style.bg.index);
}

test "root layout resumes and later root drawing stays behind clipped popup content" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 12, 5);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    try t.expectEqual(ctx.windowRect(), ctx.contentRect());
    ctx.text("first");
    ctx.openPopup("Demo");
    try t.expect(ctx.beginPopupModal("Demo", .{ .width = 6, .height = 3, .title_bar = false }));
    try t.expectEqual(ui.Rect{ .x = 4, .y = 2, .width = 4, .height = 1 }, ctx.contentRect());
    ctx.text("abcdef");
    ctx.text("hidden");
    ctx.endPopup();
    ctx.text("............");
    ctx.text("............");
    ctx.text("............");
    try ctx.endFrame(&fb);
    try expectRow(&fb, 1, "...┌────┐...");
    try expectRow(&fb, 2, "...│abcd│...");
    try expectRow(&fb, 3, "...└────┘...");

    ctx.beginFrame(.{ .size = fb.size() });
    try t.expect(ctx.beginPopupModal("Demo", .{ .width = 6, .height = 3, .border = false, .pos = .{ .x = -2, .y = 1 } }));
    try t.expectEqual(ui.Rect{ .x = -2, .y = 2, .width = 6, .height = 2 }, ctx.contentRect());
    ctx.text("abcdef");
    ctx.endPopup();
    try ctx.endFrame(&fb);
    try expectRow(&fb, 2, "cdef        ");

    try fb.resize(1, 1);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{.press(.escape)} });
    try t.expect(ctx.beginPopupModal("Demo", .{ .width = 6, .height = 3 }));
    try t.expectEqual(0, ctx.contentRect().width);
    try t.expect(ctx.shortcut(.escape));
    ctx.closeCurrentPopup();
    ctx.endPopup();
    ctx.text("x");
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "x");
}

test "popup input and focus restoration are independent of parent submission order" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 22, 6);
    defer fb.deinit();
    const events = [_]?ui.Event{ null, .{ .text = "?" }, null, .press(.tab), null, .{ .paste = "q" }, null, .{ .text = "q" } };
    for (events, 0..) |event, i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (event) |e| &.{e} else &.{} });
        try t.expect(!ctx.buttonEx("parent", .{ .shortcut = .char('q') }));
        if (ctx.shortcut(.char('?'))) ctx.openPopup("menu");
        if (ctx.beginPopupModal("menu", .{ .width = 12, .height = 4, .close_on_unhandled_key = true })) {
            defer ctx.endPopup();
            try t.expect(!ctx.shortcut(.char('?')));
            _ = ctx.button("one");
            _ = ctx.button("two");
            try t.expectEqual(ctx.getId(.{ .str = if (i <= 2) "one" else "two" }), ctx.focusedId().?);
        }
        try t.expect(!ctx.shortcut(.char('q')));
        try ctx.endFrame(&fb);
        const open = i > 0 and i < 7;
        try t.expectEqual(open, ctx.isPopupOpen("menu"));
        try t.expectEqual(!open, fb.cell(0, 0).?.style.bold);
        if (!open) {
            try t.expectEqual(ctx.getId(.{ .str = "parent" }), ctx.focusedId().?);
            try expectRow(&fb, 2, "                      ");
        }
    }
}

test "nested popups isolate shortcuts and survive an interrupted or unbalanced frame" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 24, 7);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    ctx.openPopup("outer");
    try t.expect(ctx.beginPopupModal("outer", .{}));
    _ = ctx.button("return");
    const parent = ctx.getItemId().?;
    ctx.openPopup("inner");
    try t.expect(ctx.beginPopup("inner", .{ .border = false, .title_bar = false }));
    try t.expectEqual(ctx.windowRect(), ctx.contentRect());
    ctx.endPopup();
    ctx.endPopup();
    try ctx.endFrame(&fb);

    for (0..2) |i| {
        ctx.beginFrame(.{ .size = fb.size() });
        try t.expect(ctx.beginPopupModal("outer", .{}));
        try t.expect(ctx.beginPopup("inner", .{}));
        ctx.closeCurrentPopup();
        ctx.endPopup();
        if (i == 0) ctx.abortFrame() else try t.expectError(error.UnbalancedScope, ctx.endFrame(&fb));
    }
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{.press(.ctrl('s'))} });
    try t.expect(ctx.beginPopupModal("outer", .{}));
    _ = ctx.button("return");
    try t.expect(!ctx.shortcut(.ctrl('s')));
    try t.expect(ctx.beginPopup("inner", .{}));
    try t.expect(ctx.shortcut(.ctrl('s')));
    ctx.closeCurrentPopup();
    ctx.endPopup();
    try t.expectEqual(parent, ctx.focusedId().?);
    ctx.endPopup();
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size() });
    try ctx.endFrame(&fb);
    try t.expect(!ctx.isPopupOpen("outer"));
}

test "focused text input owns printable keys and paste cannot invoke shortcuts" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 24, 3);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputText("field", "");
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{ .{ .text = "?" }, .{ .paste = "q" } } });
    try t.expect(!ctx.shortcut(.char('?')));
    try t.expectEqualStrings("?q", ctx.inputText("field", "").value);
    try ctx.endFrame(&fb);
}

test "ordinary popup dismissal is configurable and only sees unclaimed keys" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 16, 5);
    defer fb.deinit();
    const events = [_]?ui.Event{ null, .press(.escape), null, .press(.escape), null, .press(.ctrl('g')), null, .press(.ctrl('g')) };
    for (events, 0..) |event, i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (event) |e| &.{e} else &.{} });
        if (i == 0) ctx.openPopup("menu");
        try t.expect(ctx.beginPopup("menu", .{ .dismiss_key = if (i == 1) null else .ctrl('g') }));
        if (i == 5) try t.expect(ctx.shortcut(.ctrl('g')));
        ctx.endPopup();
        try t.expect(!ctx.shortcut(.ctrl('g')));
        try ctx.endFrame(&fb);
        try t.expectEqual(i != 7, ctx.isPopupOpen("menu"));
    }
}

test "built-in outlines, custom stroke ownership and last write wins" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 24, 3);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const draw = ctx.drawList();
    var custom = "abcd=!".*;
    const boxes = [_]ui.BoxStyle{ .single, .double, .rounded, .heavy, .ascii, .{ .chars = &custom } };
    for (boxes, 0..) |box, i| {
        draw.rect(.{ .x = @intCast(i * 4), .y = 0, .width = 4, .height = 3 }, box, .{});
    }
    draw.hline(1, 1, 2, .double, .{});
    draw.vline(2, 1, 1, .heavy, .{});
    @memset(&custom, '?');
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "┌──┐╔══╗╭──╮┏━━┓+--+a==b");
    try expectRow(&fb, 1, "│═┃│║  ║│  │┃  ┃|  |!  !");
    try expectRow(&fb, 2, "└──┘╚══╝╰──╯┗━━┛+--+c==d");
}

test "popup and nested split use independent style entries" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 12, 4);
    defer fb.deinit();
    ctx.style.window_box = .rounded;
    ctx.style.window_title = .{ .bold = true, .bg = .{ .index = 7 } };
    ctx.style.window_border.fg = .{ .index = 2 };
    ctx.style.window_background.bg = .{ .index = 4 };
    ctx.style.divider_box = .{ .chars = "╭╮╰╯━┃" };
    ctx.style.divider.fg = .{ .index = 5 };
    ctx.beginFrame(.{ .size = fb.size() });
    ctx.openPopup("Test");
    try t.expect(ctx.beginPopupModal("Test", .{}));
    _ = ctx.split("pane", .{ .initial_cells = 4, .min_first = 2, .min_second = 2 });
    ctx.endPopup();
    ctx.style = .{};
    ctx.drawList().fillRect(ctx.contentRect(), "x", .{ .bg = .{ .index = 9 } });
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "╭ Test     ╮");
    try expectRow(&fb, 1, "│    ┃     │");
    try expectRow(&fb, 3, "╰──────────╯");
    try t.expectEqual(2, fb.cell(0, 0).?.style.fg.index);
    try t.expectEqual(7, fb.cell(2, 0).?.style.bg.index);
    try t.expectEqual(5, fb.cell(5, 1).?.style.fg.index);
    for (0..12) |x| try t.expectEqual(4, fb.cell(@intCast(x), 1).?.style.bg.index);
}

test "clipped fills and clears, single-cell validation and narrow outlines" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 6, 4);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const draw = ctx.drawList();
    draw.fillRect(ctx.contentRect(), "x", .{ .bold = true, .bg = .{ .index = 3 } });
    draw.clearRect(.{ .x = -2, .y = 0, .width = 4, .height = 1 }, .default);
    draw.fillRect(.{ .x = 4, .y = 0, .width = 4, .height = 1 }, "é", .{});
    draw.fillRect(ctx.contentRect(), "猫", .{});
    draw.rect(.{ .x = -1, .y = 1, .width = 4, .height = 3 }, .ascii, .{});
    draw.rect(.{ .x = 3, .y = 1, .width = 1, .height = 3 }, .double, .{});
    draw.rect(.{ .x = 4, .y = 1, .width = 2, .height = 1 }, .heavy, .{});
    for ([_][]const u8{ "12345", "1234567", "12345猫", "12345\x1b", "12345\xff" }, 0..) |bad, i| {
        draw.hline(@intCast(i), 3, 1, .{ .chars = bad }, .{});
    }
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "  xxéé");
    try expectRow(&fb, 1, "--+║━━");
    try expectRow(&fb, 2, "xx|║xx");
    try expectRow(&fb, 3, "─────x");
    try t.expect(!fb.cell(0, 0).?.style.bold);
    try t.expect(fb.cell(0, 0).?.style.bg == .default);
    try t.expectEqual(3, fb.cell(4, 0).?.style.bg.index);
}

test "disabled modal focus resumes at a window-local tab position" {
    for ([_]ui.Event{ .press(.tab), .press(.shift(.tab)) }) |direction| {
        var ctx: ui.Context = .init(a);
        defer ctx.deinit();
        var fb: ui.Framebuffer = try .init(a, 24, 7);
        defer fb.deinit();
        const events = [_]ui.Event{ .press(.tab), .press(.enter), direction };
        for ([_]usize{ 0, 1, 1, 2, 2, 3 }) |frame| {
            ctx.beginFrame(.{ .size = fb.size(), .events = if (frame == 0) &events else &.{} });
            _ = ctx.button("outside");
            if (frame == 0) ctx.openPopup("dialog");
            try t.expect(ctx.beginPopupModal("dialog", .{}));
            _ = ctx.button("one");
            ctx.beginDisabled(frame >= 2);
            try t.expect(!ctx.button("two"));
            ctx.endDisabled();
            _ = ctx.button("three");
            const expected = ctx.getId(.{ .str = if (direction.is(.tab)) "three" else "one" });
            ctx.endPopup();
            try ctx.endFrame(&fb);
            if (frame == 2) try t.expect(ctx.focusedId() == null);
            if (frame == 3) try t.expectEqual(expected, ctx.focusedId().?);
        }
    }
}

test "rectangle slices use relative offsets and clamp at the edges" {
    const area: ui.Rect = .{ .x = -2, .y = 4, .width = 9, .height = 3 };
    const bar = area.lastRow();
    try t.expectEqual(ui.Rect{ .x = -2, .y = 6, .width = 9, .height = 1 }, bar);
    const left, const right = bar.splitAtColumn(4);
    try t.expectEqual(ui.Rect{ .x = -2, .y = 6, .width = 4, .height = 1 }, left);
    try t.expectEqual(ui.Rect{ .x = 2, .y = 6, .width = 5, .height = 1 }, right);
    try t.expectEqual(bar, bar.splitAtColumn(99)[0]);
    try t.expectEqual(0, bar.splitAtColumn(99)[1].width);
    try t.expectEqual(right, bar.insetColumns(4, 0));
    try t.expectEqual(left, area.subRect(0, 2, 4, 1));
    try t.expectEqual(right, area.subRect(4, 2, 99, 99));
    try t.expectEqual(ui.Rect{ .x = 7, .y = 7, .width = 0, .height = 0 }, area.subRect(10, 5, 1, 1));
    try t.expectEqual(0, area.insetColumns(5, 6).width);
    const empty = area.insetRows(5, 0);
    try t.expectEqual(empty, empty.lastRow());
}

test "textWidth counts the cells drawn by line without submitting an item" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 8, 1);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const text = "猫é\t";
    const width = ctx.textWidth(text);
    try t.expectEqual(4, width);
    const left, const right = ctx.contentRect().splitAtColumn(width);
    ctx.line(left, 0, text, .{});
    ctx.line(right, 0, "!", .{});
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "猫é�!   ");
}

test "signed slices clamp both directions without changing the source" {
    const area: ui.Rect = .{ .x = -2, .y = 4, .width = 9, .height = 3 };
    try t.expectEqual(ui.Rect{ .x = -2, .y = 4, .width = 9, .height = 2 }, area.takeRows(2));
    try t.expectEqual(ui.Rect{ .x = -2, .y = 5, .width = 9, .height = 2 }, area.takeRows(-2));
    try t.expectEqual(ui.Rect{ .x = -2, .y = 4, .width = 2, .height = 3 }, area.takeColumns(2));
    try t.expectEqual(ui.Rect{ .x = 5, .y = 4, .width = 2, .height = 3 }, area.takeColumns(-2));
    try t.expectEqual(area, area.takeRows(std.math.minInt(i32)).takeColumns(std.math.maxInt(i32)));
    try t.expectEqual(area, area.takeRows(10).takeColumns(std.math.minInt(i32)));
    const empty = area.takeRows(0).takeColumns(0);
    try t.expectEqual(ui.Rect{ .x = -2, .y = 4, .width = 0, .height = 0 }, empty);
    try t.expectEqual(empty, empty.takeRows(-2).takeColumns(-2));
}

test "replay keeps time fixed across input and redraws and resumes on an idle context" {
    const App = struct {
        presses: usize = 0,

        fn draw(self: *@This(), ctx: *ui.Context) void {
            ctx.textFmt("{d}", .{self.presses});
            if (ctx.button("Step")) self.presses += 1;
            ctx.wakeAfter(10);
        }
    };
    var app: App = .{};
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 8, 2);
    defer fb.deinit();

    try ctx.replay(&fb, &app, App.draw, .{ .now = 40, .events = &.{ .press(.enter), .press(.enter) } });
    try expectRow(&fb, 0, "2       ");
    try t.expectEqual(50, ctx.nextWake().?);
    try t.expect(!ctx.framePending());

    app.presses = 3;
    try ctx.replay(&fb, &app, App.draw, .{ .now = 50 });
    try expectRow(&fb, 0, "3       ");
    try t.expectEqual(60, ctx.nextWake().?);
}

test "replay aborts a failed draw and propagates frame errors" {
    const App = struct {
        fn draw(label: []const u8, ctx: *ui.Context) !void {
            ctx.text(label);
            if (ctx.shortcut(.escape)) return error.Interrupted;
            if (label.len == 0) ctx.beginDisabled(true);
        }
    };
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 6, 1);
    defer fb.deinit();
    try ctx.replay(&fb, "before", App.draw, .{});
    try t.expectError(error.Interrupted, ctx.replay(&fb, "failed", App.draw, .{ .events = &.{.press(.escape)} }));
    try expectRow(&fb, 0, "before");
    try t.expectError(error.UnbalancedScope, ctx.replay(&fb, "", App.draw, .{}));
    try ctx.replay(&fb, "after", App.draw, .{});
    try expectRow(&fb, 0, "after ");
}

test "each input transition schedules a follow-up, timers use the injected clock" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 16, 2);
    defer fb.deinit();
    var events: []const ui.Event = &.{ .press(.enter), .press(.enter), .press(.f5) };
    var presses: usize = 0;
    var frames: usize = 0;
    while (ctx.framePending()) {
        try t.expect(frames < 7);
        ctx.beginFrame(.{ .size = fb.size(), .events = events, .now = 100 });
        try t.expectEqual(frames % 2 == 1, ctx.hadInput());
        ctx.textFmt("Count: {d}", .{presses});
        if (ctx.button("Step")) presses += 1;
        ctx.wakeAt(500);
        ctx.wakeAfter(25);
        ctx.wakeAfter(std.math.maxInt(u64));
        try ctx.endFrame(&fb);
        events = &.{};
        frames += 1;
    }
    try t.expectEqual(7, frames);
    try t.expectEqual(2, presses);
    try expectRow(&fb, 0, "Count: 2        ");
    try t.expectEqual(125, ctx.nextWake().?);
    ctx.beginFrame(.{ .size = fb.size(), .now = 110 });
    ctx.wakeAfter(1);
    ctx.abortFrame();
    try t.expectEqual(125, ctx.nextWake().?);
    ctx.beginFrame(.{ .size = fb.size(), .now = 125 });
    try t.expect(!ctx.hadInput());
    try ctx.endFrame(&fb);
    try t.expect(!ctx.framePending() and ctx.nextWake() == null);
}

test "a fixed input area clips its decoration and never paints into the next pane" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 10, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    ctx.line(ctx.contentRect(), 0, "0123456789", .{});
    var buf: ui.FixedTextBuffer(32) = .{};
    _ = ctx.inputTextInto("Find", buf.view(), .{ .area = ctx.contentRect().takeColumns(2) });
    _ = ctx.inputTextEx("Nothing", "", .{ .area = ctx.contentRect().takeRows(0) });
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "Fi23456789");
}

test "nested splits join matching window borders, preserve colors and respect the title" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 11, 7);
    defer fb.deinit();
    ctx.style.window_border.fg = .{ .index = 2 };
    ctx.beginFrame(.{ .size = fb.size() });
    ctx.openPopup("Demo");
    try t.expect(ctx.beginPopupModal("Demo", .{ .title_bar = false }));
    const cols = ctx.split("cols", .{});
    ctx.style.divider.fg = .{ .index = 1 };
    _ = ctx.split("left", .{ .area = cols.first, .axis = .y });
    _ = ctx.split("right", .{ .area = cols.second, .axis = .y });
    ctx.endPopup();
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "┌────┬────┐");
    try expectRow(&fb, 3, "├────┼────┤");
    try expectRow(&fb, 6, "└────┴────┘");
    try t.expectEqual(2, fb.cell(0, 3).?.style.fg.index);
    try t.expectEqual(6, fb.cell(5, 3).?.style.fg.index);
    try t.expectEqual(1, fb.cell(4, 3).?.style.fg.index);

    ctx.beginFrame(.{ .size = fb.size() });
    try t.expect(ctx.beginPopupModal("Demo", .{}));
    const next = ctx.split("cols", .{});
    ctx.style.divider_box = .heavy;
    _ = ctx.split("left", .{ .area = next.first, .axis = .y, .initial_cells = 2 });
    ctx.endPopup();
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "┌ Demo    ┐");
    try expectRow(&fb, 3, "│━━━━│    │");
}

test "dragging the junction belongs to the enclosing y divider and respects minima" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 9, 9);
    defer fb.deinit();
    const events = [_][]const ui.Event{
        &.{}, &.{.{ .mouse_down = .{ .x = 4, .y = 4 } }},
        &.{}, &.{.{ .mouse_drag = .{ .x = 1, .y = 20 } }},
        &.{}, &.{.{ .mouse_up = .{ .x = 1, .y = 1 } }},
    };
    for (events, [_]i32{ 4, 4, 4, 6, 6, 2 }) |input, y| {
        ctx.beginFrame(.{ .size = fb.size(), .events = input });
        const rows_pair = ctx.split("rows", .{ .axis = .y, .min_first = 2, .min_second = 2 });
        const cols = ctx.split("top", .{ .area = rows_pair.first });
        _ = ctx.split("bottom", .{ .area = rows_pair.second });
        _ = ctx.focusRegion("top-left", cols.first);
        try ctx.endFrame(&fb);
        try t.expectEqual(ctx.getId(.{ .str = "top-left" }), ctx.focusedId().?);
        try expectRow(&fb, y, "────┼────");
        try t.expectEqual(4, cols.first.width);
    }
}

test "equal resize has no rounding drift, fixed second restores after clipping" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 17, 7);
    defer fb.deinit();
    for ([_]i32{ 17, 18, 19, 21, 2, 17 }, [_]i32{ 6, 6, 7, 8, 2, 6 }) |span, first| {
        try fb.resize(span, 7);
        ctx.beginFrame(.{ .size = fb.size() });
        const equal = ctx.split("pair", .{ .height = 3, .initial_cells = 6, .min_first = 3 });
        const fixed = ctx.split("fixed", .{ .initial_cells = 6, .resize = .keep_second, .min_first = 3 });
        try t.expectEqual(first, equal.first.width);
        try t.expectEqual(if (span < 3) @as(i32, 0) else 10, fixed.second.width);
        try ctx.endFrame(&fb);
    }
}

test "keyboard resizing moves the nearest same-axis divider both ways" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 31, 5);
    defer fb.deinit();
    for (0..3) |i| {
        ctx.beginFrame(.{ .size = fb.size() });
        const outer = ctx.split("outer", .{});
        const inner = ctx.split("inner", .{ .area = outer.first, .min_first = 4 });
        _ = ctx.focusRegion("middle", inner.second);
        if (i == 0) ctx.moveDivider(.x, -20);
        if (i == 1) ctx.moveDivider(.x, 4);
        try ctx.endFrame(&fb);
        try t.expectEqual(if (i == 0) @as(i32, 7) else if (i == 1) @as(i32, 4) else 8, inner.first.width);
        try t.expectEqual(15, outer.first.width);
    }
}

test "tiny nested splits clip without losing a constrained sidebar preference" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 1, 1);
    defer fb.deinit();
    for ([_]i32{ 1, 7, 31 }) |width| {
        try fb.resize(width, 1);
        ctx.beginFrame(.{ .size = fb.size() });
        const cols = ctx.split("cols", .{ .initial_cells = 14, .resize = .keep_first, .min_second = 2 });
        const stack = ctx.split("stack", .{ .area = cols.second, .axis = .y });
        try t.expectEqual(0, stack.second.height);
        try t.expect(cols.first.width <= width);
        _ = ctx.focusRegion("sidebar", cols.first);
        if (width == 7) ctx.moveDivider(.x, 1);
        try ctx.endFrame(&fb);
    }
    try t.expectEqualStrings("│", fb.cell(14, 0).?.char.grapheme);
}

test "nested junctions require matching built-in styles" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 7, 5);
    defer fb.deinit();
    for ([_]ui.BoxStyle{ .double, .heavy, .ascii, .rounded, .{ .chars = "1234-|" } }, [_][]const u8{ "═══╬═══", "━━━╋━━━", "---+---", "───┼───", "-------" }) |box, expected| {
        ctx.style.divider_box = box;
        ctx.beginFrame(.{ .size = fb.size() });
        const halves = ctx.split("half", .{ .axis = .y });
        _ = ctx.split("top", .{ .area = halves.first });
        _ = ctx.split("bottom", .{ .area = halves.second });
        try ctx.endFrame(&fb);
        try expectRow(&fb, 2, expected);
    }
}

test "hosted session presents into memory and releases parser resources" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    try session.begin(&ctx, 30, 5, 0, "");
    ctx.text("Hello");
    try ctx.endFrame(&session.target);
    try t.expect(std.mem.find(u8, try session.outputBytes(false), "Hello") != null);
    try session.begin(&ctx, 30, 5, 1, "\x1b[200~incomplete");
    ctx.text("Hello");
    try ctx.endFrame(&session.target);
    try t.expectEqual(0, (try session.outputBytes(false)).len);
    try t.expect((try session.outputBytes(true)).len > 0);
}

test "hosted input recovers after rejecting an unterminated terminal sequence" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();

    try session.begin(&ctx, 8, 2, 0, "");
    try ctx.endFrame(&session.target);
    const input = try a.alloc(u8, 64 * 1024 + 1);
    defer a.free(input);
    @memcpy(input[0..2], "\x1b]");
    @memset(input[2..], 'x');
    try t.expectError(error.SequenceTooLong, session.begin(&ctx, 8, 2, 1, input));
    try t.expectEqual(0, session.input.capacity);
    try t.expect(session.parser.cursor_position_requests == &session.driver.cursor_position_requests);
    try session.begin(&ctx, 8, 2, 2, "q");
    try t.expect(ctx.shortcut(.char('q')));
    try ctx.endFrame(&session.target);
}

test "hosted input retains incomplete UTF-8, paste and Escape across reads" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var value: ui.FixedTextBuffer(64) = .{};
    const ms = std.time.ns_per_ms;
    for ([_][]const u8{ "", "\xe7", "\x8c\xab", "\x1b[20", "0~ab\x1b[20", "1~", "\x1b", "[D", "", "X" }, 0..) |bytes, i| {
        try session.begin(&ctx, 40, 4, i * ms, bytes);
        _ = ctx.inputTextInto("field", value.view(), .{});
        try ctx.endFrame(&session.target);
        if (i == 6) try t.expectEqual(31 * ms, ctx.nextWake().?);
    }
    try t.expectEqualStrings("猫aXb", value.slice());
    try session.begin(&ctx, 40, 4, 50 * ms, "\x1b");
    try t.expect(!ctx.shortcut(.escape));
    try ctx.endFrame(&session.target);
    try session.begin(&ctx, 40, 4, 75 * ms, "");
    try t.expect(ctx.shortcut(.escape));
    try ctx.endFrame(&session.target);
    try t.expect(ctx.nextWake() == null);
}

test "wrapped rows preserve blank lines and break only between whole graphemes" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    const wrapped = ctx.wrapText("ab cde\r\n\né猫z\n", 4);
    try t.expectEqual(5, wrapped.len);
    for (wrapped, [_][]const u8{ "ab ", "cde", "", "é猫z", "" }) |row, expected|
        try t.expectEqualStrings(expected, row);
    const narrow = ctx.wrapText(" abcd猫", 5);
    try t.expectEqualStrings(" abcd", narrow[0]);
    try t.expectEqualStrings("猫", narrow[1]);
}

test "multiline input owns vertical arrows, preserves pasted lines and submits once" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 10, 3);
    defer fb.deinit();
    const area = grid.Rect{ .x = 0, .y = 0, .width = 10, .height = 3 };
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputTextMultiline("prompt", "", area);
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{
        .{ .paste = "hi\r\n猫" },
        .press(.up),
        .press(.home),
        .{ .text = "!" },
        .press(.down),
        .press(.end),
        .press(.ctrl('j')),
        .{ .text = "ok" },
        .press(.enter),
    } });
    try t.expect(!ctx.shortcut(.up));
    const r = ctx.inputTextMultiline("prompt", "", area);
    try t.expect(r.changed and r.submitted);
    try t.expectEqualStrings("!hi\n猫\nok", r.value);
    try ctx.endFrame(&fb);
    try expectRow(&fb, 2, "ok        ");
}

test "hosted keyboard mode pairs setup and reset and distinguishes modified Enter" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    try session.begin(&ctx, 30, 5, 0, "");
    _ = ctx.inputTextMultiline("prompt", "", ctx.contentRect());
    try ctx.endFrame(&session.target);
    const setup = try session.outputBytes(false);
    try t.expect(std.mem.find(u8, setup, "\x1b[>1u") != null);
    try session.begin(&ctx, 30, 5, 1, "a\x1b[13;2ub\x1b[27;2;13~c\x1b[13;3ud\x1b[106;5ue\r");
    const result = ctx.inputTextMultiline("prompt", "", ctx.contentRect());
    try t.expectEqualStrings("a\nb\nc\nd\ne", result.value);
    try t.expect(result.submitted);
    try ctx.endFrame(&session.target);
    try t.expect(std.mem.find(u8, try session.outputBytes(false), "\x1b[>1u") == null);
    try t.expect(std.mem.find(u8, try session.outputBytes(true), "\x1b[<u") != null);
}

test "a hosted failure before first output leaves the host keyboard stack alone" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    try t.expectEqual(0, (try session.outputBytes(true)).len);
}

test "exact-width words use a separating space as the break without editing it out" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    const wrapped = ctx.wrapText("Hello world again\n  abc\n\n猫猫a hello", 5);
    const expected = [_][]const u8{ "Hello", "world", "again", "  abc", "", "猫猫a", "hello" };
    try t.expectEqual(expected.len, wrapped.len);
    for (wrapped, expected) |row, want| try t.expectEqualStrings(want, row);

    var fb: ui.Framebuffer = try .init(a, 6, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const result = ctx.inputTextMultiline("prompt", "Hello world", ctx.contentRect());
    try t.expectEqualStrings("Hello world", result.value);
    try t.expect(!result.changed);
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "Hello ");
    try expectRow(&fb, 1, "world ");
}

test "End stays after the last grapheme on the chosen soft-wrapped row" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 6, 2);
    defer fb.deinit();
    const value = "abc猫z";
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputTextMultiline("prompt", value, ctx.contentRect());
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{ .press(.up), .press(.end) } });
    _ = ctx.inputTextMultiline("prompt", value, ctx.contentRect());
    try ctx.endFrame(&fb);
    try t.expectEqual(117, fb.cell(5, 0).?.style.bg.index);
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputTextMultiline("prompt", value, ctx.contentRect());
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{.{ .text = "!" }} });
    const result = ctx.inputTextMultiline("prompt", value, ctx.contentRect());
    try t.expectEqualStrings("abc猫!z", result.value);
    try ctx.endFrame(&fb);
}

test "vertical movement remembers the preferred column across short rows" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 9, 3);
    defer fb.deinit();
    const value = "abcde\nx\nabcde";
    for ([_][]const ui.Event{ &.{}, &.{.press(.up)}, &.{}, &.{.press(.up)}, &.{} }) |events| {
        ctx.beginFrame(.{ .size = fb.size(), .events = events });
        _ = ctx.inputTextMultiline("prompt", value, ctx.contentRect());
        try ctx.endFrame(&fb);
    }
    try t.expectEqual(117, fb.cell(5, 0).?.style.bg.index);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{ .press(.left), .press(.down), .press(.down), .{ .text = "!" } } });
    const result = ctx.inputTextMultiline("prompt", value, ctx.contentRect());
    try t.expectEqualStrings("abcde\nx\nabcd!e", result.value);
    try ctx.endFrame(&fb);
}

test "one packed stroke carries a named key or Unicode scalar and independent modifiers" {
    try t.expectEqual(4, @sizeOf(ui.Key));
    const key: ui.Key = .modified(.alt('猫'), .{ .ctrl = true, .shift = true });
    try t.expectEqual(ui.Key.char('猫'), key.base());
    try t.expectEqual(@as(u32, 0x07000000 | '猫'), @backingInt(key));
    try t.expect(key.modifiers().ctrl and key.modifiers().alt and key.modifiers().shift);
    try t.expectEqual(key, ui.Key.decode(@backingInt(key)).?);
    try t.expectEqual(ui.Key.f12, ui.Key.decode(0x110019).?);
    for ([_]u32{ 0, 0xd800, 0x11001a, 0x80000041 }) |bad| try t.expect(ui.Key.decode(bad) == null);
}

test "hosted modifier combinations route once and leave typing to the focused field" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    try session.begin(&ctx, 40, 4, 0, "");
    _ = ctx.inputText("Query", "");
    try ctx.endFrame(&session.target);
    const cases = [_]struct { bytes: []const u8, key: ui.Key, other: ui.Key }{
        .{ .bytes = "\x1b[113;3u", .key = .alt('q'), .other = .char('q') },
        .{ .bytes = "\x1b[115;6u", .key = .modified(.ctrl('s'), .{ .shift = true }), .other = .ctrl('s') },
        .{ .bytes = "\x1b[1;7A", .key = .modified(.up, .{ .ctrl = true, .alt = true }), .other = .up },
        .{ .bytes = "\x1b[13;6u", .key = .modified(.enter, .{ .ctrl = true, .shift = true }), .other = .enter },
    };
    for (cases) |case| {
        try session.begin(&ctx, 40, 4, 1, case.bytes);
        try t.expect(!ctx.shortcut(case.other));
        try t.expect(ctx.shortcut(case.key));
        try t.expect(!ctx.shortcut(case.key));
        const result = ctx.inputText("Query", "");
        try t.expect(!result.changed and !result.submitted);
        try ctx.endFrame(&session.target);
        try session.begin(&ctx, 40, 4, 1, "");
        _ = ctx.inputText("Query", "");
        try ctx.endFrame(&session.target);
    }
    try session.begin(&ctx, 40, 4, 2, "Q?");
    try t.expect(!ctx.shortcut(.modified(.char('q'), .{ .shift = true })));
    try t.expectEqualStrings("Q?", ctx.inputText("Query", "").value);
    try ctx.endFrame(&session.target);
}

test "hosted wheel bursts share one input frame and preserve boundaries" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    try session.begin(&ctx, 40, 8, 0, "");
    try ctx.endFrame(&session.target);

    const down = "\x1b[<65;5;3M";
    const up = "\x1b[<64;5;3M";
    const packet = down ++ down ++ down ++ up ++ up ++ "\x1b[<64;6;3M" ++
        "\x1b[A" ++ up ++ "\x1b[<0;5;3M" ++ up ++ "\x1b[<35;7;3M" ++ up;
    for ([_]i32{ 3, -2, -1, 0, -1, 0, -1, -1 }, 0..) |lines, i| {
        try session.begin(&ctx, 40, 8, i + 1, if (i == 0) packet else "");
        if (i == 3) try t.expect(ctx.shortcut(.up));
        try t.expectEqual(lines, ctx.wheel(ctx.contentRect()));
        try ctx.endFrame(&session.target);
        try session.begin(&ctx, 40, 8, i + 1, "");
        try t.expect(!ctx.hadInput());
        try ctx.endFrame(&session.target);
    }
    try t.expect(!ctx.framePending());
}

test "children share tab order, scope IDs, clip drawing and restore the cursor" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 25, 6);
    defer fb.deinit();
    for ([_]usize{ 0, 1, 1, 2 }) |i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (i == 0 or ctx.framePending()) &.{} else &.{.press(.tab)} });
        const panes = ctx.split("main", .{ .height = -1 });
        if (ctx.beginChild("left", .{ .area = panes.first, .border = true })) {
            defer ctx.endChild();
            try t.expectEqual(grid.Point{ .x = 1, .y = 1 }, ctx.cursorPos());
            _ = ctx.button("OK");
            ctx.text("123456789012345");
            try t.expectEqual(i == 0, ctx.isWindowFocused());
        } else return error.MissingChild;
        try t.expectEqual(i == 0, ctx.isChildFocused("left"));
        if (ctx.beginChild("right", .{ .area = panes.second })) {
            defer ctx.endChild();
            try t.expectEqual(grid.Point{ .x = 13, .y = 0 }, ctx.cursorScreenPos());
            ctx.setCursorPos(0, 1);
            try t.expectEqual(grid.Point{ .x = 0, .y = 1 }, ctx.cursorPos());
            try t.expectEqual(grid.Point{ .x = 13, .y = 1 }, ctx.cursorScreenPos());
            _ = ctx.button("OK");
            try t.expectEqual(i == 1, ctx.isWindowFocused());
        }
        try t.expectEqual(@as(i32, 5), ctx.cursorScreenPos().y);
        _ = ctx.button("OK");
        try ctx.endFrame(&fb);
        try t.expectEqual(0, ctx.idConflicts().len);
        try expectRow(&fb, 2, "│1234567890││            ");
    }
}

fn settingsFrame(ctx: *ui.Context, fb: *ui.Framebuffer, events: []const ui.Event) !void {
    try ctx.replay(fb, events.len == 0, drawSettings, .{ .events = events });
}

fn drawSettings(idle: bool, ctx: *ui.Context) !void {
    if (ctx.beginChild("settings", .{})) {
        defer ctx.endChild();
        for ([_][]const u8{ "A", "B", "C", "D", "E", "F", "G", "H" }) |label| _ = ctx.button(label);
    }
    // Discovering the scrollbar requests a redraw even without input.
    if (idle) try t.expect(!ctx.hadInput());
}

test "child scroll follows keyboard focus, wheel and proportional thumb drag" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 10, 4);
    defer fb.deinit();
    try settingsFrame(&ctx, &fb, &.{});
    try expectRow(&fb, 0, "[ A ]    █");
    try expectRow(&fb, 1, "[ B ]    █");
    try expectRow(&fb, 2, "[ C ]    ░");
    const first = ctx.focusedId();
    try settingsFrame(&ctx, &fb, &.{.{ .wheel = .{ .pos = .{ .x = 0, .y = 1 }, .lines = 2 } }});
    try expectRow(&fb, 0, "[ C ]    ░");
    try t.expectEqual(first, ctx.focusedId());
    try settingsFrame(&ctx, &fb, &.{.press(.tab)});
    try expectRow(&fb, 0, "[ B ]    ░");
    try settingsFrame(&ctx, &fb, &.{ .{ .mouse_down = .{ .x = 9, .y = 1 } }, .{ .mouse_drag = .{ .x = 9, .y = 2 } }, .{ .mouse_up = .{ .x = 9, .y = 2 } } });
    try expectRow(&fb, 3, "[ H ]    █");
}

test "child scope imbalance recovers and zero size opens no scope" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 10, 3);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    try t.expect(ctx.beginChild("x", .{}));
    try t.expectError(error.UnbalancedScope, ctx.endFrame(&fb));
    ctx.beginFrame(.{ .size = fb.size() });
    try t.expect(!ctx.beginChild("x", .{ .height = -3 }));
    ctx.text("ok");
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "ok        ");
}

test "children preserve enclosing split junctions and keyboard divider movement" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 21, 7);
    defer fb.deinit();
    for (0..3) |i| {
        ctx.beginFrame(.{ .size = fb.size() });
        if (i == 1) ctx.moveDivider(.y, 1);
        const halves = ctx.split("rows", .{ .axis = .y });
        if (ctx.beginChild("top", .{ .area = halves.first })) {
            defer ctx.endChild();
            const cols = ctx.split("columns", .{});
            if (ctx.beginChild("panel", .{ .area = cols.first, .focusable = true })) {
                defer ctx.endChild();
                try t.expect(ctx.isWindowFocused());
            }
        }
        try ctx.endFrame(&fb);
        try expectRow(&fb, if (i == 2) 4 else 3, "──────────┴──────────");
    }
}

test "popup suspends a child and restores its keyboard focus" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 32, 7);
    defer fb.deinit();
    for (0..3) |i| {
        ctx.beginFrame(.{ .size = fb.size() });
        if (i == 1) ctx.openPopup("dialog");
        if (ctx.beginChild("panel", .{})) {
            defer ctx.endChild();
            _ = ctx.button("apply");
            try t.expectEqual(i == 0, ctx.isWindowFocused());
        }
        if (ctx.beginPopupModal("dialog", .{})) {
            defer ctx.endPopup();
            _ = ctx.button("ok");
            if (i == 2) ctx.closeCurrentPopup();
        }
        try ctx.endFrame(&fb);
        try t.expectEqual(i != 1, ctx.isChildFocused("panel"));
    }
}

test "global shortcuts cross popup layers but respect editing, disabled scopes and consumption" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 30, 8);
    defer fb.deinit();
    const events = [_]?ui.Event{ null, .{ .text = "q" }, null, .press(.ctrl('q')), null, .press(.ctrl('q')) };
    for (events, 0..) |event, i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (event) |e| &.{e} else &.{} });
        if (i == 0) ctx.openPopup("outer");
        try t.expect(!ctx.shortcut(.ctrl('q')));
        try t.expect(!ctx.globalShortcut(.char('q')));
        ctx.beginDisabled(true);
        try t.expect(!ctx.globalShortcut(.ctrl('q')));
        ctx.endDisabled();
        if (i == 3) try t.expect(ctx.globalShortcut(.ctrl('q')));

        try t.expect(ctx.beginPopupModal("outer", .{}));
        if (i == 0) ctx.openPopup("inner");
        try t.expect(ctx.beginPopupModal("inner", .{}));
        try t.expectEqual(i == 5, ctx.shortcut(.ctrl('q')));
        const result = ctx.inputText("filter", "");
        if (i == 1) try t.expectEqualStrings("q", result.value);
        ctx.endPopup();
        ctx.endPopup();
        try t.expect(!ctx.globalShortcut(.ctrl('q')));
        try ctx.endFrame(&fb);
    }
}

test "reserve advances layout without consuming focus or leaving a context menu target" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 8);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.button("First");
    ctx.focusNextItem(.always);
    const row = ctx.reserve(.{});
    try t.expectEqual(ui.Rect{ .x = 0, .y = 1, .width = 20, .height = 1 }, row);
    try t.expect(ctx.getItemId() == null);
    _ = ctx.reserve(.{ .width = 4 });
    ctx.sameLine();
    const item = ctx.invisibleButton("Next", .{ .width = -1 });
    try t.expect(item.focused);
    try t.expectEqual(ui.Rect{ .x = 5, .y = 2, .width = 14, .height = 1 }, item.rect);
    try t.expectEqual(5, ctx.reserve(.{ .height = 0 }).height);
    try ctx.endFrame(&fb);
    try expectRow(&fb, 1, "                    ");
}

test "a focused child registers short-circuited shortcuts before the next key" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 4);
    defer fb.deinit();
    const App = struct {
        moves: usize = 0,
        root: usize = 0,

        fn draw(self: *@This(), ui_ctx: *ui.Context) void {
            if (ui_ctx.shortcut(.end)) self.root += 1;
            if (self.moves < 2 and ui_ctx.beginChild("list", .{ .focusable = true })) {
                defer ui_ctx.endChild();
                if (ui_ctx.shortcut(.down) or ui_ctx.shortcut(.end)) self.moves += 1;
            }
        }
    };
    var app: App = .{};
    try ctx.replay(&fb, &app, App.draw, .{ .events = &.{ .press(.down), .press(.end), .press(.end) } });
    try t.expectEqual(2, app.moves);
    try t.expectEqual(1, app.root);
}

test "shortcut priority follows focused item, child ancestry and root in either order" {
    for ([_]bool{ true, false }) |outer_first| {
        var ctx: ui.Context = .init(a);
        defer ctx.deinit();
        var fb: ui.Framebuffer = try .init(a, 40, 8);
        defer fb.deinit();
        const keys = [_]ui.Key{ .left, .home, .end, .ctrl('s'), .enter, .tab, .left, .home };
        for (0..2 * keys.len) |frame| {
            const i = if (frame % 2 == 0) 0 else (frame + 1) / 2;
            ctx.beginFrame(.{ .size = fb.size(), .events = if (i == 0) &.{} else &.{.press(keys[i - 1])} });
            if (outer_first) {
                try t.expectEqual(i == 7, ctx.shortcut(.left));
                try t.expectEqual(i == 8, ctx.shortcut(.home));
                try t.expect(!ctx.shortcut(.end));
                try t.expect(!ctx.shortcut(.ctrl('s')));
            }
            try t.expect(ctx.beginChild("outer", .{ .height = 5 }));
            if (outer_first) try t.expect(!ctx.shortcut(.home));
            try t.expect(ctx.beginChild("inner", .{}));
            if (outer_first) try t.expect(!ctx.shortcut(.left));
            const slider = ctx.invisibleButton("slider", .{});
            try t.expectEqual(i == 1, slider.shortcut(.left));
            try t.expect(!slider.shortcut(.left));
            try t.expectEqual(i == 5, slider.activated);
            try t.expect(!slider.shortcut(.enter));
            if (!outer_first) try t.expect(!ctx.shortcut(.left));
            try t.expectEqual(i == 2, ctx.shortcut(.home));
            try t.expect(!ctx.shortcut(.home));
            try t.expectEqual(i == 4, ctx.buttonEx("Save", .{ .shortcut = .ctrl('s') }));
            ctx.endChild();
            if (!outer_first) try t.expect(!ctx.shortcut(.home));
            try t.expectEqual(i == 3, ctx.shortcut(.end));
            ctx.endChild();
            if (!outer_first) {
                try t.expectEqual(i == 7, ctx.shortcut(.left));
                try t.expectEqual(i == 8, ctx.shortcut(.home));
                try t.expect(!ctx.shortcut(.end));
                try t.expect(!ctx.shortcut(.ctrl('s')));
            }
            // Skip the Save button on the next Tab by focusing a sibling.
            if (i == 6) ctx.focusNextItem(.always);
            _ = ctx.button("outside");
            try ctx.endFrame(&fb);
        }
    }
}

test "unhandled item routes expire without firing a fallback or moving focus" {
    const Change = enum { skip_binding, disable, omit };
    for (std.enums.values(Change)) |change| {
        var ctx: ui.Context = .init(a);
        defer ctx.deinit();
        var fb: ui.Framebuffer = try .init(a, 32, 4);
        defer fb.deinit();
        ctx.beginFrame(.{ .size = fb.size() });
        const first = ctx.invisibleButton("first", .{});
        try t.expect(!first.shortcut(.down));
        _ = ctx.button("second");
        try ctx.endFrame(&fb);
        const focus = ctx.focusedId().?;

        // Interrupting a draw must not lose the completed layout's binding.
        ctx.beginFrame(.{ .size = fb.size() });
        const stale = ctx.invisibleButton("first", .{});
        ctx.abortFrame();

        for ([_][]const ui.Event{ &.{.press(.down)}, &.{} }) |events| {
            ctx.beginFrame(.{ .size = fb.size(), .events = events });
            try t.expect(!ctx.shortcut(.down));
            if (change != .omit) {
                ctx.beginDisabled(change == .disable);
                const item = ctx.invisibleButton("first", .{});
                if (change == .disable) try t.expect(!item.shortcut(.down));
                ctx.endDisabled();
            }
            _ = ctx.button("second");
            try t.expect(!stale.shortcut(.down));
            try t.expect(!ctx.shortcut(.down));
            try ctx.endFrame(&fb);
            if (change == .skip_binding) try t.expectEqual(focus, ctx.focusedId().?);
        }
        ctx.beginFrame(.{ .size = fb.size(), .events = &.{.press(.down)} });
        try t.expect(ctx.shortcut(.down));
        try ctx.endFrame(&fb);
    }
}

test "primary press belongs to the clipped child surface or its control once" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 6);
    defer fb.deinit();
    const surface: ui.Point = .{ .x = 8, .y = 3 };
    const control: ui.Point = .{ .x = 6, .y = 1 };
    const hidden: ui.Point = .{ .x = 14, .y = 3 };
    const events = [_]?ui.Event{
        null, .{ .mouse_down = surface },
        null, .{ .mouse_drag = control },
        null, .{ .mouse_up = control },
        null, .{ .mouse_down = control },
        null, .{ .mouse_up = control },
        null, .{ .mouse_down = hidden },
        null, .{ .mouse_up = hidden },
        null, .{ .right_down = surface },
        null, .{ .right_up = surface },
        null, .press(.enter),
    };
    var control_held = false;
    for (events) |event| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (event) |e| &.{e} else &.{} });
        const down = if (event != null and event.? == .mouse_down) event.?.mouse_down else null;
        const right_up = event != null and event.? == .right_up;
        const released = event != null and event.? == .mouse_up;
        ctx.pushClipRect(ctx.contentRect().takeColumns(12));
        try t.expect(ctx.beginChild("pane", .{ .focusable = true, .area = .{ .x = 5, .y = 1, .width = 11, .height = 4 } }));
        const pane = ctx.lastItem();
        const press = ctx.itemMousePress();
        try t.expectEqual(if (std.meta.eql(down, surface)) surface else null, press);
        try t.expectEqual(press, ctx.itemMousePress());
        const item = ctx.invisibleButton("control", .{});
        try t.expectEqual(if (std.meta.eql(down, control)) control else null, ctx.itemMousePress());
        try t.expectEqual(press, pane.mousePress());
        try t.expectEqual(if (right_up) surface else null, pane.rightClick());
        try t.expectEqual(ctx.itemMousePress(), item.mousePress());
        try t.expectEqual(std.meta.eql(down, control), item.pressed);
        try t.expectEqual(control_held and released, item.clicked);
        if (item.pressed) control_held = true;
        if (released) control_held = false;
        ctx.endChild();
        ctx.popClipRect();
        try ctx.endFrame(&fb);
    }
}

test "toolbar buttons accept clicks and shortcuts while Enter stays with the focused control" {
    const App = struct {
        saves: usize = 0,
        checked: bool = false,
        submits: usize = 0,

        fn draw(self: *@This(), ctx: *ui.Context) void {
            if (ctx.buttonEx("Save", .{ .tab_stop = false, .shortcut = .ctrl('s') })) self.saves += 1;
            _ = ctx.checkboxEx("Flag", &self.checked, .{ .tab_stop = false, .shortcut = .ctrl('f') });
            if (ctx.button("Submit")) self.submits += 1;
        }
    };
    var app: App = .{};
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 3);
    defer fb.deinit();

    try ctx.replay(&fb, &app, App.draw, .{ .events = &.{ .press(.ctrl('s')), .press(.ctrl('f')) } });
    try t.expectEqual(1, app.saves);
    try t.expect(app.checked);
    const save = try ctx.clickWidget(ctx.getId(.{ .str = "Save" }));
    const flag = try ctx.clickWidget(ctx.getId(.{ .str = "Flag" }));
    try ctx.replay(&fb, &app, App.draw, .{ .events = &.{
        save[0], save[1], flag[0], flag[1], .press(.tab), .press(.enter),
    } });
    try t.expectEqual(2, app.saves);
    try t.expect(!app.checked);
    try t.expectEqual(1, app.submits);
    try t.expectEqual(ctx.getId(.{ .str = "Submit" }), ctx.focusedId());
}

test "a pointer-only button keeps mouse capture without taking keyboard focus" {
    const App = struct {
        presses: usize = 0,
        drags: usize = 0,
        releases: usize = 0,
        clicks: usize = 0,
        menu: usize = 0,

        fn draw(self: *@This(), ctx: *ui.Context) !void {
            const item = ctx.invisibleButton("toolbar", .{ .width = 6, .tab_stop = false });
            try t.expect(!item.focused and !item.activated and !item.shortcut(.left));
            if (item.pressed) self.presses += 1;
            if (item.dragged) {
                try t.expect(item.held and !item.hovered);
                self.drags += 1;
            }
            if (item.released) self.releases += 1;
            if (item.clicked) self.clicks += 1;
            if (item.contextRequest() != null) self.menu += 1;
            _ = ctx.button("first");
            _ = ctx.button("last");
        }
    };
    var app: App = .{};
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 3);
    defer fb.deinit();
    try ctx.replay(&fb, &app, App.draw, .{});
    const first = ctx.getId(.{ .str = "first" });
    const last = ctx.getId(.{ .str = "last" });
    try t.expectEqual(first, ctx.focusedId());
    try ctx.replay(&fb, &app, App.draw, .{ .events = &.{.press(.up)} });
    try t.expectEqual(first, ctx.focusedId());
    try ctx.replay(&fb, &app, App.draw, .{ .events = &.{.press(.shift(.tab))} });
    try t.expectEqual(last, ctx.focusedId());
    const click = try ctx.clickWidget(ctx.getId(.{ .str = "toolbar" }));
    const point = click[0].mouse_down;
    const outside: ui.Point = .{ .x = 10, .y = 0 };
    try ctx.replay(&fb, &app, App.draw, .{ .events = &.{
        click[0],                 click[1],
        click[0],                 .{ .mouse_drag = outside },
        .{ .mouse_up = outside }, .{ .right_down = point },
        .{ .right_up = point },
    } });
    try t.expectEqual(2, app.presses);
    try t.expectEqual(1, app.drags);
    try t.expectEqual(2, app.releases);
    try t.expectEqual(1, app.clicks);
    try t.expectEqual(1, app.menu);
    try t.expectEqual(last, ctx.focusedId());
    try ctx.replay(&fb, &app, App.draw, .{ .events = &.{.press(.tab)} });
    try t.expectEqual(first, ctx.focusedId());
}

test "removing a tab stop resumes traversal from its position" {
    const App = struct {
        fn draw(stop: bool, ctx: *ui.Context) !void {
            _ = ctx.button("first");
            ctx.focusNextItem(.once);
            const item = ctx.invisibleButton("middle", .{ .tab_stop = stop });
            try t.expectEqual(stop, item.focused);
            try t.expect(!item.activated);
            _ = ctx.button("last");
        }
    };
    for ([_]ui.Key{ .tab, .shift(.tab) }) |key| {
        var ctx: ui.Context = .init(a);
        defer ctx.deinit();
        var fb: ui.Framebuffer = try .init(a, 20, 3);
        defer fb.deinit();
        try ctx.replay(&fb, true, App.draw, .{});
        try ctx.replay(&fb, false, App.draw, .{ .events = &.{.press(.enter)} });
        try t.expect(ctx.focusedId() == null);
        try ctx.replay(&fb, false, App.draw, .{ .events = &.{.press(key)} });
        try t.expectEqual(ctx.getId(.{ .str = if (key == .tab) "last" else "first" }), ctx.focusedId());
    }
}

test "invisible button owns a drag through outside release and preserves relative coordinates" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 30, 8);
    defer fb.deinit();
    const inside: ui.Point = .{ .x = 7, .y = 3 };
    const outside: ui.Point = .{ .x = 1, .y = 6 };
    const events = [_]?ui.Event{
        null, .{ .mouse_down = inside },
        null, .{ .mouse_drag = outside },
        null, .{ .mouse_up = outside },
        null, .{ .mouse_down = inside },
        null, .{ .mouse_up = inside },
        null, .press(.enter),
        null, .press(.space),
        null, .press(.tab),
    };
    var held = false;
    for (events) |event| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (event) |e| &.{e} else &.{} });
        ctx.setCursorScreenPos(5, 2);
        const item = ctx.invisibleButton("drag", .{ .width = 10, .height = 2 });
        try t.expectEqual(4, ctx.cursorScreenPos().y);
        try t.expect(!ctx.button("other"));
        try t.expectEqual(event == null or !event.?.is(.tab), item.focused);
        try t.expectEqual(event != null and event.? == .mouse_down, item.pressed);
        try t.expectEqual(event != null and event.? == .mouse_drag, item.dragged);
        try t.expectEqual(event != null and event.? == .mouse_up, item.released);
        if (item.pressed) held = true;
        if (item.released) held = false;
        try t.expectEqual(held, item.held);
        try t.expectEqual(item.released and std.meta.eql(event.?.mouse_up, inside), item.clicked);
        try t.expectEqual(event != null and (event.?.is(.enter) or event.?.is(.space)), item.activated);
        if (item.dragged or (item.released and !item.clicked)) {
            try t.expect(!item.hovered);
            try t.expectEqual(-4, item.mouse_x);
            try t.expectEqual(4, item.mouse_y);
        } else if (item.pressed) {
            try t.expect(item.hovered);
            try t.expectEqual(2, item.mouse_x);
            try t.expectEqual(1, item.mouse_y);
        }
        try ctx.endFrame(&fb);
    }
}

test "invisible button hit testing uses the child clip without moving the item origin" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 6);
    defer fb.deinit();
    const hidden: ui.Point = .{ .x = 3, .y = 2 };
    const visible: ui.Point = .{ .x = 6, .y = 2 };
    const events = [_]?ui.Event{ null, .{ .mouse_down = hidden }, null, .{ .mouse_up = hidden }, null, .{ .mouse_down = visible }, null, .{ .mouse_up = visible } };
    for (events, 0..) |event, i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (event) |e| &.{e} else &.{} });
        try t.expect(ctx.beginChild("pane", .{ .area = .{ .x = 5, .y = 1, .width = 9, .height = 4 } }));
        ctx.setCursorScreenPos(2, 2);
        const item = ctx.invisibleButton("part", .{ .width = 10 });
        try t.expectEqual(i == 5 or i == 6, item.held);
        try t.expectEqual(i == 7, item.clicked);
        if (item.clicked) try t.expectEqual(4, item.mouse_x);
        ctx.endChild();
        try ctx.endFrame(&fb);
    }
}

test "draw list and context row helpers share clipping, padding and ANSI state" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 12, 4);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const left, const right = ctx.contentRect().splitAtColumn(6);
    const cursor = ctx.cursorScreenPos();
    const draw = ctx.drawList();
    const style: ui.CellStyle = .{ .bg = .{ .index = 22 } };
    draw.line(left, 0, "猫", style);
    ctx.line(right, 0, "猫", style);
    draw.lineRight(left, 1, "long/path", style);
    ctx.lineRight(right, 1, "long/path", style);
    var ansi = try ui.Text.fromAnsi(a, "\x1b[31mred\x1b[0m");
    defer ansi.deinit(a);
    draw.line(left, 2, ansi, style);
    ctx.line(right, 2, ansi, style);
    var scrolled = try ui.Text.fromAnsi(a, "\x1b[32m猫1234567");
    defer scrolled.deinit(a);
    try t.expect(draw.lineFromColumn(left, 3, scrolled, style, 2));
    try t.expect(ctx.lineFromColumn(right, 3, scrolled, style, 2));
    try t.expectEqual(cursor, ctx.cursorScreenPos());
    try ctx.endFrame(&fb);
    for (0..4) |y| {
        for (0..6) |x| {
            const l = fb.cell(@intCast(x), @intCast(y)).?;
            const r = fb.cell(@intCast(x + 6), @intCast(y)).?;
            try t.expectEqualStrings(l.char.grapheme, r.char.grapheme);
            try t.expectEqual(l.char.width, r.char.width);
            try t.expectEqual(l.style, r.style);
        }
    }
}

test "repeated hosted frames reuse arenas across resizes, aborted draws and paste" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();

    var warm_capacity: usize = 0;
    for (0..512) |i| {
        const width: i32 = if (i % 16 < 8) 48 else 64;
        try session.begin(&ctx, width, 8, i, "\x1b[200~猫\x1b[201~");
        if (ctx.beginChild("pane", .{ .height = 5 })) {
            defer ctx.endChild();
            const item = ctx.invisibleButton("slider", .{});
            const draw = ctx.drawList();
            var label = "value 猫".*;
            draw.line(item.rect, 0, &label, .{});
            @memset(&label, 'x');
            var red = try ui.Text.fromAnsi(a, "\x1b[31mred\x1b[0m");
            defer red.deinit(a);
            draw.line(ctx.contentRect(), 1, red, .{});
        }
        if (i % 8 == 3) {
            ctx.abortFrame();
        } else {
            try ctx.endFrame(&session.target);
            try t.expectEqualStrings("v", session.target.cell(0, 0).?.char.grapheme);
            _ = try session.outputBytes(false);
        }
        const capacity = ctx.scratch.queryCapacity() + session.scratch.queryCapacity() + session.target.storage.queryCapacity();
        if (i == 255) warm_capacity = capacity;
        if (i > 255) try t.expectEqual(warm_capacity, capacity);
    }
}

test "diagnostics use only completed frames and clicks follow clipped input targets" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 10, 4);
    defer fb.deinit();
    const id = ctx.getId(.{ .str = "Save" });
    try t.expect(ctx.stats() == null);
    try t.expectError(error.NoCompletedFrame, ctx.clickWidget(id));

    for (0..4) |i| {
        const click = if (i == 1) try ctx.clickWidget(id) else undefined;
        if (i == 1) {
            try t.expectEqual(9, click[0].mouse_down.x);
            try t.expectEqual(click[0].mouse_down, click[1].mouse_up);
        }
        ctx.beginFrame(.{ .size = fb.size(), .events = if (i == 1) &click else &.{} });
        try t.expect(ctx.stats() == null);
        ctx.setCursorScreenPos(8, 0);
        try t.expectEqual(i == 3, ctx.button("Save"));
        try ctx.endFrame(&fb);
        const stats = ctx.stats().?;
        try t.expectEqual(i + 1, stats.frame_number);
        try t.expectEqual(1, stats.interactive_items);
        try t.expectEqual(1, stats.draw_commands);
        try t.expectEqual(@intFromBool(i == 1 or i == 2), stats.queued_events);
        try t.expect(stats.frame_arena_capacity > 0);
    }
    ctx.beginFrame(.{ .size = fb.size() });
    ctx.abortFrame();
    try t.expect(ctx.stats() == null);
    try t.expectError(error.NoCompletedFrame, ctx.clickWidget(id));
}

test "nested paint and context clips restore independently without changing coordinates" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 12, 4);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const draw = ctx.drawList();
    const area = ctx.contentRect();
    draw.pushClipRect(area.takeColumns(4));
    ctx.pushClipRect(area.insetColumns(2, 4));
    draw.text(0, 0, "abcdefghijkl", .{});
    _ = ctx.invisibleButton("part", .{});
    const id = ctx.getItemId().?;
    draw.pushClipRectEx(.full);
    draw.text(0, 1, "abcdefghijkl", .{});
    _ = ctx.invisibleButton("full", .{});
    const full = ctx.getItemId().?;
    draw.popClipRect();
    ctx.popClipRect();
    draw.text(0, 2, "abcdefghijkl", .{});
    draw.popClipRect();
    draw.text(0, 3, "abcdefghijkl", .{});
    try t.expectEqual(2, ctx.cursorScreenPos().y);
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "  cd        ");
    try expectRow(&fb, 1, "abcdefghijkl");
    try expectRow(&fb, 2, "abcd        ");
    try expectRow(&fb, 3, "abcdefghijkl");
    try t.expectEqual(5, (try ctx.clickWidget(id))[0].mouse_down.x);
    try t.expectEqual(5, (try ctx.clickWidget(full))[0].mouse_down.x);
}

test "draw clipping cannot hide a child from input or steal wheel routing" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 12, 4);
    defer fb.deinit();
    const point: ui.Point = .{ .x = 6, .y = 1 };
    const events = [_]?ui.Event{ null, .{ .mouse_down = point }, null, .{ .mouse_up = point }, null, .{ .wheel = .{ .pos = point, .lines = 3 } } };
    for (events, 0..) |event, i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (event) |e| &.{e} else &.{} });
        const area = ctx.contentRect();
        const draw = ctx.drawList();
        draw.pushClipRect(area.takeColumns(2));
        try t.expect(ctx.beginChild("pane", .{ .area = area.insetColumns(4, 1) }));
        ctx.setCursorScreenPos(point.x, point.y);
        const item = ctx.invisibleButton("here", .{});
        try t.expectEqual(i == 3, item.clicked);
        ctx.pushClipRect(area.takeColumns(2));
        try t.expectEqual(0, ctx.wheel(area));
        ctx.popClipRect();
        try t.expectEqual(if (i == 5) @as(i32, 3) else 0, ctx.wheel(area));
        draw.text(6, 1, "hidden", .{});
        ctx.endChild();
        draw.popClipRect();
        try ctx.endFrame(&fb);
        try expectRow(&fb, 1, "            ");
    }
}

test "clip errors discard the frame and recover on the next begin" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 6, 1);
    defer fb.deinit();
    for (0..3) |i| {
        ctx.beginFrame(.{ .size = fb.size() });
        const draw = ctx.drawList();
        switch (i) {
            0 => ctx.popClipRect(),
            1 => draw.pushClipRectEx(.full),
            else => {
                ctx.pushClipRectEx(.full);
                draw.popClipRect();
            },
        }
        try t.expectError(error.UnbalancedScope, ctx.endFrame(&fb));
    }
    ctx.beginFrame(.{ .size = fb.size() });
    ctx.text("safe");
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "safe  ");
}

test "junctions require visible strokes on both sides of the contact" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 15, 7);
    defer fb.deinit();

    // Only the top two cells of the vertical divider were painted.
    ctx.beginFrame(.{ .size = fb.size() });
    const draw = ctx.drawList();
    draw.pushClipRect(ctx.contentRect().takeRows(2));
    const cols = ctx.split("cols", .{});
    draw.popClipRect();
    _ = ctx.split("right", .{ .axis = .y, .area = cols.second });
    try ctx.endFrame(&fb);
    try expectRow(&fb, 3, "        ───────");

    // A hidden right branch must not turn a later left branch into a cross.
    ctx.beginFrame(.{ .size = fb.size() });
    const pair = ctx.split("cols", .{});
    ctx.pushClipRect(ctx.contentRect().takeRows(0));
    _ = ctx.split("right", .{ .axis = .y, .area = pair.second });
    ctx.popClipRect();
    _ = ctx.split("left", .{ .axis = .y, .area = pair.first });
    try ctx.endFrame(&fb);
    try expectRow(&fb, 3, "───────┤       ");
}

test "a divider may join the pane border only where the caller permits drawing" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 9, 5);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    try t.expect(ctx.beginChild("pane", .{ .border = true }));
    const draw = ctx.drawList();
    draw.pushClipRect(ctx.contentRect());
    _ = ctx.split("cols", .{});
    draw.popClipRect();
    ctx.endChild();
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "┌───────┐");
    try expectRow(&fb, 2, "│   │   │");
    try expectRow(&fb, 4, "└───────┘");
}

test "rich text owns submitted bytes and measures across span boundaries" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 9, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    var name = [_]u8{'e'};
    const label = ui.rich(&.{
        .{ .text = &name, .bold = true },
        .{ .text = "" },
        .{ .text = "\u{301}界", .italic = true },
    });
    try t.expectEqual(3, ctx.textWidth(label));
    ctx.text(label);
    name[0] = 'x';
    ctx.sameLine();
    ctx.text("end");
    ctx.text(ui.rich(&.{}));
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "e\u{301}界 end  ");
    try t.expect(fb.cell(0, 0).?.style.bold);
    try t.expect(!fb.cell(0, 0).?.style.italic);
    try t.expect(fb.cell(1, 0).?.style.italic);
}

test "rich spans inherit independently and clipped rows pad with the base style" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 4, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const base: ui.CellStyle = .{ .bold = true, .bg = .{ .index = 42 } };
    const label = ui.rich(&.{
        .{ .text = "a", .bold = false, .bg = .default },
        .{ .text = "bc" },
        .{ .text = "界", .italic = true },
    });
    ctx.line(ctx.contentRect(), 0, label, base);
    ctx.drawList().text(1, 1, ui.rich(&.{.{ .text = "!", .underline = true }}), base);
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "abc ");
    try expectRow(&fb, 1, " !  ");
    try t.expect(!fb.cell(0, 0).?.style.bold);
    try t.expect(fb.cell(0, 0).?.style.bg == .default);
    for (1..4) |x| {
        const style = fb.cell(@intCast(x), 0).?.style;
        try t.expect(style.bold and !style.italic);
        try t.expectEqual(42, style.bg.index);
    }
    try t.expect(fb.cell(2, 1).?.style.bg == .default);
}

test "long text measures and draws past column 65535" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 4, 2);
    defer fb.deinit();
    const prefix = try a.alloc(u8, 65535);
    defer a.free(prefix);
    @memset(prefix, 'a');
    const plain = try std.mem.concat(a, u8, &.{ prefix, "tail" });
    defer a.free(plain);
    const label = ui.rich(&.{ .{ .text = prefix }, .{ .text = "tail", .bold = true } });
    ctx.beginFrame(.{ .size = fb.size() });
    try t.expectEqual(65539, ctx.textWidth(plain));
    try t.expectEqual(65539, ctx.textWidth(label));
    ctx.drawList().text(-65535, 0, plain, .{});
    ctx.drawList().text(-65535, 1, label, .{});
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "tail");
    try expectRow(&fb, 1, "tail");
    try t.expect(fb.cell(0, 1).?.style.bold);
}

test "equal resolved styles share a command across spans and SGR changes" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 4, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    var spans: [1000]ui.Span = @splat(.{ .text = "a" });
    spans[1].bold = true;
    const base: ui.CellStyle = .{ .bold = true };
    ctx.drawList().text(0, 0, ui.rich(&spans), base);
    var bold = try ui.Text.fromAnsi(a, "ab\x1b[1mcd");
    defer bold.deinit(a);
    ctx.line(ctx.contentRect(), 1, bold, base);
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "aaaa");
    try expectRow(&fb, 1, "abcd");
    try t.expectEqual(2, ctx.stats().?.draw_commands);
}

test "clipping drops hidden runs without changing rich text layout" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 8, 1);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const label = ui.rich(&.{
        .{ .text = "ab" },
        .{ .text = "cd", .bold = true },
        .{ .text = "ef" },
    });
    const draw = ctx.drawList();
    draw.pushClipRect(.{ .x = 2, .y = 0, .width = 2, .height = 1 });
    ctx.text(label);
    draw.text(0, 1, label, .{});
    draw.popClipRect();
    ctx.sameLine();
    ctx.text("!");
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "  cd   !");
    try t.expectEqual(2, ctx.stats().?.draw_commands);
}

test "large logical geometry stays signed and backend narrowing is checked" {
    const corner: ui.Rect = .{ .x = std.math.maxInt(i32), .y = std.math.maxInt(i32), .width = 1, .height = 1 };
    try t.expectEqual(corner, corner.intersect(corner));
    try t.expect(corner.contains(.{ .x = corner.x, .y = corner.y }));
    const area: ui.Rect = .{ .x = -70000, .y = -80000, .width = 100000, .height = 110000 };
    try t.expectEqual(0, area.subRect(70000, 80000, 4, 1).x);
    try t.expectEqual(0, area.insetRows(80000, 0).y);
    try t.expectEqual(0, area.insetColumns(90000, 20000).width);
    try t.expectEqual(0, area.insetRows(90000, 30000).height);
    try t.expectEqual(area, area.takeRows(std.math.minInt(i32)));
    try t.expectEqual(area, area.takeColumns(std.math.minInt(i32)));
    try t.expectEqual(30000, area.splitAtColumn(70000)[1].width);
    try t.expectEqual(0, area.subRect(0, 0, -1, 1).width);
    try t.expectEqual(0, grid.resolveSize(4, std.math.minInt(i32)));
    try t.expectError(error.InvalidSize, ui.Framebuffer.init(a, -1, 1));
    var fb: ui.Framebuffer = try .init(a, 4, 1);
    defer fb.deinit();
    try t.expectError(error.InvalidSize, fb.resize(65536, 1));
    try t.expectEqual(4, fb.size().width);
    try t.expect(fb.cell(-1, 0) == null);
    try t.expectError(error.InvalidRow, fb.rowText(a, -1));
}

test "virtual rows only allocate visible padding and keep their logical alignment" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 6, 5);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const wide: ui.Rect = .{ .x = 0, .y = 0, .width = 1000000, .height = 5 };
    const tail: ui.Rect = .{ .x = -999994, .y = 0, .width = 1000000, .height = 5 };
    ctx.drawList().fillRect(ctx.contentRect(), ".", .{});
    ctx.line(wide, 0, "Hi", .{});
    ctx.lineRight(tail, 1, "end", .{});
    ctx.line(wide, 2, ui.rich(&.{.{ .text = "Hi" }}), .{});
    _ = ctx.inputTextEx("##left", "ab", .{ .area = wide.subRect(0, 3, wide.width, 1) });
    _ = ctx.inputTextEx("##right", "cd", .{ .area = tail.subRect(0, 4, tail.width, 1) });
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "Hi    ");
    try expectRow(&fb, 1, "   end");
    try expectRow(&fb, 2, "Hi    ");
    try expectRow(&fb, 3, "ab    ");
    try expectRow(&fb, 4, "      ");
    try t.expect(ctx.stats().?.frame_arena_capacity < 1000000);
}

test "multiline input draws only intersecting rows of a tall area" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 4, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputTextMultiline("prompt", "a\nb\nc", .{ .x = 0, .y = -1, .width = 4, .height = 1000000 });
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "b   ");
    try expectRow(&fb, 1, "c   ");
    try t.expect(ctx.stats().?.draw_commands <= 3);
}

test "Text inferred init owns its spans and can be freed before endFrame" {
    const Text = ui.Text;
    const allocator = a;
    var name = [_]u8{'a'};
    const spans = &[_]ui.Span{ .{ .text = &name, .bold = true }, .{ .text = "b" } };
    var title: Text = try .init(allocator, spans);
    name[0] = 'x';
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 4, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    ctx.text(title);
    ctx.line(ctx.contentRect(), 1, title, .{ .bg = .{ .index = 22 } });
    title.deinit(allocator);
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "ab  ");
    try expectRow(&fb, 1, "ab  ");
    try t.expect(fb.cell(0, 0).?.style.bold);
    try t.expectEqual(22, fb.cell(0, 1).?.style.bg.index);
}

fn initStyledWithFailures(allocator: std.mem.Allocator) !void {
    var text: ui.Text = try .init(allocator, &.{
        .{ .text = "a\x00", .bold = true },
        .{ .text = "\xff", .bold = true },
        .{ .text = "" },
    });
    defer text.deinit(allocator);
    try t.expectEqualStrings("a��", text.bytes);
    try t.expectEqual(1, text.changes.len);
}

fn importAnsiWithFailures(allocator: std.mem.Allocator) !void {
    var text = try ui.Text.fromAnsi(allocator, "a\x1b[31mb\x1b[0mc\x1b[2Jd\x1b[1me");
    defer text.deinit(allocator);
    try t.expectEqualStrings("abcde", text.bytes);
    try t.expectEqual(4, text.changes.len);
}

test "ANSI import releases partial allocations" {
    try t.checkAllAllocationFailures(a, importAnsiWithFailures, .{});
}

test "owned text sanitizes input and releases partial allocations" {
    try t.checkAllAllocationFailures(a, initStyledWithFailures, .{});
}

test "cached text inherits each drawing style and survives its original context" {
    var label: ui.Text = try .init(a, &.{
        .{ .text = "e", .bold = false },
        .{ .text = "\u{301}界", .fg = .{ .index = 117 } },
        .{ .text = "!" },
    });
    defer label.deinit(a);
    for ([_]u8{ 22, 52 }) |bg| {
        var ctx: ui.Context = .init(a);
        defer ctx.deinit();
        var fb: ui.Framebuffer = try .init(a, 5, 1);
        defer fb.deinit();
        ctx.beginFrame(.{ .size = fb.size() });
        try t.expectEqual(4, ctx.textWidth(label));
        ctx.drawList().text(0, 0, label, .{ .bg = .{ .index = bg }, .bold = true });
        try ctx.endFrame(&fb);
        try expectRow(&fb, 0, "e\u{301}界! ");
        try t.expect(!fb.cell(0, 0).?.style.bold);
        try t.expect(fb.cell(1, 0).?.style.bold);
        try t.expectEqual(117, fb.cell(1, 0).?.style.fg.index);
        try t.expectEqual(bg, fb.cell(1, 0).?.style.bg.index);
    }
}

test "lineFromColumn pans plain, temporary, cached and ANSI lines by display cells" {
    const spans = &[_]ui.Span{ .{ .text = "ab" }, .{ .text = "界cd", .bold = true }, .{ .text = "ef" } };
    var label: ui.Text = try .init(a, spans);
    defer label.deinit(a);
    var empty: ui.Text = try .init(a, &.{});
    defer empty.deinit(a);
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 4, 7);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const area = ctx.contentRect();
    const base: ui.CellStyle = .{ .bg = .{ .index = 52 } };
    try t.expect(ctx.lineFromColumn(area, 0, "ab界cdef", base, 3));
    try t.expect(ctx.lineFromColumn(area, 1, ui.rich(spans), base, 3));
    try t.expect(ctx.drawList().lineFromColumn(area, 2, label, base, 3));
    var colored = try ui.Text.fromAnsi(a, "ab\x1b[1m界cd\x1b[0mef");
    defer colored.deinit(a);
    try t.expect(ctx.lineFromColumn(area, 3, colored, base, 3));
    try t.expect(!ctx.lineFromColumn(area, 4, label, base, 4));
    try t.expect(!ctx.lineFromColumn(area, 5, label, base, 999));
    try t.expect(!ctx.lineFromColumn(area, 6, empty, base, 0));
    try ctx.endFrame(&fb);
    for (0..4) |y| try expectRow(&fb, @intCast(y), " cde");
    for (1..4) |y| {
        try t.expect(fb.cell(1, @intCast(y)).?.style.bold);
        try t.expect(!fb.cell(3, @intCast(y)).?.style.bold);
    }
    try expectRow(&fb, 4, "cdef");
    for ([_]i32{ 5, 6 }) |y| {
        try expectRow(&fb, y, "    ");
        try t.expectEqual(52, fb.cell(0, y).?.style.bg.index);
    }
}

test "cached style changes can merge for one base and separate for another" {
    var label: ui.Text = try .init(a, &.{ .{ .text = "a" }, .{ .text = "b", .bold = true } });
    defer label.deinit(a);
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 2, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    ctx.line(ctx.contentRect(), 0, label, .{ .bold = true });
    ctx.line(ctx.contentRect(), 1, label, .{});
    try ctx.endFrame(&fb);
    try t.expectEqual(3, ctx.stats().?.draw_commands);
    try t.expect(fb.cell(0, 0).?.style.bold);
    try t.expect(!fb.cell(0, 1).?.style.bold);
    try t.expect(fb.cell(1, 1).?.style.bold);
}

test "control states use complete styles captured at submission" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 16, 3);
    defer fb.deinit();
    const theme: ui.Style = .{
        .button = .{ .fg = .{ .index = 9 }, .bg = .{ .index = 1 }, .italic = true },
        .button_focused = .{ .bold = true },
        .button_active = .{ .fg = .{ .index = 3 } },
        .checkbox_disabled = .{ .bg = .{ .index = 7 } },
    };
    var checked = false;
    for (0..2) |i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (i == 0) &.{} else &.{.{ .mouse_down = .{ .x = 0, .y = 0 } }} });
        ctx.style = theme;
        _ = ctx.button("Go");
        _ = ctx.button("Other");
        ctx.beginDisabled(true);
        _ = ctx.checkbox("Done", &checked);
        ctx.endDisabled();
        ctx.style = .{};
        try ctx.endFrame(&fb);
        const first = fb.cell(0, 0).?.style;
        try t.expect(first.bg == .default and !first.italic and first.bold == (i == 0));
        if (i == 0) try t.expect(first.fg == .default) else try t.expectEqual(3, first.fg.index);
        try t.expect(first.ul_style == .off);
        try t.expect(fb.cell(0, 1).?.style.italic);
        try t.expectEqual(7, fb.cell(0, 2).?.style.bg.index);
        try t.expect(!fb.cell(0, 2).?.style.dim);
    }
}

test "both input modes can clear the ordinary field background on focus" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 16, 3);
    defer fb.deinit();
    ctx.style.input = .{ .italic = true, .bg = .{ .index = 8 } };
    ctx.style.input_focused = .{ .underline = true };
    for (0..2) |i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (i == 0) &.{} else &.{.press(.tab)} });
        _ = ctx.inputText("##single", "abc");
        _ = ctx.inputTextMultiline("multi", "abc", ctx.availableRect());
        try ctx.endFrame(&fb);
        const focused = fb.cell(1, @intCast(i)).?.style;
        try t.expect(focused.bg == .default and !focused.italic and focused.ul_style == .single);
        try t.expect(fb.cell(1, @intCast(1 - i)).?.style.italic);
    }
}

test "late focus re-resolves explicit span attributes against the focused style" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 16, 2);
    defer fb.deinit();
    ctx.style.button_focused = .{ .italic = true };
    for (0..2) |i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (i == 0) &.{} else &.{.press(.down)} });
        _ = ctx.button("First");
        _ = ctx.button(ui.rich(&.{ .{ .text = "a" }, .{ .text = "b", .italic = false } }));
        try ctx.endFrame(&fb);
        try t.expectEqual(i == 1, fb.cell(2, 1).?.style.italic);
        try t.expect(!fb.cell(3, 1).?.style.italic);
        try t.expectEqual(i == 1, fb.cell(4, 1).?.style.italic);
    }
}

test "styled controls keep logical IDs, focus the entire caption and copy borrowed text" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 10, 2);
    defer fb.deinit();
    var checked = false;
    const label = ui.rich(&.{
        .{ .text = "Go", .fg = .{ .index = 11 }, .italic = true },
        .{ .text = "猫#" },
        .{ .text = "#run" },
    });
    for (0..2) |frame| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (frame == 0) &.{} else &.{.press(.down)} });
        _ = ctx.button(label);
        try t.expectEqual(ctx.getId(.{ .str = "Go猫##run" }), ctx.getItemId().?);
        {
            var title: ui.Text = try .init(a, &.{.{ .text = "A##B", .underline = true }});
            defer title.deinit(a);
            _ = ctx.checkboxEx(title, &checked, .{ .id = .{ .int = 1 } });
        }
        try ctx.endFrame(&fb);
        try expectRow(&fb, 0, "[ Go猫 ]  ");
        try expectRow(&fb, 1, "[ ] A##B  ");
        for (0..8) |x| try t.expectEqual(4, fb.cell(@intCast(x), @intCast(frame)).?.style.bg.index);
        try t.expect(fb.cell(2, 0).?.style.italic);
        try t.expectEqual(@as(u8, if (frame == 0) 15 else 11), fb.cell(2, 0).?.style.fg.index);
        try t.expectEqual(.single, fb.cell(4, 1).?.style.ul_style);
    }
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.button("Go猫##run");
    const plain_id = ctx.getItemId();
    _ = ctx.button(label);
    try t.expectEqual(plain_id, ctx.getItemId());
    try ctx.endFrame(&fb);
    try t.expectEqual(1, ctx.idConflicts().len);
}

test "cached list rows use the current text style unless explicitly styled" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 16, 5);
    defer fb.deinit();
    const items = [_]ui.ListRow{
        .init(.{ .int = 1 }, "plain", null),
        .init(.{ .int = 2 }, ui.rich(&.{.{ .text = "rich", .italic = true }}), null),
        .init(.{ .int = 3 }, "terminal", .{}),
        .init(.{ .int = 4 }, "custom", .{ .fg = .{ .index = 11 } }),
    };
    for ([_]u8{ 42, 117 }) |fg| {
        ctx.style.text = .{ .fg = .{ .index = fg } };
        ctx.beginFrame(.{ .size = fb.size() });
        const area = ctx.contentRect();
        _ = ctx.list("items", area.takeRows(4), &items, null, .{});
        _ = ctx.list("empty", area.lastRow(), &.{}, null, .{ .empty = "Empty" });
        try ctx.endFrame(&fb);
        try t.expectEqual(fg, fb.cell(2, 0).?.style.fg.index);
        try t.expectEqual(fg, fb.cell(2, 1).?.style.fg.index);
        try t.expect(fb.cell(2, 1).?.style.italic);
        try t.expect(fb.cell(2, 2).?.style.fg == .default);
        try t.expectEqual(11, fb.cell(2, 3).?.style.fg.index);
        try t.expectEqual(fg, fb.cell(0, 4).?.style.fg.index);
        try t.expect(fb.cell(0, 4).?.style.dim);
    }
}

test "selection restores only the requested attributes across list label runs" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 10, 2);
    defer fb.deinit();
    const spans = &[_]ui.Span{
        .{ .text = "ab", .fg = .{ .index = 11 }, .bg = .{ .index = 9 }, .italic = true },
        .{ .text = "##", .bold = false },
    };
    ctx.beginFrame(.{ .size = fb.size() });
    {
        var title: ui.Text = try .init(a, spans);
        defer title.deinit(a);
        const area = ctx.contentRect();
        _ = ctx.list("a", area.takeRows(1), &.{ui.ListRow.init(.{ .int = 1 }, title, .{})}, 0, .{});
        ctx.style.list_selected_overrides = .{ .bg = true };
        _ = ctx.list("b", area.lastRow(), &.{ui.ListRow.init(.{ .int = 2 }, ui.rich(spans), .{})}, 0, .{});
    }
    try ctx.endFrame(&fb);
    for (0..2) |i| {
        const y: i32 = @intCast(i);
        try expectRow(&fb, y, "> ab##    ");
        try t.expect(fb.cell(2, y).?.style.italic);
        try t.expect(!fb.cell(4, y).?.style.bold);
        for (0..10) |x| try t.expectEqual(4, fb.cell(@intCast(x), y).?.style.bg.index);
    }
    try t.expectEqual(15, fb.cell(2, 0).?.style.fg.index);
    try t.expectEqual(11, fb.cell(2, 1).?.style.fg.index);
}

test "repeated clips reuse the scope stack at the same nesting depth" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 8, 1);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const area = ctx.contentRect();
    ctx.pushClipRect(area);
    ctx.popClipRect();
    const capacity = ctx.scratch.queryCapacity();
    for (0..4096) |_| {
        ctx.pushClipRect(area);
        ctx.popClipRect();
    }
    try t.expectEqual(capacity, ctx.scratch.queryCapacity());
    try ctx.endFrame(&fb);
}

test "clipped text does not pin the entire source in framebuffer storage" {
    var fb: ui.Framebuffer = try .init(a, 4, 1);
    defer fb.deinit();
    const bytes = try a.alloc(u8, 256 * 1024);
    defer a.free(bytes);
    @memset(bytes, 'x');
    @memcpy(bytes[0.."猫ab".len], "猫ab");
    fb.paint(.{ .x = 0, .y = 0 }, bytes, .{});
    @memset(bytes, 'z');
    try expectRow(&fb, 0, "猫ab");
    try t.expect(fb.storage.queryCapacity() < bytes.len);
}

test "right alignment keeps combining marks independent of left padding" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 4, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    ctx.lineRight(ctx.contentRect(), 0, "\u{301}a", .{});
    ctx.lineRight(ctx.contentRect(), 1, ui.rich(&.{.{ .text = "\u{301}a" }}), .{});
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "   a");
    try expectRow(&fb, 1, "   a");
}

test "hosted SGR right clicks target a visible row without selecting or submitting" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    const down = "\x1b[<2;4;3M";
    const up = "\x1b[<2;4;3m";
    const packets = [_][]const u8{
        "", down, up, // second row
        down, "\x1b[<2;4;4m", // different release row
        "\x1b[<2;4;1M", "\x1b[<2;4;1m", // header
        down, "\x1b[<65;4;3M", up, // a different row moved under the pointer
    };
    for (packets, 0..) |packet, i| {
        try session.begin(&ctx, 30, 4, i, packet);
        const result = ctx.list("rows", ctx.contentRect(), &rows, 0, .{ .header = "Files" });
        try t.expectEqual(0, result.selected.?);
        try t.expect(!result.submitted);
        if (i == 2) {
            const request = result.context_request orelse return error.MissingContextRequest;
            try t.expectEqual(1, request.index);
            try t.expectEqual(ui.Point{ .x = 3, .y = 2 }, request.pos);
        } else try t.expect(result.context_request == null);
        try ctx.endFrame(&session.target);
        try session.begin(&ctx, 30, 4, i, "");
        _ = ctx.list("rows", ctx.contentRect(), &rows, 0, .{ .header = "Files" });
        try ctx.endFrame(&session.target);
    }
}

test "context menu fits at screen edge and consumes outside clicks" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 22, 7);
    defer fb.deinit();
    const edge: ui.Point = .{ .x = 21, .y = 6 };
    const outside: ui.Point = .{ .x = 1, .y = 0 };
    const entry: ui.Point = .{ .x = 12, .y = 5 };
    const events = [_]?ui.Event{
        null, .{ .right_down = edge },
        null, .{ .right_up = edge },
        null, .{ .right_down = outside },
        null, .{ .right_up = outside },
        null, .{ .right_down = edge },
        null, .{ .right_up = edge },
        null, .{ .mouse_down = entry },
        null, .{ .mouse_up = entry },
    };
    var copies: usize = 0;
    for (events, 0..) |event, i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (event) |e| &.{e} else &.{} });
        try t.expect(!ctx.button("Parent"));
        ctx.setCursorScreenPos(16, 6);
        try t.expect(!ctx.button("Go"));
        const open = ctx.beginPopupContextItem(.{ .width = 11, .height = 3 });
        try t.expectEqual((i >= 3 and i <= 6) or i >= 11, open);
        try t.expectEqual(event != null, ctx.hadInput());
        if (open) {
            defer ctx.endPopup();
            try t.expectEqual(ui.Rect{ .x = 11, .y = 4, .width = 11, .height = 3 }, ctx.windowRect());
            if (ctx.menuItem("Copy")) copies += 1;
        }
        try ctx.endFrame(&fb);
    }
    try t.expectEqual(1, copies);
    try t.expectEqual(ctx.getId(.{ .str = "Parent" }), ctx.focusedId());
}

test "Ctrl+V preserves selection until a split clipboard reply arrives" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();

    // Split both the payload and the terminator across reads.
    const payload: [17000][4]u8 = @splat("YWJj".*);
    const expected: [17000][3]u8 = @splat("abc".*);
    const chunks = [_][]const u8{
        "", "\x1b[1;2H\x16", "\x1b]52;c;Y", std.mem.asBytes(&payload)[1..], "\x1b", "\\",
    };
    for (chunks, 0..) |chunk, i| {
        try session.begin(&ctx, 30, 5, i * std.time.ns_per_s, chunk);
        const result = ctx.inputText("Edit", "draft");
        try t.expectEqual(i == chunks.len - 1, result.changed);
        try t.expectEqualStrings(if (result.changed) std.mem.asBytes(&expected) else "draft", result.value);
        try ctx.endFrame(&session.target);
        const output = try session.outputBytes(false);
        const requests: usize = if (i == 1) 1 else 0;
        try t.expectEqual(requests, std.mem.count(u8, output, "\x1b]52;c;?\x1b\\"));
    }
}

test "clipboard writes go to the current host immediately and survive resize before output" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();

    try session.begin(&ctx, 30, 5, 0, "");
    try ctx.endFrame(&session.target);
    _ = try session.outputBytes(false);
    try session.begin(&ctx, 30, 5, 1, "");
    try ctx.copyToClipboard("abc");
    const osc = "\x1b]52;c;YWJj\x1b\\";
    try t.expectEqualStrings(osc, session.output.written());
    try ctx.endFrame(&session.target);
    try session.begin(&ctx, 40, 6, 2, "");
    try ctx.endFrame(&session.target);
    try t.expectEqual(1, std.mem.count(u8, try session.outputBytes(false), osc));
    try t.expectEqual(0, (try session.outputBytes(false)).len);

    try session.begin(&ctx, 40, 6, 3, "");
    try ctx.copyToClipboard("abc");
    try ctx.endFrame(&session.target);
    const shutdown = try session.outputBytes(true);
    try t.expect(std.mem.startsWith(u8, shutdown, osc));
    try t.expectEqual(1, std.mem.count(u8, shutdown, osc));

    ctx.beginFrame(.{ .size = session.target.size() });
    try t.expectError(error.ClipboardUnavailable, ctx.copyToClipboard("no host"));
    ctx.abortFrame();
}

test "clipboard errors reach the caller during the action" {
    const Failing = struct {
        pub fn copyToClipboard(_: *@This(), _: []const u8) !void {
            return error.WriteFailed;
        }
    };
    var host: Failing = .{};
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    ctx.beginFrame(.{ .size = .{ .width = 4, .height = 2 }, .clipboard = ui.Clipboard.init(&host) });
    defer ctx.abortFrame();
    try t.expectError(error.WriteFailed, ctx.copyToClipboard("abc"));
}

test "wrapped text carries span styles and prewrapped lines keep their breaks" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 7, 6);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    ctx.textWrapped(ui.rich(&.{
        .{ .text = "ab cd ef", .fg = .{ .index = 42 } },
        .{ .text = " 猫", .fg = .{ .index = 51 } },
    }));
    ctx.textLines(&.{ "abcdefghi", "", "ok" });
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "ab cd  ");
    try expectRow(&fb, 1, "ef 猫  ");
    try t.expectEqual(42, fb.cell(0, 1).?.style.fg.index);
    try t.expectEqual(51, fb.cell(3, 1).?.style.fg.index);
    try expectRow(&fb, 2, "abcdefg");
    try expectRow(&fb, 3, "       ");
    try expectRow(&fb, 4, "ok     ");
}

test "selectable groups measure emitted rows and embedded controls share pane focus" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 15, 5);
    defer fb.deinit();
    var done = false;
    var surface: ?ui.Id = null;
    const events = [_]ui.Event{ .{ .mouse_down = .{ .x = 1, .y = 0 } }, .{ .mouse_up = .{ .x = 1, .y = 0 } }, .press(.tab) };
    for ([_]usize{ 0, 1, 1, 2, 2, 3 }) |i| {
        ctx.beginFrame(.{ .size = fb.size(), .events = if (i == 0) &events else &.{} });
        if (ctx.beginChild("list", .{ .focusable = true, .height = 4 })) {
            defer ctx.endChild();
            if (i == 0) surface = ctx.focusedId();
            try t.expect(ctx.beginSelectableGroup(.{ .int = 1 }, .{ .selected = true }));
            _ = ctx.checkbox("##done", &done);
            ctx.sameLine();
            ctx.textWrapped("1234567890 more");
            ctx.drawList().applyStyle(ctx.contentRect().takeRows(1), .{ .italic = true });
            const item = ctx.endSelectableGroup();
            try t.expectEqual(2, item.rect.height);
            try t.expect(!item.clicked);
        }
        _ = ctx.button("Stop");
        try t.expectEqual(if (i == 3) ctx.getItemId() else surface, ctx.focusedId());
        try ctx.endFrame(&fb);
        try t.expect(fb.cell(5, 0).?.style.italic);
        try t.expectEqual(ctx.style.list_selected.bg.?, fb.cell(5, 0).?.style.bg);
    }
    try t.expect(done);
}

test "style edits preserve text, respect command order and skip clipped halves of wide glyphs" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 6, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    const draw = ctx.drawList();
    const area = ctx.contentRect();
    const base: ui.CellStyle = .{ .fg = .{ .index = 42 }, .bold = true };
    draw.text(0, 0, "a猫b", base);
    draw.text(0, 1, "c猫d", base);
    draw.pushClipRect(area.insetColumns(1, 1));
    draw.applyStyle(area, .{ .bg = .{ .index = 58 }, .bold = false, .underline = true });
    draw.popClipRect();
    draw.applyStyle(area.takeRows(1).takeColumns(2), .{ .dim = true });
    draw.pushClipRect(area.insetColumns(2, 0));
    draw.applyStyle(area, .{ .italic = true });
    draw.popClipRect();
    draw.text(3, 1, "!", .{ .bg = .default });
    try ctx.endFrame(&fb);

    try expectRow(&fb, 0, "a猫b  ");
    try expectRow(&fb, 1, "c猫!  ");
    try t.expect(fb.cell(0, 0).?.style.dim and fb.cell(0, 0).?.style.bold);
    for (1..3) |x| {
        const style = fb.cell(@intCast(x), 0).?.style;
        try t.expectEqual(42, style.fg.index);
        try t.expectEqual(58, style.bg.index);
        try t.expect(!style.bold and !style.dim and !style.italic);
        try t.expect(style.ul_style == .single);
    }
    try t.expect(fb.cell(3, 0).?.style.italic);
    try t.expect(fb.cell(3, 1).?.style.bg == .default);
    try t.expectEqual(58, fb.cell(4, 1).?.style.bg.index);
    try t.expect(fb.cell(5, 1).?.style.bg == .default);
}

test "text builder reuses both buffers and drawing consumes a view immediately" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 8, 2);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    {
        var builder: ui.TextBuilder = .empty;
        defer builder.deinit(a);
        try builder.append(a, .{ .text = "log ", .bold = true });
        try builder.appendAnsi(a, "\x1b[31mred");
        const first = builder.view();
        try t.expectEqualStrings("log red", first.bytes);
        try t.expectEqual(7, ctx.textWidth(first));
        ctx.line(ctx.contentRect(), 0, first, .{});
        const bytes = first.bytes.ptr;
        const changes = first.changes.ptr;

        try builder.setAnsi(a, "plain");
        try t.expectEqual(bytes, builder.view().bytes.ptr);
        try t.expectEqual(changes, builder.view().changes.ptr);
        try t.expectEqualStrings("plain", builder.view().bytes);
        ctx.line(ctx.contentRect(), 1, builder.view(), .{});
        try builder.setAnsi(a, "");
        try t.expectEqual(0, builder.view().bytes.len);
        try t.expectEqual(0, builder.view().changes.len);
    }
    try ctx.endFrame(&fb);
    try expectRow(&fb, 0, "log red ");
    try expectRow(&fb, 1, "plain   ");
    try t.expect(fb.cell(0, 0).?.style.bold);
    try t.expectEqual(1, fb.cell(4, 0).?.style.fg.index);
    try t.expect(!fb.cell(0, 1).?.style.bold);
    try t.expect(fb.cell(4, 1).?.style.fg == .default);
}

fn transferText(allocator: std.mem.Allocator) !void {
    var text = owned: {
        var builder: ui.TextBuilder = .empty;
        defer builder.deinit(allocator);
        try builder.append(allocator, .{ .text = "log ", .bold = true });
        try builder.appendAnsi(allocator, "\x1b[31mred");
        var result = builder.toOwnedText(allocator) catch |err| {
            try t.expectEqualStrings("log red", builder.view().bytes);
            try t.expectEqual(2, builder.view().changes.len);
            return err;
        };
        errdefer result.deinit(allocator);
        try t.expectEqual(0, builder.view().bytes.len);
        try t.expectEqual(0, builder.view().changes.len);
        try builder.append(allocator, .{ .text = "new" });
        break :owned result;
    };
    defer text.deinit(allocator);
    try t.expectEqualStrings("log red", text.bytes);
    try t.expect(text.spanAt(0).bold.?);
    try t.expectEqual(1, text.spanAt(1).fg.?.index);
}

test "toOwnedText transfers both buffers and leaves the builder reusable" {
    try t.checkAllAllocationFailures(a, transferText, .{});
}

test "allocated wrapping owns normalized bytes and rows after context teardown" {
    const wrapped: ui.WrappedText = blk: {
        var ctx: ui.Context = .init(a);
        defer ctx.deinit();
        var input = "abc\t猫\r\n\n".*;
        const result = try ctx.wrapTextAlloc(a, &input, 4);
        @memset(&input, 'x');
        break :blk result;
    };
    defer wrapped.deinit(a);
    try t.expectEqualStrings("abc 猫\n\n", wrapped.text);
    try t.expectEqual(4, wrapped.rows.len);
    for (wrapped.rows, [_][]const u8{ "abc ", "猫", "", "" }) |row, expected|
        try t.expectEqualStrings(expected, row);
}

test "Shift+Space falls back to ordered text insertion unless a shortcut claims it" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 3);
    defer fb.deinit();
    var value: ui.FixedTextBuffer(16) = .{};
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputTextInto("Find", value.view(), .{});
    try ctx.endFrame(&fb);
    const key = ui.Key.shift(.space);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{ .{ .text = "ab" }, .press(.left), .press(key), .{ .text = "x" } } });
    while (true) {
        _ = ctx.inputTextInto("Find", value.view(), .{});
        try ctx.endFrame(&fb);
        if (!ctx.framePending()) break;
        ctx.beginFrame(.{ .size = fb.size() });
    }
    try t.expectEqualStrings("a xb", value.slice());
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{.press(key)} });
    _ = ctx.inputTextInto("Find", value.view(), .{});
    try t.expect(ctx.shortcut(key));
    try ctx.endFrame(&fb);
    try t.expect(!ctx.hasPendingInput());
}

test "terminal Shift+Space advances the multiline caret before the next character" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    try session.begin(&ctx, 30, 5, 0, "");
    _ = ctx.inputTextMultiline("prompt", "a", ctx.contentRect());
    try ctx.endFrame(&session.target);
    try session.begin(&ctx, 30, 5, 1, "\x1b[32;2ub");
    _ = ctx.inputTextMultiline("prompt", "a", ctx.contentRect());
    try ctx.endFrame(&session.target);
    try session.begin(&ctx, 30, 5, 2, "");
    _ = ctx.inputTextMultiline("prompt", "a", ctx.contentRect());
    try ctx.endFrame(&session.target);
    try session.begin(&ctx, 30, 5, 2, "");
    const result = ctx.inputTextMultiline("prompt", "a", ctx.contentRect());
    try t.expectEqualStrings("a b", result.value);
    try ctx.endFrame(&session.target);
}

test "single-line selection survives redraw, rejects oversized paste and edits whole graphemes" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 16, 1);
    defer fb.deinit();
    var value: ui.FixedTextBuffer(6) = .{};
    try value.set("猫é");
    const Step = struct {
        events: []const ui.Event = &.{},
        select: bool = false,
        expected: []const u8,
        highlighted: bool = false,
    };
    for ([_]Step{
        .{ .select = true, .expected = "猫é", .highlighted = true },
        .{ .expected = "猫é", .highlighted = true },
        .{ .events = &.{.{ .paste = "toolong" }}, .expected = "猫é", .highlighted = true },
        .{ .events = &.{.press(.right)}, .expected = "猫é" },
        .{ .events = &.{.press(.shift(.left))}, .expected = "猫é" },
        .{ .events = &.{.{ .text = "!" }}, .expected = "猫!" },
        .{ .events = &.{ .press(.home), .press(.shift(.right)), .press(.delete) }, .expected = "!" },
        .{ .select = true, .events = &.{.{ .paste = "123456" }}, .expected = "123456" },
        .{ .select = true, .events = &.{.press(.backspace)}, .expected = "" },
    }) |step| {
        var input = step.events;
        while (true) {
            ctx.beginFrame(.{ .size = fb.size(), .events = input });
            ctx.focusNextItem(.always);
            _ = ctx.inputTextInto("##input", value.view(), .{ .select_all = step.select });
            try ctx.endFrame(&fb);
            if (!ctx.framePending()) break;
            input = &.{};
        }
        try t.expectEqualStrings(step.expected, value.slice());
        if (step.highlighted) {
            try t.expectEqual(ctx.style.input_selection.bg.?, fb.cell(0, 0).?.style.bg);
            try t.expectEqual(ctx.style.input_selection.bg.?, fb.cell(2, 0).?.style.bg);
        }
    }
}

test "single-line keyboard focus selects once and popup restoration preserves the caret" {
    for ([_]ui.Key{ .tab, .shift(.tab), .down }) |key| {
        var ctx: ui.Context = .init(a);
        defer ctx.deinit();
        var fb: ui.Framebuffer = try .init(a, 32, 6);
        defer fb.deinit();
        var value: ui.FixedTextBuffer(20) = .{};
        try value.set("old");
        for (0..8) |i| {
            const events: []const ui.Event = switch (i) {
                1 => &.{.press(key)},
                3 => &.{ .{ .text = "ab" }, .press(.left) },
                7 => &.{.{ .text = "!" }},
                else => &.{},
            };
            ctx.beginFrame(.{ .size = fb.size(), .events = events });
            _ = ctx.button("Start");
            _ = ctx.inputTextInto("##query", value.view(), .{});
            if (i == 4) ctx.openPopup("Demo");
            if (ctx.beginPopupModal("Demo", .{ .width = 12, .height = 4 })) {
                _ = ctx.button("OK");
                if (i == 5) ctx.closeCurrentPopup();
                ctx.endPopup();
            }
            try ctx.endFrame(&fb);
            if (i == 1 or i == 2) {
                try t.expectEqualStrings("old", value.slice());
                try t.expectEqual(ctx.style.input_selection.bg.?, fb.cell(0, 1).?.style.bg);
            }
        }
        try t.expectEqualStrings("a!b", value.slice());
    }
}

test "mouse places caret at a visible grapheme with or without prior focus" {
    for ([_]bool{ true, false }) |focus| {
        var ctx: ui.Context = .init(a);
        defer ctx.deinit();
        var fb: ui.Framebuffer = try .init(a, 32, 3);
        defer fb.deinit();
        const point: ui.Point = .{ .x = 4, .y = 1 };
        for ([_]usize{ 0, 1, 0, 2, 0, 3 }) |i| {
            ctx.beginFrame(.{ .size = fb.size(), .events = switch (i) {
                0 => &.{},
                1 => &.{.{ .mouse_down = point }},
                2 => &.{.{ .mouse_up = point }},
                else => &.{.{ .text = "!" }},
            } });
            _ = ctx.button("Start");
            if (focus) ctx.focusNextItem(.always);
            const r = ctx.inputText("Q", "a猫b");
            if (i == 3) try t.expectEqualStrings("a!猫b", r.value);
            try ctx.endFrame(&fb);
        }
    }
}

test "multiline selection paints graphemes, omitted spaces and explicit line breaks" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 5, 5);
    defer fb.deinit();
    const value = "abcde 猫\n\né";
    // Rows: abcd / e 猫 / empty / é. The first wrap shares a byte boundary.
    const selected = ctx.style.input_selection.bg.?;
    for ([_][]const ui.Event{ &.{}, &.{.press(.shift(.up))}, &.{}, &.{.press(.shift(.up))}, &.{}, &.{.press(.shift(.up))}, &.{} }, 0..) |events, step| {
        ctx.beginFrame(.{ .size = fb.size(), .events = events });
        const r = ctx.inputTextMultiline("prompt", value, ctx.contentRect());
        try t.expect(!r.changed);
        try ctx.endFrame(&fb);
        if (step == 0) continue;
        try t.expectEqual(selected, fb.cell(0, 3).?.style.bg);
        try t.expectEqual(selected, fb.cell(0, 2).?.style.bg);
        if (step < 3) continue;
        try t.expectEqual(selected, fb.cell(2, 1).?.style.bg);
        try t.expectEqual(selected, fb.cell(4, 1).?.style.bg);
        if (step < 5) continue;
        try t.expectEqual(ctx.style.input_focused.bg.?, fb.cell(0, 0).?.style.bg);
        try t.expectEqual(selected, fb.cell(1, 0).?.style.bg);
        try t.expectEqual(ctx.style.input_focused.bg.?, fb.cell(4, 0).?.style.bg);
    }
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{.{ .paste = "x\r\ny" }} });
    const replaced = ctx.inputTextMultiline("prompt", value, ctx.contentRect());
    try t.expectEqualStrings("ax\ny", replaced.value);
    try ctx.endFrame(&fb);
}

test "selection across a full row includes the wrap separator in clipboard text" {
    const Sink = struct {
        count: usize = 0,
        pub fn copyToClipboard(self: *@This(), bytes: []const u8) !void {
            try t.expectEqualStrings(" cat", bytes);
            self.count += 1;
        }
    };
    var sink = Sink{};
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    ctx.quit_on_ctrl_c = false;
    var fb: ui.Framebuffer = try .init(a, 5, 2);
    defer fb.deinit();
    for ([_][]const ui.Event{ &.{}, &.{ .press(.shift(.home)), .press(.shift(.left)), .press(.ctrl('c')) }, &.{}, &.{.press(.ctrl('x'))} }, 0..) |events, step| {
        ctx.beginFrame(.{ .size = fb.size(), .events = events, .clipboard = .init(&sink) });
        const result = ctx.inputTextMultiline("prompt", "test cat", ctx.contentRect());
        try t.expectEqualStrings(if (step == 3) "test" else "test cat", result.value);
        try t.expectEqual(null, result.clipboard_error);
        try ctx.endFrame(&fb);
        try t.expectEqual((step + 1) / 2, sink.count);
        if (step == 1) try t.expectEqual(ctx.style.input_selection.bg.?, fb.cell(4, 0).?.style.bg);
    }
}

test "failed cut preserves the selection and fixed buffer" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 2);
    defer fb.deinit();
    var buf: ui.FixedTextBuffer(12) = .{};
    try buf.set("猫é");
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputTextInto("##q", buf.view(), .{});
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{ .press(.shift(.left)), .press(.ctrl('x')) } });
    const r = ctx.inputTextInto("##q", buf.view(), .{});
    try t.expectEqual(error.ClipboardUnavailable, r.clipboard_error.?);
    try t.expect(!r.changed);
    try t.expectEqualStrings("猫é", buf.slice());
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size() });
    _ = ctx.inputTextInto("##q", buf.view(), .{});
    try ctx.endFrame(&fb);
    ctx.beginFrame(.{ .size = fb.size(), .events = &.{.press(.delete)} });
    _ = ctx.inputTextInto("##q", buf.view(), .{});
    try t.expectEqualStrings("猫", buf.slice());
    try ctx.endFrame(&fb);
}

test "hosted input decodes modified delete keys and copies a selection via OSC 52" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    ctx.quit_on_ctrl_c = false;
    try session.begin(&ctx, 30, 5, 0, "");
    _ = ctx.inputTextMultiline("prompt", "one abc two", ctx.contentRect());
    try ctx.endFrame(&session.target);
    _ = try session.outputBytes(false);
    try session.begin(&ctx, 30, 5, 1, "\x1b[127;5u\x1b[H\x1b[3;5~\x1b[1;2F\x03");
    const result = ctx.inputTextMultiline("prompt", "one abc two", ctx.contentRect());
    try t.expectEqualStrings(" abc ", result.value);
    try t.expectEqual(null, result.clipboard_error);
    try ctx.endFrame(&session.target);
    try t.expect(std.mem.find(u8, try session.outputBytes(false), "IGFiYyA=") != null);
}

test "extending selection scrolls only when the moving end leaves the viewport" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 5, 2);
    defer fb.deinit();
    const value = "aaa\nbbb\nccc";
    for ([_][]const ui.Event{ &.{}, &.{.press(.shift(.up))}, &.{}, &.{.press(.shift(.up))}, &.{}, &.{.press(.shift(.down))} }, 0..) |events, step| {
        ctx.beginFrame(.{ .size = fb.size(), .events = events });
        _ = ctx.inputTextMultiline("prompt", value, ctx.contentRect());
        try ctx.endFrame(&fb);
        try expectRow(&fb, 0, if (step < 3) "bbb  " else "aaa  ");
        try expectRow(&fb, 1, if (step < 3) "ccc  " else "bbb  ");
        if (step == 1 or step == 3) try t.expectEqual(ctx.style.input_selection.bg.?, fb.cell(0, 1).?.style.bg);
    }
}

test "terminal Ctrl+arrows move and Ctrl+Shift+arrows select by word" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    try session.begin(&ctx, 24, 2, 0, "");
    _ = ctx.inputText("Edit", "one two");
    try ctx.endFrame(&session.target);
    try session.begin(&ctx, 24, 2, 1, "\x1b[1;5D\x1b[1;6Cthree\x1b[H\x1b[1;5C\x1b[1;6Dfirst");
    const result = ctx.inputText("Edit", "one two");
    try t.expectEqualStrings("first three", result.value);
    try ctx.endFrame(&session.target);
}

test "printable terminal bindings apply to typed text but leave bracketed paste literal" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    ctx.edit_bindings.select_word_left = .char('猫');
    ctx.edit_bindings.delete_to_start = .char('x');
    try session.begin(&ctx, 24, 2, 0, "");
    _ = ctx.inputText("Edit", "one two");
    try ctx.endFrame(&session.target);
    try session.begin(&ctx, 24, 2, 1, "xthree four猫\x1b[200~x\x1b[201~");
    const result = ctx.inputText("Edit", "one two");
    try t.expectEqualStrings("three x", result.value);
    try ctx.endFrame(&session.target);
}

test "modal area overrides the opening anchor and stays modal when empty" {
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    var fb: ui.Framebuffer = try .init(a, 20, 10);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    ctx.openPopupAt("Edit", .{ .x = 0, .y = 0 });
    const area: ui.Rect = .{ .x = 2, .y = 5, .width = 16, .height = 5 };
    try t.expect(ctx.beginPopupModal("Edit", .{ .area = area }));
    try t.expectEqual(area, ctx.windowRect());
    try t.expectEqual(ui.Rect{ .x = 3, .y = 6, .width = 14, .height = 3 }, ctx.contentRect());
    ctx.endPopup();
    try ctx.endFrame(&fb);

    ctx.beginFrame(.{ .size = fb.size(), .events = &.{.press(.escape)} });
    try t.expect(!ctx.shortcut(.escape));
    const empty = area.takeRows(0);
    try t.expect(ctx.beginPopupModal("Edit", .{ .area = empty, .border = false, .title_bar = false }));
    try t.expectEqual(0, ctx.windowRect().height);
    try t.expect(ctx.shortcut(.escape));
    ctx.closeCurrentPopup();
    ctx.endPopup();
    try ctx.endFrame(&fb);
}

test "terminal Ctrl+Home and Ctrl+End cross wrapped rows and explicit newlines" {
    var session: ui.HostedTerminal = undefined;
    try session.init(a);
    defer session.deinit();
    var ctx: ui.Context = .init(a);
    defer ctx.deinit();
    const value = "abcdefgh\n猫xyz";
    try session.begin(&ctx, 6, 2, 0, "");
    _ = ctx.inputTextMultiline("Edit", value, ctx.contentRect());
    try ctx.endFrame(&session.target);

    // Insert at both ends, then select in each direction and replace.
    try session.begin(&ctx, 6, 2, 1, "\x1b[1;5H!\x1b[1;5F?");
    const edited = ctx.inputTextMultiline("Edit", value, ctx.contentRect());
    try t.expectEqualStrings("!" ++ value ++ "?", edited.value);
    try ctx.endFrame(&session.target);
    try session.begin(&ctx, 6, 2, 1, "");
    _ = ctx.inputTextMultiline("Edit", "!" ++ value ++ "?", ctx.contentRect());
    try ctx.endFrame(&session.target);
    try session.begin(&ctx, 6, 2, 2, "\x1b[1;6Hfirst\x1b[1;5H\x1b[1;6Flast");
    const replaced = ctx.inputTextMultiline("Edit", "!" ++ value ++ "?", ctx.contentRect());
    try t.expectEqualStrings("last", replaced.value);
    try ctx.endFrame(&session.target);
}
