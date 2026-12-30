const std = @import("std");
const tui = @import("slimtui");
const Document = @import("Document.zig");
const Theme = @import("Theme.zig");
const Search = @This();

query: tui.FixedTextBuffer(256) = .{},
// The snapshot owns both the search and the rows it indexes.
rows: []const Document.Row = &.{},
// Cumulative match counts. Rows with 2, 0, 3 matches store [2, 2, 5].
// The last row contains match indices 2..5 (exclusive end).
totals: std.ArrayList(usize) = .empty,
// A newly opened file has highlights but no active match until F3.
current: ?usize = null,
origin: struct {
    top: usize = 0,
    column: usize = 0,
    pane: Pane = .files,
} = .{},
reveal: bool = false,

pub fn deinit(self: *Search, gpa: std.mem.Allocator) void {
    self.totals.deinit(gpa);
}

pub fn count(self: *const Search) usize {
    return self.totals.getLastOrNull() orelse 0;
}

fn matchesBeforeRow(self: *const Search, row: usize) usize {
    return if (row == 0) 0 else self.totals.items[row - 1];
}

fn compare(a: usize, b: usize) std.math.Order {
    return std.math.order(a, b);
}

fn rowForMatch(self: *const Search, index: usize) usize {
    // The first total greater than the zero-based match index identifies its row.
    return std.sort.upperBound(usize, self.totals.items, index, compare);
}

fn find(self: *Search, gpa: std.mem.Allocator, rows: []const Document.Row) !void {
    self.rows = rows;
    self.totals.clearRetainingCapacity();
    self.current = null;
    self.reveal = false;
    const needle = self.query.slice();
    if (needle.len == 0) return;
    try self.totals.ensureTotalCapacity(gpa, rows.len);
    var total: usize = 0;
    for (rows) |row| {
        if (row.kind != '@') total += std.mem.count(u8, row.raw, needle);
        self.totals.appendAssumeCapacity(total);
    }
}

const label = " Find";

fn clear(self: *Search) void {
    self.query.clear();
    self.totals.clearRetainingCapacity();
    self.reveal = false;
    self.current = null;
}

pub fn dismiss(self: *Search, ctx: *tui.Context, doc: ?*Document) bool {
    const editing = ctx.focusedId() == ctx.getId(.{ .str = label });
    if (!editing and self.query.len == 0) return false;
    self.clear();
    if (editing) {
        if (doc) |d| {
            d.scroll().top = self.origin.top;
            d.column = self.origin.column;
        }
        focusPane(ctx, self.origin.pane);
    }
    return true;
}

const Pane = enum { files, preview };

fn focusPane(ctx: *tui.Context, pane: Pane) void {
    if (pane == .preview and ctx.focusWindow("preview")) return;
    _ = ctx.focusWindow("files");
}

fn beginSearch(self: *Search, ctx: *tui.Context, doc: ?*Document) void {
    self.origin = .{
        .top = if (doc) |d| d.scroll().top else 0,
        .column = if (doc) |d| d.column else 0,
        .pane = if (ctx.isChildFocused("preview")) .preview else .files,
    };
    ctx.focusNextItem(.always);
}

fn keyHints(width: usize, editing: bool) []const u8 {
    if (width < 60) return "";
    if (!editing) return " F3 next  Shift+F3 prev  Esc clear ";
    if (width < 76) return " F3 next  Shift+F3 prev  Esc cancel ";
    return " Enter keep  F3 next  Shift+F3 prev  Esc cancel ";
}

fn matchCounter(self: *const Search, buf: *[64]u8) []const u8 {
    if (self.query.len == 0) return "";
    const total = self.count();
    if (total == 0) return "No matches";
    if (self.current) |index|
        return std.fmt.bufPrint(buf, "{d}/{d}", .{ index + 1, total }) catch unreachable;
    if (total == 1) return "1 match";
    return std.fmt.bufPrint(buf, "{d} matches", .{total}) catch unreachable;
}

