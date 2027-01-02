import pytest

from examples.counter import Counter
from slimtui import CheckboxResult, Context, Event, Framebuffer, Key, ScopeError


def test_key_queue_and_results():
    ctx, fb = Context(), Framebuffer(32, 3)
    events = [Key.space, Key.down, Key.enter, Key.enter, Key.right, Key.enter]
    step, value = False, 0
    values = []
    while True:
        with ctx.frame(fb, events, now_ns=len(values)):
            result = ctx.checkbox("Step", step)
            assert isinstance(result, CheckboxResult)
            changed, step = result
            assert changed == result.changed == (len(values) == 1)
            assert step == result.value
            if ctx.button("Add"):
                value += 10 if step else 1
            ctx.same_line()
            if ctx.button("Sub"):
                value -= 10 if step else 1
            ctx.text(str(value))
        values.append(value)
        assert fb.row_text(2) == str(value).ljust(32)
        if not ctx.frame_pending():
            break
        events = []
    assert values == [0, 0, 0, 0, 0, 10, 10, 20, 20, 20, 20, 10, 10]


def test_duplicate_ids_and_mouse_release():
    ctx, fb = Context(), Framebuffer(16, 2)

    def draw(events=(), second="A"):
        with ctx.frame(fb, events):
            return ctx.button("A"), ctx.button(second)

    click = [Event.mouse_down(1, 1), Event.mouse_up(1, 1)]
    assert draw() == (False, False)
    conflict, = ctx.id_conflicts()
    assert conflict.id == ctx.focused_id()
    assert (conflict.first.y, conflict.duplicate.y, conflict.first.width) == (0, 1, 5)
    assert draw([Key.enter]) == (True, False)
    assert draw() == (False, False)
    assert draw(click) == (False, False)
    assert draw() == (False, False)  # Still held
    assert draw() == (False, False)  # Release on duplicate
    assert draw(second="A##other") == (False, False)
    assert ctx.id_conflicts() == []
    assert draw(click, "A##other") == (False, False)
    assert draw(second="A##other") == (False, False)  # Still held
    assert draw(second="A##other") == (False, True)
    assert conflict.duplicate.y == 1


@pytest.mark.parametrize("mistake", ["extra", "unclosed", "mismatched"])
def test_failed_frame_preserves_screen_and_recovers(mistake):
    ctx, fb = Context(), Framebuffer(16, 2)
    with ctx.frame(fb):
        ctx.button("Before")
    old_id = ctx.focused_id()
    with pytest.raises(ScopeError):
        with ctx.frame(fb):
            ctx.text("Bad")
            if mistake == "extra":
                ctx.pop_id()
            else:
                ctx.push_id("file")
                if mistake == "mismatched":
                    ctx.end_disabled()
    assert fb.row_text(0).rstrip() == "[ Before ]"
    assert ctx.focused_id() == old_id
    with ctx.frame(fb, [Key.enter]):
        assert ctx.button("Before")


def test_exception_and_invalid_calls():
    ctx, fb = Context(), Framebuffer(16, 2)
    with pytest.raises(RuntimeError, match="no active"):
        ctx.button("Oops")
    with pytest.raises(ValueError, match="NUL"):
        with ctx.frame(fb):
            ctx.text("discarded")
            ctx.checkbox("a\0b", False)
    assert fb.row_text(0) == " " * 16
    ctx.begin_frame(fb)
    with pytest.raises(RuntimeError, match="already active"):
        ctx.begin_frame(fb)
    ctx.text("ok")
    ctx.end_frame(fb)
    assert fb.row_text(0).rstrip() == "ok"
    with pytest.raises(IndexError):
        fb.row_text(2)


def test_explicit_control_ids_follow_focus_and_keep_literal_labels():
    ctx, fb = Context(), Framebuffer(24, 2)
    with ctx.frame(fb):
        ctx.button("Save##1", id="42")
        button = ctx.get_item_id()
        ctx.checkbox("Flag##2", False, id=42)
        checkbox = ctx.get_item_id()
    assert button != checkbox
    assert not ctx.id_conflicts()
    assert fb.row_text(0).rstrip() == "[ Save##1 ]"
    assert fb.row_text(1).rstrip() == "[ ] Flag##2"

    with ctx.frame(fb, [Key.enter]):
        assert ctx.button("Save changes", id="42")
        assert ctx.get_item_id() == button
        ctx.checkbox("New flag", False, id=42)
        assert ctx.get_item_id() == checkbox

    with ctx.frame(fb):
        ctx.button("Save changes", id="42")
        ctx.checkbox("New flag", False, id=42)
    with ctx.frame(fb, [Key.ctrl("s")]):
        ctx.checkbox("New flag", False, id=42)
        assert ctx.button("Save", id="42", shortcut=Key.ctrl("s"))
        with ctx.id_scope("other"):
            ctx.button("Save", id="42")
            assert ctx.get_item_id() != button


