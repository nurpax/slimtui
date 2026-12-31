"""Context menus through the public Python API and the hosted terminal."""
import gc

import pytest

from examples.colors import Picker
from slimtui import Context, ContextRequest, Event, Framebuffer, Key, ListRow, _native


def test_context_request_for_an_unselected_row_and_keyboard():
    ctx, fb = Context(), Framebuffer(30, 6)
    requests = []
    rows = [ListRow(i, str(i)) for i in range(3)]

    def draw(ui):
        result = ui.list("rows", ui.content_rect(), rows, 0, header="Rows")
        assert result.selected == 0 and not result.submitted
        if result.context_request:
            requests.append(result.context_request)

    ctx.replay(fb, draw, [Event.right_down(5, 2), Event.right_up(5, 2), Key.shift(Key.f10)])
    assert requests == [ContextRequest(1, (5, 2)), ContextRequest(0, (0, 1))]
    ctx.replay(fb, draw, [Event.right_down(5, 1), Event.right_up(5, 2)])
    assert len(requests) == 2


def test_list_context_shortcut_requires_selection_and_focus():
    ctx, fb = Context(), Framebuffer(30, 6)
    key = Key.shift(Key.f10)
    rows = [ListRow(1, "File")]
    unclaimed = []

    def draw(ui):
        first = ui.list("empty selection", ui.content_rect().take_rows(2), rows)
        second = ui.list("unfocused", ui.content_rect().take_rows(-2), rows, 0)
        assert first.context_request is None and second.context_request is None
        if ui.shortcut(key):
            unclaimed.append(key)

    ctx.replay(fb, draw, [key])
    assert unclaimed == [key]


def test_context_item_navigation_and_outside_click():
    ctx, fb = Context(), Framebuffer(30, 8)
    copies = []

    def draw(ui):
        assert not ui.button("File")
        with ui.popup_context_item(width=14, height=5) as opened:
            if opened:
                if ui.menu_item("Path"):
                    ui.copy_to_clipboard("path")
                ui.separator()
                if ui.menu_item("Line"):
                    ui.copy_to_clipboard("file:1: 猫")

    ctx.replay(fb, draw, [Event.right_down(2, 0), Event.right_up(2, 0)])
    assert fb.cell(2, 0).text == "┌"
    ctx.replay(fb, draw, [Key.down, Key.enter], clipboard=copies.append)
    assert copies == ["file:1: 猫"]
    assert ctx.focused_id() == ctx.get_id("File")
    ctx.replay(fb, draw, [Key.shift(Key.f10), Event.mouse_down(25, 4), Event.mouse_up(25, 4)])
    assert ctx.focused_id() == ctx.get_id("File")
    ctx.replay(fb, draw, [Key.shift(Key.f10), Key.escape])
    assert copies == ["file:1: 猫"]


def test_custom_item_request_and_recovery():
    ctx, fb = Context(), Framebuffer(30, 6)
    clicks, requests = [], []

    def draw(ui):
        item = ui.invisible_button("surface", height=4)
        ui.button("Other")
        if pos := item.right_click():
            clicks.append(pos)
        if anchor := item.context_request():
            requests.append(anchor)

    ctx.replay(fb, draw, [Event.right_down(3, 1), Event.right_up(3, 1), Key.shift(Key.f10)])
    assert clicks == [(3, 1)]
    assert requests == [(3, 1), (0, 0)]
    with pytest.raises(ValueError, match="stop"), ctx.frame(fb):
        ctx.open_popup_at("menu", (3, 1))
        with ctx.popup("menu", width=10, height=3) as opened:
            assert opened
            raise ValueError("stop")
    with ctx.frame(fb):
        assert not ctx.is_popup_open("menu")


def test_headless_clipboard_is_immediate_and_frame_local():
    ctx, fb = Context(), Framebuffer(15, 5)
    copies = []
    with ctx.frame(fb, clipboard=copies.append):
        ctx.copy_to_clipboard("α")
        assert copies == ["α"]
        with pytest.raises(ValueError):
            ctx.copy_to_clipboard("a\0b")
    with pytest.raises(RuntimeError, match="no clipboard"), ctx.frame(fb):
        ctx.copy_to_clipboard("no host")
    with pytest.raises(RuntimeError, match="no active frame"):
        ctx.copy_to_clipboard("outside")

    def fail(_):
        raise OSError("clipboard failed")

    with pytest.raises(OSError, match="clipboard failed"), ctx.frame(fb, clipboard=fail):
        ctx.copy_to_clipboard("failure")
    with ctx.frame(fb, clipboard=copies.append):
        ctx.copy_to_clipboard("β")
    assert copies == ["α", "β"]


def test_live_clipboard_uses_session_and_survives_wrapper_collection():
    session, ctx = _native._Session(), Context()
    session.begin(ctx, 10, 4, 0, b"")
    ctx.copy_to_clipboard("abc")
    session.end(ctx)
    assert session.output().count(b"\x1b]52;c;YWJj\x1b\\") == 1
    session.begin(ctx, 10, 4, 1, b"")
    del session
    gc.collect()
    ctx.copy_to_clipboard("still alive")
    ctx.abort_frame()


def test_color_slider_context_menu():
    ctx, fb, picker = Context(), Framebuffer(60, 12), Picker()
    ctx.replay(fb, picker.draw, [Key.tab, Key.shift(Key.f10), Key.down, Key.enter])
    assert picker.colors[0][0] == 128
