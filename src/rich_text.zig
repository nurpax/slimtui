const std = @import("std");
const grid = @import("grid.zig");

/// Omitted attributes inherit from the surrounding style, never the previous span.
pub const Span = struct {
    text: []const u8,
    fg: ?grid.Color = null,
    bg: ?grid.Color = null,
    bold: ?bool = null,
    italic: ?bool = null,
    underline: ?bool = null,
    strikethrough: ?bool = null,
    reverse: ?bool = null,
    dim: ?bool = null,

    fn attributes(span: Span) Attributes {
        var attrs: Attributes = .{};
        inline for (@typeInfo(Attributes).@"struct".field_names) |name| {
            @field(attrs, name) = @field(span, name);
        }
        return attrs;
    }
};

const Attributes = grid.Attributes;

pub const Change = struct { offset: usize, style: grid.CellStyle };
pub const Line = struct {
    bytes: []const u8,
    changes: []const Change,

    pub fn styleAt(self: Line, index: usize, _: grid.CellStyle) grid.CellStyle {
        return self.changes[index].style;
    }
};

/// Immutable, caller-owned styled text.
pub const Text = struct {
    bytes: []const u8,
    changes: []const Run,

    const Run = struct { offset: usize, style: Attributes };

    /// Copy the text and attributes from each span.
    pub fn init(allocator: std.mem.Allocator, spans: []const Span) !Text {
        var size: usize = 0;
        var count: usize = 0;
        for (spans) |span| {
            size += span.text.len;
            if (span.text.len != 0) count += 1;
        }
        var builder: TextBuilder = .empty;
        defer builder.deinit(allocator);
        try builder.bytes.ensureTotalCapacityPrecise(allocator, size);
        try builder.changes.ensureTotalCapacityPrecise(allocator, count);
        for (spans) |span| try builder.append(allocator, span);
        return builder.toOwnedText(allocator);
    }

    /// Parse ANSI SGR escape sequences into styled text.
    pub fn fromAnsi(allocator: std.mem.Allocator, raw: []const u8) !Text {
        var builder: TextBuilder = .empty;
        defer builder.deinit(allocator);
        try builder.setAnsi(allocator, raw);
        return builder.toOwnedText(allocator);
    }

    pub fn deinit(self: *Text, allocator: std.mem.Allocator) void {
        allocator.free(self.bytes);
        allocator.free(self.changes);
        self.* = undefined;
    }

    /// Recover a span for composition without resolving inherited attributes.
    pub fn spanAt(self: Text, index: usize) Span {
        const run = self.changes[index];
        const end = if (index + 1 < self.changes.len) self.changes[index + 1].offset else self.bytes.len;
        var span: Span = .{ .text = self.bytes[run.offset..end] };
        inline for (@typeInfo(Attributes).@"struct".field_names) |name| {
            @field(span, name) = @field(run.style, name);
        }
        return span;
    }

    pub fn styleAt(self: Text, index: usize, base: grid.CellStyle) grid.CellStyle {
        return self.changes[index].style.resolve(base);
    }
};

/// Borrows the builder's storage until its next mutation or deinit.
pub const TextView = struct {
    bytes: []const u8,
    changes: []const Text.Run,
};