@pytest.mark.parametrize("key", ["query", 0])
@pytest.mark.parametrize("use_area", [True, False])
def test_input_id_keeps_caret_when_label_changes(key, use_area):
    ctx, fb = Context(), Framebuffer(32, 2)
    value = "abc"

    def draw(label):
        nonlocal value
        area = ctx.content_rect() if use_area else None
        value = ctx.input_text(label, value, id=key, area=area, select_all_on_focus=False).value
        assert ctx.get_item_id() == ctx.get_id(key)

    with ctx.frame(fb):
        draw("Find")
    ctx.replay(fb, lambda ui: draw("Find"), [Key.left])
    with ctx.frame(fb, [Event.text("x")]):
        draw("Search##literal")
    assert value == "abxc"
    assert fb.row_text(0).startswith("Search##literal abxc")


@pytest.mark.parametrize("styled", [True, False])
def test_checkbox_shortcut_toggles_once_and_respects_disabled(styled):
    from slimtui import Span

    ctx, fb = Context(), Framebuffer(24, 3)
    key = Key.ctrl("h")
    label = Span("Hidden", bold=True) if styled else "Hidden"
    changes = []
    value = False

    def draw(ui):
        nonlocal value
        ui.button("Other")
        with ui.disabled():
            assert not ui.checkbox("Disabled", False, shortcut=key).changed
        result = ui.checkbox(label, value, id="hidden", shortcut=key)
        if result.changed:
            changes.append(result.value)
        value = result.value
        assert not ui.shortcut(key)

    ctx.replay(fb, draw, [key, key])
    assert changes == [True, False]


@pytest.mark.parametrize("styled", [True, False])
def test_toolbar_buttons_and_checkboxes_preserve_text_focus(styled):
    from slimtui import Span

    ctx, fb = Context(), Framebuffer(32, 3)
    save = Span("Save", bold=True) if styled else "Save"
    flag = Span("Flag", bold=True) if styled else "Flag"
    value, checked = "", False
    actions = []

    def draw(ui):
        nonlocal value, checked
        if ui.button(save, id=1, shortcut=Key.ctrl("s"), tab_stop=False):
            actions.append("save")
        changed, checked = ui.checkbox(flag, checked, id=2, shortcut=Key.ctrl("f"), tab_stop=False)
        if changed:
            actions.append(checked)
        value = ui.input_text("Query", value).value

    ctx.replay(fb, draw, [Key.shift_tab, Key.ctrl("s"), Key.ctrl("f")])
    assert actions == ["save", True]
    assert ctx.focused_id() == ctx.get_id("Query")
    for item in (1, 2):
        ctx.replay(fb, draw, ctx.click_widget(ctx.get_id(item)))
        assert ctx.focused_id() == ctx.get_id("Query")
    ctx.replay(fb, draw, [Event.text("x")])
    assert actions == ["save", True, "save", False]
    assert value == "x"


def test_control_id_limits_and_shared_namespace():
    ctx, fb = Context(), Framebuffer(16, 3)
    with ctx.frame(fb):
        ctx.button("A", id=0)
        ctx.checkbox("B", False, id=2**64 - 1)
        ctx.button("C", id=0)
    conflict, = ctx.id_conflicts()
    assert (conflict.first.y, conflict.duplicate.y) == (0, 2)
    with ctx.frame(fb):
        ctx.button("Save")
        ctx.checkbox("Other", False, id="Save")
    assert len(ctx.id_conflicts()) == 1
    for invalid in (-1, 2**64):
        with pytest.raises(TypeError), ctx.frame(fb):
            ctx.button("A", id=invalid)
    with pytest.raises(ValueError, match="embedded NUL"), ctx.frame(fb):
        ctx.checkbox("A", False, id="a\0b")


def test_scopes_and_disabled_controls():
    ctx, fb = Context(), Framebuffer(16, 3)
    for pressed in (False, True):
        with ctx.frame(fb, [Key.enter] if pressed else []):
            with ctx.disabled():
                assert not ctx.button("A")
            with ctx.id_scope(42):
                assert ctx.button("A") is pressed
            with ctx.id_scope("42"):
                assert not ctx.button("A")
        assert not ctx.id_conflicts()


