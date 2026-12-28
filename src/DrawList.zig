//! Frame-local drawing commands. Access through Context.drawList().
const std = @import("std");
const Context = @import("Context.zig");
const Clip = Context.Clip;
const grid = @import("grid.zig");
const field = @import("text_input.zig");
const rich_text = @import("rich_text.zig");
const oom = grid.oom;
const Allocator = std.mem.Allocator;
const DrawList = @This();

const PaddedLine = struct { x: i32, bytes: []const u8 };

/// Internal only. Defer focus styling until the frame's focus target is known.
pub const FocusPaint = struct {
    list: *DrawList,
    index: usize,
    style: grid.CellStyle,
    label_styles: std.ArrayList(grid.CellStyle) = .empty,
    text: ?PaddedLine = null,
    caret: ?Paint = null,

    // A focused control owns the contrast of the entire caption. Other
    // decorations, such as an explicitly italic word, belong to the span.
    fn labelStyle(self: *const FocusPaint, content: anytype, index: usize) grid.CellStyle {
        var style = content.styleAt(index, self.style);
        style.fg = self.style.fg;
        style.bg = self.style.bg;
        style.bold = self.style.bold;
        return style;
    }

    fn apply(self: FocusPaint, commands: []Command) void {
        if (self.label_styles.items.len != 0) {
            for (self.label_styles.items, self.index..) |style, i| commands[i].paint.style = style;
            return;
        }
        commands[self.index].paint.style = self.style;
        if (self.text) |replacement| {
            commands[self.index].paint.pos.x = replacement.x;
            commands[self.index].paint.text = replacement.bytes;
        }
        if (self.caret) |caret| commands[self.index + 1] = .{ .paint = caret };
    }
};
const Command = union(enum) {
    paint: Paint,
    apply_style: struct { area: grid.Rect, attrs: grid.Attributes },
};

const Paint = struct {
    clip: grid.Rect,
    pos: grid.Point,
    text: []const u8,
    style: grid.CellStyle,
    rows: usize = 1,
};

ctx: *Context,
arena: Allocator,
clip: grid.Rect,
width_method: grid.WidthMethod,
focus_paint: ?FocusPaint = null,
commands: std.ArrayList(Command) = .empty,

/// Restrict painting without changing layout or input routing.
pub fn pushClipRect(self: *DrawList, area: grid.Rect) void {
    self.pushClipRectEx(.{ .intersect = area });
}

pub fn pushClipRectEx(self: *DrawList, mode: Clip) void {
    self.ctx.pushClip(self, .draw_clip, mode);
}

pub fn popClipRect(self: *DrawList) void {
    self.ctx.popClip(self, .draw_clip);
}

pub inline fn text(self: *DrawList, x: i32, y: i32, value: anytype, style: grid.CellStyle) void {
    return self.drawText(x, y, rich_text.input(value), style);
}

fn drawText(self: *DrawList, x: i32, y: i32, value: anytype, style: grid.CellStyle) void {
    if (@TypeOf(value) != []const u8) {
        _ = self.drawStyledLine(.{ .x = x, .y = y }, rich_text.prepare(self.arena, value, style), style, null, 0);
        return;
    }
    self.record(.{ .x = x, .y = y }, grid.copyText(self.arena, value), style);
}

/// Draw a single clipped, space-padded line, preserving complete graphemes.
pub inline fn line(self: *DrawList, area: grid.Rect, row: usize, value: anytype, style: grid.CellStyle) void {
    return self.drawLine(area, row, rich_text.input(value), style);
}

fn lineOrigin(area: grid.Rect, row: usize) ?grid.Point {
    if (row >= area.rows() or area.width <= 0) return null;
    const offset: i32 = @intCast(row);
    return .{ .x = area.x, .y = area.y +| offset };
}

