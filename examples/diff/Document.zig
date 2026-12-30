const std = @import("std");
const tui = @import("slimtui");
const syntax = @import("syntax");
const model = @import("model.zig");
const Theme = @import("Theme.zig");
const Source = @import("highlight.zig").Source;
const Allocator = std.mem.Allocator;
const Document = @This();
const ContextMenu = @import("ContextMenu.zig");
const Search = @import("Search.zig");

pub const Row = struct {
    kind: u8,
    hunk_start: bool = false,
    old: usize = 0,
    new: usize = 0,
    raw: []const u8,
    // Points into Snapshot.style_arena. A theme change clears this pointer
    // before resetting the arena. The next draw reuses raw and the syntax tokens.
    styled: ?*const tui.Text = null,
};

gpa: Allocator,
// Snapshot.arena holds rows, source bytes and syntax tokens across theme changes.
arena: Allocator,
rows: std.ArrayList(Row) = .empty,
full_rows: ?[]Row = null,
viewport: tui.Viewport = .{},
full_viewport: ?tui.Viewport = null,
old: Source = .{},
new: Source = .{},
file: *model.Node,
source_mode: bool = false,
message: []const u8 = "",
column: usize = 0,
clipped: bool = false,
hunks: usize = 0,

// Source and diff are separate cached documents. Only a diff switches
// between compact and expanded rows, each with its own scroll position.
pub fn scroll(self: *Document) *tui.Viewport {
    if (self.full_viewport) |*view| return view;
    return &self.viewport;
}

pub fn isFull(self: *const Document) bool {
    return self.full_viewport != null;
}

pub fn visibleRows(self: *Document) []Row {
    return if (self.isFull()) self.full_rows.? else self.rows.items;
}

// Each numbered patch row tells us how many unchanged lines Git omitted
// before it. Advance the two line counters independently across +/- runs.
fn expand(self: *Document) ![]Row {
    const arena = self.arena;
    var count = self.new.starts.len;
    for (self.rows.items) |row| {
        if (row.kind == '-' or (row.kind == '@' and !row.hunk_start)) count += 1;
    }
    var out = try std.ArrayList(Row).initCapacity(arena, count);
    var old: usize = 1;
    var new: usize = 1;
    var pending = false;
    for (self.rows.items) |row| {
        if (row.kind == '@') {
            // Only hunk headers disappear. Mode changes and newline markers
            // stay in patch order and consume no source line numbers.
            if (row.hunk_start) pending = true else try out.append(arena, row);
            continue;
        }
        const gap = if (row.new != 0) row.new -| new else row.old -| old;
        if (gap > self.new.starts.len -| (new - 1)) return error.InvalidPatch;
        for (0..gap) |_| {
            try out.append(arena, .{ .kind = ' ', .old = old, .new = new, .raw = self.new.line(new) });
            old += 1;
            new += 1;
        }
        var copy = row;
        if (pending and row.kind != ' ') {
            copy.hunk_start = true;
            pending = false;
        }
        try out.append(arena, copy);
        if (row.old != 0) old += 1;
        if (row.new != 0) new += 1;
    }
    while (new <= self.new.starts.len) : (new += 1) {
        try out.append(arena, .{ .kind = ' ', .old = old, .new = new, .raw = self.new.line(new) });
        old += 1;
    }
    return out.items;
}

pub fn setFull(self: *Document, full: bool) !void {
    if (self.isFull() == full or self.source_mode) return;
    if (full) {
        if (self.full_rows == null) self.full_rows = try self.expand();
        self.full_viewport = .{ .top = self.expandedTop() };
    } else self.full_viewport = null;
}

// Keep the first visible line at the same screen row, even under a hunk header.
fn expandedTop(self: *Document) usize {
    const compact = self.rows.items;
    const top = @min(self.viewport.top, compact.len);
    for (compact[top..], 0..) |anchor, offset| {
        if (anchor.kind == '@') continue;
        for (self.full_rows.?, 0..) |row, i| {
            if (row.old == anchor.old and row.new == anchor.new) return i -| offset;
        }
        break;
    }
    return 0;
}

