const std = @import("std");

/// One stroke. The low 24 bits hold a Unicode scalar or a named key outside
/// Unicode. The high byte holds modifiers. Keep this layout in sync with slimtui.h.
pub const Modifiers = packed struct(u8) {
    shift: bool = false,
    alt: bool = false,
    ctrl: bool = false,
    super: bool = false,
    hyper: bool = false,
    meta: bool = false,
    reserved: u2 = 0,
};

pub const Key = enum(u32) {
    space = ' ',
    enter = 0x110000,
    escape,
    tab,
    backspace,
    delete,
    insert,
    page_up,
    page_down,
    up,
    down,
    home,
    end,
    left,
    right,
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
    _,

    pub fn base(self: Key) Key {
        return @fromBackingInt(@backingInt(self) & 0x00ffffff);
    }

    pub fn modifiers(self: Key) Modifiers {
        const flags: u8 = @intCast(@backingInt(self) >> 24);
        return @bitCast(flags);
    }

    pub fn modified(key: Key, mods: Modifiers) Key {
        const flags: u8 = @bitCast(mods);
        return @fromBackingInt(@backingInt(key) | (@as(u32, flags) << 24));
    }

    pub fn char(c: u21) Key {
        // An invalid scalar must never alias a named key.
        if (c > 0x10ffff or (c >= 0xd800 and c <= 0xdfff)) return @fromBackingInt(0xfffd);
        return @fromBackingInt(@intCast(c));
    }

    // Let .alt('q') and .alt(.up) share the same spelling.
    fn stroke(value: anytype) Key {
        if (@TypeOf(value) == Key or @TypeOf(value) == @TypeOf(.enter)) return value;
        return char(value);
    }

    pub fn ctrl(value: anytype) Key {
        return modified(stroke(value), .{ .ctrl = true });
    }

    pub fn alt(value: anytype) Key {
        return modified(stroke(value), .{ .alt = true });
    }

    pub fn shift(value: anytype) Key {
        return modified(stroke(value), .{ .shift = true });
    }

    /// Legacy terminals report Shift+letter as the uppercase character.
    /// Do not guess keyboard layouts for shifted punctuation.
    pub fn canonical(self: Key) Key {
        const code = @backingInt(self.base());
        if (self.modifiers().shift and code >= 'a' and code <= 'z') {
            var mods = self.modifiers();
            mods.shift = false;
            return modified(char(std.ascii.toUpper(@intCast(code))), mods);
        }
        return self;
    }

    pub fn printable(self: Key) ?u21 {
        const code = @backingInt(self.canonical());
        if (code < 32 or (code >= 127 and code < 160) or code > 0x10ffff or
            (code >= 0xd800 and code <= 0xdfff)) return null;
        return @intCast(code);
    }

    pub fn decode(bits: u32) ?Key {
        const key: Key = @fromBackingInt(bits);
        if (key.modifiers().reserved != 0) return null;
        const code = @backingInt(key.base());
        if (key.base().printable() == null and (code < @backingInt(Key.enter) or code > @backingInt(Key.f12))) return null;
        return key;
    }
};
