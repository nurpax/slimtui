"""Public Python themes against the installed Zig renderer."""

import gc
import weakref

import pytest

from slimtui import Attr, BoxStyle, CellStyle, Color, Context, Framebuffer, Key, ListRow, Rect, Span, Style, _native


def test_theme_assignment_copies_values_and_saved_entries_follow_the_context():
    theme = Style()
    shared = CellStyle(fg=(7, 8, 9), bg=12)
    theme.text = shared
    theme.button = shared
    shared.fg = 4
    first, second = Context(), Context()
    saved = first.style.text
    first.style = second.style = theme
    assert saved.fg == (7, 8, 9)
    saved.fg = 21
    assert theme.text.fg == second.style.text.fg == first.style.button.fg == (7, 8, 9)
    fb = Framebuffer(10, 2)
    with first.frame(fb):
        first.text("one")
        first.style = theme
        first.text("two")
    assert fb.cell(0, 0).fg == 21
    assert fb.cell(0, 1).fg == (7, 8, 9)
    snapshot = first.style.copy()
    first.style = Style()
    assert saved.fg == Color.default and saved.bg is None
    assert snapshot.text.bg == 12


def test_nested_overrides_restore_only_changed_fields_after_exception():
    ctx, fb = Context(), Framebuffer(12, 4)
    text = ctx.style.text
    text.fg = 3
    with ctx.frame(fb):
        ctx.draw_list().clear_rect(ctx.content_rect(), 14)
        with text.override(fg=6, bg=4):
            ctx.text("a")
            with pytest.raises(ValueError), text.override(bg=Color.default, italic=True):
                text.bold = True
                ctx.text("b")
                raise ValueError
            ctx.text("c")
        ctx.text("d")
    assert [fb.cell(0, y).bg for y in range(4)] == [4, Color.default, 4, 14]
    assert [fb.cell(0, y).fg for y in range(4)] == [6, 6, 6, 3]
    assert fb.cell(0, 1).italic and not fb.cell(0, 2).italic
    assert text.bold and fb.cell(0, 3).bold
    with pytest.raises(TypeError), text.override(fg=5, bg=300):
        pass
    assert text.fg == 3 and text.bg is None


def test_late_focus_uses_the_style_at_submission():
    ctx, fb = Context(), Framebuffer(12, 2)
    ctx.style.button = CellStyle(fg=10, italic=True)
    for events in ([], [Key.down]):
        with ctx.frame(fb, events):
            ctx.button("a")
            with ctx.style.button_focused.override(bg=(10, 20, 30), bold=False):
                ctx.button("b")
    assert fb.cell(0, 0).italic and fb.cell(0, 0).fg == 10
    assert fb.cell(0, 1).bg == (10, 20, 30)
    assert not fb.cell(0, 1).bold and not fb.cell(0, 1).italic
    assert ctx.style.button_focused.bg == 4


def test_cached_rows_mask_boxes_and_direct_drawing():
    ctx, fb = Context(), Framebuffer(18, 8)
    rows = [ListRow(1, "plain"), ListRow(2, Span("color", fg=99)), ListRow(3, "explicit", CellStyle())]
    ctx.style.window_box = BoxStyle.double
    ctx.style.divider_box = BoxStyle.heavy
    ctx.style.window_border.fg = 123
    ctx.style.list_selected = CellStyle(fg=1, bg=7)
    ctx.style.list_selected_overrides = Attr.bg
    for fg in (12, 13):
        ctx.style.text.fg = fg
        with ctx.frame(fb):
            ctx.list("list", Rect(0, 0, 18, 3), rows, 1)
            with ctx.child("panel", area=Rect(0, 3, 18, 4), border=True):
                ctx.draw_list().text(1, 4, "custom", ctx.style.text)
        assert fb.cell(2, 0).fg == fb.cell(1, 4).fg == fg
        assert fb.cell(2, 1).fg == 99 and fb.cell(2, 1).bg == 7
        assert fb.cell(2, 2).fg == Color.default
        assert fb.cell(0, 3).text == "╔" and fb.cell(0, 3).fg == 123
        assert ctx.style.divider_box == BoxStyle.heavy


def test_styles_outlive_their_context():
    ctx = Context()
    weak = weakref.ref(ctx)
    theme = ctx.style
    text = theme.text
    del ctx
    gc.collect()
    assert weak() is None
    text.fg = 9
    assert theme.text.fg == 9
    del theme
    gc.collect()
    text.fg = 8
    assert text.fg == 8


def test_native_contexts_track_shared_style_edits_independently():
    theme, fb = Style(), Framebuffer(10, 2)
    contexts = [_native.Context(theme), _native.Context(theme)]
    for fg in (21, 33):
        theme.text.fg = fg
        for ctx in contexts:
            ctx.begin_frame(fb)
            ctx.text("shared")
            ctx.end_frame(fb)
            assert fb.cell(0, 0).fg == fg


def test_list_row_snapshots_a_live_entry_and_override_expires_before_draw():
    ctx, fb = Context(), Framebuffer(12, 3)
    entry = ctx.style.text
    entry.fg = 21
    row = ListRow(1, "saved", entry)
    entry.fg = 33
    with ctx.frame(fb):
        with entry.override(fg=44):
            pass
        ctx.text("current")
        ctx.list("list", Rect(0, 1, 12, 1), [row])
        ctx.draw_list().text(0, 2, "draw", entry)
    assert [fb.cell(2, y).fg for y in range(3)] == [33, 21, 33]


def test_selection_and_caret_have_independent_styles():
    ctx, fb = Context(), Framebuffer(12, 1)
    ctx.style.input_selection = CellStyle(fg=2, bg=3)
    ctx.style.input_caret = CellStyle(fg=4, bg=5)
    with ctx.frame(fb):
        ctx.input_text("##edit", "abc", select_all=True)
    for key, colors in [(Key.home, (4, 5)), (Key.shift(Key.right), (2, 3)), (Key.left, (4, 5))]:
        with ctx.frame(fb, [key]):
            ctx.input_text("##edit", "abc")
        cell = fb.cell(0, 0)
        assert cell.text == "a"
        assert (cell.fg, cell.bg) == colors
