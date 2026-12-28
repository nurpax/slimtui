const std = @import("std");
const grid = @import("grid.zig");
const Rect = grid.Rect;
const DrawList = @import("DrawList.zig");

pub const Axis = enum { x, y };
pub const Resize = enum { equal, keep_first, keep_second };
pub const Options = struct {
    axis: Axis = .x,
    /// Explicit areas do not advance the layout cursor.
    area: ?Rect = null,
    height: i32 = 0,
    initial_cells: ?i32 = null,
    min_first: i32 = 1,
    min_second: i32 = 1,
    resize: Resize = .equal,
};
pub const Pair = struct { first: Rect, second: Rect };

/// Measure from the last deliberate adjustment. Neither clipping nor rounding
/// a one-cell terminal resize should permanently change the preferred split.
pub const State = struct {
    axis: Axis,
    span: i32,
    first: i32,

    pub fn init(opts: Options, span: i32) State {
        const preferred = opts.initial_cells orelse @divTrunc(@max(0, span - 1), 2);
        // A fixed sidebar remembers even an initially clipped preference.
        // Peer panes share future changes from their actual starting sizes.
        const first = if (opts.resize == .keep_first) preferred else clamp(opts, span, preferred);
        return .{ .axis = opts.axis, .span = span, .first = first };
    }

    pub fn resolve(self: State, opts: Options, span: i32) i32 {
        const delta = span - self.span;
        const change = switch (opts.resize) {
            .equal => @divTrunc(delta, 2),
            .keep_first => 0,
            .keep_second => delta,
        };
        return clamp(opts, span, self.first +| change);
    }

    fn clamp(opts: Options, span: i32, requested: i32) i32 {
        const limit = span - 1 - @max(0, opts.min_second);
        return @min(span, @max(0, opts.min_first, @min(limit, requested)));
    }

    pub fn move(self: *State, opts: Options, span: i32, requested: i32) void {
        if (@as(i64, @max(0, opts.min_first)) + 1 + @max(0, opts.min_second) > span) return;
        const cut = clamp(opts, span, requested);
        if (cut == self.resolve(opts, span)) return;
        self.first = cut;
        self.span = span;
    }
};

pub fn divide(area: Rect, axis: Axis, cut: i32) Pair {
    var first = area;
    var second = area;
    switch (axis) {
        .x => {
            first.width = cut;
            second.x +|= @min(area.width, cut +| 1);
            second.width = @max(0, area.width - cut - 1);
        },
        .y => {
            first.height = cut;
            second.y +|= @min(area.height, cut +| 1);
            second.height = @max(0, area.height - cut - 1);
        },
    }
    return .{ .first = first, .second = second };
}

pub fn divider(area: Rect, axis: Axis, cut: i32) Rect {
    var line = area;
    switch (axis) {
        .x => {
            line.x +|= cut;
            line.width = @intFromBool(cut < area.width);
        },
        .y => {
            line.y +|= cut;
            line.height = @intFromBool(cut < area.height);
        },
    }
    return line;
}

pub const Placement = struct {
    id: u64,
    area: Rect,
    opts: Options,
    cut: i32,
    enabled: bool,
};

pub const Move = struct { axis: Axis, delta: i32 };