// Clear pointers into Snapshot.style_arena so the next render rebuilds
// styled lines as needed.
fn invalidateStyles(self: *Document) void {
    @memset(self.old.styled, null);
    @memset(self.new.styled, null);
    for (self.rows.items) |*row| row.styled = null;
    if (self.full_rows) |rows| {
        for (rows) |*row| row.styled = null;
    }
}

// A refresh replaces the tree and its cached documents together.
pub const Cache = struct {
    const Entry = struct {
        diff: ?*Document = null,
        source: ?*Document = null,
    };
    files: std.AutoHashMapUnmanaged(*model.Node, Entry) = .empty,

    pub fn invalidateStyles(self: *Cache) void {
        var entries = self.files.valueIterator();
        while (entries.next()) |entry| {
            if (entry.diff) |doc| doc.invalidateStyles();
            if (entry.source) |doc| doc.invalidateStyles();
        }
    }

    pub fn open(self: *Cache, gpa: Allocator, arena: Allocator, io: std.Io, queries: *syntax.QueryCache, review_source: model.ReviewSource, file: *model.Node, source: bool) !*Document {
        const entry = try self.files.getOrPut(arena, file);
        if (!entry.found_existing) entry.value_ptr.* = .{};
        const views = entry.value_ptr;
        const slot = if (source) &views.source else &views.diff;
        if (slot.*) |doc| return doc;

        const doc = try arena.create(Document);
        doc.* = .{ .gpa = gpa, .arena = arena, .file = file, .source_mode = source };
        // Both views share the same highlighted blob, but have different rows.
        var other = if (source) views.diff else views.source;
        if (other) |view| {
            if (view.message.len != 0) other = null;
        }
        doc.load(io, queries, review_source, other) catch |err| {
            doc.message = if (err == error.NotText) "Binary or unavailable file" else @errorName(err);
            if (err == error.NotText) slot.* = doc;
            return doc;
        };
        slot.* = doc;
        return doc;
    }
};

fn readSource(self: *Document, io: std.Io, cache: *syntax.QueryCache, review: model.Review, old: bool) !Source {
    const path = self.file.path;
    const bytes = review.blob(self.arena, io, path, old) catch return error.NotText;
    if (std.mem.findScalar(u8, bytes, 0) != null) return error.NotText;
    return Source.init(self.gpa, self.arena, cache, path, bytes);
}

fn load(self: *Document, io: std.Io, cache: *syntax.QueryCache, review_source: model.ReviewSource, other: ?*Document) !void {
    const arena = self.arena;
    const file = self.file;
    const review = switch (review_source) {
        .patch => return self.parse(file.patch orelse return error.InvalidPatch),
        .git => |git| git,
    };
    const deleted = file.status == 'D';
    const untracked = file.status == '?';
    if (deleted) {
        self.old = if (other) |view| view.old else try self.readSource(io, cache, review, true);
    } else {
        if (!self.source_mode and file.changed() and file.status != 'A' and !untracked)
            self.old = try self.readSource(io, cache, review, true);
        self.new = if (other) |view| view.new else try self.readSource(io, cache, review, false);
    }
    if (self.source_mode or untracked) {
        const src = if (deleted) self.old else self.new;
        // Git has no patch for an untracked file. Its entire contents form
        // one added hunk, using the same source bytes as the clean view.
        const added = untracked and !self.source_mode;
        if (added and src.starts.len > 0) {
            const header = try std.fmt.allocPrint(arena, "@@ -0,0 +1,{d} @@", .{src.starts.len});
            try self.rows.append(arena, .{ .kind = '@', .hunk_start = true, .raw = header });
            self.hunks = 1;
        }
        try self.rows.ensureUnusedCapacity(arena, src.starts.len);
        for (1..src.starts.len + 1) |n| self.rows.appendAssumeCapacity(.{
            .kind = if (added) '+' else ' ',
            .old = if (deleted) n else 0,
            .new = if (deleted) 0 else n,
            .raw = src.line(n),
        });
        if (self.rows.items.len == 0) self.message = "Empty file";
        return;
    }

    try self.parse(try review.patch(arena, io, file.path));
}

