"""Public child layout, clipping and keyboard routing through the installed wheel."""
import pytest

from slimtui import Context, Event, Framebuffer, Key, Rect, Viewport


def test_child_coordinates_and_scope_recovery():
    ctx, fb = Context(), Framebuffer(24, 6)
    with ctx.frame(fb):
        ctx.set_cursor_screen_pos(1, 5)
        with ctx.child("panel", area=Rect(5, 1, 10, 4), border=True) as visible:
            assert visible
            assert ctx.cursor_pos() == (1, 1)
            assert ctx.cursor_screen_pos() == (6, 2)
            assert ctx.window_rect().width == 10
            ctx.set_cursor_pos(2, 1)
            ctx.text("abcdefghijk")
        assert ctx.cursor_screen_pos() == (1, 5)
        with ctx.child("hidden", height=-1) as visible:
            assert not visible
        ctx.text("footer")
    assert fb.row_text(2)[5:16] == "│ abcdefg│ "
    assert fb.row_text(5).startswith("footer")
    with pytest.raises(RuntimeError, match="interrupted"):
        with ctx.frame(fb):
            with ctx.child("panel"):
                raise RuntimeError("interrupted")
    with ctx.frame(fb):
        with pytest.raises(ValueError):
            with ctx.child("bad", area=ctx.content_rect(), height=1):
                pass
        ctx.text("ready")
    assert fb.row_text(0).startswith("ready")


def test_nested_child_focus_and_restoration():
    ctx, fb = Context(), Framebuffer(45, 6)
    active = []

    def draw(ui):
        left, right = ui.split("pair")
        if ui.shortcut(Key.char("1")):
            assert ui.focus_window("left")
        with ui.child("left", area=left) as visible:
            assert visible
            with ui.child("inner") as inner:
                assert inner
                ui.button("A")
                ui.button("B")
                active.append(ui.is_window_focused())
            assert ui.is_window_focused() == active[-1]
        assert ui.is_child_focused("left") == active[-1]
        with ui.child("right", area=right, focusable=True) as visible:
            assert visible
            assert ui.is_window_focused() != active[-1]

    ctx.replay(fb, draw, [Key.tab])
    second = ctx.focused_id()
    ctx.replay(fb, draw, [Key.tab])
    assert not active[-1]
    ctx.replay(fb, draw, [Key.char("1")])
    assert active[-1] and ctx.focused_id() == second


def test_wheel_passes_from_inner_to_outer_at_edge():
    ctx, fb = Context(), Framebuffer(20, 5)

    def draw(ui):
        with ui.child("outer", scrollbar_y="never") as visible:
            assert visible
            ui.text("heading")
            with ui.child("inner", height=3) as inner:
                if inner:
                    for line in "ABCD":
                        ui.text(line)
            ui.text("first")
            ui.text("second")

    ctx.replay(fb, draw)
    assert fb.row_text(1).startswith("A")
    ctx.replay(fb, draw, [Event.wheel(4, 2, 2)])
    assert fb.row_text(1).startswith("B")
    ctx.replay(fb, draw, [Event.wheel(4, 2, 1)])
    assert fb.row_text(0).startswith("B")
    assert fb.row_text(4).startswith("second")
    ctx.replay(fb, draw, [Event.wheel(4, 2, -1)])
    assert fb.row_text(0).startswith("A")


def test_explicit_viewport_has_one_draggable_scrollbar():
    ctx, fb, state = Context(), Framebuffer(16, 5), Viewport()

    def draw(ui):
        with ui.child("preview", focusable=True) as visible:
            assert visible
            rows = ui.viewport(ui.content_rect(), state, 20, scrollbar="auto")
            assert rows.area.width == 15
            for y, row in enumerate(rows):
                ui.line(rows.area, y, str(row))

    ctx.replay(fb, draw)
    assert fb.row_text(0).endswith(" █")
    ctx.replay(fb, draw, [Event.mouse_down(15, 0), Event.mouse_drag(15, 4), Event.mouse_up(15, 4)])
    assert state.top == 15 and fb.row_text(4).startswith("19")


def test_modal_bounds_and_focus_restoration():
    ctx, fb = Context(), Framebuffer(40, 10)

    def draw(ui):
        ui.button("First")
        if ui.button("Second"):
            ui.open_popup("Details")
        with ui.popup_modal("Details", width=16, height=5, title_bar=False) as visible:
            if visible:
                assert ui.window_rect().width == 16
                assert ui.content_rect().height == 3
                if ui.shortcut(Key.escape):
                    ui.close_current_popup()
                ui.button("Inside")

    ctx.replay(fb, draw, [Key.tab])
    second = ctx.focused_id()
    ctx.replay(fb, draw, [Key.enter])
    assert ctx.is_popup_open("Details")
    assert ctx.focused_id() != second
    ctx.replay(fb, draw, [Key.escape])
    assert not ctx.is_popup_open("Details")
    assert ctx.focused_id() == second


def test_shortcut_scope_and_modal_input():
    ctx, fb = Context(), Framebuffer(40, 8)
    with ctx.frame(fb):
        ctx.open_popup("Modal")
        with ctx.popup_modal("Modal") as visible:
            assert visible
            ctx.input_text("Filter", "")

    with ctx.frame(fb, [Key.ctrl("q")]):
        with pytest.raises(ValueError, match="scope"):
            ctx.shortcut(Key.ctrl("q"), scope="invalid")
        assert not ctx.shortcut(Key.ctrl("q"), scope="local")
        assert ctx.shortcut(Key.ctrl("q"), scope="global")
        with ctx.popup_modal("Modal") as visible:
            assert visible
            assert not ctx.shortcut(Key.ctrl("q"))
            ctx.input_text("Filter", "")
