"""Keyboard editing through the public Python draw path."""

import pytest

from slimtui import Context, Event, Framebuffer, Key


@pytest.mark.parametrize("multiline", [False, True])
def test_clipboard_selection_and_following_input(multiline):
    ctx, fb = Context(), Framebuffer(20, 4)
    ctx.quit_on_ctrl_c = False
    value = "a猫éz"
    copies = []

    def draw(ui):
        nonlocal value
        assert not ui.shortcut(Key.ctrl("x"))
        assert not ui.shortcut(Key.ctrl("c"))
        if multiline:
            result = ui.input_text_multiline("Edit", value, ui.content_rect())
        else:
            result = ui.input_text("Edit", value)
        value = result.value

    ctx.replay(fb, draw, [
        Key.home, Key.right, Key.shift(Key.right), Key.shift(Key.right),
        Key.ctrl("c"), Key.ctrl("x"), Event.text("!"), Key.ctrl("x"),
    ], clipboard=copies.append)
    assert copies == ["猫é", "猫é"]
    assert value == "a!z"
    assert not ctx.quit_requested()


def test_selection_crosses_soft_wraps_and_newlines():
    ctx, fb = Context(), Framebuffer(5, 4)
    ctx.quit_on_ctrl_c = False
    value = "abcdefgh\n猫z"
    copies = []

    def draw(ui):
        nonlocal value
        value = ui.input_text_multiline("Edit", value, ui.content_rect()).value

    def send(*events):
        ctx.replay(fb, draw, events, clipboard=copies.append)

    send(Key.home, Key.shift(Key.up), Key.shift(Key.up), Key.ctrl("c"))
    assert copies == ["abcdefgh\n"]
    send(Key.shift(Key.down), Key.ctrl("c"))
    assert copies[-1] == "efgh\n"
    send(Key.left, Key.shift(Key.end), Key.ctrl("c"))
    assert copies[-1] == "efgh"
    send(Key.shift(Key.right), Key.shift(Key.right), Key.ctrl("c"))
    assert copies[-1] == "efgh\n猫"
    send(Event.paste("α\r\nβ"))
    assert value == "abcdα\nβz"


@pytest.mark.parametrize("key", [Key.delete, Key.backspace])
def test_multiline_selection_reverses_at_anchor(key):
    ctx, fb = Context(), Framebuffer(16, 3)
    with ctx.frame(fb):
        ctx.input_text_multiline("Edit", "a\n猫é", ctx.content_rect())
    with ctx.frame(fb, [Key.left, Key.shift(Key.left), Key.shift(Key.right), Key.shift(Key.right), key]):
        r = ctx.input_text_multiline("Edit", "a\n猫é", ctx.content_rect())
        assert r.value == "a\n猫" and r.changed


def test_cut_failure_preserves_selection_for_retry():
    ctx, fb = Context(), Framebuffer(20, 2)
    copies = []

    def fail(text):
        assert text == "last"
        raise OSError("clipboard is busy")

    def draw(ui):
        return ui.input_text("Edit", "first last")

    ctx.replay(fb, draw, [Key.home, *([Key.right] * 6), Key.shift(Key.end)])
    with pytest.raises(OSError, match="clipboard is busy"), ctx.frame(fb, [Key.ctrl("x")], clipboard=fail):
        draw(ctx)
    ctx.replay(fb, draw)
    with pytest.raises(RuntimeError, match="no clipboard"), ctx.frame(fb, [Key.ctrl("x")]):
        draw(ctx)
    ctx.replay(fb, draw)
    with ctx.frame(fb, [Key.ctrl("x")], clipboard=copies.append):
        assert draw(ctx).value == "first "
    assert copies == ["last"]


