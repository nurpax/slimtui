// Each recipe draws with the public TUI API. Run with zig build demo.
const std = @import("std");
const tui = @import("slimtui");
const Hex = @import("DemoHex.zig");
pub const std_options: std.Options = .{ .log_level = .warn };

const ink: tui.Color = .{ .index = 16 };
const light: tui.Color = .{ .index = 231 };
const Theme = @import("DemoTheme.zig");
const RGB = [3]u8;

fn contrast(rgb: RGB) tui.Color {
    const luma = @as(u32, rgb[0]) * 299 + @as(u32, rgb[1]) * 587 + @as(u32, rgb[2]) * 114;
    return if (luma >= 140000) ink else light;
}

// Map the inclusive endpoints exactly and round intermediate positions to the nearest cell.
fn scale(value: i32, from_max: i32, to_max: i32) i32 {
    std.debug.assert(from_max > 0 and value <= from_max);
    return @intCast(@divTrunc(@as(i64, value) * to_max + @divTrunc(from_max, 2), from_max));
}

fn slider(ctx: *tui.Context, dragging_track: *bool, label: []const u8, value: *u8, max: u8, color: tui.Color, muted: tui.CellStyle) void {
    std.debug.assert(max > 0 and value.* <= max);
    const item = ctx.invisibleButton(label, .{});
    if (item.rect.width < 20) return;
    const caption, const rest = item.rect.splitAtColumn(13);
    const track, const number = rest.splitAtColumn(rest.columns() - 5);
    const last = track.width - 1; // Both endpoints occupy a cell.
    const track_x = item.mouse_x -| caption.width;
    // The whole row takes focus, but only a press on the track starts an edit.
    if (item.pressed) dragging_track.* = track_x >= 0 and track_x <= last;
    if (dragging_track.* and (item.pressed or item.dragged or item.released)) {
        const x = std.math.clamp(track_x, 0, last);
        if (item.released) dragging_track.* = false;
        value.* = @intCast(scale(x, last, max));
    }
    if (item.focused) {
        if (ctx.shortcut(.left)) value.* -|= 1;
        if (ctx.shortcut(.right)) value.* = @min(max, value.* +| 1);
        if (ctx.shortcut(.home)) value.* = 0;
        if (ctx.shortcut(.end)) value.* = max;
    }

    const draw = ctx.drawList();
    const thumb = scale(value.*, max, last);
    const emphasis: tui.CellStyle = .{ .fg = color, .bold = true };
    draw.line(caption.insetColumns(2, 1), 0, label, if (item.focused) ctx.style.button_focused else ctx.style.button);
    draw.hline(track.x, track.y, track.width, .single, muted);
    draw.hline(track.x, track.y, thumb, .heavy, emphasis);
    draw.text(track.x + thumb, track.y, "●", emphasis);
    var buf: [4]u8 = undefined;
    const digits = std.fmt.bufPrint(&buf, "{d}", .{value.*}) catch unreachable;
    draw.lineRight(number, 0, digits, if (item.focused) emphasis else ctx.style.text);
}

// All segments share one Tab stop. The same cell width drives drawing and picking.
fn segments(ctx: *tui.Context, name: []const u8, labels: []const []const u8, selected: *usize, rgb: RGB, surface: tui.CellStyle) void {
    std.debug.assert(labels.len > 0 and selected.* < labels.len);
    const item = ctx.invisibleButton(name, .{});
    const r = item.rect;
    const width = r.columns() / labels.len;
    if (width == 0) return;
    if (item.pressed or item.dragged or item.released) {
        const x: usize = @intCast(@max(0, item.mouse_x));
        selected.* = @min(labels.len - 1, x / width);
    }
    if (item.activated) {
        selected.* = (selected.* + 1) % labels.len;
    }
    if (item.focused) {
        if (ctx.shortcut(.left)) selected.* -|= 1;
        if (ctx.shortcut(.right)) selected.* = @min(labels.len - 1, selected.* + 1);
    }
    const draw = ctx.drawList();
    for (labels, 0..) |label, i| {
        const cell = r.subRect(@intCast(i * width), 0, @intCast(width - 1), 1);
        const style: tui.CellStyle = if (i == selected.*)
            .{ .fg = contrast(rgb), .bg = .{ .rgb = rgb }, .bold = true, .underline = item.focused }
        else
            surface;
        const pad = (cell.columns() -| ctx.textWidth(label)) / 2;
        draw.clearRect(cell, style.bg orelse .default);
        draw.line(cell.splitAtColumn(pad)[1], 0, label, style);
    }
}

