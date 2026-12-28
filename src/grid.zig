const std = @import("std");
const vx = @import("vaxis");
const Allocator = std.mem.Allocator;

pub const Color = vx.Cell.Color;
pub const Size = struct { width: i32, height: i32 };
/// Only the physical framebuffer is limited by the terminal's 16-bit dimensions.
pub fn winsize(w: i32, h: i32) !vx.Winsize {
    return .{
        .cols = std.math.cast(u16, w) orelse return error.InvalidSize,
        .rows = std.math.cast(u16, h) orelse return error.InvalidSize,
        .x_pixel = 0,
        .y_pixel = 0,
    };
}

/// Positive sizes are exact. Zero fills the available space and negative sizes leave a margin.
pub fn resolveSize(available: i32, requested: i32) i32 {
    return if (requested > 0) requested else @max(0, available +| requested);
}

pub const Point = struct { x: i32, y: i32 };
pub const Rect = struct {
    x: i32,
    y: i32,
    width: i32,
    height: i32,

    /// Nonnegative counts for slice indices and iteration.
    pub fn rows(r: Rect) usize {
        return @intCast(@max(0, r.height));
    }

    pub fn columns(r: Rect) usize {
        return @intCast(@max(0, r.width));
    }

    pub fn insetRows(r: Rect, top: i32, bottom: i32) Rect {
        const skip = std.math.clamp(top, 0, @max(0, r.height));
        return .{ .x = r.x, .y = r.y +| skip, .width = r.width, .height = @max(0, r.height - skip -| @max(0, bottom)) };
    }

    /// Remove columns from each side, stopping at an empty rectangle.
    pub fn insetColumns(r: Rect, left: i32, right: i32) Rect {
        const skip = std.math.clamp(left, 0, @max(0, r.width));
        return .{ .x = r.x +| skip, .y = r.y, .width = @max(0, r.width - skip -| @max(0, right)), .height = r.height };
    }

    /// Clamp negative offsets to zero, then fit the requested size inside the parent.
    pub fn subRect(r: Rect, x: i32, y: i32, w: i32, h: i32) Rect {
        const rest = r.insetColumns(x, 0).insetRows(y, 0);
        return rest.takeColumns(@max(0, w)).takeRows(@max(0, h));
    }

    /// Select from the top for positive counts and the bottom for negative counts.
    pub fn takeRows(r: Rect, count: i32) Rect {
        const height: i32 = @intCast(@min(r.rows(), @abs(count)));
        const y = if (count < 0) r.y +| (r.height - height) else r.y;
        return .{ .x = r.x, .y = y, .width = r.width, .height = height };
    }

    /// Select from the left for positive counts and the right for negative counts.
    pub fn takeColumns(r: Rect, count: i32) Rect {
        const taken: i32 = @intCast(@min(r.columns(), @abs(count)));
        const x = if (count < 0) r.x +| (r.width - taken) else r.x;
        return .{ .x = x, .y = r.y, .width = taken, .height = r.height };
    }

    pub fn lastRow(r: Rect) Rect {
        return r.takeRows(-1);
    }

    /// Divide at a cell offset from the left edge, clamped to this rectangle.
    pub fn splitAtColumn(r: Rect, offset: usize) [2]Rect {
        const left: i32 = @intCast(@min(r.columns(), offset));
        return .{
            .{ .x = r.x, .y = r.y, .width = left, .height = r.height },
            .{ .x = r.x +| left, .y = r.y, .width = @max(0, r.width - left), .height = r.height },
        };
    }

    // Exclusive edges may lie beyond the last representable coordinate.
    fn rightEdge(r: Rect) i64 {
        return @as(i64, r.x) + r.width;
    }

    fn bottomEdge(r: Rect) i64 {
        return @as(i64, r.y) + r.height;
    }

    pub fn intersect(r: Rect, other: Rect) Rect {
        const x = @max(r.x, other.x);
        const y = @max(r.y, other.y);
        return .{
            .x = x,
            .y = y,
            .width = @intCast(@max(0, @min(r.rightEdge(), other.rightEdge()) - x)),
            .height = @intCast(@max(0, @min(r.bottomEdge(), other.bottomEdge()) - y)),
        };
    }

    pub fn contains(r: Rect, p: Point) bool {
        return p.x >= r.x and p.y >= r.y and p.x < r.rightEdge() and p.y < r.bottomEdge();
    }
};

