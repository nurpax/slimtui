const std = @import("std");
const vx = @import("vaxis");
const grid = @import("grid.zig");
const Event = @import("Context.zig").Event;
const Allocator = std.mem.Allocator;
const oom = grid.oom;

pub const Result = struct {
    value: []const u8,
    changed: bool,
    submitted: bool,
};

const Key = @import("key.zig").Key;

fn newline(key: Key) bool {
    return key == Key.shift(.enter) or
        key == Key.alt(.enter) or key == Key.ctrl('j');
}

pub fn handles(event: Event, multiline: bool) bool {
    return switch (event) {
        .text, .paste => true,
        .key => |key| switch (key) {
            .left, .right, .home, .end, .backspace, .delete, .enter => true,
            .up, .down => multiline,
            Key.shift(.left), Key.shift(.right), Key.shift(.home), Key.shift(.end) => !multiline,
            else => key.printable() != null or (multiline and newline(key)),
        },
        else => false,
    };
}

// Byte offsets always fall on a grapheme boundary, even after external edits.
fn boundary(text: []const u8, offset: usize) usize {
    if (offset >= text.len) return text.len;
    var it = vx.unicode.graphemeIterator(text);
    var pos: usize = 0;
    while (pos < offset) pos += it.next().?.bytes(text).len;
    return pos;
}

fn previous(text: []const u8, offset: usize) usize {
    var it = vx.unicode.graphemeIterator(text);
    var pos: usize = 0;
    while (it.next()) |g| {
        const next = pos + g.bytes(text).len;
        if (next >= offset) break;
        pos = next;
    }
    return pos;
}

pub const Caret = struct {
    pos: usize = std.math.maxInt(usize),
    anchor: ?usize = null,
    select_on_focus: bool = false,
    // A soft boundary can represent the end of one row or the start of the next.
    at_row_end: bool = false,
    preferred_column: ?usize = null,

    pub fn stored(self: Caret, len: usize) Caret {
        var saved = self;
        if (saved.pos == len) saved.pos = std.math.maxInt(usize);
        return saved;
    }
};

pub fn edit(arena: Allocator, value: []const u8, caret: *Caret, events: []const Event, limit: ?usize, layout: ?Layout) Result {
    var text: std.ArrayList(u8) = .empty;
    if (layout != null) {
        appendNormalized(arena, &text, value, '\n') catch oom();
    } else {
        text.ensureTotalCapacity(arena, value.len) catch oom();
        grid.appendText(arena, &text, value, "�") catch oom();
        // Replacement characters may overflow a fixed-capacity buffer.
        if (limit != null and text.items.len > limit.? and text.items.len > value.len) {
            text.clearRetainingCapacity();
            grid.appendText(arena, &text, value, "?") catch oom();
        }
    }
    var pos = boundary(text.items, caret.pos);
    if (layout != null) {
        caret.anchor = null;
        caret.select_on_focus = false;
    }
    if (caret.anchor) |anchor| caret.anchor = boundary(text.items, anchor);
    if (caret.anchor == pos) caret.anchor = null;
    var submitted = false;
    for (events) |event| {
        if (!event.is(.up) and !event.is(.down)) caret.preferred_column = null;
        if (layout) |l| if (event == .key) switch (event.key) {
            .home, .end, .up, .down => {
                caret.pos = pos;
                pos = move(arena, text.items, caret, l, event.key);
                continue;
            },
            else => {},
        };
        caret.at_row_end = false;
        const anchor = caret.anchor orelse pos;
        const lo = @min(anchor, pos);
        const hi = @max(anchor, pos);
        var buf: [4]u8 = undefined;
        const bytes = switch (event) {
            .text => |s| grid.copyText(arena, s),
            .paste => |s| if (layout != null) multilineText(arena, s) else blk: {
                var paste: std.ArrayList(u8) = .empty;
                appendNormalized(arena, &paste, std.mem.trimEnd(u8, s, "\r\n"), ' ') catch oom();
                break :blk paste.items;
            },
            .key => |key| switch (key) {
                .enter => {
                    submitted = true;
                    continue;
                },
                .home, .end, .left, .right, Key.shift(.home), Key.shift(.end), Key.shift(.left), Key.shift(.right) => {
                    const extend = key.modifiers().shift;
                    pos = switch (key.base()) {
                        .home => 0,
                        .end => text.items.len,
                        .left => if (!extend and lo != hi) lo else previous(text.items, pos),
                        .right => if (!extend and lo != hi) hi else boundary(text.items, pos + 1),
                        else => unreachable,
                    };
                    caret.anchor = if (extend and anchor != pos) anchor else null;
                    continue;
                },
                .backspace, .delete => {
                    const start = if (lo == hi and key == .backspace) previous(text.items, pos) else lo;
                    const end = if (lo == hi and key == .delete) boundary(text.items, pos + 1) else hi;
                    caret.anchor = null;
                    text.replaceRange(arena, start, end - start, "") catch oom();
                    pos = boundary(text.items, start);
                    continue;
                },
                else => if (newline(key)) "\n" else buf[0 .. std.unicode.utf8Encode(key.printable().?, &buf) catch unreachable],
            },
            else => unreachable,
        };
        if (bytes.len == 0) continue;
        const removed = hi - lo;
        if (limit) |max| if (bytes.len > max -| (text.items.len - removed)) continue;
        text.replaceRange(arena, lo, removed, bytes) catch oom();
        caret.anchor = null;
        pos = boundary(text.items, lo + bytes.len);
    }
    caret.pos = pos;
    return .{ .value = text.items, .changed = !std.mem.eql(u8, value, text.items), .submitted = submitted };
}