const Controls = struct {
    volume: u8 = 65,
    balance: u8 = 50,
    mode: usize = 1,
    dragging_track: bool = false,

    fn draw(self: *Controls, ctx: *tui.Context, rgb: RGB, theme: *const Theme) void {
        const accent: tui.Color = .{ .rgb = rgb };
        ctx.text("Volume: right-click or Shift+F10");
        _ = ctx.reserve(.{});
        slider(ctx, &self.dragging_track, "Volume", &self.volume, 100, accent, theme.muted);
        if (ctx.beginPopupContextItem(.{ .width = 19, .height = 7 })) {
            defer ctx.endPopup();
            if (ctx.menuItem("Mute")) self.volume = 0;
            if (ctx.menuItem("Half volume")) self.volume = 50;
            if (ctx.menuItem("Full volume")) self.volume = 100;
            ctx.separator();
            if (ctx.menuItem("Reset volume")) self.volume = (Controls{}).volume;
        }
        slider(ctx, &self.dragging_track, "Balance", &self.balance, 100, accent, theme.muted);
        _ = ctx.reserve(.{});
        segments(ctx, "repeat", &.{ "Once", "Loop", "Shuffle" }, &self.mode, rgb, theme.surface);
        _ = ctx.reserve(.{});
        ctx.text(([_][]const u8{ "Play the queue once.", "Repeat the queue.", "Play in random order." })[self.mode]);
        _ = ctx.reserve(.{});
        if (ctx.button("Reset")) self.* = .{};
    }
};

const red: RGB = .{ 250, 116, 128 };
const green: RGB = .{ 154, 222, 98 };
const blue: RGB = .{ 104, 190, 255 };

const default_palette = [2][8]RGB{
    .{
        red,               .{ 255, 164, 88 }, .{ 250, 211, 85 },  green,
        .{ 75, 215, 187 }, blue,              .{ 175, 150, 255 }, .{ 242, 146, 207 },
    },
    .{
        .{ 164, 42, 66 },  .{ 180, 81, 23 }, .{ 163, 128, 12 }, .{ 61, 133, 52 },
        .{ 17, 114, 110 }, .{ 30, 95, 188 }, .{ 98, 68, 172 },  .{ 168, 48, 126 },
    },
};

const Picker = struct {
    palette: @TypeOf(default_palette) = default_palette,
    row: usize = 0,
    col: usize = 4,
    dragging_track: bool = false,

    fn selected(self: *Picker) *RGB {
        return &self.palette[self.row][self.col];
    }

    fn draw(self: *Picker, ctx: *tui.Context, muted: tui.CellStyle) void {
        const caption = ctx.reserve(.{ .width = 13 });
        _ = ctx.reserve(.{});
        const rows: i32 = self.palette.len;
        const columns: i32 = self.palette[0].len;
        const item = ctx.invisibleButton("swatches", .{ .height = rows });
        const width = @divTrunc(item.rect.width, columns);
        if (width == 0) return;
        if (item.pressed or item.dragged or item.released) {
            self.col = @intCast(std.math.clamp(@divFloor(item.mouse_x, width), 0, columns - 1));
            self.row = @intCast(std.math.clamp(item.mouse_y, 0, rows - 1));
        }
        if (item.focused) {
            if (ctx.shortcut(.left)) self.col -|= 1;
            if (ctx.shortcut(.right)) self.col = @min(self.col + 1, columns - 1);
            if (ctx.shortcut(.up)) self.row -|= 1;
            if (ctx.shortcut(.down)) self.row = @min(self.row + 1, rows - 1);
        }

        const rgb = self.selected();
        _ = ctx.reserve(.{});
        slider(ctx, &self.dragging_track, "Red", &rgb[0], 255, .{ .rgb = red }, muted);
        slider(ctx, &self.dragging_track, "Green", &rgb[1], 255, .{ .rgb = green }, muted);
        slider(ctx, &self.dragging_track, "Blue", &rgb[2], 255, .{ .rgb = blue }, muted);
        _ = ctx.reserve(.{});
        ctx.textFmt("RGB   #{x:0>2}{x:0>2}{x:0>2}", .{ rgb[0], rgb[1], rgb[2] });
        if (ctx.button("Reset palette")) self.* = .{};

        // Paint after the sliders so their edits appear in the swatch this frame.
        const list = ctx.drawList();
        list.line(caption.insetColumns(2, 1), 0, "Palette", if (item.focused) ctx.style.button_focused else ctx.style.button);
        for (self.palette, 0..) |colors, row| {
            const y: i32 = @intCast(row);
            for (colors, 0..) |color, col| {
                const column: i32 = @intCast(col);
                const cell = item.rect.subRect(column * width, y, width, 1);
                list.clearRect(cell, .{ .rgb = color });
                if (row == self.row and col == self.col) {
                    const edge: tui.CellStyle = .{ .fg = ink };
                    list.fillRect(cell.takeColumns(1), "▌", edge);
                    list.fillRect(cell.takeColumns(-1), "▐", edge);
                }
            }
        }
    }
};

