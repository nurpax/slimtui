"""Immediate-mode controls backed by the Zig core."""

import asyncio
from collections.abc import Callable, Generator, Iterator, Sequence
from contextlib import contextmanager
from dataclasses import dataclass
from typing import Literal, NamedTuple, Self

from . import _native
from ._style import Attr, ColorValue, Style
from ._native import (
    BoxStyle, Cell, CellStyle, Color, Cond, DrawList, Event, Framebuffer, IdConflict,
    Interaction, Item, ListRow, Rect, ScopeError, Shortcut, Span, Stats, Text, Viewport,
)


__all__ = [
    "alternate_screen",
    "Attr",
    "ContextRequest",
    "BoxStyle",
    "Cell",
    "CellStyle",
    "Color",
    "DrawList",
    "Interaction",
    "Item",
    "CheckboxResult",
    "Cond",
    "Context",
    "Event",
    "Framebuffer",
    "IdConflict",
    "InputTextResult",
    "Key",
    "ListResult",
    "ListRow",
    "Rect",
    "ScopeError",
    "SelectableResult",
    "Shortcut",
    "Span",
    "Stats",
    "Style",
    "Text",
    "TextLike",
    "ColorValue",
    "Viewport",
    "VisibleRows",
]


type TextLike = str | Span | Text


class Key:
    char = staticmethod(_native.char)
    page_up = _native.page_up
    page_down = _native.page_down
    f1 = _native.f1
    f2 = _native.f2
    f3 = _native.f3
    f4 = _native.f4
    f5 = _native.f5
    f6 = _native.f6
    f7 = _native.f7
    f8 = _native.f8
    f9 = _native.f9
    f10 = _native.f10
    f11 = _native.f11
    f12 = _native.f12
    insert = _native.insert
    home = _native.home
    end = _native.end
    backspace = _native.backspace
    delete = _native.delete
    escape = _native.escape
    tab = _native.tab
    shift_tab = _native.shift_tab
    up = _native.up
    down = _native.down
    left = _native.left
    right = _native.right
    enter = _native.enter
    space = _native.space

    @staticmethod
    def ctrl(key: str | Shortcut) -> Shortcut:
        return Key.char(key, ctrl=True) if isinstance(key, str) else key.with_mods(ctrl=True)

    @staticmethod
    def alt(key: str | Shortcut) -> Shortcut:
        return Key.char(key, alt=True) if isinstance(key, str) else key.with_mods(alt=True)

    @staticmethod
    def shift(key: str | Shortcut) -> Shortcut:
        return Key.char(key, shift=True) if isinstance(key, str) else key.with_mods(shift=True)


class CheckboxResult(NamedTuple):
    changed: bool
    value: bool


class InputTextResult(NamedTuple):
    value: str
    changed: bool
    submitted: bool


@dataclass(frozen=True, slots=True)
class ContextRequest:
    index: int
    pos: tuple[int, int]


@dataclass(frozen=True, slots=True)
class ListResult:
    selected: int | None
    submitted: bool
    top: int
    context_request: ContextRequest | None


@dataclass(slots=True)
class SelectableResult:
    """Final bounds and actions are available after leaving the group."""
    rect: Rect
    clicked: bool = False
    activated: bool = False


@dataclass(frozen=True, slots=True)
class VisibleRows:
    """Row indices in [start, stop) and the space left for drawing after the scrollbar."""

    start: int
    stop: int
    area: Rect

    def __iter__(self) -> Iterator[int]:
        return iter(range(self.start, self.stop))

    def __len__(self) -> int:
        return self.stop - self.start

    def __contains__(self, index: object) -> bool:
        return index in range(self.start, self.stop)


@contextmanager
def alternate_screen() -> Iterator[None]:
    """Keep the alternate screen active across runs. Pass alternate_screen=False
    to each run inside the block. The shell screen returns on exit.
    """
    from . import _terminal

    with _terminal.screen_output() as terminal:
        try:
            terminal.write(b"\x1b[?1049h")
            terminal.flush()
            yield
        finally:
            terminal.write(b"\x1b[?1049l")