def test_independent_lifetimes_and_unicode():
    ctx, fb = Context(), Framebuffer(8, 1)
    with ctx.frame(fb):
        ctx.text(" " + "猫" * 2)
    old = fb.row_text(0)
    with ctx.frame(fb):
        ctx.text("new")
    del ctx
    assert fb.row_text(0) == "new     "
    del fb
    assert old == " 猫猫   "


def test_counter_stops_before_processing_the_key_after_quit():
    ctx, fb = Context(), Framebuffer(32, 5)
    app = Counter()
    ctx.replay(fb, app.draw, [Key.space, Key.down, Key.enter, Key.down, Key.enter, Key.up])
    assert fb.row_text(3).rstrip() == "Value: 10"
    assert ctx.quit_requested() and ctx.has_pending_input()


@pytest.mark.parametrize("button_first", [False, True])
def test_enter_has_one_owner_in_both_orders(button_first):
    ctx, fb = Context(), Framebuffer(32, 3)

    def draw(value, events=()):
        with ctx.frame(fb, events):
            if button_first:
                pressed = ctx.button("Next", shortcut=Key.enter)
            result = ctx.input_text("Find", value)
            if not button_first:
                pressed = ctx.button("Next", shortcut=Key.enter)
        return result, pressed

    draw("")
    if button_first:
        draw("", [Key.tab])
        draw("")
    focus = ctx.focused_id()
    first, clicked = draw("", [Event.text("foo"), Key.backspace, Event.text("r"), Key.enter, Key.enter])
    assert first.value == "for" and first.changed and first.submitted
    assert not clicked and ctx.has_pending_input()
    idle, clicked = draw(first.value)
    assert not idle.submitted and not clicked
    second, clicked = draw(first.value)
    assert not second.changed and second.submitted and not clicked
    assert ctx.focused_id() == focus
    assert not ctx.has_pending_input()
    draw(second.value)
    draw(second.value, [Key.tab])
    draw(second.value)
    result, clicked = draw(second.value, [Key.enter])
    assert clicked and not result.submitted


def test_paste_and_unicode_results_survive_redraw_and_teardown():
    ctx, fb = Context(), Framebuffer(40, 2)
    with ctx.frame(fb, [Event.paste("猫\r\né\n")]):
        ctx.input_text("Find", "")
    with ctx.frame(fb):
        saved = ctx.input_text("Find", "")
        ctx.input_text("Other", "x" * 10000)
    assert saved.changed and not saved.submitted and saved.value == "猫 é"
    with ctx.frame(fb):
        ctx.input_text("Find", saved.value)
    with ctx.frame(fb, [Key.backspace, Key.home, Key.delete, Key.end, Event.text("Ω")]):
        result = ctx.input_text("Find", saved.value)
    assert result.value == " Ω"
    del ctx, fb
    assert saved.value == "猫 é"


def test_shortcuts_consume_once_and_escape_preserves_text():
    ctx, fb = Context(), Framebuffer(32, 3)
    with ctx.frame(fb):
        ctx.input_text("Find", "needle")
    with ctx.frame(fb, [Key.escape, Key.ctrl("s"), Key.ctrl("f")]):
        assert ctx.button("Cancel", shortcut=Key.escape)
        assert not ctx.shortcut(Key.escape)
        result = ctx.input_text("Find", "needle")
        assert result.value == "needle" and not result.submitted and not result.changed
    with ctx.frame(fb):
        ctx.input_text("Find", "needle")
    with ctx.frame(fb):
        with ctx.disabled():
            assert not ctx.button("Disabled", shortcut=Key.ctrl("s"))
        assert ctx.button("Save", shortcut=Key.ctrl("s"))
        assert not ctx.shortcut(Key.ctrl("s"))
    with ctx.frame(fb):
        assert not ctx.shortcut(Key.ctrl("f"))
    with ctx.frame(fb):
        assert ctx.shortcut(Key.ctrl("f"))
        assert not ctx.shortcut(Key.ctrl("f"))
        with pytest.raises(TypeError):
            ctx.shortcut(Event.text("x"))