const Motion = struct {
    start: ?u64 = null,
    elapsed: u64 = 0,

    fn draw(self: *Motion, ctx: *tui.Context, rgb: RGB, bar: tui.CellStyle) void {
        const tick = 100 * std.time.ns_per_ms;
        const duration = 100 * tick;
        if (self.start) |start| {
            self.elapsed = @min(duration, self.elapsed +| (ctx.now -| start));
            self.start = if (self.elapsed == duration) null else ctx.now;
        }
        ctx.text("Timed progress");
        _ = ctx.reserve(.{});
        const action: []const u8 = if (self.start != null) "Pause" else if (self.elapsed == 0) "Start" else if (self.elapsed == duration) "Again" else "Resume";
        if (ctx.buttonEx(action, .{ .id = .{ .str = "play" } })) {
            if (self.elapsed == duration) self.elapsed = 0;
            self.start = if (self.start == null) ctx.now else null;
        }
        ctx.sameLine();
        if (ctx.button("Reset")) self.* = .{};
        _ = ctx.reserve(.{});
        const frames = [_][]const u8{ "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" };
        const percent = self.elapsed / tick;
        if (self.start != null) {
            ctx.textFmt("{s} Working", .{frames[percent % frames.len]});
            ctx.wakeAfter(tick - self.elapsed % tick);
        } else {
            ctx.text(if (percent == 100) "Complete" else if (percent == 0) "Ready" else "Paused");
        }
        const track = ctx.reserve(.{});
        const draw_list = ctx.drawList();
        var buf: [4]u8 = undefined;
        const label = std.fmt.bufPrint(&buf, "{d}%", .{percent}) catch unreachable;
        const padding: i32 = @intCast((track.columns() -| label.len) / 2);
        const x = track.x + padding;
        draw_list.fillRect(track, " ", bar);
        draw_list.text(x, track.y, label, bar);

        // Paint the same label through the filled portion, so its contrast changes at the fill edge.
        const filled = track.takeColumns(@intCast(track.columns() * percent / 100));
        const accent: tui.CellStyle = .{ .fg = contrast(rgb), .bg = .{ .rgb = rgb } };
        draw_list.pushClipRectEx(.{ .intersect = filled });
        defer draw_list.popClipRect();
        draw_list.fillRect(track, " ", accent);
        draw_list.text(x, track.y, label, accent);
    }
};

fn borders(ctx: *tui.Context, rgb: RGB) void {
    const styles = [_]tui.BoxStyle{ .single, .rounded, .heavy, .double, .ascii, .{ .chars = "╒╕╘╛═│" } };
    const labels = [_][]const u8{ "Single", "Rounded", "Heavy", "Double", "ASCII", "Custom" };
    const area = ctx.reserve(.{ .height = 9 });
    const width = @divTrunc(area.width, 2);
    const draw_list = ctx.drawList();
    for (styles, labels, 0..) |box, label, i| {
        const col: i32 = @intCast(i % 2);
        const row: i32 = @intCast(i / 2);
        const r = area.subRect(col * width, row * 3, @max(0, width - 1), 3);
        if (r.height < 3) break;
        draw_list.rect(r, box, .{ .fg = .{ .rgb = rgb } });
        draw_list.text(r.x + 2, r.y + 1, label, ctx.style.text);
    }
}

fn richText(ctx: *tui.Context, picker: *Picker, highlight: *bool) void {
    const rgb = picker.selected().*;
    ctx.text(tui.rich(&.{
        .{ .text = "Build " },
        .{ .text = "passed", .fg = .{ .index = 114 }, .bold = true },
        .{ .text = "   2 warnings", .fg = .{ .index = 221 } },
        .{ .text = "   0.42s", .dim = true },
    }));
    _ = ctx.reserve(.{});
    _ = ctx.checkbox(tui.rich(&.{
        .{ .text = "Highlight " },
        .{ .text = "matches", .underline = true },
    }), highlight);
    if (ctx.availableRect().width >= 36) ctx.sameLine();
    if (ctx.buttonEx(tui.rich(&.{
        .{ .text = "Next " },
        .{ .text = "color", .fg = .{ .rgb = rgb }, .italic = true },
    }), .{ .id = .{ .str = "next-color" } })) {
        picker.col = (picker.col + 1) % picker.palette[0].len;
    }
    const match: tui.Span = if (highlight.*)
        .{ .text = "text", .fg = contrast(rgb), .bg = .{ .rgb = rgb }, .bold = true }
    else
        .{ .text = "text" };
    ctx.text(tui.rich(&.{
        .{ .text = "src/con" }, match, .{ .text = ".zig" },
    }));
    ctx.text(tui.rich(&.{
        .{ .text = "src/" }, match, .{ .text = "_input.zig" },
    }));
}