class Context(_native.Context):
    _redraw: Callable[[], None] | None = None

    def __init__(self) -> None:
        self._style = Style()
        super().__init__(self._style)

    @property
    def style(self) -> Style:
        return self._style

    @style.setter
    def style(self, value: Style) -> None:
        self._style._assign(value)

    def request_redraw(self) -> None:
        """Wake a live runner from any thread. External updates share a refresh."""
        notify = self._redraw
        if notify is not None:
            notify()

    def request_quit(self) -> None:
        """End the runner, including when another UI-loop task asks while idle."""
        super().request_quit()
        self.request_redraw()

    def run(self, draw: Callable[[Self], None], *, alternate_screen: bool = True) -> None:
        """Run on the controlling terminal until quit. Use run_async inside asyncio."""
        try:
            asyncio.get_running_loop()
        except RuntimeError:
            pass
        else:
            raise RuntimeError("an event loop is running, use await ctx.run_async(draw)")
        asyncio.run(self.run_async(draw, alternate_screen=alternate_screen))

    async def run_async(self, draw: Callable[[Self], None], *, alternate_screen: bool = True) -> None:
        """Run a synchronous draw callback on the current asyncio loop.

        Set alternate_screen=False when the caller manages the alternate screen.
        The runner still restores input modes and terminal settings on exit.
        """
        from . import _terminal

        if self._redraw is not None:
            raise RuntimeError("context is already running")
        redraw = _terminal.Redraw()
        self._redraw = redraw.request
        try:
            await _terminal.run(self, lambda: draw(self), redraw, alternate_screen)
        finally:
            redraw.close()
            self._redraw = None

    @property
    def time(self) -> float:
        """Monotonic seconds from the current frame's supplied clock."""
        return self.now_ns / 1_000_000_000

    def wake_at(self, deadline: float) -> None:
        """Request a frame at an absolute time in seconds."""
        self._wake_at_ns(round(deadline * 1_000_000_000))

    def wake_after(self, delay: float) -> None:
        """Request a frame after a delay in seconds. The earliest request wins."""
        self._wake_after_ns(round(delay * 1_000_000_000))

    def replay(
        self, fb: Framebuffer, draw: Callable[[Self], None],
        events: Sequence[Event] = (), *, now_ns: int = 0, clipboard: Callable[[str], None] | None = None,
    ) -> None:
        """Drain input at a fixed time, redrawing without input after each transition."""
        while not self.quit_requested():
            with self.frame(fb, events, now_ns=now_ns, clipboard=clipboard):
                draw(self)
            if not self.frame_pending():
                break
            events = ()

    def set_edit_binding(
        self, action: Literal[
            "copy", "cut", "paste", "word_left", "word_right", "select_word_left", "select_word_right",
            "delete_word_left", "delete_word_right",
            "line_start", "line_end", "delete_to_start", "delete_to_end",
        ], key: Shortcut | None,
    ) -> None:
        """Assign a shortcut in both editors starting next frame. None disables it.

        To use Ctrl+C for Copy in a terminal, set quit_on_ctrl_c to False.
        """
        self._set_edit_binding(action, key)

    @contextmanager
    def popup_context_item(
        self, *, width: int, height: int, border: bool = True,
    ) -> Generator[bool]:
        """Attach to the preceding widget. Right-click or Shift+F10 opens the menu."""
        visible = self._begin_popup_context_item(width, height, border)
        try:
            yield visible
        finally:
            if visible:
                self._end_popup()

    @contextmanager
    def popup(
        self, name: str, *, width: int, height: int, title_bar: bool = False, border: bool = True,
    ) -> Generator[bool]:
        """Submit an ordinary popup. Escape or an outside click dismisses it."""
        visible = self._begin_popup(name, width, height, title_bar, border)
        try:
            yield visible
        finally:
            if visible:
                self._end_popup()

    @contextmanager
    def popup_modal(
        self, name: str, *, area: Rect | None = None, width: int = 0, height: int = 0,
        title_bar: bool = True, border: bool = True,
    ) -> Generator[bool]:
        """Draw an open modal. Guard the body with the yielded flag.

        Pass the outer screen rectangle each frame with area, or use width
        and height. Zero dimensions fill the screen only when area is omitted.
        """
        visible = self._begin_popup_modal(name, area, width, height, title_bar, border)
        try:
            yield visible
        finally:
            if visible:
                self._end_popup()

    @contextmanager
    def child(
        self, name: str, *, area: Rect | None = None, width: int = 0, height: int = 0,
        border: bool = False, focusable: bool = False, scroll_x: bool = False,
        scroll_y: bool = True, scrollbar_x: Literal["auto", "always", "never"] = "auto",
        scrollbar_y: Literal["auto", "always", "never"] = "auto",
    ) -> Generator[bool]:
        """Enter a clipped child. Guard the body with the yielded visibility flag."""
        visible = self._begin_child(name, area, width, height, border, focusable,
                                    scroll_x, scroll_y, scrollbar_x, scrollbar_y)
        try:
            yield visible
        finally:
            if visible:
                self._end_child()

    def text_lines(self, lines: Sequence[TextLike]) -> None:
        """Emit prewrapped lines, including blank lines, at the same indentation."""
        if isinstance(lines, str):
            raise TypeError("expected a sequence of lines, not a string")
        x, y = self.cursor_screen_pos()
        for i, line in enumerate(lines):
            self.set_cursor_screen_pos(x, y + i)
            self.text(line)

    @contextmanager
    def selectable_group(
        self, id: str | int, *, selected: bool = False, reveal: bool = False,
    ) -> Generator[SelectableResult]:
        """Measure one row inside a focusable child. Check actions after the block."""
        item = SelectableResult(Rect(0, 0, 0, 0))
        self._begin_selectable_group(id, selected, reveal)
        try:
            yield item
        finally:
            item.rect, item.clicked, item.activated = self._end_selectable_group()

    def viewport(
        self, area: Rect, state: Viewport, count: int, *, keyboard: bool = False, follow: bool = False,
        scrollbar: Literal["auto", "always", "never"] = "never", wheel_area: Rect | None = None,
        to_end: bool = False,
    ) -> VisibleRows:
        """Return visible rows and their drawing area. Wheel input defaults to area.

        Set wheel_area to accept scrolling over a different rectangle. Set to_end
        to jump to the bottom on this draw. Use follow to stay there as rows arrive.
        """
        return VisibleRows(*self._viewport(area, state, count, keyboard, follow, scrollbar, wheel_area, to_end))

    @contextmanager
    def list_selection(
        self, style: CellStyle | None = None, *, overrides: Attr | None = None,
    ) -> Generator[None]:
        """Replace the selected style or its attribute mask for lists in this scope."""
        previous = self.style.list_selected.copy() if style is not None else None
        mask = self.style.list_selected_overrides
        try:
            if style is not None:
                self.style.list_selected = style
            if overrides is not None:
                self.style.list_selected_overrides = overrides
            yield
        finally:
            if previous is not None:
                self.style.list_selected = previous
            if overrides is not None:
                self.style.list_selected_overrides = mask

    def list(
        self, name: str, area: Rect, rows: Sequence[ListRow], selected: int | None = None,
        *, header: str | None = None, empty: str = "", reveal: bool = False,
        navigate_from: int | None = None,
    ) -> ListResult:
        """Shift+F10 requests a menu for the selected row. Pass the filter ID to navigate while typing."""
        index, submitted, top, request = self._list(
            name, area, rows, selected, header, empty, reveal, navigate_from,
        )
        return ListResult(index, submitted, top, ContextRequest(*request) if request else None)

    def input_text(
        self, label: str, value: str, *, id: str | int | None = None, width: int | None = None,
        max_bytes: int | None = None, area: Rect | None = None,
        select_all_on_focus: bool = True, select_all: bool = False,
    ) -> InputTextResult:
        """Fill the first row of area, or use width editing cells at the cursor (default 16).

        Set id to keep identity when the label changes and display the entire label literally.
        Keyboard navigation and explicit focus changes select all by default.
        Click to place the caret. Set select_all for one draw to reselect the value.
        """
        if area is not None and width is not None:
            raise ValueError("specify either area or width")
        return InputTextResult(*self._input_text(
            label, value, 16 if width is None else width, max_bytes, area, select_all_on_focus, select_all, id
        ))

    def input_text_multiline(self, name: str, value: str, area: Rect) -> InputTextResult:
        """Enter submits. Shift+Enter, Alt+Enter or Ctrl+J inserts a newline. Reserve one column for the caret."""
        return InputTextResult(*self._input_text_multiline(name, value, area))

    def checkbox(
        self, label: TextLike, value: bool, *, id: str | int | None = None, shortcut: Shortcut | None = None,
        tab_stop: bool = True,
    ) -> CheckboxResult:
        """Toggle by click, keyboard activation or a shortcut in the current scope.

        Set tab_stop=False to keep clicks and the shortcut without taking keyboard focus.
        """
        return CheckboxResult(*self._checkbox(label, value, id, shortcut, tab_stop))

    @contextmanager
    def frame(
        self, fb: Framebuffer, events: Sequence[Event] = (), *, now_ns: int = 0,
        clipboard: Callable[[str], None] | None = None,
    ) -> Generator[Self]:
        """Draw once. The draw after an input transition queues new events without consuming them.

        Exceptions discard the draw and preserve the previous screen.
        """
        self.begin_frame(fb, events, now_ns, clipboard)
        try:
            yield self
        except BaseException:
            self.abort_frame()
            raise
        else:
            self.end_frame(fb)

    @contextmanager
    def disabled(self, condition: bool = True) -> Generator[None]:
        self.begin_disabled(condition)
        try:
            yield
        finally:
            self.end_disabled()

    @contextmanager
    def id_scope(self, key: str | int) -> Generator[None]:
        self.push_id(key)
        try:
            yield
        finally:
            self.pop_id()
