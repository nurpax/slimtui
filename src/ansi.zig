// Row-local SGR importer. Runs borrow the input and omit escape sequences.
const std = @import("std");
const grid = @import("grid.zig");
const Attributes = grid.Attributes;

pub const Iterator = struct {
    remaining: []const u8,
    style: Attributes = .{},

    const Run = struct { text: []const u8, style: Attributes };

    pub fn next(self: *Iterator) ?Run {
        var rest = self.remaining;
        while (rest.len > 0) {
            const n = std.mem.findScalar(u8, rest, 0x1b) orelse rest.len;
            if (n != 0) {
                self.remaining = rest[n..];
                return .{ .text = rest[0..n], .style = self.style };
            }
            rest = rest[1..];
            if (rest.len == 0) break;
            const kind = rest[0];
            rest = rest[1..];
            switch (kind) {
                '[' => {
                    var i: usize = 0;
                    while (i < rest.len and rest[i] >= 0x20 and rest[i] <= 0x3f) i += 1;
                    if (i == rest.len) break;
                    if (rest[i] == 'm') self.style = sgr(rest[0..i], self.style) orelse self.style;
                    rest = rest[i + @as(usize, @intFromBool(rest[i] >= 0x40 and rest[i] <= 0x7e)) ..];
                },
                ']', 'P', 'X', '^', '_' => {
                    // OSC may terminate at BEL. All control strings terminate at ST.
                    while (rest.len != 0) {
                        if (std.mem.startsWith(u8, rest, "\x1b\\")) {
                            rest = rest[2..];
                            break;
                        }
                        const c = rest[0];
                        rest = rest[1..];
                        if (kind == ']' and c == 7) break;
                    }
                },
                0x20...0x2f => {
                    while (rest.len != 0 and rest[0] >= 0x20 and rest[0] <= 0x2f) rest = rest[1..];
                    if (rest.len != 0 and rest[0] >= 0x30 and rest[0] <= 0x7e) rest = rest[1..];
                },
                else => {},
            }
        }
        self.remaining = "";
        return null;
    }
};

fn number(bytes: []const u8) ?u8 {
    if (bytes.len == 0) return null;
    var value: u16 = 0;
    for (bytes) |b| {
        if (b < '0' or b > '9') return null;
        value = value * 10 + (b - '0');
        if (value > 255) return null;
    }
    return @intCast(value);
}

// Reject the entire sequence on unknown or malformed parameters.
fn sgr(params: []const u8, current: Attributes) ?Attributes {
    var style = current;
    var it = std.mem.splitScalar(u8, params, ';');
    while (it.next()) |part| {
        const code = if (part.len == 0) 0 else number(part) orelse return null;
        switch (code) {
            0 => style = .{},
            1 => style.bold = true,
            2 => style.dim = true,
            3 => style.italic = true,
            4 => style.underline = true,
            7 => style.reverse = true,
            9 => style.strikethrough = true,
            22 => {
                style.bold = null;
                style.dim = null;
            },
            23 => style.italic = null,
            24 => style.underline = null,
            27 => style.reverse = null,
            29 => style.strikethrough = null,
            30...37 => style.fg = .{ .index = code - 30 },
            40...47 => style.bg = .{ .index = code - 40 },
            90...97 => style.fg = .{ .index = code - 90 + 8 },
            100...107 => style.bg = .{ .index = code - 100 + 8 },
            39 => style.fg = null,
            49 => style.bg = null,
            38, 48 => {
                const color: grid.Color = switch (number(it.next() orelse return null) orelse return null) {
                    5 => .{ .index = number(it.next() orelse return null) orelse return null },
                    2 => blk: {
                        var rgb: [3]u8 = undefined;
                        for (&rgb) |*c| c.* = number(it.next() orelse return null) orelse return null;
                        break :blk .{ .rgb = rgb };
                    },
                    else => return null,
                };
                if (code == 38) style.fg = color else style.bg = color;
            },
            else => return null,
        }
    }
    return style;
}