pub const View = struct {
    bytes: []const u8,
    padding: usize,
    caret_x: i32,
    caret_text: []const u8,
};

// Reserve room for the insertion point. Clip only at complete graphemes.
pub fn view(text: []const u8, caret: ?usize, width: usize, method: grid.WidthMethod) View {
    var start: usize = 0;
    var caret_x: i32 = 0;
    var caret_text: []const u8 = " ";
    if (caret) |pos| {
        if (pos < text.len) caret_text = text[pos..boundary(text, pos + 1)];
        const needed = @max(1, grid.width(caret_text, method));
        var cells: usize = 0;
        var it = vx.unicode.graphemeIterator(text);
        var tail = vx.unicode.graphemeIterator(text);
        var i: usize = 0;
        while (i < pos) {
            const bytes = it.next().?.bytes(text);
            cells += vx.gwidth.gwidth(bytes, method);
            i += bytes.len;
            while (start < i and cells + needed > width) {
                const first = tail.next().?.bytes(text);
                cells -= vx.gwidth.gwidth(first, method);
                start += first.len;
            }
        }
        caret_x = @intCast(cells);
        if (needed > width) caret_text = " ";
    }
    var end = start;
    var space = width;
    var it = vx.unicode.graphemeIterator(text[start..]);
    while (it.next()) |g| {
        const bytes = g.bytes(text[start..]);
        const w = vx.gwidth.gwidth(bytes, method);
        if (w > space) break;
        space -= @intCast(w);
        end += bytes.len;
    }
    return .{ .bytes = text[start..end], .padding = space, .caret_x = caret_x, .caret_text = caret_text };
}

/// Internal only. Paint the visible selection in the caret's draw slot.
pub fn singleLineView(text: []const u8, caret: Caret, width: usize, method: grid.WidthMethod) View {
    const anchor = caret.anchor orelse return view(text, caret.pos, width, method);
    // Show the beginning of a fully selected query, even in a one-cell field.
    const all = anchor == 0 and caret.pos == text.len;
    var visible = view(text, if (all) null else caret.pos, width, method);
    const start = rowOffset(text, visible.bytes);
    const lo = @max(start, @min(anchor, caret.pos));
    const hi = @min(start + visible.bytes.len, @max(anchor, caret.pos));
    if (lo < hi) {
        visible.caret_x = @intCast(grid.width(text[start..lo], method));
        visible.caret_text = text[lo..hi];
    }
    return visible;
}

// A row borrows the normalized source. A break can omit a newline or a
// separating space. Splitting a long word leaves a shared byte boundary.
pub fn wrap(arena: Allocator, text: []const u8, width: usize, method: grid.WidthMethod) []const []const u8 {
    return (collectRows(arena, text, width, method) catch oom()).items;
}

pub const WrappedText = struct {
    /// Each row is a slice pointing into `text`. Call `deinit` to free both allocations.
    rows: []const []const u8,
    text: []const u8,

    pub fn deinit(self: WrappedText, allocator: Allocator) void {
        allocator.free(self.rows);
        allocator.free(self.text);
    }
};

/// Internal only.
pub fn wrapAlloc(allocator: Allocator, raw: []const u8, width: usize, method: grid.WidthMethod) !WrappedText {
    var normalized: std.ArrayList(u8) = .empty;
    defer normalized.deinit(allocator);
    try appendNormalized(allocator, &normalized, raw, '\n');
    const text = try normalized.toOwnedSlice(allocator);
    errdefer allocator.free(text);
    var rows = try collectRows(allocator, text, width, method);
    defer rows.deinit(allocator);
    return .{ .rows = try rows.toOwnedSlice(allocator), .text = text };
}

