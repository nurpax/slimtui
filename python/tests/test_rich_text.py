"""Styled text ownership, cell geometry and widget identity in the installed wheel."""

import pytest

from slimtui import CellStyle, Color, Context, Framebuffer, Key, ListRow, Rect, Span, Text


def test_nested_text_owns_its_parts_and_inherits_each_time():
    title = Text("a", Text(Span("b", bold=False, italic=True), "c"),
                 Span("d", fg=Color.default, bg=(10, 20, 30)))
    fb = Framebuffer(6, 1)
    for fg in (7, 221):
        ctx = Context()
        with ctx.frame(fb):
            assert ctx.text_width(title) == 4
            ctx.line(ctx.content_rect(), 0, title, CellStyle(fg=fg, bg=4, bold=True))
        del ctx
        assert fb.row_text(0) == "abcd  "
        assert fb.cell(0, 0).fg == fb.cell(1, 0).fg == fg
        assert fb.cell(0, 0).bold and not fb.cell(1, 0).bold
        assert fb.cell(1, 0).italic and not fb.cell(2, 0).italic
        assert fb.cell(2, 0).bold and fb.cell(2, 0).bg == 4
        assert fb.cell(3, 0).fg == Color.default
        assert fb.cell(3, 0).bg == (10, 20, 30)


def test_horizontal_offsets_and_alignment_use_display_cells():
    ctx, fb = Context(), Framebuffer(4, 5)
    title = Text("A", Span("猫", fg=11), Span("xyz", underline=True))
    with ctx.frame(fb):
        draw = ctx.draw_list()
        area = ctx.content_rect()
        assert ctx.text_width(title) == 6
        assert ctx.line_from_column(area, 0, title, column=1)
        assert not draw.line_from_column(area, 1, title, column=2)
        ctx.line(area, 2, title, right=True)
        draw.line(area, 3, Span("x", italic=True), right=True)
        assert not ctx.line_from_column(area, 4, "abcdef", column=2)
        del title
    assert fb.row_text(0) == "猫xy"
    assert fb.cell(0, 0).fg == 11
    for row in (1, 2):
        assert fb.row_text(row) == " xyz"
        assert not fb.cell(0, row).underline and fb.cell(1, row).underline
    assert fb.row_text(3) == "   x" and fb.cell(3, 3).italic
    assert fb.row_text(4) == "cdef"


def test_temporary_text_and_grapheme_boundaries():
    ctx, fb = Context(), Framebuffer(5, 3)
    with ctx.frame(fb):
        assert ctx.text_width(Text()) == 0
        assert ctx.text_width(Span("猫")) == 2
        ctx.text(Text(Span("e", fg=42), Span("\u0301", fg=21), "!"))
        ctx.text(Span("ok", dim=True, strikethrough=True))
        ctx.draw_list().text(1, 2, Text("a", Span("b", reverse=True)))
    assert fb.cell(0, 0).text == "é" and fb.cell(0, 0).fg == 42
    assert fb.cell(0, 1).dim and fb.cell(0, 1).strikethrough
    assert fb.cell(2, 2).reverse


def test_styled_controls_and_retained_rows():
    ctx, fb = Context(), Framebuffer(16, 4)
    rows = [ListRow(1, Text("a", Span("b", fg=221, underline=True))), ListRow(2, Span("c", fg=42))]
    for events in ([], [Key.ctrl("s")]):
        with ctx.frame(fb, events):
            label = Text(Span("Save#", italic=True), "#file")
            assert ctx.button(label, shortcut=Key.ctrl("s")) == bool(events)
            assert ctx.get_item_id() == ctx.get_id("Save##file")
            assert not ctx.checkbox(Span("a##b", fg=42), False, id=1).changed
            ctx.list("files", Rect(0, 2, 16, 2), rows, 0)
            del label
        assert fb.row_text(0).rstrip() == "[ Save ]"
        assert fb.cell(2, 0).italic
        assert fb.row_text(1).rstrip() == "[ ] a##b"
        assert fb.cell(4, 1).fg == 42
        assert fb.cell(3, 2).underline and fb.cell(3, 2).fg == 15
        assert fb.cell(2, 3).fg == 42


def test_no_implicit_sequences_or_mutation():
    span = Span("a")
    text = Text(span)
    for value in (span, text):
        with pytest.raises(AttributeError):
            value.fg = 4
    with pytest.raises(TypeError):
        Text([span])
    with pytest.raises(ValueError):
        Span("a\0b")
    with pytest.raises(ValueError):
        Text("a\0b")
    ctx, fb = Context(), Framebuffer(8, 1)
    with pytest.raises(TypeError), ctx.frame(fb):
        ctx.text([span])


def test_standalone_span_survives_reuse_and_row_keeps_its_label():
    span = Span("abc", italic=True)
    fb = Framebuffer(8, 2)
    for fg in (14, 21):
        ctx = Context()
        with ctx.frame(fb):
            assert ctx.text_width(span) == 3
            ctx.line(ctx.content_rect(), 0, span, CellStyle(fg=fg))
        assert fb.cell(0, 0).fg == fg
        del ctx
    row = ListRow(1, span)
    del span
    ctx = Context()
    with ctx.frame(fb):
        ctx.list("files", ctx.content_rect(), [row])
    assert fb.row_text(0).strip() == "abc"
    assert fb.cell(2, 0).italic
    with pytest.raises(TypeError), ctx.frame(fb):
        ctx.text(None)


def test_selected_attributes_replace_and_restore_in_nested_scopes():
    from slimtui import Attr

    ctx, fb = Context(), Framebuffer(16, 5)
    rows = [ListRow("a", Span("X", fg=11, bg=12, italic=True))]

    def render(y):
        ctx.list(str(y), Rect(0, y, 16, 1), rows, 0)

    with ctx.frame(fb):
        with ctx.list_selection(CellStyle(fg=21, bg=22), overrides=Attr.bg):
            render(0)
            with ctx.list_selection(overrides=Attr.fg | Attr.italic):
                render(1)
            with pytest.raises(ValueError), ctx.list_selection(overrides=Attr(0)):
                render(2)
                raise ValueError
            render(3)
        render(4)
    assert [(fb.cell(2, y).fg, fb.cell(2, y).bg) for y in range(5)] == [
        (11, 22), (21, 12), (11, 12), (11, 22), (15, 4),
    ]
    assert fb.cell(2, 0).italic and not fb.cell(2, 1).italic


def test_ansi_resets_inherit_each_draw_and_survive_composition():
    value = Text.from_ansi("\x1b[31;1m猫\x1b[22;39m!\x1b[0m")
    assert value.plain == "猫!"
    title = Text(">", value)
    del value
    assert title.plain == ">猫!"
    ctx, fb = Context(), Framebuffer(4, 2)
    with ctx.frame(fb):
        area = ctx.content_rect()
        for row, bold in enumerate((True, False)):
            assert ctx.line(area, row, title, CellStyle(fg=12 + row, bold=bold)) is None
        assert ctx.text_width(title) == 4
    for row in (0, 1):
        assert fb.cell(1, row).bold and fb.cell(1, row).fg == 1
        assert fb.cell(3, row).fg == 12 + row
        assert fb.cell(3, row).bold == (row == 0)
