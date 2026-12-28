"""An in-memory todo list with variable-height rows. Run with Python 3.13+."""

from dataclasses import dataclass

import slimtui
from slimtui import Attr, CellStyle, Key, Span, Text

COLORS = {"personal": 183, "work": 117, "bug": 203, "priority": 220, "zig": 214, "tui": 114}
SELECTION = CellStyle(bg=24)
MUTED = CellStyle(fg=245)


@dataclass
class Todo:
    id: int
    title: str
    tags: tuple[str, ...] = ()
    done: bool = False

    def tag_line(self) -> Text:
        parts: list[Span | str] = []
        for tag in self.tags:
            if parts:
                parts.append(" ")
            parts.append(Span(f"#{tag}", fg=COLORS[tag]))
        return Text(*parts)


class Todos:
    def __init__(self) -> None:
        self.todos = [
            Todo(1, "Buy groceries", ("personal",), done=True),
            Todo(2, "Investigate why the terminal occasionally loses keyboard focus after a resize",
                 ("tui", "bug", "priority")),
            Todo(3, "Review the allocator changes in the file browser", ("work", "zig")),
            Todo(4, "Call the dentist"),
            Todo(5, "Try the diff viewer over SSH and check that scrolling stays responsive",
                 ("work", "tui")),
            Todo(6, "Book train tickets", ("personal", "priority")),
            Todo(7, "Write a recipe for a custom slider", ("zig", "tui")),
        ]
        self.selected = 0
        self.editing: Todo | None = None
        self.draft = ""

    def draw(self, tui: slimtui.Context) -> None:
        if tui.shortcut(Key.ctrl("q"), scope="global") or tui.shortcut(Key.char("q")):
            tui.request_quit()
        area = tui.content_rect()
        if area.width < 18 or area.height < 4:
            tui.text("Resize · Ctrl+Q")
            return

        # A small terminal can hide every control and clear focus.
        # Give the todo list focus when it returns.
        if tui.focused_id() is None:
            tui.focus_next_item()
        with tui.child("todos", area=area.inset_rows(1, 1), focusable=True) as visible:
            if visible:
                self.rows(tui)
        done = sum(todo.done for todo in self.todos)
        tui.line(area, 0, f" Todos   {done}/{len(self.todos)} done", CellStyle(fg=117, bold=True))
        tui.line(area.last_row(), 0, " ↑↓ Select  Space Toggle  Enter Edit  Right-click Menu  q Quit", MUTED)
        self.editor(tui)

    def rows(self, tui: slimtui.Context) -> None:
        reveal = False
        if tui.is_window_focused():
            if tui.shortcut(Key.up):
                self.selected = max(0, self.selected - 1)
                reveal = True
            if tui.shortcut(Key.down):
                self.selected = min(len(self.todos) - 1, self.selected + 1)
                reveal = True
            if tui.shortcut(Key.space):
                todo = self.todos[self.selected]
                todo.done = not todo.done

        with tui.list_selection(SELECTION, overrides=Attr.bg):
            for i, todo in enumerate(self.todos):
                selected = i == self.selected
                with tui.selectable_group(todo.id, selected=selected, reveal=selected and reveal) as item:
                    _, todo.done = tui.checkbox("##done", todo.done)
                    tui.same_line()
                    indent, _ = tui.cursor_screen_pos()
                    tui.text_wrapped(todo.title)
                    if todo.tags:
                        _, y = tui.cursor_screen_pos()
                        tui.set_cursor_screen_pos(indent, y)
                        tui.text_wrapped(todo.tag_line())

                if item.clicked:
                    self.selected = i
                edit = item.activated
                with tui.popup_context_item(width=20, height=5) as opened:
                    if opened:
                        edit = tui.menu_item("Edit title..")
                        if tui.menu_item("Reopen" if todo.done else "Mark done"):
                            todo.done = not todo.done
                        if tui.menu_item("Copy title"):
                            tui.copy_to_clipboard(todo.title)
                if edit:
                    self.editing = todo
                    self.draft = todo.title

    def editor(self, tui: slimtui.Context) -> None:
        if self.editing is None:
            return
        if not tui.is_popup_open("Edit title"):
            tui.open_popup("Edit title")
        with tui.popup_modal("Edit title", width=64, height=5) as opened:
            if not opened:
                self.editing = None
                return
            area = tui.content_rect().inset_columns(1, 1)
            result = tui.input_text("##title", self.draft, area=area.take_rows(1))
            self.draft = result.value
            tui.line(area.last_row(), 0, "Enter Save   Esc Cancel", MUTED)
            if tui.shortcut(Key.escape):
                self.editing = None
                tui.close_current_popup()
            elif result.submitted and self.draft.strip():
                self.editing.title = self.draft.strip()
                self.editing = None
                tui.close_current_popup()


if __name__ == "__main__":
    slimtui.Context().run(Todos().draw)