fn drawLine(self: *DrawList, area: grid.Rect, row: usize, value: anytype, style: grid.CellStyle) void {
    const pos = lineOrigin(area, row) orelse return;
    if (@TypeOf(value) != []const u8) {
        _ = self.drawStyledLine(pos, rich_text.prepare(self.arena, value, style), style, area.columns(), 0);
        return;
    }
    const clean = grid.copyText(self.arena, value);
    const v = field.view(clean, null, area.columns(), self.width_method);
    const result = self.paddedLine(area, v);
    self.record(.{ .x = result.x, .y = pos.y }, result.bytes, style);
}

/// Internal only. Allocate padding only for visible columns of a virtual row.
pub fn paddedLine(self: *DrawList, area: grid.Rect, view: field.View) PaddedLine {
    const padding: i32 = @intCast(view.padding);
    const gap = area.x +| (area.width - padding);
    const end = @min(area.x +| area.width, self.clip.x +| self.clip.width);
    const start = @max(gap, self.clip.x);
    if (start >= end) return .{ .x = area.x, .bytes = view.bytes };
    const before = if (gap < self.clip.x) "" else view.bytes;
    const spaces: usize = @intCast(end - start);
    const bytes = self.arena.alloc(u8, before.len + spaces) catch oom();
    @memcpy(bytes[0..before.len], before);
    @memset(bytes[before.len..], ' ');
    return .{ .x = if (gap < self.clip.x) self.clip.x else area.x, .bytes = bytes };
}

/// Right-align a single line, keeping the trailing graphemes when clipped.
pub inline fn lineRight(self: *DrawList, area: grid.Rect, row: usize, value: anytype, style: grid.CellStyle) void {
    self.drawLineRight(area, row, rich_text.input(value), style);
}

fn drawLineRight(self: *DrawList, area: grid.Rect, row: usize, value: anytype, style: grid.CellStyle) void {
    const pos = lineOrigin(area, row) orelse return;
    const content = rich_text.prepare(self.arena, value, style);
    const width = grid.width(content.bytes, self.width_method);
    const pad = area.columns() -| width;
    // Keep padding separate so a leading combining mark cannot attach to it.
    self.padRun(pos, 0, pad, style);
    const offset: i32 = @intCast(pad);
    const origin: grid.Point = .{ .x = area.x +| offset, .y = pos.y };
    _ = self.drawStyledLine(origin, content, style, area.columns() - pad, width -| area.columns());
}

/// Skip terminal cells. Returns true if there is more text to the right.
pub inline fn lineFromColumn(self: *DrawList, area: grid.Rect, row: usize, value: anytype, style: grid.CellStyle, column: usize) bool {
    return self.drawLineFromColumn(area, row, rich_text.input(value), style, column);
}

fn drawLineFromColumn(self: *DrawList, area: grid.Rect, row: usize, value: anytype, style: grid.CellStyle, column: usize) bool {
    const pos = lineOrigin(area, row) orelse return false;
    const content = rich_text.prepare(self.arena, value, style);
    return self.drawStyledLine(pos, content, style, area.columns(), column).more;
}

const Extent = struct { width: usize, more: bool };

/// Internal only. Pad fixed-width rows and use the first byte's style for each grapheme.
pub fn drawStyledLine(self: *DrawList, origin: grid.Point, content: anytype, base: grid.CellStyle, row_width: ?usize, column: usize) Extent {
    var change: usize = 0;
    return self.drawStyledSlice(origin, content, base, row_width, column, 0, &change, null);
}

