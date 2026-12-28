const std = @import("std");
const tui = @import("slimtui");
const syntax = @import("syntax");
const Allocator = std.mem.Allocator;

const Theme = @import("Theme.zig");
const Token = Theme.Token;

const Paint = struct {
    tokens: []Token,
    priorities: []i32,

    fn capture(self: *Paint, range: syntax.Range, scope: []const u8, _: u32, _: usize, priority: i32, _: u32, _: *const syntax.Node) error{Stop}!void {
        const name = std.mem.trimStart(u8, scope, "@");
        const scopes = .{
            .{ "comment", .comment },   .{ "string", .string },       .{ "character", .string },
            .{ "keyword", .keyword },   .{ "conditional", .keyword }, .{ "repeat", .keyword },
            .{ "function", .function }, .{ "method", .function },     .{ "type", .type_name },
            .{ "constant", .constant }, .{ "number", .constant },     .{ "boolean", .constant },
            .{ "operator", .operator }, .{ "attribute", .operator },  .{ "builtin", .function },
        };
        const token: Token = inline for (scopes) |pair| {
            if (std.mem.startsWith(u8, name, pair[0])) break pair[1];
        } else return;
        const end = @min(range.end_byte, self.tokens.len);
        if (range.start_byte >= end) return;
        for (range.start_byte..end) |i| {
            if (priority < self.priorities[i]) continue;
            self.priorities[i] = priority;
            self.tokens[i] = token;
        }
    }
};

pub const Source = struct {
    bytes: []const u8 = "",
    starts: []const usize = &.{},
    tokens: []const Token = &.{},
    // The diff and clean source share this line cache. A theme change clears it.
    styled: []?*const tui.Text = &.{},

    pub fn init(gpa: Allocator, arena: Allocator, cache: *syntax.QueryCache, path: []const u8, bytes: []const u8) !Source {
        var starts: std.ArrayList(usize) = .empty;
        if (bytes.len != 0) try starts.append(arena, 0);
        for (bytes, 0..) |b, i| if (b == '\n' and i + 1 < bytes.len) {
            try starts.append(arena, i + 1);
        };
        const styled = try arena.alloc(?*const tui.Text, starts.items.len);
        @memset(styled, null);
        var src = Source{ .bytes = bytes, .starts = starts.items, .styled = styled };
        if (bytes.len == 0 or bytes.len > 1024 * 1024 or !std.unicode.utf8ValidateSlice(bytes)) return src;
        // The parser duplicates the source during refresh_full. Release that copy
        // with the parser instead of keeping it in the snapshot.
        const parser = syntax.create_guess_file_type_static(gpa, bytes, path, cache) catch return src;
        defer parser.destroy();
        parser.refresh_full(bytes) catch return src;
        const tokens = try arena.alloc(Token, bytes.len);
        const priorities = try gpa.alloc(i32, bytes.len);
        defer gpa.free(priorities);
        var paint = Paint{ .tokens = tokens, .priorities = priorities };
        @memset(paint.tokens, .plain);
        @memset(paint.priorities, std.math.minInt(i32));
        try parser.render(&paint, Paint.capture, syntax.SimpleNonRegex(*Paint), null, 0);
        src.tokens = paint.tokens;
        return src;
    }

    pub fn line(self: Source, number: usize) []const u8 {
        if (number == 0 or number > self.starts.len) return "";
        const end = if (number == self.starts.len) self.bytes.len else self.starts[number];
        return std.mem.trimEnd(u8, self.bytes[self.starts[number - 1]..end], "\r\n");
    }

    pub fn styledLine(self: Source, gpa: Allocator, arena: Allocator, number: usize, raw: []const u8, theme: *const Theme) !*const tui.Text {
        // Standalone patches and mismatched context must display the patch bytes.
        if (number == 0 or number > self.styled.len or !std.mem.eql(u8, self.line(number), raw))
            return makeLine(gpa, arena, raw, &.{}, theme);
        const index = number - 1;
        if (self.styled[index]) |cached| return cached;
        const tokens = if (self.tokens.len == 0) &.{} else self.tokens[self.starts[index]..][0..raw.len];
        const text = try makeLine(gpa, arena, raw, tokens, theme);
        self.styled[index] = text;
        return text;
    }
};