const Inputs = struct {
    const Buffer = tui.FixedTextBuffer(256);
    values: [4]Buffer = .{ .{}, .{}, .{}, .{} },
    initialized: bool = false,

    fn draw(self: *Inputs, ctx: *tui.Context, muted: tui.CellStyle) void {
        if (!self.initialized) {
            for (&self.values) |*value| value.set("Review changes") catch unreachable;
            self.initialized = true;
        }
        const labels, const fields = ctx.contentRect().splitAtColumn(10);
        const draw_list = ctx.drawList();
        const edge = ctx.style.window_border;

        draw_list.line(labels, 0, "Flat", muted);
        _ = ctx.inputTextInto("##flat", self.values[0].view(), .{ .area = fields.takeRows(1) });

        draw_list.line(labels, 2, "Accent", muted);
        const stripe, const accented = fields.insetRows(2, 0).takeRows(1).splitAtColumn(2);
        _ = ctx.inputTextInto("##accent", self.values[1].view(), .{ .area = accented });
        draw_list.line(stripe, 0, "▎", if (ctx.focusedId() == ctx.getItemId()) edge else muted);

        // Blend these two fields into the page even when focused.
        const input = ctx.style.input;
        defer ctx.style.input = input;
        const focused = ctx.style.input_focused;
        defer ctx.style.input_focused = focused;
        ctx.style.input = ctx.style.text;
        ctx.style.input_focused = ctx.style.text;

        draw_list.line(labels, 4, "Prompt", muted);
        _ = ctx.inputTextInto("›##prompt", self.values[2].view(), .{ .area = fields.insetRows(4, 0).takeRows(1) });

        draw_list.line(labels, 7, "Border", muted);
        const box = fields.insetRows(6, 0).takeRows(3);
        _ = ctx.inputTextInto("##border", self.values[3].view(), .{ .area = box.insetRows(1, 1).insetColumns(1, 1) });
        draw_list.rect(box, .rounded, if (ctx.focusedId() == ctx.getItemId()) edge else muted);
    }
};

const Page = enum {
    controls,
    colors,
    progress,
    borders,
    hex,
    rich_text,
    inputs,

    fn title(page: Page) []const u8 {
        return switch (page) {
            .controls => "Controls",
            .colors => "Colors",
            .progress => "Progress",
            .borders => "Borders",
            .hex => "Hex viewer",
            .rich_text => "Rich text",
            .inputs => "Inputs",
        };
    }

    fn hint(page: Page) []const u8 {
        return switch (page) {
            .controls => " ←/→ Adjust   Home/End Limits   Tab Next ",
            .colors => " Arrows Pick   Tab RGB   ←/→ Adjust ",
            .progress => " Enter Activate   Tab Next ",
            .borders => " Choose a border color on the Colors page ",
            .rich_text => " Space Toggle matches   Tab Next control ",
            .inputs => " Type to edit   Tab Next field ",
            .hex => " Arrows Move   PgUp/PgDn Page   Drag Select ",
        };
    }
};

const pages = std.meta.tags(Page);
const menu_rows = blk: {
    var rows: [pages.len]tui.ListRow = undefined;
    for (pages, 0..) |page, i| {
        const label = std.fmt.comptimePrint("{d}  {s}", .{ i + 1, page.title() });
        rows[i] = .init(.{ .str = page.title() }, label, null);
    }
    break :blk rows;
};

