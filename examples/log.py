"""Pipe a command into this viewer, or run it directly for sample output."""

import asyncio
from bisect import bisect_left
from collections import deque
from dataclasses import dataclass
import os
import stat
import sys

import slimtui
from slimtui import CellStyle, DrawList, Key, Rect, Text, Viewport


@dataclass
class Line:
    number: int
    text: str | Text
    plain: str


class History:
    """Keep the last 4096 rows, including a possibly incomplete final row."""

    def __init__(self, capacity: int = 4096) -> None:
        self.lines: deque[Line] = deque(maxlen=capacity)
        self.pending = b""
        self.total = 0

    def append(self, chunk: bytes) -> None:
        # Re-decode the last row if a read split a UTF-8 character or escape.
        if self.pending:
            self.lines.pop()
            self.total -= 1
        parts = chunk.split(b"\n")
        for i, part in enumerate(parts):
            self.pending += part[:8192 - len(self.pending)]
            complete = i < len(parts) - 1
            if complete or self.pending:
                raw = self.pending.removesuffix(b"\r").decode(errors="replace")
                raw = raw.replace("\0", "�").replace("\t", "    ")
                text = raw if raw.isprintable() else Text.from_ansi(raw)
                plain = text if isinstance(text, str) else text.plain
                self.total += 1
                self.lines.append(Line(self.total, text, plain))
            if complete:
                self.pending = b""