fn parse(self: *Document, patch: []const u8) !void {
    const arena = self.arena;
    var old: usize = 0;
    var new: usize = 0;
    var hunk = false;
    var it = std.mem.splitScalar(u8, patch, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "@@ -")) {
            const header = try model.Hunk.parse(line);
            old = header.old.start;
            new = header.new.start;
            hunk = true;
            self.hunks += 1;
            try self.rows.append(arena, .{ .kind = '@', .raw = line, .hunk_start = true });
        } else if (hunk and (line[0] == ' ' or line[0] == '-' or line[0] == '+')) {
            const removed = line[0] == '-';
            const added = line[0] == '+';
            try self.rows.append(arena, .{
                .kind = line[0],
                .old = if (added) 0 else old,
                .new = if (removed) 0 else new,
                .raw = line[1..],
            });
            if (!added) old +|= 1;
            if (!removed) new +|= 1;
        } else if (line[0] == '\\' or std.mem.startsWith(u8, line, "Binary files ") or
            std.mem.startsWith(u8, line, "rename ") or std.mem.startsWith(u8, line, "old mode ") or std.mem.startsWith(u8, line, "new mode "))
        {
            try self.rows.append(arena, .{ .kind = '@', .raw = line });
        }
    }
    if (self.rows.items.len == 0) self.message = "No textual changes";
}

pub fn jump(self: *Document, forward: bool) void {
    if (self.message.len != 0 or self.visibleRows().len == 0) return;
    const view = self.scroll();
    var i = view.top;
    while (if (forward) i + 1 < self.visibleRows().len else i != 0) {
        i = if (forward) i + 1 else i - 1;
        if (self.visibleRows()[i].hunk_start) {
            view.top = @min(i, view.max_top);
            return;
        }
    }
}

// The focusable preview child is the hit target for all custom-drawn rows.
// Without a line cursor, Shift+F10 targets the first visible source line.
fn lineRequest(ctx: *tui.Context, area: tui.Rect, visible: []const Row, focused: bool) ?tui.ContextRequest {
    if (ctx.itemRightClick()) |p| {
        if (!area.contains(p)) return null;
        const i: usize = @intCast(p.y - area.y);
        if (i < visible.len and visible[i].kind != '@') return .{ .index = i, .pos = p };
    }
    if (focused and ctx.shortcut(tui.Context.context_menu_key)) {
        for (visible, 0..) |row, i| {
            if (row.kind == '@') continue;
            const row_offset: i32 = @intCast(i);
            return .{ .index = i, .pos = .{ .x = area.x, .y = area.y + row_offset } };
        }
    }
    return null;
}