const Demo = struct {
    theme: Theme.Name = .Terminal,
    page: Page = .controls,
    controls: Controls = .{},
    picker: Picker = .{},
    motion: Motion = .{},
    hex: Hex = .{},
    inputs: Inputs = .{},
    highlight: bool = true,

    fn draw(self: *Demo, ctx: *tui.Context) void {
        if (ctx.shortcut(.char('q')) or ctx.shortcutEx(.ctrl('q'), .global)) ctx.requestQuit();
        if (ctx.shortcut(.f2)) self.theme = self.theme.next();
        const rgb = self.picker.selected().*;
        const theme: Theme = .init(self.theme);
        ctx.style = theme.style;
        // The Terminal theme takes its highlight from the editable palette.
        if (self.theme == .Terminal) {
            ctx.style.list_selected = .{ .fg = contrast(rgb), .bg = .{ .rgb = rgb }, .bold = true };
            ctx.style.list_focused = ctx.style.list_selected;
            ctx.style.window_border.fg = .{ .rgb = rgb };
        }
        const bar = theme.surface;
        const screen = ctx.contentRect();
        const draw_list = ctx.drawList();
        if (ctx.style.text.bg) |bg| draw_list.clearRect(screen, bg);
        if (screen.width < 54 or screen.height < 13) {
            ctx.text("Resize to 54 × 13 or larger.  q Quit");
            return;
        }
        const menu, const panel = screen.insetRows(1, 1).splitAtColumn(17);
        var jump = false;
        for (pages, 0..) |page, i| {
            if (ctx.shortcut(.char(@intCast('1' + i)))) {
                self.page = page;
                jump = true;
            }
        }
        // A small terminal can hide every control and clear focus.
        // Return focus to Recipes, just as Escape does.
        if (ctx.shortcut(.escape) or ctx.focusedId() == null) ctx.focusNextItem(.always);
        const menu_focus = ctx.focusedId() == ctx.getId(.{ .str = "recipes" });
        const list = ctx.list("recipes", menu, &menu_rows, @backingInt(self.page), .{ .header = "Recipes" });
        self.page = pages[list.selected orelse 0];
        const enter = jump or list.submitted or (menu_focus and ctx.shortcut(.right));
        const title, const heading = screen.splitAtColumn(17);
        draw_list.line(title, 0, " TUI  /  DEMO", ctx.style.list_selected);
        draw_list.line(heading, 0, self.page.title(), bar);

        var buf: [32]u8 = undefined;
        const hint = std.fmt.bufPrint(&buf, "F2 Theme  {s} ", .{@tagName(self.theme)}) catch unreachable;
        draw_list.lineRight(heading.takeColumns(-20), 0, hint, bar);
        draw_list.rect(panel, ctx.style.window_box, ctx.style.window_border);
        const inner = panel.insetRows(1, 1).insetColumns(2, 2);
        const body = switch (self.page) {
            .borders => inner.takeColumns(72),
            .hex => inner,
            else => inner.takeColumns(60),
        };
        // Focus the first control in the recipe. Borders has no controls, so its child takes focus.
        if (enter) ctx.focusNextItem(.always);
        if (ctx.beginChild(self.page.title(), .{ .area = body, .focusable = self.page == .borders })) {
            defer ctx.endChild();
            switch (self.page) {
                .controls => self.controls.draw(ctx, rgb, &theme),
                .colors => self.picker.draw(ctx, theme.muted),
                .progress => self.motion.draw(ctx, rgb, theme.surface),
                .borders => borders(ctx, rgb),
                .hex => self.hex.draw(ctx, theme.surface),
                .inputs => self.inputs.draw(ctx, theme.muted),
                .rich_text => richText(ctx, &self.picker, &self.highlight),
            }
        }
        const keys, const status = screen.lastRow().splitAtColumn(screen.columns() - 18);
        draw_list.line(keys, 0, if (ctx.isChildFocused(self.page.title())) self.page.hint() else " ↑↓ Browse   Enter Try   1–7 Jump ", bar);
        draw_list.lineRight(status, 0, " Esc Menu  ^Q Quit", bar);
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

const t = std.testing;
fn frame(demo: *Demo, ctx: *tui.Context, fb: *tui.Framebuffer, now: u64, events: []const tui.Event) !void {
    var pending = events;
    for (0..events.len + 4) |_| {
        ctx.beginFrame(.{ .size = fb.size(), .now = now, .events = pending });
        demo.draw(ctx);
        try ctx.endFrame(fb);
        try t.expectEqual(0, ctx.idConflicts().len);
        if (!ctx.framePending()) return;
        pending = &.{};
    }
    return error.DidNotSettle;
}

test "F2 changes the theme without resetting the focused control or input" {
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 54, 13);
    defer fb.deinit();
    var demo: Demo = .{};
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.char('1')), .press(.right) });
    const slider_id = ctx.focusedId().?;
    try frame(&demo, &ctx, &fb, 0, &.{.press(.f2)});
    try t.expectEqual(Theme.Name.Dusk, demo.theme);
    try t.expectEqual(slider_id, ctx.focusedId().?);
    try t.expectEqual(66, demo.controls.volume);
    try t.expectEqual(ctx.style.button_focused.bg.?, fb.cell(21, 4).?.style.bg);
    try t.expectEqual(ctx.style.text.bg.?, fb.cell(0, 10).?.style.bg);

    try frame(&demo, &ctx, &fb, 0, &.{ .press(.char('7')), .press(.char('a')) });
    const field_id = ctx.focusedId().?;
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.f2), .press(.char('b')) });
    try t.expectEqual(Theme.Name.Paper, demo.theme);
    try t.expectEqual(field_id, ctx.focusedId().?);
    try t.expectEqualStrings("ab", demo.inputs.values[0].slice());
    try t.expectEqualStrings("┌", fb.cell(17, 1).?.char.grapheme);
    try t.expectEqual(ctx.style.input_focused.bg.?, fb.cell(29, 2).?.style.bg);
    try frame(&demo, &ctx, &fb, 0, &.{.press(.f2)});
    try t.expectEqual(Theme.Name.Terminal, demo.theme);
    try t.expect(fb.cell(0, 10).?.style.bg == .default);
}

test "slider maps both endpoints and rounds to the nearest position" {
    try t.expectEqual(0, scale(0, 41, 100));
    try t.expectEqual(100, scale(41, 41, 100));
    try t.expectEqual(21, scale(50, 100, 41));
    try t.expectEqual(255, scale(65535, 65535, 255));
}

