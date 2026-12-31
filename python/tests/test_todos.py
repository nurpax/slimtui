"""Variable-height groups through the installed Python API."""

import pytest

from examples.todos import Todos
from slimtui import Attr, CellStyle, Context, Event, Framebuffer, Key, Span, Text


def click(x, y):
    return [Event.mouse_down(x, y), Event.mouse_up(x, y)]


def test_todos_recover_keyboard_focus_after_resize():
    ctx, fb, app = Context(), Framebuffer(35, 9), Todos()
    ctx.replay(fb, app.draw, [Key.down])
    ctx.replay(Framebuffer(35, 3), app.draw)
    ctx.replay(fb, app.draw)
    ctx.replay(fb, app.draw, [Key.down])
    assert app.selected == 2


def test_wrapping_and_preformatted_lines():
    ctx, fb = Context(), Framebuffer(7, 7)
    with ctx.frame(fb):
        ctx.text_wrapped(Text(Span("ab cd ef", fg=42), " ", Span("猫", fg=51)))
        ctx.text_lines(["123456789", "", Span("last", bold=True)])
        ctx.text_wrapped("x\ny")
        with pytest.raises(TypeError):
            ctx.text_lines("oops")
    assert [fb.row_text(y).rstrip() for y in range(7)] == [
        "ab cd", "ef 猫", "1234567", "", "last", "x", "y",
    ]
    assert fb.cell(0, 1).fg == 42 and fb.cell(3, 1).fg == 51
    assert fb.cell(0, 4).bold


def test_resize_remeasures_group_and_selection_preserves_tags():
    app, ctx = Todos(), Context()
    wide, narrow = Framebuffer(110, 18), Framebuffer(35, 9)
    ctx.replay(wide, app.draw, [Key.down])
    assert "#tui" in wide.row_text(4)
    ctx.replay(narrow, app.draw)
    assert "#tui" in narrow.row_text(6)
    assert narrow.cell(4, 6).fg == 114 and narrow.cell(9, 6).fg == 203
    for y in range(3, 7):
        assert narrow.cell(0, y).bg == 24 and narrow.cell(33, y).bg == 24
    assert not ctx.id_conflicts()


def test_checkbox_does_not_select_and_body_click_targets_wrapped_row():
    app, ctx, fb = Todos(), Context(), Framebuffer(35, 9)
    ctx.replay(fb, app.draw, click(1, 3))
    assert app.todos[1].done and app.selected == 0
    ctx.replay(fb, app.draw, [Key.space])
    assert not app.todos[0].done
    ctx.replay(fb, app.draw, [Event.mouse_down(1, 3), Event.mouse_up(11, 4)])
    assert app.todos[1].done and app.selected == 0
    ctx.replay(fb, app.draw, click(11, 4) + [Key.enter])
    assert app.selected == 1 and app.editing is app.todos[1]
    ctx.replay(fb, app.draw, [Key.escape])
    assert app.editing is None


def test_wheel_keeps_selection_and_keyboard_reveals_next_item():
    app, ctx, fb = Todos(), Context(), Framebuffer(35, 9)
    ctx.replay(fb, app.draw)
    focus = ctx.focused_id()
    ctx.replay(fb, app.draw, [Event.wheel(4, 3, 20)])
    assert "Buy groceries" not in fb.row_text(1)
    assert ctx.focused_id() == focus and app.selected == 0
    copies = []
    ctx.replay(fb, app.draw, [Key.shift(Key.f10), Key.down, Key.down, Key.enter], clipboard=copies.append)
    assert copies == [app.todos[0].title]
    ctx.replay(fb, app.draw, [Key.down])
    assert app.selected == 1 and "Investigate" in fb.row_text(1)


def test_row_menu_and_editing_target_unselected_item():
    app, ctx, fb = Todos(), Context(), Framebuffer(35, 9)
    ctx.replay(fb, app.draw, [Event.right_down(10, 5), Event.right_up(10, 5), Key.enter])
    assert app.selected == 0 and app.editing is app.todos[1]
    ctx.replay(fb, app.draw, [Key.char("!"), Key.enter])
    assert app.editing is None and app.todos[1].title.endswith("!")


def test_entire_list_is_one_tab_stop_and_enter_requires_stable_identity():
    ctx, fb = Context(), Framebuffer(20, 6)
    current = "a"
    activated = []

    def draw(ui):
        with ui.child("items", height=5, focusable=True) as visible:
            assert visible
            for key in (current, "b"):
                with ui.selectable_group(key, selected=key == current) as item:
                    ui.checkbox("##done", False)
                    ui.same_line()
                    ui.text_lines([key, "description"])
                assert item.rect.height == 2
                if item.activated:
                    activated.append(key)
        if ui.button("Stop"):
            activated.append("stop")

    ctx.replay(fb, draw)
    current = "replacement"
    ctx.replay(fb, draw, [Key.enter, Key.tab, Key.enter, Key.shift_tab, Key.enter])
    assert activated == ["stop", "replacement"]