pub fn draw(self: *Document, ctx: *tui.Context, menu: *ContextMenu, search: *Search, theme: *const Theme, style_arena: Allocator) !void {
    const bounds = ctx.contentRect();
    const focused = ctx.isWindowFocused();
    if (self.message.len != 0 or self.visibleRows().len == 0) {
        ctx.line(bounds, 0, if (self.message.len != 0) self.message else "Empty file", .{ .fg = theme.gutter });
        return;
    }
    if (focused and ctx.shortcut(.home)) {
        self.column = 0;
        self.scroll().top = 0;
    }
    search.revealRow(self.scroll(), bounds.rows());
    const range = ctx.viewport(bounds, self.scroll(), self.visibleRows().len, .{ .keyboard = focused, .scrollbar = .auto });
    const area = range.area;
    const visible = self.visibleRows()[range.start..range.end];
    if (lineRequest(ctx, area, visible, focused)) |request| {
        const row = visible[request.index];
        menu.open(ctx, request.pos, range.start + request.index, self.file.path, .{
            .number = if (row.new == 0) row.old else row.new,
            .deleted = row.new == 0,
            .text = row.raw,
        });
    }
    const compact = area.width < 22;
    const number_area, const rest = area.splitAtColumn(if (compact) 0 else if (self.source_mode) 7 else 12);
    const sign, const body = rest.splitAtColumn(if (self.source_mode and !compact) 0 else 2);
    search.revealColumn(ctx, &self.column, body.columns());
    const step = @min(8, @max(1, body.columns() / 2));
    if (focused) {
        if (ctx.shortcut(.left)) self.column -|= step;
        if (ctx.shortcut(.right) and self.clipped) self.column +|= step;
    }
    self.clipped = false;
    for (visible, 0..) |*row, i| {
        if (row.kind == '@') {
            ctx.line(area, i, row.raw, theme.hunk);
            continue;
        }
        const bg: tui.Color = switch (row.kind) {
            '+' => theme.addition,
            '-' => theme.deletion,
            else => theme.context,
        };
        var buf: [64]u8 = undefined;
        var left: [24]u8 = undefined;
        var right: [24]u8 = undefined;
        const l = if (row.old == 0) "" else try std.fmt.bufPrint(&left, "{d}", .{row.old});
        const r = if (row.new == 0) "" else try std.fmt.bufPrint(&right, "{d}", .{row.new});
        const numbers = if (compact) "" else if (self.source_mode)
            try std.fmt.bufPrint(&buf, "{s:>6}", .{if (row.new != 0) r else l})
        else
            try std.fmt.bufPrint(&buf, "{s:>5} {s:>5}", .{ l, r });
        ctx.line(number_area, i, numbers, .{ .fg = theme.gutter, .bg = bg });
        if (sign.width > 0) {
            const fg = switch (row.kind) {
                '+' => theme.added,
                '-' => theme.deleted,
                else => theme.gutter,
            };
            ctx.line(sign, i, &[_]u8{row.kind}, .{ .fg = fg, .bg = bg });
        }
        const text = row.styled orelse blk: {
            const src = if (row.new == 0) self.old else self.new;
            const cached = try src.styledLine(self.gpa, style_arena, if (row.new == 0) row.old else row.new, row.raw, theme);
            row.styled = cached;
            break :blk cached;
        };
        if (ctx.lineFromColumn(body, i, text.*, .{ .fg = theme.code, .bg = bg }, self.column))
            self.clipped = true;
    }
    search.highlightMatches(ctx, body, range.start, self.column, theme);
    try menu.draw(ctx, area, range.start);
}

test "full diff fills omitted context, preserves both line numbers and navigates changes" {
    const t = std.testing;
    const cache = try syntax.QueryCache.create(t.io, t.allocator, .{});
    defer cache.deinit();
    var file: model.Node = .{ .path = "demo.txt", .folder = false, .parent = null, .status = 'M' };
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var doc: Document = .{ .gpa = t.allocator, .arena = arena.allocator(), .file = &file };
    doc.old = try Source.init(t.allocator, doc.arena, cache, file.path, "first\nold\nkeep\nmore\nremoved\nlast\n");
    doc.new = try Source.init(t.allocator, doc.arena, cache, file.path, "first\nnew\nadded\nkeep\nmore\nlast\n");
    try doc.parse("@@ -2 +2,2 @@\n-old\n+new\n+added\n@@ -5 +5,0 @@\n-removed\n");
    doc.viewport.top = 4;
    try doc.setFull(true);
    try t.expectEqual(5, doc.scroll().top);
    const rows = doc.visibleRows();
    try t.expectEqual(8, rows.len);
    for (rows, [_][]const u8{ "first", "old", "new", "added", "keep", "more", "removed", "last" }, " -++  - ", [_]usize{ 1, 2, 0, 0, 3, 4, 5, 6 }, [_]usize{ 1, 0, 2, 3, 4, 5, 0, 6 }) |row, text, kind, old, new| {
        try t.expectEqualStrings(text, row.raw);
        try t.expectEqual(kind, row.kind);
        try t.expectEqual(old, row.old);
        try t.expectEqual(new, row.new);
    }
    doc.scroll().max_top = 7;
    doc.jump(false);
    try t.expectEqual(1, doc.scroll().top);
    doc.jump(true);
    try t.expectEqual(6, doc.scroll().top);
    try doc.setFull(false);
    try t.expectEqual(4, doc.scroll().top);
    try t.expectEqual(6, doc.visibleRows().len);
    try doc.setFull(true);
    try t.expectEqual(rows.ptr, doc.visibleRows().ptr);
}

