const std = @import("std");
const vx = @import("vaxis");
const grid = @import("grid.zig");
const Context = @import("Context.zig");
const Event = Context.Event;
const Key = Context.Key;
const uucode = @import("uucode");
const Allocator = std.mem.Allocator;
const oom = grid.oom;

pub const Result = struct {
    value: []const u8,
    changed: bool,
    submitted: bool,
    /// A failed clipboard write or paste request leaves the selection intact.
    clipboard_error: ?anyerror = null,
};

/// Optional shortcuts shared by single-line and multiline editors.
/// Set a field to null to release that shortcut to the application.
pub const EditBindings = struct {
    copy: ?Key = .ctrl('c'),
    cut: ?Key = .ctrl('x'),
    paste: ?Key = .ctrl('v'),
    word_left: ?Key = .ctrl(.left),
    word_right: ?Key = .ctrl(.right),
    select_word_left: ?Key = .shift(Key.ctrl(.left)),
    select_word_right: ?Key = .shift(Key.ctrl(.right)),
    delete_word_left: ?Key = .ctrl(.backspace),
    delete_word_right: ?Key = .ctrl(.delete),
    line_start: ?Key = .ctrl('a'),
    line_end: ?Key = .ctrl('e'),
    delete_to_start: ?Key = .ctrl('u'),
    delete_to_end: ?Key = .ctrl('k'),

    fn action(self: *const EditBindings, event: Event, multiline: bool) ?Action {
        const key = event.shortcutKey() orelse switch (event) {
            .text, .paste => return .insert,
            else => return null,
        };
        inline for (@typeInfo(EditBindings).@"struct".field_names) |name| {
            if (@field(self, name)) |binding| {
                if (key.canonical() == binding.canonical()) return @field(Action, name);
            }
        }
        if (event == .text) return .insert;
        return switch (key) {
            .left, .right, .home, .end, Key.shift(.left), Key.shift(.right), Key.shift(.home), Key.shift(.end) => .move,
            .up, .down, Key.shift(.up), Key.shift(.down) => if (multiline) .move else null,
            Key.ctrl(.home), Key.ctrl(.end), Key.shift(Key.ctrl(.home)), Key.shift(Key.ctrl(.end)) => if (multiline) .move else null,
            .backspace => .backspace,
            .delete => .delete,
            .enter => .submit,
            Key.shift(.enter), Key.alt(.enter), Key.ctrl('j') => if (multiline) .newline else null,
            else => if (key.printable() != null) .insert else null,
        };
    }

    /// Internal only. Decide ownership before application shortcuts run.
    pub fn handles(self: *const EditBindings, event: Event, multiline: bool) bool {
        return self.action(event, multiline) != null;
    }
};

const Action = enum {
    insert,
    newline,
    submit,
    move,
    backspace,
    delete,
    copy,
    cut,
    paste,
    word_left,
    word_right,
    select_word_left,
    select_word_right,
    delete_word_left,
    delete_word_right,
    line_start,
    line_end,
    delete_to_start,
    delete_to_end,
};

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
    top_row: usize = 0,

    pub fn stored(self: Caret, len: usize) Caret {
        var saved = self;
        if (saved.pos == len) saved.pos = std.math.maxInt(usize);
        return saved;
    }
};

const WordClass = enum { space, word, punctuation };

fn wordClass(bytes: []const u8) WordClass {
    const n = std.unicode.utf8ByteSequenceLength(bytes[0]) catch unreachable;
    const cp = std.unicode.utf8Decode(bytes[0..n]) catch unreachable;
    return switch (uucode.get(.general_category, cp)) {
        .separator_space, .separator_line, .separator_paragraph, .other_control => .space,
        .letter_uppercase,
        .letter_lowercase,
        .letter_titlecase,
        .letter_modifier,
        .letter_other,
        .mark_nonspacing,
        .mark_spacing_combining,
        .mark_enclosing,
        .number_decimal_digit,
        .number_letter,
        .number_other,
        .punctuation_connector,
        => .word,
        else => .punctuation,
    };
}

// Movement and deletion skip adjacent whitespace and one run of word or punctuation graphemes.
fn wordLeft(text: []const u8) usize {
    var it = vx.unicode.graphemeIterator(text);
    var last: WordClass = .space;
    var start: usize = 0;
    while (it.next()) |g| {
        const class = wordClass(g.bytes(text));
        if (class != .space and class != last) start = g.start;
        last = class;
    }
    return start;
}

fn wordRight(text: []const u8) usize {
    var it = vx.unicode.graphemeIterator(text);
    var last: WordClass = .space;
    while (it.next()) |g| {
        const class = wordClass(g.bytes(text));
        if (last != .space and class != last) return g.start;
        last = class;
    }
    return text.len;
}

fn lineStart(text: []const u8, pos: usize) usize {
    return if (std.mem.findScalarLast(u8, text[0..pos], '\n')) |i| i + 1 else 0;
}

fn lineEnd(text: []const u8, pos: usize) usize {
    return pos + (std.mem.findScalar(u8, text[pos..], '\n') orelse (text.len - pos));
}

