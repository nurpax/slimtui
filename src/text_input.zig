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
                .home, .end, .left, .right => {
                    pos = switch (key) {
                        .home => 0,
                        .end => text.items.len,
                        .left => previous(text.items, pos),
                        .right => boundary(text.items, pos + 1),
                        else => unreachable,
                    };
                    continue;
                },
                .backspace, .delete => {
                    const start = if (key == .backspace) previous(text.items, pos) else pos;
                    const end = if (key == .backspace) pos else boundary(text.items, pos + 1);
                    text.replaceRange(arena, start, end - start, "") catch oom();
                    pos = boundary(text.items, start);
                    continue;
                },
                else => if (newline(key)) "\n" else buf[0 .. std.unicode.utf8Encode(key.printable().?, &buf) catch unreachable],
            },
            else => unreachable,
        };
        if (limit) |max| if (bytes.len > max -| text.items.len) continue;
        text.insertSlice(arena, pos, bytes) catch oom();
        pos = boundary(text.items, pos + bytes.len);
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
    var col = caret.preferred_column orelse grid.width(text[start..pos], layout.method);
    caret.preferred_column = col;
    var result = rowOffset(text, rows[dest]);
    var it = vx.unicode.graphemeIterator(rows[dest]);
    while (it.next()) |g| {
        const bytes = g.bytes(rows[dest]);
        const n = vx.gwidth.gwidth(bytes, layout.method);
        if (n > col) break;
        result += bytes.len;
        col -= n;
    }
    caret.at_row_end = result == rowOffset(text, rows[dest]) + rows[dest].len;
    return result;
}