// Build temporary spans over source slices. Only the resulting text survives.
// Escape bytes in a file are data, even when followed by a valid SGR sequence.
fn makeLine(gpa: Allocator, arena: Allocator, raw: []const u8, tokens: []const Token, theme: *const Theme) !*const tui.Text {
    var buffer: [2048]u8 = undefined;
    var scratch: std.heap.BufferFirstAllocator = .init(&buffer, gpa);
    const allocator = scratch.allocator();
    var spans: std.ArrayList(tui.Span) = .empty;
    defer spans.deinit(allocator);
    var start: usize = 0;
    while (start < raw.len) {
        const token: Token = if (tokens.len == 0) .plain else tokens[start];
        var end = start + 1;
        const text = switch (raw[start]) {
            0x1b => "␛",
            '\t' => "    ",
            else => blk: {
                while (end < raw.len and raw[end] != 0x1b and raw[end] != '\t' and
                    (tokens.len == 0 or tokens[end] == token)) end += 1;
                break :blk raw[start..end];
            },
        };
        try spans.append(allocator, .{ .text = text, .fg = theme.syntax.get(token) });
        start = end;
    }
    const result = try arena.create(tui.Text);
    result.* = try tui.Text.init(arena, spans.items);
    return result;
}

test "Flow highlights whole blobs for Zig, Python and C while source escapes stay literal" {
    const t = std.testing;
    const cache = try syntax.QueryCache.create(t.io, t.allocator, .{});
    defer cache.deinit();
    var arena_instance: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();
    for ([_][]const u8{ "a.zig", "b.py", "c.c" }, [_][]const u8{ "const i = 12;", "def f(): return 42", "int main() { return 1; }" }) |path, text| {
        const doc: Source = try .init(t.allocator, arena, cache, path, text);
        const row = try doc.styledLine(t.allocator, arena, 1, text, &Theme.dark);
        try t.expectEqualStrings(text, row.bytes);
        try t.expect(row.changes.len > 1);
        try t.expectEqual(row, try doc.styledLine(t.allocator, arena, 1, text, &Theme.dark));
    }
    const empty: Source = .{};
    const literal = try empty.styledLine(t.allocator, arena, 0, "\x1b[2J\tfile", &Theme.dark);
    try t.expectEqualStrings("␛[2J    file", literal.bytes);
}

test "source cache shares matching lines but never styles unrelated patch bytes" {
    const t = std.testing;
    var arena_instance: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_instance.deinit();
    var slots = [_]?*const tui.Text{null};
    const src: Source = .{
        .bytes = "\tfoo",
        .starts = &.{0},
        .tokens = &.{ .plain, .function, .function, .function },
        .styled = &slots,
    };
    const other_view = src;
    const first = try src.styledLine(t.allocator, arena_instance.allocator(), 1, "\tfoo", &Theme.dark);
    try t.expectEqualStrings("    foo", first.bytes);
    try t.expectEqual(117, first.styleAt(1, .{}).fg.index);
    const patch = try src.styledLine(t.allocator, arena_instance.allocator(), 1, "bar", &Theme.dark);
    try t.expectEqualStrings("bar", patch.bytes);
    try t.expect(patch.styleAt(0, .{}).fg == .default);
    try t.expectEqual(first, try other_view.styledLine(t.allocator, arena_instance.allocator(), 1, "\tfoo", &Theme.dark));
}

test "temporary spans spill to the caller's allocator and are released" {
    const t = std.testing;
    var arena_instance: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_instance.deinit();
    const raw: [256]u8 = @splat('x');
    var tokens: [raw.len]Token = undefined;
    for (&tokens, 0..) |*token, i| token.* = if (i % 2 == 0) .function else .string;
    const arena = arena_instance.allocator();
    var failing: t.FailingAllocator = .init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, makeLine(failing.allocator(), arena, &raw, &tokens, &Theme.dark));
    const text = try makeLine(t.allocator, arena, &raw, &tokens, &Theme.dark);
    try t.expectEqualStrings(&raw, text.bytes);
    try t.expectEqual(raw.len, text.changes.len);
}