/// Internal only.
pub fn edit(ctx: *Context, value: []const u8, caret: *Caret, events: []const Event, limit: ?usize, layout: ?Layout) Result {
    const arena = ctx.scratch.allocator();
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
    caret.pos = boundary(text.items, caret.pos);
    if (layout != null) caret.select_on_focus = false;
    if (caret.anchor) |anchor| caret.anchor = boundary(text.items, anchor);
    if (caret.anchor == caret.pos) caret.anchor = null;
    var submitted = false;
    var clipboard_error: ?anyerror = null;
    for (events) |event| {
        const action = ctx.frame_edit_bindings.action(event, layout != null) orelse continue;
        const pos = caret.pos;
        const anchor = caret.anchor orelse pos;
        var start = @min(anchor, pos);
        var end = @max(anchor, pos);
        var buf: [4]u8 = undefined;
        var bytes: []const u8 = "";
        switch (action) {
            .submit => {
                submitted = true;
                continue;
            },
            .move, .word_left, .word_right, .select_word_left, .select_word_right => {
                moveCaret(arena, text.items, caret, layout, action, event.shortcutKey().?);
                continue;
            },
            .line_start, .line_end => {
                caret.pos = if (action == .line_start) lineStart(text.items, pos) else lineEnd(text.items, pos);
                caret.at_row_end = action == .line_end;
                caret.preferred_column = null;
                caret.anchor = null;
                continue;
            },
            .paste => {
                const host = ctx.clipboard orelse continue;
                const request = host.request_paste orelse continue;
                request(host.host) catch |err| {
                    clipboard_error = err;
                };
                continue;
            },
            .copy, .cut => {
                if (start == end) continue;
                ctx.copyToClipboard(text.items[start..end]) catch |err| {
                    clipboard_error = err;
                    continue;
                };
                if (action == .copy) continue;
            },
            .newline => bytes = "\n",
            .insert => {
                bytes = switch (event) {
                    .text => |s| grid.copyText(arena, s),
                    .paste => |s| if (layout != null) multilineText(arena, s) else blk: {
                        var paste: std.ArrayList(u8) = .empty;
                        appendNormalized(arena, &paste, std.mem.trimEnd(u8, s, "\r\n"), ' ') catch oom();
                        break :blk paste.items;
                    },
                    .key => |key| buf[0 .. std.unicode.utf8Encode(key.printable().?, &buf) catch unreachable],
                    else => unreachable,
                };
                if (bytes.len == 0) continue;
            },
            else => if (start == end) {
                switch (action) {
                    .backspace => start = previous(text.items, pos),
                    .delete => end = boundary(text.items, pos + 1),
                    .delete_word_left => start = wordLeft(text.items[0..pos]),
                    .delete_word_right => end = pos + wordRight(text.items[pos..]),
                    .delete_to_start => start = lineStart(text.items, pos),
                    .delete_to_end => end = lineEnd(text.items, pos),
                    else => unreachable,
                }
                if (start == end) continue;
            },
        }
        const removed = end - start;
        if (limit) |max| if (bytes.len > max -| (text.items.len - removed)) continue;
        text.replaceRange(arena, start, removed, bytes) catch oom();
        caret.* = .{ .pos = boundary(text.items, start + bytes.len), .top_row = caret.top_row };
    }
    return .{
        .value = text.items,
        .changed = !std.mem.eql(u8, value, text.items),
        .submitted = submitted,
        .clipboard_error = clipboard_error,
    };
}

fn moveCaret(arena: Allocator, text: []const u8, caret: *Caret, layout: ?Layout, action: Action, key: Key) void {
    const base: Key = switch (action) {
        .move => key.base(),
        .word_left, .select_word_left => .left,
        .word_right, .select_word_right => .right,
        else => unreachable,
    };
    const extend = if (action == .move) key.modifiers().shift else action == .select_word_left or action == .select_word_right;
    const pos = caret.pos;
    const anchor = caret.anchor orelse pos;
    if (base != .up and base != .down) caret.preferred_column = null;
    const row_move = switch (base) {
        .up, .down => true,
        .home, .end => !key.modifiers().ctrl,
        else => false,
    };
    if (layout != null and row_move) {
        caret.pos = moveInRows(arena, text, caret, layout.?, base);
    } else {
        caret.at_row_end = false;
        if (!extend and anchor != pos and (base == .left or base == .right)) {
            caret.pos = if (base == .left) @min(pos, anchor) else @max(pos, anchor);
            caret.anchor = null;
            return;
        }
        caret.pos = switch (base) {
            .home => 0,
            .end => text.len,
            .left => if (action == .move) previous(text, pos) else wordLeft(text[0..pos]),
            .right => if (action == .move) boundary(text, pos + 1) else pos + wordRight(text[pos..]),
            else => unreachable,
        };
    }
    caret.anchor = if (extend and anchor != caret.pos) anchor else null;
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

fn moveInRows(arena: Allocator, text: []const u8, caret: *Caret, layout: Layout, event: Key) usize {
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
