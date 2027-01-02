"""Run mypy against the installed package, including its generated native stub."""

from typing import assert_type

from slimtui import (
    Attr,
    BoxStyle,
    ContextRequest,
    Cell,
    CellStyle,
    Color,
    ColorValue,
    DrawList,
    Interaction,
    Item,
    CheckboxResult,
    Cond,
    Context,
    Event,
    Framebuffer,
    IdConflict,
    InputTextResult,
    Key,
    ListResult,
    ListRow,
    Rect,
    SelectableResult,
    Shortcut,
    Span,
    Stats,
    Style,
    Text,
    TextLike,
    Viewport,
    VisibleRows,
    alternate_screen,
)


def check_api(ctx: Context, fb: Framebuffer) -> None:
    assert_type(ctx.set_edit_binding("copy", Key.alt("c")), None)
    assert_type(ctx.set_edit_binding("paste", None), None)
    assert_type(ctx.set_edit_binding("delete_to_start", None), None)
    theme = Style()
    theme.input_selection = CellStyle(fg=15, bg=25)
    theme.text.fg = (1, 2, 3)
    theme.button_focused = CellStyle(fg=4, bg=5)
    theme.window_box = BoxStyle.rounded
    theme.list_selected_overrides = Attr.bg
    ctx.style = theme
    assert_type(ctx.style.copy(), Style)
    assert_type(ctx.style.text, CellStyle)
    assert_type(ctx.style.text.fg, ColorValue)
    assert_type(ctx.style.text.bg, ColorValue | None)
    with ctx.style.text.override(fg=42, bg=None, dim=True):
        assert_type(ctx.style.text.dim, bool)
    assert_type(Key.enter, Shortcut)
    assert_type(Key.shift(Key.enter), Shortcut)
    assert_type(Key.alt("q"), Shortcut)
    assert_type(Key.ctrl("s"), Shortcut)
    assert_type(Key.char("s", ctrl=True, shift=True), Shortcut)
    assert_type(Key.up.with_mods(shift=True, alt=True), Shortcut)
    assert_type(Key.tab, Event)
    with ctx.frame(fb, [Key.enter, Event.text("a")]) as frame:
        assert_type(frame, Context)
        assert_type(ctx.invisible_button("toolbar", tab_stop=False), Interaction)
        item = ctx.invisible_button("sample", height=2)
        assert_type(item, Interaction)
        assert_type(ctx.last_item(), Item)
        assert_type(item.shortcut(Key.left), bool)
        assert_type(item.mouse_press(), tuple[int, int] | None)
        assert_type(item.right_click(), tuple[int, int] | None)
        assert_type(item.context_request(), tuple[int, int] | None)
        assert_type(item.activated, bool)
        assert_type(item.rect, Rect)
        draw = ctx.draw_list()
        assert_type(draw, DrawList)
        color: ColorValue = (10, 30, 50)
        part = Span("src/", fg=color, bold=False)
        parts: list[TextLike] = [part, "main", Text(".zig")]
        title = Text(*parts)
        assert_type(ctx.text_width(title), int)
        assert_type(ctx.button(title, id=1, tab_stop=False), bool)
        assert_type(ctx.checkbox(part, True, tab_stop=False), CheckboxResult)
        assert_type(ListRow("file", title), ListRow)
        assert_type(ctx.line_from_column(item.rect, 0, title, column=1), bool)
        assert_type(draw.line_from_column(item.rect, 0, part, column=0), bool)
        draw.text(0, 0, title)
        ctx.text(part)
        with ctx.clip_rect(item.rect), draw.clip_rect(item.rect, replace=True):
            draw.text(0, 0, "example")
        with ctx.full_clip(), draw.full_clip():
            draw.text(0, 0, "example")
        draw.rect(item.rect, BoxStyle.rounded, CellStyle(fg=(1, 2, 3), bg=Color.default))
        imported = assert_type(Text.from_ansi("log"), Text)
        assert_type(imported.plain, str)
        draw.line(item.rect, 0, imported)
        draw.apply_style(item.rect, bg=58, bold=False)
        assert_type(ctx.time, float)
        ctx.wake_at(ctx.time + 0.5)
        ctx.wake_after(1.0)
        assert_type(ctx.input_text("/", "", area=ctx.content_rect().take_rows(1)), InputTextResult)
        assert_type(Key.char("q"), Shortcut)
        ctx.focus_next_item(when=Cond.appearing)
        files, preview = ctx.split("browser", height=-1)
        assert_type(files, Rect)
        assert_type(preview, Rect)
        assert_type(ctx.split("stack", area=preview, axis="y", resize="keep_second"), tuple[Rect, Rect])
        assert_type(ctx.move_divider("y", -1), None)
        with ctx.child("panel", area=preview, scrollbar_y="always") as visible:
            assert_type(visible, bool)
            if visible:
                assert_type(ctx.cursor_pos(), tuple[int, int])
                assert_type(ctx.cursor_screen_pos(), tuple[int, int])
                assert_type(ctx.is_window_focused(), bool)
        assert_type(ctx.focus_window("panel"), bool)
        assert_type(ctx.text_width("猫"), int)
        with ctx.child("todos", focusable=True):
            with ctx.selectable_group(42, selected=True, reveal=True) as group:
                ctx.text_wrapped(Text("a ", Span("tag", fg=42)))
                ctx.text_lines(["a", Span("b"), Text("c")])
            assert_type(group, SelectableResult)
            assert_type(group.rect, Rect)
            assert_type(group.clicked, bool)
        assert_type(files.take_rows(-2).take_columns(4), Rect)
        assert_type(files.inset_rows(top=1).last_row(), Rect)
        assert_type(files.inset_columns(left=2).sub_rect(1, 0, 4, 3), Rect)
        assert_type(files.split_at_column(4), tuple[Rect, Rect])
        assert_type(files.intersect(preview).contains(0, 0), bool)
        rows = [ListRow("file", "File", CellStyle(fg=6)), ListRow(2, "Other")]
        with ctx.list_selection(CellStyle(bg=4), overrides=Attr.bg | Attr.bold):
            selection = ctx.list("files", files, rows, navigate_from=ctx.get_item_id())
        assert_type(selection.context_request, ContextRequest | None)
        if request := selection.context_request:
            assert_type(request.index, int)
            ctx.open_popup_at("copy", request.pos)
        with ctx.popup_modal("edit", area=preview, title_bar=False, border=False) as visible:
            assert_type(visible, bool)
        with ctx.popup("copy", width=15, height=3) as visible:
            if visible and ctx.menu_item("Copy"):
                ctx.copy_to_clipboard("path")
        assert_type(ctx.had_input(), bool)
        assert_type(ctx.item_mouse_press(), tuple[int, int] | None)
        assert_type(ctx.item_right_click(), tuple[int, int] | None)
        assert_type(ctx.item_context_request(), tuple[int, int] | None)
        with ctx.popup_context_item(width=15, height=3) as visible:
            assert_type(visible, bool)
        assert_type(selection, ListResult)
        assert_type(selection.selected, int | None)
        scroll = Viewport()
        scroll.discard(1)
        assert_type(scroll.at_end, bool)
        assert_type(ctx.wheel(preview), int)
        assert_type(ctx.scroll_wheel(preview, scroll.top, scroll.max_top), int)
        visible_rows = ctx.viewport(preview, scroll, 20, keyboard=True, wheel_area=preview, to_end=True)
        assert_type(visible_rows, VisibleRows)
        assert_type(visible_rows.area, Rect)
        assert_type(next(iter(visible_rows)), int)
        with ctx.disabled(), ctx.id_scope(42):
            assert_type(ctx.button("OK", id="confirm", shortcut=Key.enter), bool)
            assert_type(ctx.get_item_id(), int | None)
        assert_type(ctx.global_shortcut(Key.ctrl("q")), bool)
        assert_type(ctx.checkbox("Flag", False, id=42, shortcut=Key.ctrl("f")), CheckboxResult)
        result = ctx.input_text("Name", "", id="name", select_all_on_focus=False, select_all=True)
        assert_type(result, InputTextResult)
        assert_type(result.value, str)
        assert_type(result.submitted, bool)
    assert_type(ctx.next_wake_ns(), int | None)
    assert_type(ctx.frame_pending(), bool)
    ctx.replay(fb, lambda ui: ui.text("Ready"), [Key.tab], now_ns=123)
    assert_type(ctx.focused_id(), int | None)
    assert_type(ctx.id_conflicts(), list[IdConflict])
    for conflict in ctx.id_conflicts():
        assert_type(conflict.first, Rect)