@pytest.mark.parametrize("first", [True, False])
def test_palette_shortcut_keeps_typing_focus(first):
    ctx, fb = Context(), Framebuffer(32, 3)
    with ctx.frame(fb):
        ctx.input_text("Query", "")
        ctx.button("Other")
    query = ctx.focused_id()
    with ctx.frame(fb, [Key.down, Event.text("x")]):
        if first:
            assert ctx.shortcut(Key.down)
        ctx.input_text("Query", "")
        ctx.button("Other")
        if not first:
            assert ctx.shortcut(Key.down)
        assert not ctx.shortcut(Key.down)
    assert ctx.focused_id() == query
    with ctx.frame(fb):
        ctx.input_text("Query", "")
        ctx.button("Other")
    with ctx.frame(fb):
        assert ctx.input_text("Query", "").value == "x"
        ctx.button("Other")


def test_arrow_button_shortcut_and_editor_precedence():
    ctx, fb = Context(), Framebuffer(32, 2)
    with ctx.frame(fb):
        ctx.input_text("Query", "ab")
    with ctx.frame(fb, [Key.left, Event.text("!"), Key.down]):
        assert not ctx.button("Before", shortcut=Key.left)
        assert ctx.input_text("Query", "ab").value == "a!b"
    with ctx.frame(fb):
        ctx.input_text("Query", "a!b")
    with ctx.frame(fb):
        assert ctx.button("Before", shortcut=Key.down)
        assert not ctx.shortcut(Key.down)
        ctx.input_text("Query", "a!b")


def test_clipped_quit_shortcut_still_works():
    ctx, fb = Context(), Framebuffer(14, 2)
    for events in ([], [Key.escape]):
        with ctx.frame(fb, events):
            ctx.input_text("Find", "")
            ctx.button("Find Next")
            ctx.same_line()
            assert ctx.button("Quit", shortcut=Key.escape) == bool(events)


def test_last_item_id_is_scoped_and_frame_local():
    ctx, fb = Context(), Framebuffer(32, 2)
    assert ctx.get_item_id() is None
    with ctx.frame(fb):
        ctx.input_text("Filter", "")
        field = ctx.get_item_id()
        assert isinstance(field, int)
        with ctx.id_scope("pane"):
            ctx.input_text("Filter", "")
            nested = ctx.get_item_id()
            assert isinstance(nested, int) and nested != field
        assert ctx.get_item_id() == nested
        ctx.text("No ID")
        assert ctx.get_item_id() is None
        ctx.button("Clipped")
        assert isinstance(ctx.get_item_id(), int)
    assert ctx.focused_id() == field
    assert ctx.get_item_id() is None
    with ctx.frame(fb):
        assert ctx.get_item_id() is None
        ctx.input_text("Filter", "")
        assert ctx.get_item_id() == field


def test_installed_type_information():
    from importlib.resources import files

    package = files("slimtui")
    assert package.joinpath("py.typed").is_file()
    stub = package.joinpath("_native.pyi").read_text(encoding="utf-8")
    compile(stub, "_native.pyi", "exec")
    assert "class Context:" in stub
    assert "def __init__(self, *parts: str | Span | Text)" in stub
    assert "def text_width(self, text: str | Span | Text)" in stub
    assert "def _input_text(" in stub
    assert "def _checkbox(" in stub
    context = stub.split("class Context:", 1)[1]
    assert "def shortcut(self, key: Shortcut) -> bool:" in context
    assert "def global_shortcut(self, key: Shortcut) -> bool:" in context
    assert 'axis: Literal["x", "y"]' in stub
    assert 'resize: Literal["equal", "keep_first", "keep_second"]' in stub
    assert 'def move_divider(self, axis: Literal["x", "y"], delta: int)' in stub


def test_pane_inputs_and_character_shortcuts():
    from slimtui import CellStyle, ListRow, Rect, Viewport

    ctx, fb = Context(), Framebuffer(40, 6)
    with pytest.raises(RuntimeError):
        ctx.content_rect()
    with pytest.raises(ValueError):
        Key.char("qq")
    with pytest.raises(ValueError):
        ListRow("a", "x\0y")
    with pytest.raises(TypeError):
        CellStyle(fg=256)
    with ctx.frame(fb):
        assert ctx.get_id(1) != ctx.get_id("1")
        ctx.line(Rect(0, 0, 6, 1), 0, "abc", right=True)
        ctx.list("files", Rect(0, 1, 20, 4), [ListRow(1, "same"), ListRow("1", "same")], 1)
    assert fb.row_text(0).startswith("   abc")
    assert not ctx.id_conflicts()
    with ctx.frame(fb, [Event.text("é")]):
        assert ctx.button("Open", shortcut=Key.char("é"))
        assert not ctx.shortcut(Key.char("é"))
        state = Viewport()
        assert list(ctx.viewport(ctx.content_rect(), state, 10)) == list(range(6))
        assert state.max_top == 4
    with ctx.frame(fb):
        ctx.focus_next_item()
        ctx.input_text("/", "", width=4, max_bytes=2)
    with ctx.frame(fb, [Event.text("é"), Event.text("x")]):
        assert ctx.input_text("/", "", width=4, max_bytes=2).value == "é"