@pytest.mark.parametrize(("value", "keys", "expected"), [
    ("abc  café_猫  ", [Key.ctrl(Key.backspace)], "abc  "),
    ("猫é...rest", [Key.ctrl("a"), Key.ctrl(Key.delete)], "...rest"),
    ("abc!!!", [Key.ctrl(Key.backspace)], "abc"),
    ("abc...def", [Key.ctrl("a"), Key.ctrl(Key.delete), Key.ctrl(Key.delete)], "def"),
    ("  one two", [Key.ctrl("a"), Key.ctrl(Key.delete)], " two"),
    ("a\nb", [Key.home, Key.ctrl(Key.backspace)], "b"),
    ("猫é", [Key.shift(Key.left), Key.ctrl(Key.backspace)], "猫"),
    ("abc", [Key.ctrl(Key.delete), Key.home, Key.ctrl(Key.backspace)], "abc"),
    ("abc", [Key.ctrl("a"), Key.right, Key.ctrl("k")], "a"),
    ("abcdef\nghijkl", [Key.up, Key.up, Key.ctrl("e"), Key.left, Key.ctrl("u")], "f\nghijkl"),
    ("abcdef\nghijkl", [Key.ctrl("a"), Key.right, Key.ctrl("k")], "abcdef\ng"),
])
def test_word_and_line_deletion(value, keys, expected):
    ctx, fb = Context(), Framebuffer(5, 5)
    with ctx.frame(fb):
        ctx.input_text_multiline("Edit", value, ctx.content_rect())
    with ctx.frame(fb, keys):
        assert ctx.input_text_multiline("Edit", value, ctx.content_rect()).value == expected


def test_edit_bindings_are_per_context_and_applied_at_frame_start():
    ctx, fb = Context(), Framebuffer(20, 2)
    with ctx.frame(fb):
        ctx.input_text("Edit", "abcd")
    ctx.set_edit_binding("delete_to_start", Key.ctrl("g"))
    ctx.set_edit_binding("delete_to_end", None)
    with ctx.frame(fb, [Key.ctrl("u")]):
        assert ctx.shortcut(Key.ctrl("u"))
        ctx.input_text("Edit", "abcd")
    with ctx.frame(fb):
        ctx.input_text("Edit", "abcd")
    with ctx.frame(fb, [Key.ctrl("k")]):
        assert ctx.shortcut(Key.ctrl("k"))
        ctx.input_text("Edit", "abcd")
    with ctx.frame(fb):
        ctx.input_text("Edit", "abcd")
    with ctx.frame(fb, [Key.left, Key.ctrl("g")]):
        ctx.set_edit_binding("delete_to_start", None)
        assert not ctx.shortcut(Key.ctrl("g"))
        assert ctx.input_text("Edit", "abcd").value == "d"
    with ctx.frame(fb):
        ctx.input_text("Edit", "d")
    with ctx.frame(fb, [Key.ctrl("g")]):
        assert ctx.shortcut(Key.ctrl("g"))
    other = Context()
    with other.frame(fb):
        other.input_text("Edit", "abcd")
    with other.frame(fb, [Key.ctrl("u")]):
        assert other.input_text("Edit", "abcd").value == ""
    with pytest.raises(ValueError, match="unknown edit action"):
        ctx.set_edit_binding("bogus", Key.ctrl("g"))


def test_clipboard_callback_cannot_end_the_frame_during_an_edit():
    ctx, fb = Context(), Framebuffer(10, 2)
    ctx.replay(fb, lambda ui: ui.input_text("Edit", "text"))
    with pytest.raises(RuntimeError, match="reenter"), ctx.frame(
        fb, [Key.shift(Key.left), Key.ctrl("x")], clipboard=lambda _: ctx.abort_frame()
    ):
        ctx.input_text("Edit", "text")
    with ctx.frame(fb):
        assert ctx.input_text("Edit", "text").value == "text"