test "controls, keyboard picker and timed progress" {
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 76, 17);
    defer fb.deinit();
    var demo: Demo = .{};
    try frame(&demo, &ctx, &fb, 0, &.{});
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.enter), .press(.right) });
    try t.expectEqual(66, demo.controls.volume);
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.tab), .press(.tab), .press(.right) });
    try t.expectEqual(2, demo.controls.mode);
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.char('2')), .press(.down) });
    try t.expectEqual(default_palette[1][4], demo.picker.selected().*);
    try frame(&demo, &ctx, &fb, 0, &.{.press(.down)});
    try t.expectEqual(default_palette[1][4], demo.picker.selected().*);
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.tab), .press(.end) });
    try t.expectEqual(255, demo.picker.selected()[0]);
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.char('3')), .press(.space) });
    try t.expectEqual(100 * std.time.ns_per_ms, ctx.nextWake().?);
    try frame(&demo, &ctx, &fb, 5 * std.time.ns_per_s, &.{});
    try t.expectEqual(5 * std.time.ns_per_s, demo.motion.elapsed);
    // At 50% the edge cuts through the label, leaving the percentage intact.
    try t.expectEqualStrings("5", fb.cell(45, 7).?.char.grapheme);
    try t.expectEqualStrings("0", fb.cell(46, 7).?.char.grapheme);
    try t.expectEqualStrings("%", fb.cell(47, 7).?.char.grapheme);
    try t.expectEqual(demo.picker.selected().*, fb.cell(45, 7).?.style.bg.rgb);
    try t.expectEqual(Theme.init(demo.theme).surface.bg.?, fb.cell(46, 7).?.style.bg);
    try frame(&demo, &ctx, &fb, 5 * std.time.ns_per_s, &.{.press(.space)});
    try t.expect(ctx.nextWake() == null);
    try frame(&demo, &ctx, &fb, 7 * std.time.ns_per_s, &.{.press(.space)});
    try frame(&demo, &ctx, &fb, 12 * std.time.ns_per_s, &.{});
    try t.expect(ctx.nextWake() == null);
    try t.expectEqual(10 * std.time.ns_per_s, demo.motion.elapsed);
}

test "the slider thumb keeps its glyph while focused and held" {
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 76, 17);
    defer fb.deinit();
    var demo: Demo = .{};
    const thumb: tui.Point = .{ .x = 55, .y = 4 };
    for ([_]?tui.Event{ null, .press(.enter), .{ .mouse_down = thumb }, .{ .mouse_up = thumb } }) |event| {
        try frame(&demo, &ctx, &fb, 0, if (event) |e| &.{e} else &.{});
        try t.expectEqualStrings("●", fb.cell(55, 4).?.char.grapheme);
    }
}

test "editing a swatch updates its cells and preserves other swatches" {
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 76, 17);
    defer fb.deinit();
    var demo: Demo = .{};
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.char('2')), .press(.up) });
    try t.expectEqualStrings("▌", fb.cell(43, 4).?.char.grapheme);
    try t.expectEqualStrings(" ", fb.cell(44, 4).?.char.grapheme);
    try t.expectEqualStrings("▐", fb.cell(48, 4).?.char.grapheme);
    try t.expectEqual(ctx.style.button_focused.bg.?, fb.cell(21, 2).?.style.bg);
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.tab), .press(.end) });
    try t.expect(!std.meta.eql(ctx.style.button_focused.bg.?, fb.cell(21, 2).?.style.bg));
    const edited: RGB = .{ 255, 215, 187 };
    try t.expectEqual(edited, fb.cell(44, 4).?.style.bg.rgb);
    try t.expectEqualStrings("▌", fb.cell(43, 4).?.char.grapheme);
    try t.expectEqualStrings(" ", fb.cell(44, 4).?.char.grapheme);
    try t.expectEqualStrings("▐", fb.cell(48, 4).?.char.grapheme);
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.shift(.tab)), .press(.right) });
    try t.expectEqual(default_palette[0][5], demo.picker.selected().*);
    try t.expectEqual(edited, fb.cell(44, 4).?.style.bg.rgb);
    try frame(&demo, &ctx, &fb, 0, &.{.press(.left)});
    try t.expectEqual(edited, demo.picker.selected().*);
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.tab), .press(.tab), .press(.tab), .press(.tab), .press(.enter) });
    try t.expectEqual(default_palette, demo.picker.palette);
}