/// Reusable storage for styled text. Use the same allocator for every operation.
/// Input slices must not point into this builder's storage. Growth can invalidate them.
pub const TextBuilder = struct {
    bytes: std.ArrayList(u8) = .empty,
    changes: std.ArrayList(Text.Run) = .empty,

    pub const empty: TextBuilder = .{};

    pub fn deinit(self: *TextBuilder, allocator: std.mem.Allocator) void {
        self.bytes.deinit(allocator);
        self.changes.deinit(allocator);
    }

    pub fn clearRetainingCapacity(self: *TextBuilder) void {
        self.bytes.clearRetainingCapacity();
        self.changes.clearRetainingCapacity();
    }

    /// Replace the contents, reusing storage. On allocation failure the builder is empty.
    pub fn setAnsi(self: *TextBuilder, allocator: std.mem.Allocator, raw: []const u8) !void {
        self.clearRetainingCapacity();
        try self.appendAnsi(allocator, raw);
    }

    /// Each ANSI fragment starts with the surrounding drawing style.
    pub fn appendAnsi(self: *TextBuilder, allocator: std.mem.Allocator, raw: []const u8) !void {
        const byte_count = self.bytes.items.len;
        const run_count = self.changes.items.len;
        errdefer {
            self.bytes.shrinkRetainingCapacity(byte_count);
            self.changes.shrinkRetainingCapacity(run_count);
        }
        var it: @import("ansi.zig").Iterator = .{ .remaining = raw };
        while (it.next()) |run| try self.appendRun(allocator, run.text, run.style);
    }

    pub fn append(self: *TextBuilder, allocator: std.mem.Allocator, span: Span) !void {
        try self.appendRun(allocator, span.text, span.attributes());
    }

    fn appendRun(self: *TextBuilder, allocator: std.mem.Allocator, text: []const u8, attrs: Attributes) !void {
        if (text.len == 0) return;
        const changed = if (self.changes.getLastOrNull()) |last| !std.meta.eql(last.style, attrs) else true;
        if (changed) try self.changes.ensureUnusedCapacity(allocator, 1);
        const offset = self.bytes.items.len;
        errdefer self.bytes.shrinkRetainingCapacity(offset);
        try grid.appendText(allocator, &self.bytes, text, "�");
        if (changed) self.changes.appendAssumeCapacity(.{ .offset = offset, .style = attrs });
    }

    pub fn view(self: *const TextBuilder) TextView {
        return .{ .bytes = self.bytes.items, .changes = self.changes.items };
    }

    /// Transfer the contents to the caller and leave the builder empty.
    /// On allocation failure the builder retains its contents.
    pub fn toOwnedText(self: *TextBuilder, allocator: std.mem.Allocator) !Text {
        const bytes = try self.bytes.toOwnedSlice(allocator);
        errdefer self.bytes = std.ArrayList(u8).fromOwnedSlice(bytes);
        return .{ .bytes = bytes, .changes = try self.changes.toOwnedSlice(allocator) };
    }
};

pub fn addStyle(arena: std.mem.Allocator, changes: *std.ArrayList(Change), offset: usize, style: grid.CellStyle) void {
    if (changes.getLastOrNull()) |last| {
        if (std.meta.eql(last.style, style)) return;
    }
    changes.append(arena, .{ .offset = offset, .style = style }) catch grid.oom();
}

/// Borrow the input until the drawing or measurement call returns.
pub const Rich = struct {
    spans: []const Span,

    pub fn resolve(self: Rich, arena: std.mem.Allocator, base: grid.CellStyle) Line {
        var changes: std.ArrayList(Change) = .empty;
        const bytes = self.flatten(arena, .{ .changes = &changes, .base = base });
        return .{ .bytes = bytes, .changes = changes.items };
    }

    pub fn plainText(self: Rich, arena: std.mem.Allocator) []const u8 {
        return self.flatten(arena, null);
    }

    const Styles = struct { changes: *std.ArrayList(Change), base: grid.CellStyle };

    // Measurement needs the combined graphemes but no style runs.
    fn flatten(self: Rich, arena: std.mem.Allocator, styles: ?Styles) []const u8 {
        var bytes: std.ArrayList(u8) = .empty;
        var size: usize = 0;
        for (self.spans) |span| size += span.text.len;
        bytes.ensureTotalCapacity(arena, size) catch grid.oom();
        for (self.spans) |span| {
            if (span.text.len == 0) continue;
            if (styles) |s| addStyle(arena, s.changes, bytes.items.len, span.attributes().resolve(s.base));
            grid.appendText(arena, &bytes, span.text, "�") catch grid.oom();
        }
        return bytes.items;
    }
};

pub fn rich(spans: []const Span) Rich {
    return .{ .spans = spans };
}

pub fn prepare(arena: std.mem.Allocator, value: anytype, base: grid.CellStyle) if (@TypeOf(value) == Text) Text else Line {
    if (@TypeOf(value) == Text) return value;
    if (@TypeOf(value) == Rich) return value.resolve(arena, base);
    return .{ .bytes = grid.copyText(arena, value), .changes = &.{} };
}

// Coerce literals to slices before instantiating the renderer. Otherwise each
// literal length generates another copy of the drawing code in debug builds.
fn Input(comptime T: type) type {
    if (T == TextView) return Text;
    return if (T == Rich or T == Text) T else []const u8;
}

pub inline fn input(value: anytype) Input(@TypeOf(value)) {
    if (@TypeOf(value) == TextView) return .{ .bytes = value.bytes, .changes = value.changes };
    if (@TypeOf(value) == Rich or @TypeOf(value) == Text) return value;
    if (@typeInfo(@TypeOf(value)) != .pointer)
        @compileError("expected a string, tui.rich(&.{ ... }) tui.Text or tui.TextView, got " ++ @typeName(@TypeOf(value)));
    return value;
}