/// Corner order is top left, top right, bottom left, bottom right,
/// followed by the horizontal and vertical strokes. Invalid sets use .single.
/// A style borrows its bytes. Drawing copies them during the call.
pub const BoxStyle = union(enum) {
    single,
    double,
    rounded,
    heavy,
    ascii,
    chars: []const u8,

    pub const Glyphs = struct {
        tl: []const u8,
        tr: []const u8,
        bl: []const u8,
        br: []const u8,
        horizontal: []const u8,
        vertical: []const u8,
    };

    pub fn glyphs(box: BoxStyle, method: WidthMethod) Glyphs {
        const standard = [6][]const u8{ "┌", "┐", "└", "┘", "─", "│" };
        const parts: [6][]const u8 = switch (box) {
            .single => standard,
            .double => .{ "╔", "╗", "╚", "╝", "═", "║" },
            .rounded => .{ "╭", "╮", "╰", "╯", "─", "│" },
            .heavy => .{ "┏", "┓", "┗", "┛", "━", "┃" },
            .ascii => .{ "+", "+", "+", "+", "-", "|" },
            .chars => |bytes| cellGlyphs(6, bytes, method) orelse standard,
        };
        return .{ .tl = parts[0], .tr = parts[1], .bl = parts[2], .br = parts[3], .horizontal = parts[4], .vertical = parts[5] };
    }
};

/// Reject malformed text and control codes before handing it to the grapheme iterator.
pub fn cellGlyphs(comptime count: usize, bytes: []const u8, method: WidthMethod) ?[count][]const u8 {
    const view = std.unicode.Utf8View.init(bytes) catch return null;
    var scalars = view.iterator();
    while (scalars.nextCodepoint()) |c| {
        if (c < 32 or (c >= 127 and c < 160)) return null;
    }
    var result: [count][]const u8 = undefined;
    var it = vx.unicode.graphemeIterator(bytes);
    for (&result) |*part| {
        const g = it.next() orelse return null;
        part.* = g.bytes(bytes);
        if (vx.gwidth.gwidth(part.*, method) != 1) return null;
    }
    return if (it.next() == null) result else null;
}

/// Omitted fields preserve the underlying style. False explicitly disables a flag.
pub const Attributes = struct {
    fg: ?Color = null,
    bg: ?Color = null,
    bold: ?bool = null,
    italic: ?bool = null,
    underline: ?bool = null,
    strikethrough: ?bool = null,
    reverse: ?bool = null,
    dim: ?bool = null,

    pub fn resolve(span: Attributes, base: CellStyle) CellStyle {
        return .{
            .fg = span.fg orelse base.fg,
            .bg = span.bg orelse base.bg,
            .bold = span.bold orelse base.bold,
            .italic = span.italic orelse base.italic,
            .underline = span.underline orelse base.underline,
            .strikethrough = span.strikethrough orelse base.strikethrough,
            .reverse = span.reverse orelse base.reverse,
            .dim = span.dim orelse base.dim,
        };
    }
};

pub const CellStyle = struct {
    fg: Color = .default,
    bg: ?Color = null,
    bold: bool = false,
    italic: bool = false,
    underline: bool = false,
    strikethrough: bool = false,
    reverse: bool = false,
    dim: bool = false,

    fn resolve(s: CellStyle, old_bg: Color) vx.Cell.Style {
        return .{
            .fg = s.fg,
            .bg = s.bg orelse old_bg,
            .bold = s.bold,
            .italic = s.italic,
            .ul_style = if (s.underline) .single else .off,
            .strikethrough = s.strikethrough,
            .reverse = s.reverse,
            .dim = s.dim,
        };
    }
};

pub fn oom() noreturn {
    @panic("tui: out of memory");
}