test "hex selection links the hex and ASCII columns and follows the cursor" {
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 76, 17);
    defer fb.deinit();
    var demo: Demo = .{};
    try frame(&demo, &ctx, &fb, 0, &.{.press(.char('5'))});
    try t.expectEqual(8, demo.hex.columns);
    try frame(&demo, &ctx, &fb, 0, &.{
        .{ .mouse_down = .{ .x = 28, .y = 2 } },
        .{ .mouse_drag = .{ .x = 53, .y = 3 } },
        .{ .mouse_up = .{ .x = 53, .y = 3 } },
    });
    try t.expectEqual(1, demo.hex.anchor);
    try t.expectEqual(11, demo.hex.cursor);
    // The byte at offset 1 is highlighted in both columns.
    try t.expectEqual(ctx.style.list_selected.bg.?, fb.cell(28, 2).?.style.bg);
    try t.expectEqual(ctx.style.list_selected.bg.?, fb.cell(51, 2).?.style.bg);
    // Dragging from an address into a byte must leave the previous selection alone.
    try frame(&demo, &ctx, &fb, 0, &.{
        .{ .mouse_down = .{ .x = 20, .y = 7 } },
        .{ .mouse_drag = .{ .x = 28, .y = 7 } },
        .{ .mouse_up = .{ .x = 28, .y = 7 } },
    });
    try t.expectEqual(1, demo.hex.anchor);
    try t.expectEqual(11, demo.hex.cursor);
    try frame(&demo, &ctx, &fb, 0, &.{.press(.end)});
    try t.expect(demo.hex.scroll.top > 0);
    try fb.resize(76, 13);
    try frame(&demo, &ctx, &fb, 0, &.{});
    try t.expect(demo.hex.scroll.atEnd());
    try t.expectEqual(demo.hex.cursor / demo.hex.columns, demo.hex.scroll.top + 7);
    try frame(&demo, &ctx, &fb, 0, &.{.{ .wheel = .{ .pos = .{ .x = 27, .y = 4 }, .lines = -4 } }});
    try t.expectEqual(demo.hex.scroll.max_top - 4, demo.hex.scroll.top);
    try frame(&demo, &ctx, &fb, 0, &.{.press(.home)});
    try t.expectEqual(0, demo.hex.scroll.top);
}

test "wide terminals keep controls compact and give the hex viewer the full panel" {
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 158, 24);
    defer fb.deinit();
    var demo: Demo = .{};
    const left = 19;
    try frame(&demo, &ctx, &fb, 0, &.{});
    try t.expectEqualStrings("5", fb.cell(left + 59, 4).?.char.grapheme);
    try frame(&demo, &ctx, &fb, 0, &.{.press(.char('2'))});
    try t.expectEqualStrings("5", fb.cell(left + 59, 7).?.char.grapheme);
    try frame(&demo, &ctx, &fb, 0, &.{.press(.char('3'))});
    try t.expectEqual(Theme.init(demo.theme).surface.bg.?, fb.cell(left + 59, 7).?.style.bg);
    try t.expect(!std.meta.eql(Theme.init(demo.theme).surface.bg.?, fb.cell(left + 60, 7).?.style.bg));
    try frame(&demo, &ctx, &fb, 0, &.{.press(.char('4'))});
    try t.expectEqualStrings("╮", fb.cell(left + 70, 2).?.char.grapheme);
    try frame(&demo, &ctx, &fb, 0, &.{.press(.char('5'))});
    try t.expectEqualStrings("█", fb.cell(155, 2).?.char.grapheme);
}

test "the slider caption and number focus without editing" {
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 54, 13);
    defer fb.deinit();
    var demo: Demo = .{};
    try frame(&demo, &ctx, &fb, 0, &.{});
    const caption: tui.Point = .{ .x = 21, .y = 4 };
    const number: tui.Point = .{ .x = 50, .y = 5 };
    try frame(&demo, &ctx, &fb, 0, &.{ .{ .mouse_down = caption }, .{ .mouse_up = caption }, .press(.right) });
    try t.expectEqual(66, demo.controls.volume);
    try frame(&demo, &ctx, &fb, 0, &.{
        .{ .mouse_down = number },
        .{ .mouse_drag = .{ .x = 35, .y = 5 } },
        .{ .mouse_up = .{ .x = 35, .y = 5 } },
        .press(.left),
    });
    try t.expectEqual(49, demo.controls.balance);
}

test "drag outside the slider, select a swatch and navigate at the minimum size" {
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 54, 13);
    defer fb.deinit();
    var demo: Demo = .{};
    try frame(&demo, &ctx, &fb, 0, &.{});
    try frame(&demo, &ctx, &fb, 0, &.{
        .{ .mouse_down = .{ .x = 35, .y = 4 } },
        .{ .mouse_drag = .{ .x = 52, .y = 5 } },
        .{ .mouse_up = .{ .x = 53, .y = 6 } },
    });
    try t.expectEqual(100, demo.controls.volume);
    try t.expectEqual(50, demo.controls.balance);
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.escape), .press(.down) });
    try t.expectEqual(Page.colors, demo.page);
    const swatch: tui.Point = .{ .x = 20, .y = 5 };
    try frame(&demo, &ctx, &fb, 0, &.{ .{ .mouse_down = swatch }, .{ .mouse_up = swatch } });
    try t.expectEqual(default_palette[1][0], demo.picker.selected().*);
    for ("12345") |key| try frame(&demo, &ctx, &fb, 0, &.{.press(.char(key))});
    try t.expectEqual(4, demo.hex.columns);
    try fb.resize(32, 6);
    try frame(&demo, &ctx, &fb, 0, &.{});
    try fb.resize(100, 25);
    try frame(&demo, &ctx, &fb, 0, &.{});
    try t.expectEqual(16, demo.hex.columns);
}