fn collectRows(allocator: Allocator, text: []const u8, width: usize, method: grid.WidthMethod) !std.ArrayList([]const u8) {
    var rows: std.ArrayList([]const u8) = .empty;
    errdefer rows.deinit(allocator);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var start: usize = 0;
        var end: usize = 0;
        var space: usize = 0;
        var cells: usize = 0;
        var after_space: usize = 0;
        var it = vx.unicode.graphemeIterator(line);
        while (it.next()) |g| {
            const bytes = g.bytes(line);
            const n = vx.gwidth.gwidth(bytes, method);
            if (end > start and cells + n > width) {
                // A separator immediately after a full row belongs to the break.
                // Keep its byte in the editable value, like an explicit newline.
                if (std.mem.eql(u8, bytes, " ") and end + 1 < line.len and
                    line[end - 1] != ' ' and line[end + 1] != ' ')
                {
                    try rows.append(allocator, line[start..end]);
                    end += 1;
                    start = end;
                    cells = 0;
                    after_space = 0;
                    continue;
                }
                // Only carry a partial word if the incoming grapheme still fits.
                const cut = if (space > start and after_space + n <= width and bytes[0] != ' ') space else end;
                try rows.append(allocator, line[start..cut]);
                start = cut;
                cells = if (cut == end) 0 else after_space;
            }
            end += bytes.len;
            cells += n;
            if (bytes[0] == ' ') {
                space = end;
                after_space = 0;
            } else after_space += n;
        }
        try rows.append(allocator, line[start..]);
    }
    return rows;
}

pub fn multilineText(arena: Allocator, raw: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    appendNormalized(arena, &out, raw, '\n') catch oom();
    return out.items;
}

fn appendNormalized(arena: Allocator, out: *std.ArrayList(u8), raw: []const u8, line_break: u8) !void {
    try out.ensureTotalCapacity(arena, raw.len);
    var start: usize = 0;
    for (raw, 0..) |b, i| switch (b) {
        '\r', '\n', '\t' => {
            try grid.appendText(arena, out, raw[start..i], "�");
            if (b != '\n' or i == 0 or raw[i - 1] != '\r')
                try out.append(arena, if (b == '\t') ' ' else line_break);
            start = i + 1;
        },
        else => {},
    };
    try grid.appendText(arena, out, raw[start..], "�");
}

pub fn rowOffset(text: []const u8, row: []const u8) usize {
    return @intFromPtr(row.ptr) - @intFromPtr(text.ptr);
}

pub fn rowAt(text: []const u8, rows: []const []const u8, caret: Caret) usize {
    for (rows[1..], 0..) |next, i| {
        const offset = rowOffset(text, next);
        if (offset > caret.pos or (caret.at_row_end and offset == caret.pos and
            rowOffset(text, rows[i]) + rows[i].len == offset)) return i;
    }
    return rows.len - 1;
}

pub const Layout = struct { width: usize, method: grid.WidthMethod };

fn move(arena: Allocator, text: []const u8, caret: *Caret, layout: Layout, event: Key) usize {
    const rows = wrap(arena, text, layout.width, layout.method);
    const pos = caret.pos;
    const i = rowAt(text, rows, caret.*);
    const start = rowOffset(text, rows[i]);
    if (event == .home or event == .end) {
        caret.at_row_end = event == .end;
        return if (event == .home) start else start + rows[i].len;
    }
    const dest = switch (event) {
        .up => if (i == 0) return pos else i - 1,
        .down => if (i + 1 == rows.len) return pos else i + 1,
        else => unreachable,
    };
    const col = caret.preferred_column orelse grid.width(text[start..pos], layout.method);
    caret.preferred_column = col;
    const result = rowOffset(text, rows[dest]) + byteAtColumn(rows[dest], col, layout.method);
    caret.at_row_end = result == rowOffset(text, rows[dest]) + rows[dest].len;
    return result;
}

/// Internal only. Both cells of a wide grapheme map to its leading byte.
pub fn byteAtColumn(row: []const u8, column: usize, method: grid.WidthMethod) usize {
    var col = column;
    var result: usize = 0;
    var it = vx.unicode.graphemeIterator(row);
    while (it.next()) |g| {
        const bytes = g.bytes(row);
        const n = vx.gwidth.gwidth(bytes, method);
        if (n > col) break;
        result += bytes.len;
        col -= n;
    }
    return result;
}