/// Internal only. Keep byte offsets relative to the original text so wrapped
/// rows can share a single pass over the style changes.
pub fn drawStyledSlice(self: *DrawList, origin: grid.Point, content: anytype, base: grid.CellStyle, row_width: ?usize, column: usize, byte_start: usize, next_change: *usize, focus: ?*FocusPaint) Extent {
    const vx = @import("vaxis");
    const limit = row_width orelse std.math.maxInt(usize);
    var it = vx.unicode.graphemeIterator(content.bytes);
    const borrowed = @TypeOf(content) == rich_text.Text;
    var change = next_change.*;
    defer next_change.* = change;
    var style = if (change == 0) base else content.styleAt(change - 1, base);
    // A styled button may gain or lose focus after it is submitted.
    // Keep explicit span decoration for both appearances, even when two
    // spans happen to look identical in the unfocused state.
    var focused_style = if (focus) |paint| paint.style else base;
    var start: usize = 0;
    var run_column: usize = 0;
    var offset: usize = 0;
    var used: usize = 0;
    var skip = column;
    while (it.next()) |g| {
        const bytes = g.bytes(content.bytes);
        const w = vx.gwidth.gwidth(bytes, self.width_method);
        if (skip > 0) {
            // A wide grapheme cut by the left edge leaves blank cells.
            if (w > skip) {
                used = @min(w - skip, limit);
                self.padRun(origin, 0, used, base);
                run_column = used;
            }
            skip -|= w;
            offset += bytes.len;
            start = offset;
            continue;
        }
        if (w > limit - used) break;
        if (change < content.changes.len and content.changes[change].offset <= byte_start + offset) {
            // Several changes may fall inside a skipped region or one grapheme.
            while (change < content.changes.len and content.changes[change].offset <= byte_start + offset) change += 1;
            const next = content.styleAt(change - 1, base);
            const next_focused = if (focus) |paint| paint.labelStyle(content, change - 1) else base;
            if (!borrowed or !std.meta.eql(style, next) or (focus != null and !std.meta.eql(focused_style, next_focused))) {
                if (offset > start) self.recordRun(origin, run_column, used, content.bytes[start..offset], style, borrowed, focus, focused_style);
                run_column = used;
                start = offset;
                style = next;
                focused_style = next_focused;
            }
        }
        used += w;
        offset += bytes.len;
    }
    if (offset > start) self.recordRun(origin, run_column, used, content.bytes[start..offset], style, borrowed, focus, focused_style);
    if (row_width != null and used < limit) self.padRun(origin, used, limit, base);
    return .{ .width = used, .more = offset < content.bytes.len };
}

// Compare offsets in line coordinates before converting to screen positions.
// A long line may start far offscreen and still have a visible tail.
fn runPosition(self: *const DrawList, origin: grid.Point, start: usize, end: usize) ?grid.Point {
    const clip = self.clip;
    if (clip.width == 0 or origin.y < clip.y or origin.y >= clip.y +| clip.height) return null;
    const left = @as(i64, clip.x) - origin.x;
    const right = @as(i64, clip.x +| clip.width) - origin.x;
    if (right <= 0 or start >= right or end <= left or start == end) return null;
    const offset: i64 = @intCast(start);
    return .{ .x = @intCast(origin.x + offset), .y = origin.y };
}

fn recordRun(self: *DrawList, origin: grid.Point, start: usize, end: usize, bytes: []const u8, style: grid.CellStyle, comptime borrowed: bool, focus: ?*FocusPaint, focused_style: grid.CellStyle) void {
    const pos = self.runPosition(origin, start, end) orelse return;
    if (focus) |paint| paint.label_styles.append(self.arena, focused_style) catch oom();
    // A cached line may be destroyed immediately after submission.
    self.record(pos, if (borrowed) self.arena.dupe(u8, bytes) catch oom() else bytes, style);
}

fn padRun(self: *DrawList, origin: grid.Point, start: usize, end: usize, base: grid.CellStyle) void {
    const pos = self.runPosition(origin, start, end) orelse return;
    self.repeat(.{ .x = pos.x, .y = pos.y, .width = @intCast(end - start), .height = 1 }, " ", base);
}

/// Change only the specified attributes of previously drawn cells.
/// Wide glyphs cut by the rectangle or clip are left untouched.
pub fn applyStyle(self: *DrawList, area: grid.Rect, attrs: grid.Attributes) void {
    const r = self.clip.intersect(area);
    if (r.width == 0 or r.height == 0) return;
    self.commands.append(self.arena, .{ .apply_style = .{ .area = r, .attrs = attrs } }) catch oom();
}

pub fn clearRect(self: *DrawList, area: grid.Rect, bg: grid.Color) void {
    self.repeat(area, " ", .{ .bg = bg });
}