class Viewer:
    def __init__(self) -> None:
        self.history = History()
        self.scroll = Viewport()
        self.eof = False
        self.query = ""
        self.filtered = False
        self.current: int | None = None
        self.row_numbers: list[int] = []
        self.origin = 0

    def edit_query(self, tui: slimtui.Context, area: Rect) -> bool:
        if area.width >= 60:
            area, hints = area.split_at_column(area.width - 36)
            tui.line(hints, 0, " Enter keep  F3 next  Esc cancel", CellStyle(dim=True))
        edit = tui.input_text(" Find", self.query, area=area, max_bytes=256)
        self.query = edit.value
        if not self.query:
            self.filtered = False
        if edit.submitted:
            tui.focus_window("log")
        return edit.changed

    def top_number(self) -> int:
        return self.row_numbers[self.scroll.top] if self.scroll.top < len(self.row_numbers) else 0

    def navigate(self, tui: slimtui.Context, hits: list[int], changed: bool) -> bool:
        if not hits:
            self.current = None
            return False
        if self.current and self.current not in hits:
            self.current = None
        if changed:
            index = bisect_left(hits, self.origin)
        elif tui.shortcut(Key.f3):
            start = self.current + 1 if self.current else self.top_number()
            index = bisect_left(hits, start)
        elif tui.shortcut(Key.shift(Key.f3)):
            index = bisect_left(hits, self.current or self.top_number()) - 1
        else:
            return False
        self.current = hits[index % len(hits)]
        return True

    def filter_anchor(self, height: int) -> int:
        # Keep a visible match in view, but don't jump back after manual scrolling.
        top = self.scroll.top
        visible = self.row_numbers[top:top + height]
        if self.current is not None and self.current in visible:
            return self.current
        return self.top_number()

    def update_scroll(self, rows: list[Line], anchor: int | None, offset: int = 0) -> bool:
        """Map a stable line number to the new rows and report whether to follow incoming lines."""
        numbers = [line.number for line in rows]
        follow = self.scroll.at_end
        if anchor is not None:
            self.scroll.top = max(0, bisect_left(numbers, anchor) - offset)
            follow = False
        elif numbers:
            self.scroll.discard(bisect_left(self.row_numbers, numbers[0]))
        self.row_numbers = numbers
        return follow

    def draw(self, tui: slimtui.Context) -> None:
        if tui.shortcut(Key.ctrl("q")) or tui.shortcut(Key.char("q")):
            tui.request_quit()
        area = tui.content_rect()
        body, footer = area.inset_rows(bottom=1), area.last_row()
        was_filtered = self.filtered
        editing = tui.focused_id() == tui.get_id(" Find")
        cancel = False
        if tui.shortcut(Key.escape):
            if not editing and not self.query:
                tui.request_quit()
            cancel = editing
            editing = False
            self.filtered = False
            self.query = ""
            tui.focus_window("log")
        elif tui.shortcut(Key.ctrl("f")) or tui.shortcut(Key.char("/")):
            self.origin = self.top_number()
            editing = True
            self.filtered = False
            self.query = ""
            tui.focus_next_item()
        elif self.query and tui.shortcut(Key.ctrl("l")):
            self.filtered = not self.filtered

        changed = editing and self.edit_query(tui, footer)
        lines = list(self.history.lines)
        hits = [line for line in lines if self.query in line.plain] if self.query else []
        jump = self.navigate(tui, [line.number for line in hits], changed)
        rows = hits if self.filtered else lines

        anchor = None
        if jump:
            anchor = self.current
        elif cancel:
            anchor = self.origin
        elif was_filtered != self.filtered:
            anchor = self.filter_anchor(body.height)
        follow = self.update_scroll(rows, anchor, body.height // 2 if jump else 0)

        # The child owns keyboard focus. The viewport scrolls the log rows.
        with tui.child("log", area=body, focusable=True, scroll_y=False) as visible:
            if visible:
                self.draw_rows(tui, rows, follow)
        if not editing:
            self.footer(tui, footer, len(hits))

    def footer(self, tui: slimtui.Context, area: Rect, count: int) -> None:
        state = "EOF" if self.eof else "LIVE" if self.scroll.at_end else "PAUSED"
        if self.query:
            toggle = "all" if self.filtered else "filter"
            matches = "1 line" if count == 1 else f"{count} lines"
            status = f"{matches}  F3 next  Shift+F3 prev  ^L {toggle}  Esc clear  {self.query}"
        else:
            status = f"{self.history.total} lines  ↑↓ PgUp/PgDn  End follow  / find  q quit"
        tui.line(area, 0, f" {state}  {status}", CellStyle(fg=0, bg=6, bold=True))

    def draw_rows(self, tui: slimtui.Context, rows: list[Line], follow: bool) -> None:
        body = tui.content_rect()
        visible = tui.viewport(body, self.scroll, len(rows), keyboard=tui.is_window_focused(),
                               follow=follow, scrollbar="auto")
        draw = tui.draw_list()
        width = tui.text_width(self.query)
        for y, i in enumerate(visible):
            line = rows[i]
            draw.line(visible.area, y, line.text)
            if self.query:
                self.highlight(tui, draw, visible.area, y, line, width)
        if not rows:
            hint = "No matches" if self.filtered else "No output" if self.eof else "Waiting for input…"
            tui.line(visible.area, 0, hint, CellStyle(dim=True))

    def highlight(self, tui: slimtui.Context, draw: DrawList, area: Rect, y: int, line: Line, width: int) -> None:
        start = x = 0
        while x < area.width:
            pos = line.plain.find(self.query, start)
            if pos < 0:
                break
            x += tui.text_width(line.plain[start:pos])
            if x >= area.width:
                break
            rect = area.sub_rect(x, y, width, 1)
            draw.apply_style(rect, bg=166 if line.number == self.current else 58, reverse=False)
            x += width
            start = pos + len(self.query)


async def receive(tui: slimtui.Context, app: Viewer, fd: int) -> None:
    # Pipes must never block the UI. Regular files cannot use add_reader
    # on every platform, so yield between bounded reads for redirected files.
    mode = os.fstat(fd).st_mode
    if stat.S_ISFIFO(mode) or stat.S_ISSOCK(mode):
        loop = asyncio.get_running_loop()
        reader = asyncio.StreamReader()
        with os.fdopen(os.dup(fd), "rb", buffering=0) as pipe:
            transport, _ = await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), pipe)
            try:
                while chunk := await reader.read(16384):
                    app.history.append(chunk)
                    tui.request_redraw()
                    await asyncio.sleep(0)
            finally:
                transport.close()
    else:
        while chunk := os.read(fd, 16384):
            app.history.append(chunk)
            tui.request_redraw()
            await asyncio.sleep(0)
    app.eof = True
    tui.request_redraw()


async def sample(tui: slimtui.Context, app: Viewer) -> None:
    while True:
        n = app.history.total + 1
        message = "\x1b[93mWARN\x1b[0m  slow query" if n % 7 == 0 else "\x1b[32mINFO\x1b[0m  request completed"
        app.history.append(f"{n:06}  {message}\n".encode())
        tui.request_redraw()
        await asyncio.sleep(0.25)


async def main() -> None:
    tui, app = slimtui.Context(), Viewer()
    async with asyncio.TaskGroup() as tasks:
        producer = tasks.create_task(sample(tui, app) if sys.stdin.isatty() else receive(tui, app, 0))
        try:
            await tui.run_async(app.draw)
        finally:
            producer.cancel()


if __name__ == "__main__":
    asyncio.run(main())