def test_rect_helpers_and_text_width():
    from slimtui import Rect

    area = Rect(-2, 4, 9, 3)
    bar = area.last_row()
    assert (bar.x, bar.y, bar.width, bar.height) == (-2, 6, 9, 1)
    assert bar.contains(-2, 6) and not bar.contains(7, 6)
    assert area.inset_rows(top=1, bottom=1).y == 5
    assert area.inset_rows(bottom=9).last_row().height == 0
    inner = area.inset_columns(left=2, right=1)
    assert (inner.x, inner.width) == (0, 6)
    cell = inner.sub_rect(4, 1, 8, 3)
    assert (cell.x, cell.y, cell.width, cell.height) == (4, 5, 2, 2)
    assert area.intersect(Rect(0, 0, 20, 20)).width == 7
    left, right = bar.split_at_column(4)
    assert (left.width, right.x, right.width) == (4, 2, 5)
    assert bar.split_at_column(10)[1].width == 0
    ctx = Context()
    with pytest.raises(RuntimeError):
        ctx.text_width("before frame")
    with ctx.frame(Framebuffer(10, 1)):
        assert ctx.text_width("") == 0
        assert ctx.text_width("猫e\u0301") == 3
        assert ctx.text_width("é") == 1
        assert ctx.text_width("x" * 70000) == 70000


def test_signed_rectangle_slices():
    from slimtui import Rect

    rect = Rect(10, 20, 80, 24)
    corner = rect.take_rows(-2).take_columns(-8)
    assert (corner.x, corner.y, corner.width, corner.height) == (82, 42, 8, 2)
    assert rect.take_rows(1).y == 20
    assert rect.take_columns(1).x == 10
    assert rect.take_rows(-1).y == rect.last_row().y
    assert rect.take_rows(0).height == rect.take_columns(0).width == 0
    assert rect.take_rows(-100).height == 24
    assert rect.take_columns(100).width == 80
    assert (rect.x, rect.y, rect.width, rect.height) == (10, 20, 80, 24)


def test_child_press_and_frame_input():
    ctx, fb = Context(), Framebuffer(20, 4)
    frames = []

    def draw(ui):
        with ui.child("preview", focusable=True) as visible:
            assert visible
            frames.append((ui.had_input(), ui.item_mouse_press()))

    ctx.replay(fb, draw, [Event.mouse_down(4, 2), Event.mouse_up(4, 2)])
    assert frames == [(False, None), (True, (4, 2)), (False, None), (True, None), (False, None)]


@pytest.mark.parametrize("batched", [False, True])
def test_child_shortcuts_follow_the_current_branch(batched):
    ctx, fb = Context(), Framebuffer(20, 4)
    seen = []

    def draw(ui):
        if ui.shortcut(Key.end):
            seen.append("root")
        with ui.child("list", focusable=True):
            if ui.shortcut(Key.down):
                seen.append("down")
            elif len(seen) < 2 and ui.shortcut(Key.end):
                seen.append("end")

    keys = [Key.down, Key.end, Key.end]
    batches = [keys] if batched else [[key] for key in keys]
    for batch in batches:
        ctx.replay(fb, draw, batch)
    assert seen == ["down", "end", "root"]


def test_input_arriving_during_redraw_waits_for_the_next_draw():
    ctx, fb = Context(), Framebuffer(20, 2)
    with ctx.frame(fb):
        ctx.button("Step")
    with ctx.frame(fb, [Key.enter]):
        assert ctx.button("Step")
    with ctx.frame(fb, [Key.enter]):
        assert not ctx.had_input() and ctx.has_pending_input()
        assert not ctx.button("Step")
    with ctx.frame(fb):
        assert ctx.button("Step")
        assert not ctx.has_pending_input()


