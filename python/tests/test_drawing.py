"""Public custom controls and the lifetime of the borrowed native draw list."""

import gc

import pytest

from examples.colors import PALETTE, Picker
from slimtui import BoxStyle, CellStyle, Color, Context, Event, Framebuffer, Key, Rect, _native


def test_pointer_capture_and_keyboard_activation_are_distinct():
    ctx, fb = Context(), Framebuffer(18, 5)

    def draw(*events):
        with ctx.frame(fb, events):
            ctx.set_cursor_screen_pos(2, 1)
            item = ctx.invisible_button("pick", width=5, height=2)
            assert ctx.cursor_screen_pos() == (0, 3)
        if events:
            draw()
        return item

    first = draw()
    assert first.focused
    down = draw(Event.mouse_down(4, 1))
    assert down.pressed and down.held and down.hovered and not down.dragged
    drag = draw(Event.mouse_drag(0, 4))
    assert drag.dragged and drag.held and not drag.hovered and (drag.mouse_x, drag.mouse_y) == (-2, 3)
    release = draw(Event.mouse_up(0, 4))
    assert release.released and not release.clicked and not release.activated
    draw(Event.mouse_down(4, 1))
    click = draw(Event.mouse_up(4, 1))
    assert click.released and click.clicked and not click.activated
    for key in (Key.enter, Key.space):
        item = draw(key)
        assert item.activated and not item.clicked and not item.released
    assert first.rect.width == 5 and not first.activated


def test_toolbar_click_preserves_filter_caret_and_tab_wraps_through_results():
    ctx, fb = Context(), Framebuffer(32, 6)
    value = "abc"
    clicks = []
    results = None

    def draw(ui):
        nonlocal value, results
        action = ui.invisible_button("action", width=6, tab_stop=False)
        assert not action.focused and not action.activated
        if action.clicked:
            clicks.append("action")
        value = ui.input_text("Filter", value, select_all_on_focus=False).value
        with ui.child("results", focusable=True):
            results = ui.get_item_id()
            ui.text("Result")

    ctx.replay(fb, draw, [Key.left])
    field = ctx.get_id("Filter")
    assert ctx.focused_id() == field
    ctx.replay(fb, draw, [Event.mouse_down(1, 0), Event.mouse_up(1, 0), Event.text("x")])
    assert clicks == ["action"] and value == "abxc"
    assert ctx.focused_id() == field

    for key in (Key.tab, Key.shift_tab):
        ctx.replay(fb, draw, [key])
        assert results is not None and ctx.focused_id() == results
        ctx.replay(fb, draw, [key])
        assert ctx.focused_id() == field


def test_reserve_sizes_and_advances_without_a_tab_stop():
    ctx, fb = Context(), Framebuffer(18, 5)
    with ctx.frame(fb):
        row = ctx.reserve()
        assert (row.width, row.height) == (18, 1)
        space = ctx.reserve(width=-2, height=2)
        assert (space.width, space.height) == (16, 2)
        assert ctx.cursor_screen_pos() == (0, 3)
        assert ctx.invisible_button("first").focused


@pytest.mark.parametrize("x", [1, 46])
def test_slider_label_and_number_only_focus(x):
    ctx, fb, app = Context(), Framebuffer(48, 12), Picker()
    ctx.replay(fb, app.draw, [Event.mouse_down(x, 4), Event.mouse_up(x, 4)])
    assert app.colors == list(PALETTE)
    ctx.replay(fb, app.draw, [Key.left])
    assert app.colors[0][0] == PALETTE[0][0] - 1
    ctx.replay(fb, app.draw, [Event.mouse_down(x, 4), Event.mouse_drag(25, 4), Event.mouse_up(25, 4)])
    assert app.colors[0][0] == PALETTE[0][0] - 1


def test_held_slider_ignores_resize_and_wheel():
    ctx, fb, app = Context(), Framebuffer(48, 12), Picker()
    ctx.replay(fb, app.draw, [Event.mouse_down(25, 4)])
    red = app.colors[0][0]
    assert red == 124
    ctx.replay(Framebuffer(32, 12), app.draw)
    assert app.colors[0][0] == red
    ctx.replay(fb, app.draw, [Event.wheel(37, 8, 1)])
    assert app.colors[0][0] == red
    ctx.replay(fb, app.draw, [Event.mouse_up(42, 4)])
    assert app.colors[0][0] == 255