/// Use the footer while editing. Enter keeps the matches for F3 navigation.
pub fn bar(self: *Search, ctx: *tui.Context, gpa: std.mem.Allocator, doc: ?*Document, theme: *const Theme) !bool {
    const opening = ctx.shortcut(.ctrl('f')) or ctx.shortcut(.char('/'));
    const focused = ctx.focusedId() == ctx.getId(.{ .str = label });
    const editing = opening or focused;
    if (!editing and self.query.len == 0) return false;

    const area = ctx.contentRect().lastRow();
    const hints = keyHints(area.columns(), editing);
    const counter_width = @min(area.columns() / 2, 14);
    const field, const status = area.splitAtColumn(area.columns() -| counter_width -| ctx.textWidth(hints));
    const counter, const keys = status.splitAtColumn(counter_width);

    var changed = false;
    if (editing) {
        if (!focused) self.beginSearch(ctx, doc);
        const result = ctx.inputTextInto(label, self.query.view(), .{ .area = field, .select_all = opening });
        changed = result.changed;
        if (result.submitted) focusPane(ctx, .preview);
    } else {
        var buf: [280]u8 = undefined;
        ctx.line(field, 0, std.fmt.bufPrint(&buf, label ++ " {s}", .{self.query.slice()}) catch unreachable, theme.footer);
    }

    try self.update(ctx, gpa, doc, changed);
    var buf: [64]u8 = undefined;
    ctx.lineRight(counter, 0, self.matchCounter(&buf), theme.footer);
    ctx.line(keys, 0, hints, theme.footer);
    return true;
}

fn update(self: *Search, ctx: *tui.Context, gpa: std.mem.Allocator, doc: ?*Document, changed: bool) !void {
    // Each cached view owns a stable row slice for the snapshot's lifetime.
    const rows: []const Document.Row = if (doc) |d| d.visibleRows() else &.{};
    if (changed or rows.ptr != self.rows.ptr or rows.len != self.rows.len) {
        try self.find(gpa, rows);
    }
    const total = self.count();
    if (total == 0) return;

    const top = if (doc) |d| d.scroll().top else 0;
    if (changed) {
        // Refine from the original position, even if a shorter query jumped away.
        const first = self.matchesBeforeRow(@min(self.origin.top, rows.len));
        self.current = first % total;
    } else if (ctx.shortcut(.f3)) {
        const next = if (self.current) |i| i + 1 else self.matchesBeforeRow(@min(top, rows.len));
        self.current = next % total;
    } else if (ctx.shortcut(.shift(.f3))) {
        const before = self.current orelse self.matchesBeforeRow(@min(top, rows.len));
        self.current = if (before == 0) total - 1 else before - 1;
    } else return;
    self.reveal = true;
}

// Source tabs are displayed as four spaces by highlight.makeLine.
fn columns(ctx: *tui.Context, raw: []const u8) usize {
    var parts = std.mem.splitScalar(u8, raw, '\t');
    var width = ctx.textWidth(parts.first());
    while (parts.next()) |part| width += 4 + ctx.textWidth(part);
    return width;
}

pub fn revealRow(self: *Search, viewport: *tui.Viewport, height: usize) void {
    if (!self.reveal) return;
    const index = self.current orelse return;
    const row = self.rowForMatch(index);
    if (row < viewport.top or row >= viewport.top + height)
        viewport.top = row -| height / 2;
}

pub fn revealColumn(self: *Search, ctx: *tui.Context, column: *usize, width: usize) void {
    if (!self.reveal or width == 0) return;
    self.reveal = false;
    const index = self.current orelse return;
    const row = self.rowForMatch(index);
    const raw = self.rows[row].raw;
    const needle = self.query.slice();
    var byte: usize = 0;
    for (self.matchesBeforeRow(row)..index + 1) |_| {
        byte = (std.mem.findPos(u8, raw, byte, needle) orelse unreachable) + needle.len;
    }
    const start = columns(ctx, raw[0 .. byte - needle.len]);
    const end = start + columns(ctx, needle);
    if (start < column.* or end > column.* + width)
        column.* = start -| ((width -| (end - start)) / 2);
}

pub fn highlightMatches(self: *const Search, ctx: *tui.Context, body: tui.Rect, top: usize, column: usize, theme: *const Theme) void {
    if (self.count() == 0) return;
    const needle = self.query.slice();
    const width = columns(ctx, needle);
    for (top..@min(top + body.rows(), self.rows.len)) |row| {
        const raw = self.rows[row].raw;
        var byte: usize = 0;
        var x: usize = 0;
        for (self.matchesBeforeRow(row)..self.totals.items[row]) |i| {
            if (x >= column + body.columns()) break;
            const start = std.mem.findPos(u8, raw, byte, needle) orelse unreachable;
            x += columns(ctx, raw[byte..start]);
            const left = @max(x, column);
            const right = @min(x + width, column + body.columns());
            if (left < right) {
                const rect = body.subRect(@intCast(left - column), @intCast(row - top), @intCast(right - left), 1);
                ctx.drawList().applyStyle(rect, if (i == self.current) theme.current_match else theme.match);
            }
            x += width;
            byte = start + needle.len;
        }
    }
}