test "rich text recipe toggles match highlighting" {
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 80, 16);
    defer fb.deinit();
    var demo: Demo = .{};
    try frame(&demo, &ctx, &fb, 0, &.{.press(.char('6'))});
    try t.expectEqual(Page.rich_text, demo.page);
    try t.expect(fb.cell(26, 5).?.style.bold);
    try frame(&demo, &ctx, &fb, 1, &.{.press(.space)});
    try t.expect(!demo.highlight);
    try t.expect(!fb.cell(26, 5).?.style.bold);

    try fb.resize(54, 13);
    try frame(&demo, &ctx, &fb, 2, &.{.press(.tab)});
    const button = try fb.rowText(t.allocator, 5);
    defer t.allocator.free(button);
    try t.expect(std.mem.indexOf(u8, button, "[ Next color ]") != null);
    const previous = demo.picker.col;
    try frame(&demo, &ctx, &fb, 3, &.{.press(.enter)});
    try t.expectEqual(previous + 1, demo.picker.col);
}

test "volume menu handles secondary clicks, keyboard activation and dismissal" {
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 76, 17);
    defer fb.deinit();
    var demo: Demo = .{};
    try frame(&demo, &ctx, &fb, 0, &.{});
    const focus = ctx.focusedId();
    const p: tui.Point = .{ .x = 71, .y = 4 };
    try frame(&demo, &ctx, &fb, 0, &.{ .{ .right_down = p }, .{ .right_up = p } });
    try t.expectEqual(65, demo.controls.volume);
    try t.expect(ctx.focusedId() != focus);
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.down), .press(.enter) });
    try t.expectEqual(50, demo.controls.volume);
    try t.expectEqual(focus, ctx.focusedId());
    try frame(&demo, &ctx, &fb, 0, &.{.press(.enter)});
    const volume = ctx.focusedId();
    try frame(&demo, &ctx, &fb, 0, &.{.press(.modified(.f10, .{ .shift = true }))});
    try t.expect(ctx.focusedId() != volume);
    try frame(&demo, &ctx, &fb, 0, &.{.press(.escape)});
    try t.expectEqual(volume, ctx.focusedId());
}

test "each theme distinguishes a selected character from the caret on that character" {
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 80, 15);
    defer fb.deinit();
    var demo: Demo = .{};
    try frame(&demo, &ctx, &fb, 0, &.{.press(.char('7'))});
    for (0..3) |_| {
        try frame(&demo, &ctx, &fb, 0, &.{.press(.home)});
        const caret = fb.cell(29, 2).?.style.bg;
        try t.expectEqual(ctx.style.input_caret.bg.?, caret);
        try frame(&demo, &ctx, &fb, 0, &.{.press(.shift(.right))});
        const selection = fb.cell(29, 2).?.style.bg;
        try t.expectEqual(ctx.style.input_selection.bg.?, selection);
        try t.expect(!std.meta.eql(caret, selection));
        try frame(&demo, &ctx, &fb, 0, &.{.press(.f2)});
        try t.expectEqual(ctx.style.input_selection.bg.?, fb.cell(29, 2).?.style.bg);
    }
}

test "input styles compare the same text without leaking local overrides" {
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 54, 13);
    defer fb.deinit();
    var demo: Demo = .{};
    const original = ctx.style.input;
    try frame(&demo, &ctx, &fb, 0, &.{.press(.char('7'))});
    try t.expectEqual(Page.inputs, demo.page);
    try t.expectEqual(original, ctx.style.input);
    try t.expectEqualStrings("R", fb.cell(29, 2).?.char.grapheme);
    try t.expectEqual(ctx.style.input_selection.bg.?, fb.cell(29, 2).?.style.bg);
    try t.expectEqual(238, fb.cell(43, 2).?.style.bg.index);
    try t.expectEqual(235, fb.cell(31, 4).?.style.bg.index);
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.tab), .press(.char('q')), .press(.char('1')) });
    try t.expectEqualStrings("q1", demo.inputs.values[1].slice());
    try t.expectEqual(ctx.style.window_border.fg, fb.cell(29, 4).?.style.fg);
    try frame(&demo, &ctx, &fb, 0, &.{.press(.tab)});
    try t.expectEqual(ctx.style.input_selection.bg.?, fb.cell(31, 6).?.style.bg);
    try t.expect(fb.cell(45, 6).?.style.bg == .default);
    try frame(&demo, &ctx, &fb, 0, &.{.press(.tab)});
    try t.expectEqual(ctx.style.window_border.fg, fb.cell(29, 8).?.style.fg);
    try frame(&demo, &ctx, &fb, 0, &.{ .press(.escape), .press(.char('1')) });
    try t.expectEqual(Page.controls, demo.page);
}