// Single-line display text. A control byte must never become terminal output.
pub fn copyText(arena: Allocator, raw: []const u8) []const u8 {
    var bytes: std.ArrayList(u8) = .empty;
    bytes.ensureTotalCapacity(arena, raw.len) catch oom();
    appendText(arena, &bytes, raw, "�") catch oom();
    return bytes.items;
}

pub fn appendText(allocator: Allocator, bytes: *std.ArrayList(u8), raw: []const u8, replacement: []const u8) !void {
    var i: usize = 0;
    while (i < raw.len) {
        const n = std.unicode.utf8ByteSequenceLength(raw[i]) catch 0;
        const cp = if (n > 0 and n <= raw.len - i)
            std.unicode.utf8Decode(raw[i..][0..n]) catch null
        else
            null;
        if (cp) |c| {
            const control = c < 32 or (c >= 127 and c < 160);
            try bytes.appendSlice(allocator, if (control) replacement else raw[i..][0..n]);
            i += n;
        } else {
            try bytes.appendSlice(allocator, replacement);
            i += 1;
        }
    }
}

pub const WidthMethod = vx.gwidth.Method;

pub fn width(text: []const u8, method: WidthMethod) usize {
    var it = vx.unicode.graphemeIterator(text);
    var cells: usize = 0;
    while (it.next()) |g| cells +|= vx.gwidth.gwidth(g.bytes(text), method);
    return cells;
}

