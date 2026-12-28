"""A palette and three RGB sliders built from invisible buttons and a draw list."""

import slimtui
from slimtui import BoxStyle, CellStyle, Key, Style

type RGB = tuple[int, int, int]

RED: RGB = (231, 82, 91)
GREEN: RGB = (91, 207, 135)
BLUE: RGB = (94, 135, 243)

PALETTE: tuple[RGB, ...] = (
    RED, (249, 149, 53), (248, 208, 85), GREEN,
    (64, 193, 212), BLUE, (168, 112, 228), (240, 129, 178),
)
MUTED = CellStyle(fg=245)
EDGE = CellStyle(fg=16)


def dusk() -> Style:
    style = Style()
    style.text = CellStyle(fg=(236, 231, 250), bg=(32, 30, 48))
    style.button = CellStyle(fg=style.text.fg, bg=(57, 53, 78))
    style.button_focused = CellStyle(fg=style.text.bg, bg=(197, 173, 255), bold=True)
    style.button_active = CellStyle(fg=style.text.bg, bg=(255, 191, 147), bold=True)
    style.window_box = BoxStyle.rounded
    style.window_background = style.text
    style.window_border.fg = (197, 173, 255)
    style.list_selected = style.button_focused
    return style


class Picker:
    def __init__(self) -> None:
        self.colors = list(PALETTE)
        self.selected = 0
        self.use_dusk = False
        self.dragging_track = False

    def slider(self, tui: slimtui.Context, label: str, value: int, color: RGB, width: int) -> int:
        item = tui.invisible_button(label, width=width)
        with tui.popup_context_item(width=15, height=5) as opened:
            if opened:
                if tui.menu_item("Minimum"):
                    value = 0
                if tui.menu_item("Midpoint"):
                    value = 128
                if tui.menu_item("Maximum"):
                    value = 255
        caption, rest = item.rect.split_at_column(9)
        track, number = rest.split_at_column(max(0, rest.width - 5))
        last = track.width - 1
        if last < 1:
            return value

        track_x = item.mouse_x - caption.width
        # The whole row takes focus, but only a press on the track starts an edit.
        if item.pressed:
            self.dragging_track = 0 <= track_x <= last
        if self.dragging_track and (item.pressed or item.dragged or item.released):
            x = min(last, max(0, track_x))
            if item.released:
                self.dragging_track = False
            value = round(255 * x / last)
        if item.focused:
            if tui.shortcut(Key.left):
                value = max(0, value - 1)
            if tui.shortcut(Key.right):
                value = min(255, value + 1)
            if tui.shortcut(Key.home):
                value = 0
            if tui.shortcut(Key.end):
                value = 255

        draw = tui.draw_list()
        accent = CellStyle(fg=color, bold=True)
        thumb = round(last * value / 255)
        draw.line(caption, 0, f" {label}", tui.style.button_focused if item.focused else tui.style.text)
        draw.hline(track.x, track.y, track.width, BoxStyle.single, MUTED)
        draw.hline(track.x, track.y, thumb, BoxStyle.heavy, accent)
        draw.text(track.x + thumb, track.y, "●", accent)
        draw.line(number, 0, str(value), accent, right=True)
        return value

    def draw(self, tui: slimtui.Context) -> None:
        if tui.shortcut(Key.ctrl("q"), scope="global") or tui.shortcut(Key.char("q")):
            tui.request_quit()
        if tui.shortcut(Key.f2):
            self.use_dusk = not self.use_dusk
            tui.style = dusk() if self.use_dusk else Style()
        area = tui.available_rect()
        if tui.style.text.bg is not None:
            tui.draw_list().clear_rect(area, tui.style.text.bg)
        if area.width < 24 or area.height < 10:
            tui.text("Resize to 24×10 or larger. q Quit")
            return

        caption = tui.reserve(width=9)
        count = len(self.colors)
        cell_width = min(area.width, 64) // count
        width = count * cell_width
        # A small terminal can hide every control and clear focus.
        # Give the palette focus when it returns.
        if tui.focused_id() is None:
            tui.focus_next_item()
        item = tui.invisible_button("palette", width=width, height=2)
        if item.pressed or item.dragged or item.released:
            x = min(item.rect.width - 1, max(0, item.mouse_x))
            self.selected = x // cell_width
        if item.focused:
            if tui.shortcut(Key.left):
                self.selected = max(0, self.selected - 1)
            if tui.shortcut(Key.right):
                self.selected = min(count - 1, self.selected + 1)

        tui.reserve()
        r, g, b = self.colors[self.selected]
        r = self.slider(tui, "Red", r, RED, width)
        g = self.slider(tui, "Green", g, GREEN, width)
        b = self.slider(tui, "Blue", b, BLUE, width)
        self.colors[self.selected] = (r, g, b)
        if tui.button("Reset palette"):
            self.colors = list(PALETTE)

        # Paint after editing so the selected swatch changes in this frame.
        draw = tui.draw_list()
        draw.line(caption, 0, " Palette", tui.style.button_focused if item.focused else tui.style.text)
        for i, rgb in enumerate(self.colors):
            cell = item.rect.sub_rect(i * cell_width, 0, cell_width, 2)
            draw.clear_rect(cell, rgb)
            if i == self.selected:
                draw.fill_rect(cell.take_columns(1), "▌", EDGE)
                draw.fill_rect(cell.take_columns(-1), "▐", EDGE)

        r, g, b = self.colors[self.selected]
        with tui.style.text.override(bold=True):
            tui.text(f"#{r:02X}{g:02X}{b:02X}")
        draw.line(area.last_row(), 0, " F2 Theme  Tab  ←→ edit  q quit   Right-click slider or Shift+F10", MUTED)


if __name__ == "__main__":
    slimtui.Context().run(Picker().draw)
