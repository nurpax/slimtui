const std = @import("std");
const tui = @import("slimtui");
const Theme = @This();

pub const Name = enum { dark, catppuccin };
pub const Token = enum(u8) { plain, comment, string, keyword, function, type_name, constant, operator };

name: Name,
style: tui.Style,
footer: tui.CellStyle,
help_footer: tui.CellStyle = (tui.Style{}).window_title,
match: tui.Attributes,
current_match: tui.Attributes,
inactive: tui.CellStyle,
hunk: tui.CellStyle,
code: tui.Color,
gutter: tui.Color,
context: tui.Color,
addition: tui.Color,
deletion: tui.Color,
folder: tui.Color,
added: tui.Color,
deleted: tui.Color,
modified: tui.Color,
unchanged: tui.Color,
syntax: std.EnumArray(Token, ?tui.Color),

pub fn next(self: *const Theme) *const Theme {
    return switch (self.name) {
        .dark => &catppuccin,
        .catppuccin => &dark,
    };
}

pub fn fileStyle(self: *const Theme, folder: bool, status: u8) tui.CellStyle {
    const fg = if (folder) self.folder else switch (status) {
        'A', '?' => self.added,
        'D' => self.deleted,
        ' ' => self.unchanged,
        else => self.modified,
    };
    return .{ .fg = fg, .bold = folder };
}

fn index(i: u8) tui.Color {
    return .{ .index = i };
}

fn rgb(hex: u24) tui.Color {
    return .{ .rgb = .{ @truncate(hex >> 16), @truncate(hex >> 8), @truncate(hex) } };
}

pub const dark: Theme = .{
    .name = .dark,
    .match = .{ .bg = index(58) },
    .current_match = .{ .fg = index(16), .bg = index(220), .bold = true },
    .style = .{},
    .footer = .{ .bg = index(236), .fg = index(252) },
    .inactive = .{ .fg = index(15), .bg = index(238), .bold = true },
    .hunk = .{ .fg = index(117), .bg = index(24), .bold = true },
    .code = index(252),
    .gutter = index(250),
    .context = rgb(0x1b1b1b),
    .addition = index(22),
    .deletion = index(52),
    .folder = index(14),
    .added = index(10),
    .deleted = index(9),
    .modified = index(11),
    .unchanged = index(7),
    .syntax = .init(.{
        .plain = null,
        .comment = index(109),
        .string = index(150),
        .keyword = index(183),
        .function = index(117),
        .type_name = index(80),
        .constant = index(215),
        .operator = index(222),
    }),
};

// Codex CLI's dark truecolor diff fills and Catppuccin Mocha syntax colors.
// The surrounding panes use the same palette with the terminal background.
const text = rgb(0xcdd6f4);
const muted = rgb(0x9399b2);
const surface = rgb(0x313244);
const blue = rgb(0x89b4fa);
const bar: tui.CellStyle = .{ .fg = blue, .bg = surface, .bold = true };

pub const catppuccin: Theme = .{
    .name = .catppuccin,
    .match = .{ .bg = rgb(0x594624) },
    .current_match = .{ .fg = rgb(0x1e1e2e), .bg = rgb(0xf9e2af), .bold = true },
    .style = .{
        .text = .{ .fg = text },
        .list_header = .{ .fg = muted, .bold = true },
        .list_focused = bar,
        .list_selected = .{ .fg = text, .bg = rgb(0x364766), .bold = true },
        .window_border = .{ .fg = muted, .bg = surface },
        .window_background = .{ .fg = text, .bg = surface },
        .window_title = .{ .fg = rgb(0x1e1e2e), .bg = blue, .bold = true },
        .divider = .{ .fg = rgb(0x585b70) },
        .scrollbar_track = .{ .fg = surface },
        .scrollbar_thumb = .{ .fg = muted },
    },
    .footer = .{ .fg = text, .bg = surface },
    .help_footer = bar,
    .inactive = .{ .fg = text, .bg = surface, .bold = true },
    .hunk = bar,
    .code = text,
    .gutter = muted,
    .context = rgb(0x1e1e1e),
    .addition = rgb(0x213a2b),
    .deletion = rgb(0x4a221d),
    .folder = blue,
    .added = rgb(0xa6e3a1),
    .deleted = rgb(0xf38ba8),
    .modified = rgb(0xf9e2af),
    .unchanged = text,
    .syntax = .init(.{
        .plain = null,
        .comment = rgb(0x7f849c),
        .string = rgb(0xa6e3a1),
        .keyword = rgb(0xcba6f7),
        .function = blue,
        .type_name = rgb(0xf9e2af),
        .constant = rgb(0xfab387),
        .operator = rgb(0x89dceb),
    }),
};