def check_invalid_calls(ctx: Context) -> None:
    # Strict mypy reports unused ignores if these calls become valid.
    ctx.global_shortcut(Key.tab)  # type: ignore[arg-type]
    ctx.shortcut(Key.tab)  # type: ignore[arg-type]
    ctx.shortcut(Event.text("x"))  # type: ignore[arg-type]
    ctx.button("Open", shortcut=Event.mouse_up(1, 2))  # type: ignore[arg-type]
    Event()  # type: ignore[call-arg]
    Rect()  # type: ignore[call-arg]
    IdConflict()  # type: ignore[call-arg]
    Text(["hello"])  # type: ignore[arg-type]
    ctx.text(["hello"])  # type: ignore[arg-type]
    Span("hello", fg=(0, 0))  # type: ignore[arg-type]
    ctx.button("Save", id=1.5)  # type: ignore[arg-type]
    ctx.checkbox("Flag", False, shortcut=Key.tab)  # type: ignore[arg-type]
    ctx.input_text("Name", "", id=[])  # type: ignore[arg-type]
    ctx.checkbox("Flag", False, id=[])  # type: ignore[arg-type]
    ctx.button("Save", shortcut="ctrl+s")  # type: ignore[arg-type]


async def check_runner(ctx: Context) -> None:
    def draw(ui: Context) -> None:
        ui.text("Hello")

    assert_type(ctx.quit_on_ctrl_c, bool)
    ctx.quit_on_ctrl_c = False
    assert_type(ctx.run(draw), None)
    assert_type(await ctx.run_async(draw), None)
    with alternate_screen():
        assert_type(ctx.run(draw, alternate_screen=False), None)
        assert_type(await ctx.run_async(draw, alternate_screen=False), None)
    assert_type(ctx.request_redraw(), None)


def check_diagnostics(ctx: Context, fb: Framebuffer, item_id: int) -> None:
    assert_type(ctx.stats(), Stats)
    assert_type(ctx.stats().frame_arena_capacity, int)
    assert_type(ctx.click_widget(item_id), tuple[Event, Event])
    cell = fb.cell(0, 0)
    assert_type(cell, Cell)
    assert_type(cell.text, str)
    assert_type(cell.bg, int | tuple[int, int, int] | Color)