def test_drawing_and_child_clip():
    ctx, fb = Context(), Framebuffer(12, 5)
    with ctx.frame(fb):
        draw = ctx.draw_list()
        area = ctx.available_rect()
        draw.fill_rect(area, ".")
        draw.rect(area, BoxStyle.rounded)
        draw.vline(1, 1, 3, BoxStyle.double)
        draw.hline(2, 1, 8, BoxStyle.heavy)
        draw.clear_rect(Rect(2, 2, 8, 1), Color.default)
        with ctx.child("clip", area=Rect(3, 2, 4, 1)) as visible:
            assert visible
            ctx.draw_list().text(2, 2, "abcdef")
        draw.line(Rect(2, 3, 8, 1), 0, "猫", right=True)
        assert ctx.cursor_screen_pos() == (0, 0)
    assert fb.row_text(0) == "╭──────────╮"
    assert fb.row_text(1) == "│║━━━━━━━━.│"
    assert fb.row_text(2) == "│║ bcde   .│"
    assert fb.row_text(3) == "│║      猫.│"


def test_expired_lists_never_access_reused_arena_memory():
    ctx, fb = Context(), Framebuffer(10, 4)
    with ctx.frame(fb):
        old = ctx.draw_list()
    with pytest.raises(RuntimeError, match="expired"):
        old.text(0, 0, "late")
    with pytest.raises(ValueError):
        with ctx.frame(fb):
            aborted = ctx.draw_list()
            raise ValueError
    with ctx.frame(fb):
        for draw in (old, aborted):
            with pytest.raises(RuntimeError, match="expired"):
                draw.text(0, 0, "late")
        ctx.draw_list().text(0, 0, "ok")
    assert fb.row_text(0) == "ok        "
    ctx.begin_frame(fb)
    orphan = ctx.draw_list()
    del ctx
    gc.collect()
    with pytest.raises(RuntimeError, match="expired"):
        orphan.text(0, 0, "late")


@pytest.mark.parametrize("bad", [(-1, 0, 0), (0, 256, 0), (1, 2), 256])
def test_color_channels_are_bytes(bad):
    with pytest.raises(TypeError):
        CellStyle(bg=bad)


def test_hosted_style_and_lifetime():
    session, ctx = _native._Session(), Context()
    session.begin(ctx, 10, 4, 0, b"")
    draw = ctx.draw_list()
    draw.clear_rect(ctx.content_rect(), (9, 17, 200))
    draw.text(0, 0, "X", CellStyle(fg=(24, 67, 205), bold=True, underline=True))
    draw.text(1, 0, "Y", CellStyle(fg=15, bg=Color.default))
    session.end(ctx)
    output = session.output(False)
    assert b"38:2:24:67:205" in output and b"48:2:9:17:200" in output
    assert b"49m" in output
    session.begin(ctx, 10, 4, 1, b"")
    with pytest.raises(RuntimeError, match="expired"):
        draw.clear_rect(ctx.content_rect(), 0)
    session.end(ctx)


def test_picker_switches_theme_without_resetting_focus_or_edits():
    ctx, fb, app = Context(), Framebuffer(64, 12), Picker()
    ctx.replay(fb, app.draw, [Key.tab, Key.home])
    focus = ctx.focused_id()
    ctx.replay(fb, app.draw, [Key.f2])
    assert fb.cell(1, 4).bg == (197, 173, 255)
    assert fb.cell(1, 7).bg == (57, 53, 78)
    assert fb.cell(0, 8).bold and not ctx.style.text.bold
    assert fb.cell(0, 9).bg == (32, 30, 48)
    ctx.replay(fb, app.draw, [Key.f2, Key.right])
    assert fb.cell(0, 9).bg == Color.default
    assert ctx.focused_id() == focus and app.colors[0][0] == 1


@pytest.mark.parametrize("events", [[], [Key.f2]])
def test_picker_only_highlights_the_focused_caption(events):
    ctx, fb, app = Context(), Framebuffer(64, 12), Picker()
    ctx.replay(fb, app.draw, events)
    captions = (0, 4, 5, 6)
    for focused in captions:
        page = fb.cell(0, 9).bg
        for y in captions:
            expected = ctx.style.button_focused.bg if y == focused else page
            assert all(fb.cell(x, y).bg == expected for x in range(9))
        ctx.replay(fb, app.draw, [Key.tab])


def test_picker_recovers_keyboard_focus_after_resize():
    ctx, fb, app = Context(), Framebuffer(40, 10), Picker()
    ctx.replay(fb, app.draw, [Key.tab])
    ctx.replay(Framebuffer(16, 10), app.draw)
    ctx.replay(fb, app.draw)
    ctx.replay(fb, app.draw, [Key.right])
    assert app.selected == 1