def test_new_editor_receives_queued_text_in_one_edit():
    ctx, fb = Context(), Framebuffer(20, 4)
    edits = []
    editing = False

    def draw(ui):
        nonlocal editing
        if editing:
            ui.focus_next_item()
            result = ui.input_text("Edit", edits[-1] if edits else "")
            if result.changed:
                edits.append(result.value)
        elif ui.shortcut(Key.char("e")):
            editing = True

    ctx.replay(fb, draw, [Key.char("e"), Event.text("a"), Event.text("b")])
    assert edits == ["ab"]


def test_replay_settles_after_each_transition_including_unhandled_input():
    ctx, fb = Context(), Framebuffer(20, 2)
    count = 0
    frames = []

    def draw(ui):
        nonlocal count
        frames.append(count)
        ui.text(f"Count: {count}")
        if ui.button("Step"):
            count += 1

    ctx.replay(fb, draw, [Key.enter, Key.enter, Key.f5])
    assert frames == [0, 0, 1, 1, 2, 2, 2]
    assert fb.row_text(0).strip() == "Count: 2"
    assert not ctx.frame_pending()
    with ctx.frame(fb, [Key.enter]):
        draw(ctx)
    assert ctx.frame_pending() and not ctx.has_pending_input()
    assert count == 3 and fb.row_text(0).strip() == "Count: 2"
    ctx.replay(fb, draw)
    assert fb.row_text(0).strip() == "Count: 3"


def test_replay_timers_use_frame_time_and_do_not_spin():
    ctx, fb = Context(), Framebuffer(20, 2)
    times = []

    def draw(ui):
        times.append(ui.time)
        if ui.time < 1.5:
            ui.wake_after(1.0)
            ui.wake_at(1.5)
            ui.wake_after(0.75)

    ctx.replay(fb, draw, now_ns=1_000_000_000)
    assert ctx.next_wake_ns() == 1_500_000_000
    ctx.replay(fb, draw, now_ns=ctx.next_wake_ns())
    assert times == [1, 1.5]
    assert ctx.next_wake_ns() is None
    with ctx.frame(fb, now_ns=42):
        ctx.wake_after(0.125)
    assert ctx.next_wake_ns() == 125_000_042


def test_conditional_focus_and_area_sizing():
    from slimtui import Cond, Rect, Shortcut

    ctx, fb = Context(), Framebuffer(24, 3)
    assert isinstance(Key.enter, Shortcut)
    assert isinstance(Key.enter, Event)
    assert not isinstance(Key.tab, Shortcut)
    for index, events in enumerate(([], [Key.tab], [])):
        with ctx.frame(fb, events):
            ctx.focus_next_item(when=Cond.appearing)
            ctx.button("A")
            first = ctx.get_item_id()
            ctx.focus_next_item(when=Cond.once)
            ctx.input_text("/", "abc", area=Rect(1, 1, 10, 1))
            field = ctx.get_item_id()
            with pytest.raises(ValueError):
                ctx.input_text("X", "", area=ctx.content_rect(), width=3)
            with pytest.raises(TypeError):
                ctx.shortcut(Key.tab)
        assert fb.row_text(1).rstrip() == " / abc"
        assert ctx.focused_id() == (field if index == 0 else first)


def test_nested_divider_movement_and_validation():
    ctx, fb = Context(), Framebuffer(11, 7)

    def draw(ctx):
        top, bottom = ctx.split("rows", axis="y", height=-1, initial_cells=2)
        left, right = ctx.split("cols", axis="x", area=top, initial_cells=4, resize="keep_first")
        ctx.focus_region("left", left)
        ctx.focus_region("right", right)
        ctx.focus_region("bottom", bottom)
        if ctx.shortcut(Key.char("j")):
            ctx.move_divider("y", 1)
        if ctx.shortcut(Key.char("k")):
            ctx.move_divider("y", -1)

    ctx.replay(fb, draw)
    assert fb.row_text(2) == "────┴──────"
    focused = ctx.focused_id()
    ctx.replay(fb, draw, [Key.char("j")])
    assert fb.row_text(3) == "────┴──────"
    ctx.replay(fb, draw, [Key.char("k")])
    assert fb.row_text(2) == "────┴──────"
    assert ctx.focused_id() == focused
    with ctx.frame(fb):
        with pytest.raises(ValueError, match="axis"):
            ctx.split("unknown", axis="z")
        with pytest.raises(ValueError, match="resize"):
            ctx.split("unknown", resize="other")
        with pytest.raises(ValueError, match="axis"):
            ctx.move_divider("other", 1)


