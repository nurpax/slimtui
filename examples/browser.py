"""Read-only file browser. Run with an optional directory path."""

import os
import re
import stat
import sys
from collections.abc import Generator, Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from itertools import islice
from pathlib import Path

import slimtui
from slimtui import Attr, CellStyle, Key, ListRow, Rect, Span, Text, Viewport

ACCENT = CellStyle(fg=6, bold=True)
MUTED = CellStyle(dim=True)
BAR = CellStyle(fg=252, bg=236)
LIMIT = 256 * 1024


def display_name(name: str) -> str:
    # POSIX names can include bytes that aren't UTF-8.
    return os.fsencode(name).decode(errors="replace")


@contextmanager
def directory(path: Path) -> Generator[Iterator[os.DirEntry[str]]]:
    fd = os.open(path, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        with os.scandir(fd) as entries:
            yield entries
    finally:
        os.close(fd)


@dataclass
class Entry:
    name: str
    kind: str
    suffix: str
    style: CellStyle | None

    def row(self, match: re.Match[str] | None) -> ListRow:
        # Distinct filenames can have the same replacement characters on screen.
        key = os.fsencode(self.name).hex()
        if match is None:
            return ListRow(key, display_name(self.name) + self.suffix, self.style)
        start, end = match.span()
        label = Text(
            display_name(self.name[:start]),
            Span(match.group(), fg=221, underline=True),
            display_name(self.name[end:]) + self.suffix,
        )
        return ListRow(key, label, self.style)


def scan(path: Path) -> list[Entry]:
    entries = []
    with directory(path) as items:
        for item in items:
            if item.is_dir(follow_symlinks=False):
                kind, suffix, style = "dir", "/", ACCENT
            elif item.is_symlink():
                kind, suffix, style = "link", "@", MUTED
            elif item.is_file(follow_symlinks=False):
                kind, suffix, style = "file", "", None
            else:
                kind, suffix, style = "special", "", MUTED
            entries.append(Entry(item.name, kind, suffix, style))
    entries.sort(key=lambda e: (e.kind != "dir", os.fsencode(e.name).lower(), e.name))
    if path.resolve() != Path("/"):
        entries.insert(0, Entry("..", "dir", "", ACCENT))
    return entries


def summary(path: Path) -> str:
    with directory(path) as items:
        sample = list(islice(items, 128))
        if not sample:
            return "Empty directory"
        folders = sum(item.is_dir(follow_symlinks=False) for item in sample)
        files = len(sample) - folders
        prefix = "First 128 entries · " if next(items, None) else ""
    return (f"{prefix}{folders} {'directory' if folders == 1 else 'directories'}"
            f" · {files} {'file' if files == 1 else 'files'}")


class Preview:
    def __init__(self, path: Path, entry: Entry | None) -> None:
        self.entry = entry
        self.scroll = Viewport()
        self.lines: list[str] | None = None
        self.info = self.size = ""
        if entry:
            try:
                self.read(path / entry.name, entry)
            except OSError as error:
                self.info = error.strerror or str(error)

    def read(self, path: Path, entry: Entry) -> None:
        if entry.kind == "dir":
            self.info = "Parent directory" if entry.name == ".." else summary(path)
        elif entry.kind == "link":
            self.info = "Symbolic link · not followed"
        elif entry.kind != "file":
            self.info = "Special file · preview disabled"
        else:
            # Recheck the opened file in case it changed after scanning.
            fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            with os.fdopen(fd, "rb") as stream:
                st = os.fstat(fd)
                if not stat.S_ISREG(st.st_mode):
                    self.info = "Entry changed"
                    return
                data = stream.read(min(LIMIT, st.st_size))
            self.size = f"{st.st_size} bytes"
            if b"\0" in data:
                self.info = "Binary file"
                return
            if st.st_size > LIMIT:
                self.size += " · first 256 KiB"
            lines = data.decode(errors="replace").split("\n")
            if not lines[-1]:
                lines.pop()
            self.lines = [line.rstrip("\r") for line in lines]

    def draw(self, tui: slimtui.Context, area: Rect, focused: bool) -> None:
        if not self.entry:
            return
        if self.entry.kind == "dir":
            tui.line(area, 0, display_name(self.entry.name), ACCENT)
            tui.line(area, 1, self.info, MUTED)
            tui.line(area, 3, "→ Go up" if self.entry.name == ".." else "→ Enter directory")
        elif not self.lines:
            tui.line(area, 0, self.info or "Empty file", MUTED)
        else:
            visible = tui.viewport(area, self.scroll, len(self.lines), keyboard=focused, scrollbar="auto")
            for row, index in enumerate(visible):
                tui.line(visible.area, row, self.lines[index])


class Browser:
    def __init__(self, path: Path) -> None:
        self.entries = scan(path)
        self.path = path.resolve()
        self.query = ""
        self.copy_path = ""
        self.copy_from_filter = False
        # Each directory has a distinct list ID. Focus the new list on its first frame.
        self.entering_directory = True
        self.preview = Preview(self.path, None)
        self.filter(None)

    @property
    def current(self) -> Entry | None:
        return self.matches[self.selected] if self.selected is not None else None

    def filter(self, preferred: str | None) -> None:
        pattern = re.compile(re.escape(self.query), re.ASCII | re.IGNORECASE) if self.query else None
        self.matches: list[Entry] = []
        self.rows: list[ListRow] = []
        for entry in self.entries:
            match = pattern.search(entry.name) if pattern else None
            if pattern and (entry.name == ".." or match is None):
                continue
            self.matches.append(entry)
            self.rows.append(entry.row(match))
        self.selected = next((i for i, e in enumerate(self.matches) if e.name == preferred), None)
        if self.selected is None:
            self.selected = next((i for i, e in enumerate(self.matches) if e.name != ".."), None)
        self.reveal = True
        self.message = ""

    def navigate(self, name: str) -> None:
        path = self.path.parent if name == ".." else self.path / name
        try:
            self.entries = scan(path)
        except OSError as error:
            self.message = error.strerror or str(error)
            return
        preferred = self.current.name if self.current else None
        if name != ".":
            preferred = self.path.name if name == ".." else None
            self.query = ""
            self.entering_directory = True
        self.path = path
        self.filter(preferred)
        self.preview = Preview(path, None)

    def files(self, tui: slimtui.Context, area: Rect, editing: bool) -> bool:
        filter_id = None
        submitted = False
        empty = not self.entries or (len(self.entries) == 1 and self.entries[0].name == "..")
        header: str | None = "Empty directory" if empty else "Files"
        if editing and area.height:
            edit = tui.input_text("/", self.query, area=area.take_rows(1), max_bytes=256)
            filter_id = tui.get_item_id()
            if edit.changed:
                self.query = edit.value
                self.filter(self.current.name if self.current else None)
            submitted = edit.submitted
            header = None
            area = area.inset_rows(top=1)
        elif self.query:
            header = f"Files / {self.query}"

        with tui.child("files", area=area) as visible:
            if not visible:
                return False
            # Keep the match color and underline on the selected row.
            with tui.list_selection(overrides=Attr.bg):
                result = tui.list(
                    display_name(str(self.path)), tui.content_rect(), self.rows, self.selected, header=header,
                    empty="" if empty else "No matches", reveal=self.reveal, navigate_from=filter_id,
                )

        if request := result.context_request:
            name = self.matches[request.index].name
            path = self.path.parent if name == ".." else self.path / name
            self.copy_path = display_name(str(path))
            self.copy_from_filter = editing
            tui.open_popup_at("copy-path", request.pos)
        with tui.popup("copy-path", width=15, height=3) as opened:
            if opened and tui.menu_item("Copy path.."):
                tui.copy_to_clipboard(self.copy_path)
        self.reveal = area.height < (2 if header else 1) or area.width < 4
        if self.selected != result.selected:
            self.message = ""
        self.selected = result.selected
        return submitted or result.submitted

    def footer(self, tui: slimtui.Context, hints: str) -> None:
        bar = tui.content_rect().last_row()
        if self.message:
            tui.line(bar, 0, self.message, BAR)
            return
        label = display_name(self.current.name) if self.current else ""
        if self.preview.size and bar.width >= 48:
            label += "  " + self.preview.size
        reserve = min(bar.width // 2, tui.text_width(label) + 2)
        left, right = bar.split_at_column(min(tui.text_width(hints), bar.width - reserve))
        tui.line(left, 0, hints, BAR)
        tui.line(right, 0, label, BAR, right=True)

    def draw(self, tui: slimtui.Context) -> None:
        if tui.shortcut(Key.ctrl("q"), scope="global"):
            tui.request_quit()
        if not tui.is_popup_open("preview-full"):
            self.draw_split(tui)
        with tui.popup_modal("preview-full", title_bar=False, border=False) as visible:
            if not visible:
                return
            if tui.shortcut(Key.alt(Key.up)):
                tui.close_current_popup()
                self.navigate("..")
                return
            if tui.shortcut(Key.left) or tui.shortcut(Key.escape) or tui.shortcut(Key.backspace):
                tui.close_current_popup()
            else:
                self.preview.draw(tui, tui.content_rect().inset_rows(bottom=1), True)
                self.footer(tui, " ←/Esc Back  ↑↓ Scroll  Ctrl+Q Quit ")
                return

        # Submit the restored control before the next key arrives.
        self.reveal = True
        self.draw_split(tui)

    def draw_split(self, tui: slimtui.Context) -> None:
        if tui.shortcut(Key.alt(Key.up)):
            self.navigate("..")
            return
        screen = tui.content_rect()
        fits = screen.width >= 4 and screen.height >= 4
        title = display_name(str(self.path)) if fits else "Resize to show files (4 rows minimum)"
        tui.line(screen, 0, title, ACCENT)
        tui.set_cursor_screen_pos(0, 1)
        files, preview = tui.split(
            "browser", height=-1, resize="keep_first", initial_cells=34, min_first=16, min_second=18,
        )

        editing = tui.focused_id() == tui.get_id("/") and not self.entering_directory
        if tui.is_popup_open("copy-path"):
            # Keep the filter in place while the popup owns focus.
            editing = self.copy_from_filter
        # A resize can hide the focused pane and clear focus.
        # Return focus to Files, just as when entering a directory.
        if self.entering_directory or tui.focused_id() is None:
            tui.focus_next_item()
            self.entering_directory = False
        if tui.shortcut(Key.ctrl("f")) or tui.shortcut(Key.char("/")):
            editing = True
            tui.focus_next_item()
        elif tui.is_child_focused("preview"):
            if not preview.width or tui.shortcut(Key.left) or tui.shortcut(Key.backspace) or tui.shortcut(Key.escape):
                tui.focus_next_item()
        elif (editing or self.query) and tui.shortcut(Key.escape):
            self.query = ""
            self.filter(self.current.name if self.current else None)
            editing = False
            tui.focus_next_item()
        elif tui.is_child_focused("files") and (tui.shortcut(Key.left) or tui.shortcut(Key.backspace)):
            self.navigate("..")
            return

        submitted = self.files(tui, files, editing)
        entry = self.current
        if entry is not self.preview.entry:
            self.preview = Preview(self.path, entry)
        if fits and entry:
            right = tui.is_child_focused("files") and tui.shortcut(Key.right)
            expand = tui.is_child_focused("preview") and (tui.shortcut(Key.enter) or tui.shortcut(Key.right))
            if right and preview.width and entry.kind != "dir":
                tui.focus_next_item()
            elif submitted or right or expand:
                if entry.kind == "dir":
                    self.navigate(entry.name)
                    return
                if self.preview.lines is not None:
                    tui.open_popup("preview-full")
                    return

        with tui.child("preview", area=preview, focusable=True) as visible:
            if visible:
                self.preview.draw(tui, tui.content_rect(), tui.is_window_focused())
        if tui.shortcut(Key.f5):
            self.navigate(".")
            return
        if editing:
            self.footer(tui, " ↑↓ Select  Enter Open  Esc Clear  Ctrl+Q Quit ")
        elif tui.is_child_focused("preview"):
            hints = " ← Files  ↑↓ Scroll  → Expand  Ctrl+Q Quit " if self.preview.lines is not None else " ← Files  Ctrl+Q Quit "
            self.footer(tui, hints)
        else:
            key = "/ or Ctrl+F" if screen.width >= 76 else "/"
            self.footer(tui, f" ← Parent  → Open  {key} Filter  Ctrl+Q Quit ")


if __name__ == "__main__":
    if len(sys.argv) > 2:
        raise SystemExit("usage: browser.py [directory]")
    app = Browser(Path(sys.argv[1] if len(sys.argv) > 1 else "."))
    slimtui.Context().run(app.draw)