/// Owns the backing bytes for all non-static graphemes. Cell views last
/// until the next successful draw into this target, resize, or deinit.
pub const Framebuffer = struct {
    screen: vx.Screen,
    screen_allocator: ?Allocator,
    storage: std.heap.ArenaAllocator,

    pub fn init(gpa: Allocator, w: i32, h: i32) !Framebuffer {
        var grid: vx.Screen = try .init(gpa, try winsize(w, h));
        grid.width_method = .unicode;
        return .{ .screen = grid, .screen_allocator = gpa, .storage = .init(gpa) };
    }

    /// Borrow an existing screen. The caller owns the cell array.
    /// Cell contents are invalidated when the framebuffer is destroyed.
    pub fn initBorrowed(gpa: Allocator, screen: vx.Screen) Framebuffer {
        return .{ .screen = screen, .screen_allocator = null, .storage = .init(gpa) };
    }

    pub fn deinit(self: *Framebuffer) void {
        if (self.screen_allocator) |gpa| self.screen.deinit(gpa);
        self.storage.deinit();
    }

    pub fn resize(self: *Framebuffer, w: i32, h: i32) !void {
        const gpa = self.screen_allocator orelse return error.BorrowedScreen;
        const replacement = try init(gpa, w, h);
        self.deinit();
        self.* = replacement;
    }

    pub fn size(self: *const Framebuffer) Size {
        return .{ .width = self.screen.width, .height = self.screen.height };
    }

    /// Continuation cells have an empty grapheme and width zero.
    pub fn cell(self: *const Framebuffer, col: i32, row: i32) ?vx.Cell {
        if (col < 0 or row < 0 or col >= self.screen.width or row >= self.screen.height) return null;
        return self.screen.readCell(@intCast(col), @intCast(row));
    }

    fn rowStart(self: *const Framebuffer, row: i32) usize {
        const y: usize = @intCast(row);
        return y * self.screen.width;
    }

    pub fn rowText(self: *const Framebuffer, gpa: Allocator, row: i32) ![]u8 {
        if (row < 0 or row >= self.screen.height) return error.InvalidRow;
        const start = self.rowStart(row);
        var result: std.ArrayList(u8) = .empty;
        errdefer result.deinit(gpa);
        for (self.screen.buf[start..][0..self.screen.width]) |c|
            try result.appendSlice(gpa, c.char.grapheme);
        return result.toOwnedSlice(gpa);
    }

    pub fn capture(self: *const Framebuffer, gpa: Allocator) !Framebuffer {
        var snapshot = try init(gpa, self.screen.width, self.screen.height);
        errdefer snapshot.deinit();
        snapshot.screen.width_method = self.screen.width_method;
        for (self.screen.buf, snapshot.screen.buf) |src, *dest| {
            dest.* = src;
            dest.char.grapheme = try snapshot.storage.allocator().dupe(u8, src.char.grapheme);
        }
        return snapshot;
    }

    pub fn clear(self: *Framebuffer) void {
        self.screen.clear();
        _ = self.storage.reset(.retain_capacity);
    }

    // Replacing either half of a wide glyph must also erase the other half.
    fn erase(self: *Framebuffer, i: usize) void {
        const cells = self.screen.buf;
        var start = i;
        while (cells[start].char.width == 0) start -= 1;
        const end = start + cells[start].char.width;
        for (cells[start..end]) |*c| c.* = .{ .style = .{ .bg = c.style.bg } };
    }

    /// Only restyle complete glyphs inside the rectangle.
    pub fn applyStyle(self: *Framebuffer, area: Rect, attrs: Attributes) void {
        const r = area.intersect(.{ .x = 0, .y = 0, .width = self.screen.width, .height = self.screen.height });
        if (r.width == 0 or r.height == 0) return;
        const left: usize = @intCast(r.x);
        const top: usize = @intCast(r.y);
        for (top..top + r.rows()) |y| {
            const start = y * self.screen.width + left;
            const cells = self.screen.buf[start..][0..r.columns()];
            var i: usize = 0;
            while (i < cells.len) {
                const glyph_width = cells[i].char.width;
                if (glyph_width == 0) {
                    i += 1;
                    continue;
                }
                if (glyph_width > cells.len - i) break;
                for (cells[i..][0..glyph_width]) |*c| {
                    inline for (.{ "fg", "bg", "bold", "dim", "italic", "strikethrough", "reverse" }) |field| {
                        if (@field(attrs, field)) |value| @field(c.style, field) = value;
                    }
                    if (attrs.underline) |on| c.style.ul_style = if (on) .single else .off;
                }
                i += glyph_width;
            }
        }
    }

    pub fn paint(self: *Framebuffer, pos: Point, text: []const u8, style: CellStyle) void {
        self.paintClipped(pos, text, style, .{ .x = 0, .y = 0, .width = self.screen.width, .height = self.screen.height });
    }

    pub fn paintClipped(self: *Framebuffer, pos: Point, text: []const u8, style: CellStyle, clip: Rect) void {
        if (pos.y < 0 or pos.y >= self.screen.height or pos.y < clip.y or pos.y >= clip.y +| clip.height) return;
        const min_x = @max(0, clip.x);
        const max_x = @min(self.screen.width, clip.x +| clip.width);
        if (max_x <= min_x or pos.x >= max_x) return;
        var x = pos.x;
        const row = self.rowStart(pos.y);
        var it = vx.unicode.graphemeIterator(text);
        // Usually copy the run once. If it exceeds even four UTF-8 bytes
        // per available cell, copy just the visible graphemes instead.
        const arena = self.storage.allocator();
        const columns: usize = @intCast(max_x - @max(min_x, pos.x));
        const copy_run = text.len <= columns *| 4;
        var saved: ?[]const u8 = null;
        while (it.next()) |g| {
            if (x >= max_x) break;
            const w = vx.gwidth.gwidth(g.bytes(text), self.screen.width_method);
            if (w == 0) continue;
            const left = x;
            x += w;
            if (x <= min_x) continue;
            const first_col: usize = @intCast(@max(min_x, left));
            const end_col: usize = @intCast(@min(max_x, x));
            const start = row + first_col;
            const end = row + end_col;
            for (start..end) |i| self.erase(i);
            if (left < min_x or x > max_x or w > std.math.maxInt(u8)) continue;
            const bytes = if (copy_run) blk: {
                if (saved == null) saved = arena.dupe(u8, text) catch oom();
                break :blk g.bytes(saved.?);
            } else arena.dupe(u8, g.bytes(text)) catch oom();
            const resolved = style.resolve(self.screen.buf[start].style.bg);
            self.screen.buf[start] = .{
                .char = .{ .grapheme = bytes, .width = @intCast(w) },
                .style = resolved,
            };
            for (self.screen.buf[start + 1 .. end]) |*c| c.* = .{
                .char = .{ .grapheme = "", .width = 0 },
                .style = resolved,
            };
        }
    }
};
