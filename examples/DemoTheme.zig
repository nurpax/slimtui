// Themes are ordinary application code. Each one builds an independent tui.Style.
const tui = @import("slimtui");
const Theme = @This();

pub const Name = enum {
    Terminal,
    Dusk,
    Paper,

    pub fn next(name: Name) Name {
        return switch (name) {
            .Terminal => .Dusk,
            .Dusk => .Paper,
            .Paper => .Terminal,
        };
    }
};

style: tui.Style,
muted: tui.CellStyle,
surface: tui.CellStyle,

pub fn init(name: Name) Theme {
    const terminal_bar: tui.CellStyle = .{ .fg = .{ .index = 231 }, .bg = .{ .index = 237 } };
    return switch (name) {
        .Terminal => .{
            .style = .{
                .list_header = terminal_bar,
                .window_box = .rounded,
            },
            .muted = .{ .fg = .{ .index = 245 } },
            .surface = terminal_bar,
        },
        .Dusk => fromPalette(.{
            .paper = rgb(0x201e30),
            .ink = rgb(0xece7fa),
            .quiet = rgb(0xaba4c6),
            .surface = rgb(0x39354e),
            .highlight = rgb(0xc5adff),
            .caret = rgb(0xffbf93),
        }, .rounded),
        .Paper => fromPalette(.{
            .paper = rgb(0xfff8e9),
            .ink = rgb(0x302b26),
            .quiet = rgb(0x776551),
            .surface = rgb(0xe8deca),
            .highlight = rgb(0x175e62),
            .caret = rgb(0x9e3f20),
        }, .single),
    };
}

fn rgb(hex: u24) tui.Color {
    return .{ .rgb = .{ @truncate(hex >> 16), @truncate(hex >> 8), @truncate(hex) } };
}

const Palette = struct {
    paper: tui.Color,
    ink: tui.Color,
    quiet: tui.Color,
    surface: tui.Color,
    highlight: tui.Color,
    caret: tui.Color,
};

fn fromPalette(p: Palette, box: tui.BoxStyle) Theme {
    const normal: tui.CellStyle = .{ .fg = p.ink };
    const muted: tui.CellStyle = .{ .fg = p.quiet };
    const bar: tui.CellStyle = .{ .fg = p.ink, .bg = p.surface };
    const selected: tui.CellStyle = .{ .fg = p.paper, .bg = p.highlight, .bold = true };
    const pressed: tui.CellStyle = .{ .fg = p.paper, .bg = p.caret, .bold = true };
    return .{
        .muted = muted,
        .surface = bar,
        .style = .{
            .text = .{ .fg = p.ink, .bg = p.paper },
            .button = bar,
            .button_focused = selected,
            .button_active = pressed,
            .button_disabled = muted,
            .checkbox = normal,
            .checkbox_focused = selected,
            .checkbox_active = pressed,
            .checkbox_disabled = muted,
            .input = bar,
            .input_focused = .{ .fg = p.highlight, .bg = p.surface, .bold = true },
            .input_caret = pressed,
            .input_selection = selected,
            .input_disabled = muted,
            .list_header = bar,
            .list_focused = selected,
            .list_selected = selected,
            .window_box = box,
            .window_border = .{ .fg = p.highlight },
            .window_title = selected,
            .window_background = .{ .fg = p.ink, .bg = p.paper },
            .scrollbar_track = muted,
            .scrollbar_thumb = .{ .fg = p.highlight },
            .divider = .{ .fg = p.quiet },
            .divider_box = box,
        },
    };
}