/// Frame-local geometry for a single window. Children follow their enclosing
/// splits in submission order, so the first match backwards is the nearest.
pub const Layout = struct {
    placements: std.ArrayList(Placement) = .empty,
    movement: ?Move = null,
    strokes: std.ArrayList(Stroke) = .empty,
    contacts: std.AutoHashMapUnmanaged(grid.Point, u8) = .empty,

    pub fn applyMove(self: *Layout, bounds: Rect, states: *std.AutoHashMapUnmanaged(u64, State)) bool {
        const request = self.movement orelse return false;
        const axis = request.axis;
        var i = self.placements.items.len;
        while (i > 0) {
            i -= 1;
            const p = self.placements.items[i];
            if (p.opts.axis != axis) continue;
            const pair = divide(p.area, axis, p.cut);
            if (!std.meta.eql(bounds.intersect(pair.first), bounds) and
                !std.meta.eql(bounds.intersect(pair.second), bounds)) continue;
            if (!p.enabled) return false;
            const span = if (axis == .x) p.area.width else p.area.height;
            const state = states.getPtr(p.id).?;
            state.move(p.opts, span, p.cut +| request.delta);
            return state.resolve(p.opts, span) != p.cut;
        }
        return false;
    }

    const Box = std.meta.Tag(grid.BoxStyle);
    const Stroke = struct { line: Rect, axis: Axis, box: Box, style: grid.CellStyle };

    fn remember(self: *Layout, list: *DrawList, line: Rect, axis: Axis, box: Box, style: grid.CellStyle) void {
        const visible = line.intersect(list.clip);
        if (visible.width == 0 or visible.height == 0) return;
        self.strokes.append(list.arena, .{ .line = visible, .axis = axis, .box = box, .style = style }) catch grid.oom();
    }

    pub fn border(self: *Layout, list: *DrawList, r: Rect, box: grid.BoxStyle, style: grid.CellStyle, title: bool) void {
        if (box == .chars or r.width < 3 or r.height < 3) return;
        const tag = std.meta.activeTag(box);
        if (!title) self.remember(list, r.takeRows(1), .y, tag, style);
        self.remember(list, r.lastRow(), .y, tag, style);
        self.remember(list, r.takeColumns(1), .x, tag, style);
        self.remember(list, r.takeColumns(-1), .x, tag, style);
    }

    pub fn draw(self: *Layout, list: *DrawList, line: Rect, axis: Axis, box: grid.BoxStyle, style: grid.CellStyle, junctions: Rect) void {
        if (line.width == 0 or line.height == 0) return;
        switch (axis) {
            .x => list.vline(line.x, line.y, line.height, box, style),
            .y => list.hline(line.x, line.y, line.width, box, style),
        }
        if (box == .chars) return;
        const tag = std.meta.activeTag(box);
        self.remember(list, line, axis, tag, style);
        const clip = list.clip;
        defer list.clip = clip;
        list.clip = junctions;
        // A hidden endpoint must not contribute a branch to a later junction.
        for ([_]bool{ false, true }) |end| {
            const endpoint = if (end) line.lastRow().takeColumns(-1) else line;
            var point: grid.Point = .{ .x = endpoint.x, .y = endpoint.y };
            if (!clip.contains(point)) continue;
            const step: i32 = if (end) 1 else -1;
            if (axis == .x) point.y +|= step else point.x +|= step;
            if (!junctions.contains(point)) continue;
            for (self.strokes.items) |stroke| {
                if (stroke.axis == axis or stroke.box != tag or !stroke.line.contains(point)) continue;
                const contact = self.contacts.getOrPut(list.arena, point) catch grid.oom();
                if (!contact.found_existing) contact.value_ptr.* = 0;
                contact.value_ptr.* |= if (end) @as(u8, 2) else 1;
                const glyph = junction(tag, axis, contact.value_ptr.*);
                list.text(point.x, point.y, glyph, stroke.style);
                break;
            }
        }
    }

    fn junction(box: Box, axis: Axis, sides: u8) []const u8 {
        const glyphs: [5][]const u8 = switch (box) {
            .single, .rounded => .{ "┬", "┴", "├", "┤", "┼" },
            .double => .{ "╦", "╩", "╠", "╣", "╬" },
            .heavy => .{ "┳", "┻", "┣", "┫", "╋" },
            .ascii => return "+",
            .chars => unreachable,
        };
        if (sides == 3) return glyphs[4];
        const offset: usize = if (axis == .x) 0 else 2;
        return glyphs[offset + sides - 1];
    }
};