def test_packed_shortcuts_use_the_same_stroke_for_injection_buttons_and_routing():
    ctx, fb = Context(), Framebuffer(40, 5)
    # Let the button claim Ctrl+Left while the query has focus.
    ctx.set_edit_binding("word_left", None)
    with ctx.frame(fb):
        ctx.input_text("Query", "")
    cases = [
        (Key.alt("q"), Key.char("q", alt=True), Key.char("q")),
        (Key.ctrl("s").with_mods(shift=True), Key.char("s", ctrl=True, shift=True), Key.ctrl("s")),
        (Key.alt(Key.up), Key.up.with_mods(alt=True), Key.up),
        (Key.shift(Key.f12), Key.f12.with_mods(shift=True), Key.f12),
        (Key.char("猫", super=True, meta=True), Key.char("猫").with_mods(super=True, meta=True), Key.char("猫")),
        (Key.ctrl(Key.left), Key.left.with_mods(ctrl=True), Key.left),
        (Key.alt(Key.insert), Key.insert.with_mods(alt=True), Key.insert),
    ]
    for event, expected, other in cases:
        assert event == expected and event != other
        assert {event: "action"}[expected] == "action"
        with ctx.frame(fb, [event]):
            assert not ctx.shortcut(other)
            assert ctx.button("Action", shortcut=expected)
            assert not ctx.shortcut(expected)
            assert ctx.input_text("Query", "").value == ""
        with ctx.frame(fb):
            ctx.input_text("Query", "")

    with ctx.frame(fb, [Key.shift("q"), Key.char("猫"), Event.paste("abc")]):
        assert not ctx.shortcut(Key.shift("q"))
        assert ctx.input_text("Query", "").value == "Q猫abc"
    # Move focus off the field before testing legacy uppercase text.
    with ctx.frame(fb):
        ctx.focus_next_item()
        ctx.button("Action")
    with ctx.frame(fb, [Event.text("Q")]):
        assert not ctx.shortcut(Key.char("q"))
        assert ctx.shortcut(Key.shift("q"))
    for invalid in ("\x00", "\n", "\ud800"):
        with pytest.raises(ValueError):
            Key.char(invalid)


def test_cell_snapshot_survives_redraw_and_framebuffer_destruction():
    from slimtui import CellStyle, Color

    ctx, fb = Context(), Framebuffer(5, 2)
    with ctx.frame(fb):
        draw = ctx.draw_list()
        draw.clear_rect(ctx.content_rect(), 0)
        draw.text(1, 0, "猫", CellStyle(fg=(255, 0, 21), underline=True, italic=True, reverse=True))
        draw.text(0, 1, "X", CellStyle(fg=16, bg=Color.default, bold=True, dim=True, strikethrough=True))
    for x, y in [(-1, 0), (0, -1), (5, 0), (0, 2), (65536, 0)]:
        with pytest.raises(IndexError):
            fb.cell(x, y)
    first, tail, other = fb.cell(1, 0), fb.cell(2, 0), fb.cell(0, 1)
    with ctx.frame(fb):
        ctx.text("new")
    assert fb.cell(1, 0).text == "e"
    del fb
    assert (first.text, first.width, first.fg, first.bg) == ("猫", 2, (255, 0, 21), 0)
    assert first.underline and first.italic and first.reverse and not first.bold
    assert (tail.text, tail.width, tail.fg, tail.bg) == ("", 0, first.fg, first.bg)
    assert other.fg == 16 and other.bg == Color.default
    assert other.bold and other.dim and other.strikethrough and not other.reverse


def test_stats_are_snapshots_of_successful_frames():
    from slimtui import Cond

    ctx, fb = Context(), Framebuffer(40, 8)
    with pytest.raises(RuntimeError, match="completed frame"):
        ctx.stats()
    with ctx.frame(fb):
        first, _ = ctx.split("main", height=5)
        with ctx.child("panel", area=first) as visible:
            assert visible
            ctx.focus_next_item(when=Cond.once)
            ctx.button("A")
            ctx.button("A")
    stats = ctx.stats()
    assert stats.frame_number == stats.interactive_items == stats.id_conflicts == 1
    assert stats.child_states == stats.split_states == stats.focus_once_ids == 1
    assert stats.draw_commands >= 2 and stats.frame_arena_capacity > 0
    assert stats.queued_events == 0
    with pytest.raises(ScopeError):
        with ctx.frame(fb):
            ctx.pop_id()
    with pytest.raises(RuntimeError, match="completed frame"):
        ctx.stats()
    with ctx.frame(fb):
        ctx.text("new")
    assert ctx.stats().frame_number == 2 and stats.frame_number == 1
    assert ctx.stats().id_conflicts == 0 and stats.id_conflicts == 1
    assert ctx.stats().child_states == 1 and ctx.stats().interactive_items == 0