@pytest.mark.parametrize("multiline", [False, True])
def test_word_motion_and_selection(multiline):
    ctx, fb = Context(), Framebuffer(6, 4)
    ctx.quit_on_ctrl_c = False
    value = "one  猫é...tail"
    copies = []
    left, right = Key.ctrl(Key.left), Key.ctrl(Key.right)

    def draw(ui):
        nonlocal value
        assert not ui.shortcut(left) and not ui.shortcut(right)
        if multiline:
            value = ui.input_text_multiline("Edit", value, ui.content_rect()).value
        else:
            value = ui.input_text("Edit", value, area=ui.content_rect()).value

    ctx.replay(fb, draw, [
        left, left, Key.shift(left), Key.ctrl("c"),
        right, Key.shift(right), Key.ctrl("c"),
        left, left, left, left, right, Event.text("!"),
    ], clipboard=copies.append)
    assert copies == ["猫é", "..."]
    assert value == "one!  猫é...tail"


def test_rebind_word_motion_and_cross_newline():
    ctx, fb = Context(), Framebuffer(8, 3)
    ctx.set_edit_binding("word_left", Key.alt("b"))
    ctx.set_edit_binding("select_word_right", Key.alt("f"))
    value = "one\ntwo"

    def draw(ui):
        nonlocal value
        value = ui.input_text_multiline("Edit", value, ui.content_rect()).value

    ctx.replay(fb, draw, [Key.alt("b"), Key.alt("b"), Key.ctrl(Key.right), Key.alt("f"), Key.delete])
    assert value == "one"
    with ctx.frame(fb, [Key.ctrl(Key.left)]):
        assert ctx.shortcut(Key.ctrl(Key.left))


def test_disabling_ctrl_v_leaves_terminal_paste_working():
    ctx, fb = Context(), Framebuffer(20, 2)
    with ctx.frame(fb):
        ctx.input_text("Edit", "draft")
    with ctx.frame(fb, [Key.shift(Key.home), Key.ctrl("v")]):
        assert not ctx.shortcut(Key.ctrl("v"))
        assert ctx.input_text("Edit", "draft").value == "draft"
    ctx.set_edit_binding("paste", None)
    with ctx.frame(fb):
        ctx.input_text("Edit", "draft")
    with ctx.frame(fb, [Key.ctrl("v")]):
        assert ctx.shortcut(Key.ctrl("v"))
        ctx.input_text("Edit", "draft")
    with ctx.frame(fb):
        ctx.input_text("Edit", "draft")
    with ctx.frame(fb, [Event.paste("new")]):
        assert ctx.input_text("Edit", "draft").value == "new"


@pytest.mark.parametrize("stroke", [Key.char("x"), Event.text("x")])
def test_printable_edit_binding_keeps_multi_character_text_and_paste_literal(stroke):
    ctx, fb = Context(), Framebuffer(20, 2)
    ctx.set_edit_binding("delete_to_start", Key.char("x"))
    with ctx.frame(fb):
        ctx.input_text_multiline("Edit", "draft", ctx.content_rect())
    with ctx.frame(fb, [stroke, Event.text("xy"), Event.paste("x")]):
        result = ctx.input_text_multiline("Edit", "draft", ctx.content_rect())
        assert result.value == "xyx"


def test_multiline_ctrl_home_end_preserve_selection_anchor_across_rows():
    ctx, fb = Context(), Framebuffer(6, 2)
    ctx.quit_on_ctrl_c = False
    copies = []
    value = "abcdefgh\n猫xyz"
    start, end = Key.ctrl(Key.home), Key.ctrl(Key.end)

    def draw(ui):
        assert not ui.shortcut(start)
        assert not ui.shortcut(end)
        ui.input_text_multiline("Edit", value, ui.content_rect())

    ctx.replay(fb, draw, [
        start, Key.right, Key.shift(end), Key.ctrl("c"),
        Key.shift(start), Key.ctrl("c"), end, Key.ctrl("c"),
    ], clipboard=copies.append)
    assert copies == [value[1:], "a"]


@pytest.mark.parametrize("key", [Key.ctrl(Key.home), Key.ctrl(Key.end)])
def test_single_line_leaves_ctrl_home_end_for_application(key):
    ctx, fb = Context(), Framebuffer(20, 2)
    with ctx.frame(fb):
        ctx.input_text("Edit", "abc")
    with ctx.frame(fb, [key]):
        assert ctx.shortcut(key)
        ctx.input_text("Edit", "abc")
