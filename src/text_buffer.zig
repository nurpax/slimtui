/// Caller-owned UTF-8 storage. The length counts initialized bytes and must
/// fit in bytes. Both references are borrowed only during inputTextInto.
pub const TextBufferView = struct {
    bytes: []u8,
    len: *usize,

    pub fn slice(self: TextBufferView) []const u8 {
        return self.bytes[0..self.len.*];
    }

    pub fn set(self: TextBufferView, value: []const u8) error{NoSpaceLeft}!void {
        if (value.len > self.bytes.len) return error.NoSpaceLeft;
        @memmove(self.bytes[0..value.len], value);
        self.len.* = value.len;
    }
};

/// Inline application storage, independent of any UI context. Capacity is in bytes.
pub fn FixedTextBuffer(comptime capacity: usize) type {
    return struct {
        const Self = @This();

        bytes: [capacity]u8 = undefined,
        len: usize = 0,

        pub fn view(self: *Self) TextBufferView {
            return .{ .bytes = &self.bytes, .len = &self.len };
        }

        pub fn slice(self: *const Self) []const u8 {
            return self.bytes[0..self.len];
        }

        pub fn set(self: *Self, value: []const u8) error{NoSpaceLeft}!void {
            try self.view().set(value);
        }

        pub fn clear(self: *Self) void {
            self.len = 0;
        }
    };
}