def test_picker_edits_selected_swatch_and_drags_outside():
    ctx, fb, app = Context(), Framebuffer(40, 10), Picker()
    ctx.replay(fb, app.draw, [Key.right])
    assert fb.row_text(0).strip() == "Palette"
    assert fb.cell(1, 0).bg == ctx.style.button_focused.bg
    for row in (1, 2):
        assert fb.row_text(row).strip() == "▌   ▐"
    ctx.replay(fb, app.draw, [Key.tab, Key.home])
    for row in (1, 2):
        assert fb.row_text(row)[5:10] == "▌   ▐"
        assert fb.cell(5, row).fg == fb.cell(9, row).fg == 16
        assert fb.cell(5, row).bg == app.colors[1]
    assert fb.cell(1, 0).bg == Color.default
    assert fb.cell(1, 4).bg == ctx.style.button_focused.bg
    assert app.selected == 1 and app.colors[1][0] == 0
    assert fb.row_text(4).endswith("    0")
    ctx.replay(fb, app.draw, [Event.mouse_down(10, 4), Event.mouse_drag(39, 9), Event.mouse_up(39, 9)])
    assert app.colors[1][0] == 255 and app.colors[0] == PALETTE[0]
    assert fb.row_text(8).startswith("#FF")
    ctx.replay(fb, app.draw, ctx.click_widget(ctx.get_id("Reset palette")))
    assert app.colors == list(PALETTE)


def test_draw_clip_follows_scrolled_child_and_restores_on_exception():
    ctx, fb = Context(), Framebuffer(14, 5)
    pane = Rect(3, 1, 7, 2)

    def draw(ui):
        paint = ui.draw_list()
        with ui.child("pane", area=pane, scrollbar_y="never") as visible:
            assert visible
            for i in range(4):
                item = ui.invisible_button(str(i), width=12)
                with paint.clip_rect(item.rect):
                    paint.text(0, item.rect.y, "abc" + str(i) * 10)
            with pytest.raises(ValueError):
                with paint.clip_rect(Rect(0, 3, 1, 1), replace=True):
                    paint.text(0, 3, "XY")
                    raise ValueError
            paint.text(0, 3, "outside")
        paint.text(0, 4, "restored")

    ctx.replay(fb, draw)
    ctx.replay(fb, draw, [Event.wheel(4, 1, 1)])
    assert fb.row_text(0).strip() == ""
    assert fb.row_text(1) == "   1111111    "
    assert fb.row_text(2) == "   2222222    "
    assert fb.row_text(3).strip() == "X"
    assert fb.row_text(4).strip() == "restored"


def test_popup_has_its_own_clip_and_full_clip_stays_on_its_layer():
    ctx, fb = Context(), Framebuffer(16, 5)
    with ctx.frame(fb):
        root = ctx.draw_list()
        with root.clip_rect(Rect(0, 0, 1, 1)):
            ctx.open_popup("modal")
            with ctx.popup_modal("modal", width=8, height=3, border=False, title_bar=False) as visible:
                assert visible
                paint = ctx.draw_list()
                with paint.clip_rect(Rect(0, 1, 6, 1)):
                    paint.text(0, 1, "abcdefghijklmnop")
                with paint.full_clip():
                    paint.text(0, 3, "overlay")
                paint.text(0, 2, "hidden")
            root.text(0, 0, "root")
        root.text(0, 3, "beneath")
    assert fb.row_text(0).strip() == "r"
    assert fb.row_text(1) == "    ef          "
    assert fb.row_text(2) == "    en          "
    assert fb.row_text(3).startswith("overlay")


def test_context_clip_limits_hits_even_inside_full_draw_clip():
    ctx, fb = Context(), Framebuffer(12, 3)
    clicks = []

    def draw(ui):
        with ui.clip_rect(Rect(3, 0, 2, 1)):
            with ui.draw_list().full_clip():
                if ui.button("A"):
                    clicks.append("A")
            with ui.clip_rect(Rect(0, 1, 5, 1), replace=True):
                if ui.button("B"):
                    clicks.append("B")
            with ui.full_clip():
                if ui.button("C"):
                    clicks.append("C")

    ctx.replay(fb, draw)
    assert fb.row_text(0).startswith("[ A ]")
    ctx.replay(fb, draw, [Event.mouse_down(1, 0), Event.mouse_up(1, 0)])
    assert not clicks
    for name in "ABC":
        ctx.replay(fb, draw, ctx.click_widget(ctx.get_id(name)))
    assert clicks == ["A", "B", "C"]


