// Browse the demo's own source. Both representations address the same bytes.
const std = @import("std");
const tui = @import("slimtui");
const Hex = @This();
const bytes = @embedFile("demo.zig");

cursor: usize = 0,
anchor: usize = 0,
scroll: tui.Viewport = .{},
columns: usize = 0,
height: usize = 0,
selecting: bool = false,

// Four address digits, two spaces, "XX " per byte, a gap, then ASCII.
const Layout = struct {
    const hex_start = 6;
    const stride = 3;

    columns: usize,
    ascii_start: usize,

    fn init(width: usize) Layout {
        const capacity = (width -| (hex_start + 1)) / (stride + 1);
        const columns: usize = if (capacity >= 16) 16 else if (capacity >= 8) 8 else 4;
        return .{ .columns = columns, .ascii_start = hex_start + stride * columns + 1 };
    }

    fn pick(layout: Layout, x: i32) ?usize {
        if (x < hex_start) return null;
        const col: usize = @intCast(x);
        if (col < layout.ascii_start - 1) return (col - hex_start) / stride;
        if (col >= layout.ascii_start and col < layout.ascii_start + layout.columns)
            return col - layout.ascii_start;
        return null;
    }
};

pub fn draw(self: *Hex, ctx: *tui.Context, inactive: tui.CellStyle) void {
    const area = ctx.availableRect();
    // Reserve the last row for status and the last column for the scrollbar.
    const item = ctx.invisibleButton("bytes", .{ .height = -1, .width = -1 });
    const height = item.rect.rows();
    if (height == 0) return;
    const layout: Layout = .init(item.rect.columns());
    const columns = layout.columns;
    const old = self.cursor;
    if (item.focused) {
        const page = height * columns;
        if (ctx.shortcut(.left)) self.cursor -|= 1;
        if (ctx.shortcut(.right)) self.cursor += 1;
        if (ctx.shortcut(.up)) self.cursor -|= columns;
        if (ctx.shortcut(.down)) self.cursor += columns;
        if (ctx.shortcut(.page_up)) self.cursor -|= page;
        if (ctx.shortcut(.page_down)) self.cursor += page;
        if (ctx.shortcut(.home)) self.cursor = 0;
        if (ctx.shortcut(.end)) self.cursor = bytes.len - 1;
        self.cursor = @min(bytes.len - 1, self.cursor);
        if (old != self.cursor) self.anchor = self.cursor;
    }
    // Keep a visible cursor in view on resize. Wheel scrolling may have
    // deliberately left the cursor offscreen.
    const row_index = self.cursor / columns;
    const was_visible = row_index >= self.scroll.top and row_index < self.scroll.top + self.height;
    if (old != self.cursor or columns != self.columns or (height < self.height and was_visible)) {
        self.scroll.top = std.math.clamp(self.scroll.top, row_index + 1 -| height, row_index);
    }
    self.columns = columns;
    self.height = height;

    const count = (bytes.len + columns - 1) / columns;
    const visible = ctx.viewport(area.insetRows(0, 1), &self.scroll, count, .{ .scrollbar = .always });
    if (item.pressed or item.dragged or item.released) {
        self.selectByte(layout, item, visible.start);
        if (item.released) self.selecting = false;
    }

    const first = @min(self.cursor, self.anchor);
    const last = @max(self.cursor, self.anchor);
    const draw_list = ctx.drawList();
    const accent = ctx.style.window_border.fg;
    const selected = if (item.focused) ctx.style.list_selected else inactive;
    for (visible.start..visible.end, 0..) |row, i| {
        const offset = row * columns;
        const x = area.x;
        const row_offset: i32 = @intCast(i);
        const y = area.y + row_offset;
        var buf: [16]u8 = undefined;
        draw_list.text(x, y, std.fmt.bufPrint(&buf, "{X:0>4}", .{offset}) catch unreachable, .{ .fg = accent });
        for (bytes[offset..@min(offset + columns, bytes.len)], 0..) |byte, j| {
            var style: tui.CellStyle = if (offset + j >= first and offset + j <= last) selected else ctx.style.text;
            if (item.focused and offset + j == self.cursor) style.underline = true;
            const hex = std.fmt.bufPrint(&buf, "{X:0>2}", .{byte}) catch unreachable;
            const ascii = if (std.ascii.isPrint(byte)) byte else '.';
            const hex_col: i32 = @intCast(Layout.hex_start + Layout.stride * j);
            const ascii_col: i32 = @intCast(layout.ascii_start + j);
            draw_list.text(x + hex_col, y, hex, style);
            draw_list.text(x + ascii_col, y, &.{ascii}, style);
        }
    }
    var summary: [72]u8 = undefined;
    draw_list.line(area.lastRow(), 0, std.fmt.bufPrint(&summary, "demo.zig   0x{X:0>4}   {d} byte{s}", .{ self.cursor, last - first + 1, if (first == last) "" else "s" }) catch unreachable, .{ .fg = accent });
}

// A press in the gutter or a blank area must not reuse a previous drag's anchor.
fn selectByte(self: *Hex, layout: Layout, item: tui.Context.Interaction, top: usize) void {
    if (item.pressed) self.selecting = false;
    const col = layout.pick(item.mouse_x) orelse return;
    const y: usize = @intCast(std.math.clamp(item.mouse_y, 0, item.rect.height - 1));
    const offset = (top + y) * layout.columns + col;
    if (item.pressed and offset < bytes.len) {
        self.anchor = offset;
        self.selecting = true;
    }
    if (self.selecting) self.cursor = @min(bytes.len - 1, offset);
}