def test_group_scope_recovery_and_preformatted_content():
    ctx, fb = Context(), Framebuffer(12, 4)
    with pytest.raises(ValueError, match="focusable child"), ctx.frame(fb):
        with ctx.selectable_group("bad"):
            pass
    with pytest.raises(RuntimeError), ctx.frame(fb), ctx.child("items", focusable=True):
        with ctx.selectable_group(1):
            raise RuntimeError
    with ctx.frame(fb), ctx.child("items", focusable=True):
        with ctx.list_selection(CellStyle(bg=19), overrides=Attr.bg):
            with ctx.selectable_group(1, selected=True) as item:
                ctx.text_lines(["0123456789abcdef", "", Span("end", fg=112)])
            assert item.rect.height == 3
    assert fb.cell(0, 2).fg == 112 and fb.cell(0, 1).bg == 19


def test_checkbox_secondary_click_uses_row_menu():
    app, ctx, fb = Todos(), Context(), Framebuffer(35, 9)
    copies = []
    ctx.replay(fb, app.draw, [
        Event.right_down(1, 3), Event.right_up(1, 3), Key.down, Key.down, Key.enter,
    ], clipboard=copies.append)
    assert copies == [app.todos[1].title]
    assert not app.todos[1].done and app.selected == 0


def test_tall_row_and_empty_list_keep_one_tab_stop():
    ctx, fb = Context(), Framebuffer(16, 5)
    names = []
    actions = []

    def draw(ui):
        with ui.child("list", height=4, focusable=True) as visible:
            assert visible
            for name in names:
                with ui.selectable_group(name, selected=True) as item:
                    ui.text_lines([f"line {i}" for i in range(10)])
                if item.clicked:
                    actions.append(name)
        if ui.button("Stop"):
            actions.append("stop")

    ctx.replay(fb, draw, [Key.tab, Key.enter, Key.shift_tab])
    names.append("tall")
    ctx.replay(fb, draw)
    ctx.replay(fb, draw, [Event.wheel(4, 2, 3)] + click(6, 3) + [Key.tab, Key.enter])
    assert actions == ["stop", "tall", "stop"]
    assert fb.row_text(0).startswith("line 3")


@pytest.mark.parametrize("label", ["##done", Span("##done", fg=42)])
def test_pressed_checkbox_without_caption_ends_at_bracket(label):
    ctx, fb = Context(), Framebuffer(18, 2)

    def draw(ui):
        ui.checkbox(label, False)
        ui.same_line()
        ui.text("Title")

    ctx.replay(fb, draw, [Event.mouse_down(1, 0)])
    assert fb.row_text(0).startswith("[ ] Title")
    assert all(fb.cell(x, 0).underline for x in range(3))
    assert not fb.cell(3, 0).underline


def test_editor_uses_flat_field_and_block_caret():
    app, ctx, fb = Todos(), Context(), Framebuffer(44, 10)
    ctx.replay(fb, app.draw, [Key.enter])
    assert fb.row_text(3).startswith("│ Buy groceries ")
    assert fb.cell(1, 3).bg == 236
    assert fb.cell(2, 3).bg == 238 and not fb.cell(2, 3).bold
    assert fb.cell(15, 3).bg == 117
    assert fb.cell(16, 3).bg == 238


def test_checkbox_menu_does_not_transfer_to_another_row_on_release():
    ctx, fb = Context(), Framebuffer(24, 5)
    keys = ["first", "second"]
    requests = []

    def draw(ui):
        with ui.child("items", focusable=True):
            for key in keys:
                with ui.selectable_group(key):
                    ui.checkbox("##done", False)
                    ui.same_line()
                    ui.text(key)
                if ui.item_right_click():
                    requests.append(key)

    ctx.replay(fb, draw, [Event.right_down(1, 0)])
    keys.reverse()
    ctx.replay(fb, draw, [Event.right_up(1, 0)])
    assert requests == []


def test_selected_background_preserves_late_focus_paint_and_draw_order():
    ctx, fb = Context(), Framebuffer(25, 6)

    def draw(ui):
        with ui.child("items", focusable=True):
            with ui.list_selection(CellStyle(bg=19), overrides=Attr.bg):
                with ui.selectable_group(42, selected=True):
                    ui.text("Title")
                    ui.input_text("##edit", "xyz", width=8)
                    ui.text_lines(["", "Footer"])
                ui.draw_list().text(20, 1, "!", CellStyle(fg=21, bg=22))

    ctx.replay(fb, draw, [Key.tab])
    assert fb.row_text(1).startswith("xyz")
    assert all(fb.cell(x, 1).bg == ctx.style.input_selection.bg for x in range(3))
    assert fb.cell(3, 1).bg == 238
    assert fb.cell(20, 1).bg == 22
    assert all(fb.cell(24, y).bg == 19 for y in range(4))
    assert fb.row_text(3).startswith("Footer")