def test_saved_clip_cannot_change_a_later_frame():
    ctx, fb = Context(), Framebuffer(6, 2)
    with ctx.frame(fb):
        scopes = ctx.clip_rect(ctx.content_rect()), ctx.draw_list().full_clip()
    with ctx.frame(fb):
        for scope in scopes:
            with pytest.raises(RuntimeError, match="expired"):
                with scope:
                    pytest.fail("stale clip entered")
        ctx.text("safe")
    assert fb.row_text(0) == "safe  "


@pytest.mark.parametrize("full", [True, False])
def test_clip_around_scrollable_child_keeps_offscreen_tab_targets(full):
    ctx, fb = Context(), Framebuffer(18, 2)

    def draw(ui):
        with ui.full_clip() if full else ui.clip_rect(ui.content_rect()):
            with ui.child("pane", height=2) as visible:
                assert visible
                for i in range(5):
                    ui.button(str(i))

    ctx.replay(fb, draw)
    assert ctx.stats().interactive_items == 5
    ctx.replay(fb, draw, [Key.tab] * 4)
    assert fb.row_text(1).startswith("[ 4 ]")


@pytest.mark.parametrize("paint_only, expected", [(True, 5), (False, 1)])
def test_clip_inside_scrollable_child_limits_tab_targets_only_for_context(paint_only, expected):
    ctx, fb = Context(), Framebuffer(18, 2)
    with ctx.frame(fb):
        with ctx.child("pane", height=2) as visible:
            assert visible
            owner = ctx.draw_list() if paint_only else ctx
            with owner.clip_rect(Rect(0, 0, 18, 1)):
                for i in range(5):
                    ctx.button(str(i))
    assert ctx.stats().interactive_items == expected


@pytest.mark.parametrize("full", [True, False])
def test_modal_hit_testing_stays_inside_the_modal(full):
    ctx, fb = Context(), Framebuffer(24, 7)
    with ctx.frame(fb):
        ctx.open_popup("Modal")
        with ctx.popup_modal("Modal", width=10, height=3) as visible:
            assert visible
            with ctx.full_clip() if full else ctx.clip_rect(Rect(0, 0, 24, 7), replace=True):
                ctx.set_cursor_screen_pos(0, 0)
                ctx.button("Outside")
                outside = ctx.get_item_id()
                ctx.set_cursor_screen_pos(8, 3)
                ctx.button("OK")
                inside = ctx.get_item_id()
    assert fb.row_text(0).startswith("[ Outside ]")
    assert ctx.focused_id() == inside
    with pytest.raises(ValueError, match="clipped"):
        ctx.click_widget(outside)


def test_empty_context_clip_keeps_submitted_shortcuts():
    ctx, fb = Context(), Framebuffer(10, 2)
    actions = []

    def draw(ui):
        with ui.clip_rect(Rect(0, 0, 0, 0)):
            if ui.button("Save", shortcut=Key.ctrl("s")):
                actions.append("save")
            if ui.shortcut(Key.ctrl("q")):
                actions.append("quit")

    ctx.replay(fb, draw, [Key.ctrl("s"), Key.ctrl("q")])
    assert actions == ["save", "quit"]
    assert ctx.stats().interactive_items == 0


def test_apply_style_preserves_syntax_colors_and_clears_explicit_flags():
    from slimtui import Span, Text

    ctx, fb = Context(), Framebuffer(8, 1)
    line = Text(Span("let", fg=99, italic=True), Span(" name", fg=117, bold=True))
    with ctx.frame(fb):
        draw = ctx.draw_list()
        draw.line(ctx.content_rect(), 0, line, CellStyle(bg=22))
        with draw.clip_rect(Rect(1, 0, 6, 1)):
            draw.apply_style(ctx.content_rect(), bg=58, bold=False, underline=True)
        draw.apply_style(Rect(4, 0, 1, 1), fg=(10, 20, 30), bg=Color.default,
                         dim=True, reverse=True, strikethrough=True, underline=False)
    assert fb.row_text(0) == "let name"
    assert fb.cell(0, 0).bg == 22 and fb.cell(7, 0).bold
    assert fb.cell(1, 0).italic and fb.cell(1, 0).fg == 99
    assert fb.cell(5, 0).fg == 117 and fb.cell(5, 0).bg == 58
    assert fb.cell(5, 0).underline and not fb.cell(5, 0).bold
    current = fb.cell(4, 0)
    assert current.fg == (10, 20, 30) and current.bg == Color.default
    assert current.dim and current.reverse and current.strikethrough and not current.underline
    with pytest.raises(RuntimeError):
        draw.apply_style(Rect(0, 0, 1, 1), bold=True)