test "full diff preserves standalone mode changes and newline markers" {
    const t = std.testing;
    var file: model.Node = .{ .path = "demo", .folder = false, .parent = null, .status = 'M' };
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var doc: Document = .{ .gpa = t.allocator, .arena = arena.allocator(), .file = &file };
    try doc.parse("old mode 100644\nnew mode 100755\n");
    try doc.setFull(true);
    try t.expectEqual(2, doc.visibleRows().len);
    try t.expectEqualStrings("old mode 100644", doc.visibleRows()[0].raw);
    try t.expectEqualStrings("new mode 100755", doc.visibleRows()[1].raw);

    var edit: Document = .{ .gpa = t.allocator, .arena = arena.allocator(), .file = &file };
    edit.new = .{ .bytes = "context\nnew", .starts = &.{ 0, 8 } };
    const marker = "\\ No newline at end of file";
    try edit.parse("@@ -2 +2 @@\n-old\n" ++ marker ++ "\n+new\n" ++ marker ++ "\n");
    const rows = try edit.expand();
    try t.expectEqual(5, rows.len);
    try t.expectEqualStrings("context", rows[0].raw);
    try t.expect(rows[1].hunk_start);
    try t.expectEqualStrings(marker, rows[2].raw);
    try t.expectEqual(2, rows[3].new);
    try t.expectEqualStrings(marker, rows[4].raw);
}

test "clean source shares highlighted bytes with the diff, including deleted files" {
    const t = std.testing;
    var arena_instance: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();
    const queries = try syntax.QueryCache.create(t.io, t.allocator, .{});
    defer queries.deinit();
    const review: model.Review = .{ .cwd = ".", .mode = .{ .commit = .{ .sha = "fixture", .parent = null } }, .title = "" };
    for ("MAD") |status| {
        var documents: Cache = .{};
        var file: model.Node = .{ .path = "demo.zig", .folder = false, .parent = null, .status = status };
        const src: Source = try .init(t.allocator, arena, queries, file.path, "const x = 1;\n");
        try t.expect(src.tokens.len > 0);
        var diff: Document = .{ .gpa = t.allocator, .arena = arena, .file = &file };
        if (status == 'D') diff.old = src else diff.new = src;
        try documents.files.put(arena, &file, .{ .diff = &diff });
        const clean = try documents.open(t.allocator, arena, t.io, queries, .{ .git = review }, &file, true);
        try t.expectEqualStrings("", clean.message);
        try t.expectEqual(1, clean.visibleRows().len);
        const shared = if (status == 'D') clean.old else clean.new;
        try t.expectEqual(src.tokens.ptr, shared.tokens.ptr);
        try t.expectEqual(&diff, try documents.open(t.allocator, arena, t.io, queries, .{ .git = review }, &file, false));
        try t.expectEqual(clean, try documents.open(t.allocator, arena, t.io, queries, .{ .git = review }, &file, true));
    }
}