/// Repeat one single-cell grapheme. Invalid fill glyphs leave the area alone.
pub fn fillRect(self: *DrawList, area: grid.Rect, glyph: []const u8, style: grid.CellStyle) void {
    _ = grid.cellGlyphs(1, glyph, self.width_method) orelse return;
    self.repeat(area, glyph, style);
}

// Copy one clipped row into frame storage and share it across all rows.
fn repeat(self: *DrawList, area: grid.Rect, glyph: []const u8, style: grid.CellStyle) void {
    const command = self.fillCommand(area, glyph, style) orelse return;
    self.commands.append(self.arena, command) catch oom();
}

/// Internal only. Build a clipped fill without appending it to the list.
pub fn fillCommand(self: *DrawList, area: grid.Rect, glyph: []const u8, style: grid.CellStyle) ?Command {
    const r = self.clip.intersect(area);
    if (r.width <= 0 or r.height <= 0) return null;
    const row = self.arena.alloc(u8, glyph.len * r.columns()) catch oom();
    if (glyph.len == 1) {
        @memset(row, glyph[0]);
    } else {
        for (0..r.columns()) |i| @memcpy(row[i * glyph.len ..][0..glyph.len], glyph);
    }
    return .{ .paint = .{ .clip = self.clip, .pos = .{ .x = r.x, .y = r.y }, .text = row, .style = style, .rows = r.rows() } };
}

pub fn hline(self: *DrawList, x: i32, y: i32, length: i32, box: grid.BoxStyle, style: grid.CellStyle) void {
    self.repeat(.{ .x = x, .y = y, .width = length, .height = 1 }, box.glyphs(self.width_method).horizontal, style);
}

pub fn vline(self: *DrawList, x: i32, y: i32, length: i32, box: grid.BoxStyle, style: grid.CellStyle) void {
    self.repeat(.{ .x = x, .y = y, .width = 1, .height = length }, box.glyphs(self.width_method).vertical, style);
}

pub fn rect(self: *DrawList, r: grid.Rect, box: grid.BoxStyle, style: grid.CellStyle) void {
    if (r.width <= 0 or r.height <= 0) return;
    if (r.height == 1) return self.hline(r.x, r.y, r.width, box, style);
    if (r.width == 1) return self.vline(r.x, r.y, r.height, box, style);
    const g = box.glyphs(self.width_method);
    const right = r.x +| (r.width - 1);
    const bottom = r.y +| (r.height - 1);
    for ([_]i32{ r.y, bottom }) |y| {
        self.repeat(.{ .x = r.x +| 1, .y = y, .width = r.width - 2, .height = 1 }, g.horizontal, style);
    }
    for ([_]i32{ r.x, right }) |x| {
        self.repeat(.{ .x = x, .y = r.y +| 1, .width = 1, .height = r.height - 2 }, g.vertical, style);
    }
    self.text(r.x, r.y, g.tl, style);
    self.text(right, r.y, g.tr, style);
    self.text(r.x, bottom, g.bl, style);
    self.text(right, bottom, g.br, style);
}

/// Internal only. Supply sanitized bytes that remain valid through endFrame().
pub fn record(self: *DrawList, pos: grid.Point, bytes: []const u8, style: grid.CellStyle) void {
    self.commands.append(self.arena, .{ .paint = .{ .pos = pos, .text = bytes, .style = style, .clip = self.clip } }) catch oom();
}

/// Internal only. Replay the completed list into the framebuffer.
pub fn render(self: *DrawList, fb: *grid.Framebuffer, focused: bool) void {
    if (focused) {
        if (self.focus_paint) |paint| paint.apply(self.commands.items);
    }
    for (self.commands.items) |cmd| switch (cmd) {
        .paint => |paint| {
            var pos = paint.pos;
            for (0..paint.rows) |_| {
                fb.paintClipped(pos, paint.text, paint.style, paint.clip);
                pos.y +|= 1;
            }
        },
        .apply_style => |edit| fb.applyStyle(edit.area, edit.attrs),
    };
}