def test_click_widget_respects_scopes_and_modal_routing():
    ctx, fb = Context(), Framebuffer(30, 8)
    presses = []

    def draw(ui):
        ui.button("Outside")
        with ui.popup_modal("Dialog", width=16, height=5) as visible:
            assert visible
            if ui.button("OK"):
                presses.append("OK")
            return ui.get_item_id()

    with ctx.frame(fb):
        ctx.open_popup("Dialog")
        ok = draw(ctx)
    assert ok != ctx.get_id("OK")
    with pytest.raises(ValueError, match="covered"):
        ctx.click_widget(ctx.get_id("Outside"))
    ctx.replay(fb, draw, ctx.click_widget(ok))
    assert presses == ["OK"]


def test_click_widget_rejects_ambiguous_or_inaccessible_targets():
    ctx, fb = Context(), Framebuffer(20, 6)
    with ctx.frame(fb):
        ctx.button("A")
        ctx.button("A")
        with ctx.disabled():
            ctx.button("Disabled")
        ctx.set_cursor_screen_pos(0, 0)
        ctx.button("B")
        ctx.set_cursor_screen_pos(0, 10)
        ctx.button("Clipped")
    with pytest.raises(ValueError, match="duplicate"):
        ctx.click_widget(ctx.get_id("A"))
    with pytest.raises(ValueError, match="unknown"):
        ctx.click_widget(ctx.get_id("Missing"))
    for name in ("Disabled", "B", "Clipped"):
        with pytest.raises(ValueError, match="disabled, clipped or covered"):
            ctx.click_widget(ctx.get_id(name))


def test_signed_geometry_and_framebuffer_limits():
    from slimtui import Rect

    area = Rect(-70000, -80000, 100000, 110000)
    assert area.sub_rect(70000, 80000, 4, 1).x == 0
    assert area.inset_rows(80000, 0).y == 0
    assert area.take_columns(-(2**31)).width == 100000
    assert area.split_at_column(70000)[1].width == 30000
    with pytest.raises(ValueError):
        Rect(0, 0, -1, 1)
    with pytest.raises(ValueError):
        Framebuffer(65536, 1)
    ctx, fb = Context(), Framebuffer(8, 2)
    with ctx.frame(fb):
        ctx.line(Rect(-69992, 0, 70000, 1), 0, "end", right=True)
        ctx.set_cursor_screen_pos(0, 1)
        item = ctx.invisible_button("wide", width=70000)
        assert item.rect.width == 70000
        ctx.draw_list().hline(-69992, 1, 70000)
    assert fb.row_text(0) == "     end"
    assert fb.row_text(1) == "────────"
    with pytest.raises(IndexError):
        fb.row_text(-1)


def test_viewport_result_keeps_its_own_drawing_area():
    from slimtui import Rect, Viewport

    ctx, fb, scroll = Context(), Framebuffer(30, 8), Viewport()
    scroll.top = 2
    with ctx.frame(fb):
        first = ctx.viewport(Rect(1, 0, 12, 3), scroll, 10, scrollbar="auto")
        second = ctx.viewport(Rect(0, 4, 20, 2), scroll, 0, scrollbar="auto")
        assert not second and second.area.width == 20
        assert scroll.top == 0
        assert list(first) == [2, 3, 4]
        assert 4 in first and 5 not in first
        assert first.area.width == 11
        for y, index in enumerate(first):
            ctx.line(first.area, y, str(index))
    assert fb.row_text(0).startswith(" 2 ")


@pytest.mark.parametrize("auto", [True, False])
def test_input_selection_on_tab_and_explicit_request(auto):
    ctx, fb = Context(), Framebuffer(32, 3)
    value = "old"

    def draw(ui):
        nonlocal value
        ui.button("Start")
        value = ui.input_text("Find", value, select_all_on_focus=auto).value

    ctx.replay(fb, draw, [Key.tab, Event.text("x")])
    assert value == ("x" if auto else "oldx")
    with ctx.frame(fb):
        ctx.input_text("Find", value, area=ctx.content_rect(), select_all=True)
    with ctx.frame(fb, [Event.text("new")]):
        assert ctx.input_text("Find", value, area=ctx.content_rect()).value == "new"
