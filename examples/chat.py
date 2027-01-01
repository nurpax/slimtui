"""A multiline prompt and a scrolling transcript with simulated streaming replies."""

import asyncio
from bisect import bisect_right
from dataclasses import dataclass, field

import slimtui
from slimtui import CellStyle, Key, Rect, Viewport

YOU = CellStyle(fg=117, bold=True)
ASSISTANT = CellStyle(fg=150, bold=True)
MUTED = CellStyle(fg=245)
BAR = CellStyle(fg=252, bg=236)
PLAIN = CellStyle()


@dataclass
class Message:
    role: str
    style: CellStyle
    text: str = ""
    _width: int = 0
    _source: str | None = None
    _rows: list[str] = field(default_factory=list)
    offsets: list[int] = field(default_factory=list)

    def wrap(self, tui: slimtui.Context, width: int) -> list[str]:
        if (width, self.text) != (self._width, self._source):
            source = self.text.replace("\0", "�").replace("\r\n", "\n").replace("\r", "\n")
            self._rows = tui.wrap_text(source, width)
            # Anchor to source positions. A break can consume a newline or the
            # space between two words, while a split inside a word consumes none.
            self.offsets = []
            pos = 0
            for row in self._rows:
                if self.offsets and pos < len(source):
                    if source[pos] == "\n" or (source[pos] == " " and not row.startswith(" ")):
                        pos += 1
                self.offsets.append(pos)
                pos += len(row)
            self.offsets.append(len(source))
            self._width, self._source = width, self.text
        return self._rows


def scripted_reply(prompt: str) -> str:
    return (
        f"You sent {len(prompt.splitlines())} line(s) and {len(prompt)} characters. "
        "This reply is generated locally.\n\n"
        "Try typing another prompt while this text arrives. Press Ctrl+J to add a line, "
        "or paste several lines at once.\n\n"
        "Scroll up to read an earlier message. The transcript will stay there until "
        "you scroll back to the bottom. Resize the terminal to see the lines reflow."
    )


class ChatPane:
    def __init__(self) -> None:
        self.messages: list[Message] = []
        self.scroll = Viewport()
        self.draft = ""
        self.busy = False
        self.interrupted = False
        self.requests: asyncio.Queue[str] = asyncio.Queue()
        self.anchor: tuple[int, int] | None = None
        self.width = 0

    async def serve(self, tui: slimtui.Context) -> None:
        while True:
            prompt = await self.requests.get()
            answer = Message("Assistant", ASSISTANT)
            self.messages.append(answer)
            response = scripted_reply(prompt)
            for i in range(0, len(response), 5):
                if i > 0:
                    await asyncio.sleep(0.045)
                if self.interrupted:
                    answer.text += "\n[Interrupted]"
                    break
                answer.text += response[i:i + 5]
                tui.request_redraw()
            self.busy = False
            self.requests.task_done()
            tui.request_redraw()

    def transcript(self, tui: slimtui.Context, area: Rect) -> None:
        if not area.width or not area.height:
            return
        if not self.messages:
            tui.line(area, 0, "Chat", ASSISTANT)
            tui.line(area, 1, "Send a prompt to try a simulated streaming reply.", MUTED)
            return

        # Anchor a scrolled reader to a message and character, even on reflow.
        blocks = [m.wrap(tui, area.width) for m in self.messages]
        count = sum(len(rows) + 2 for rows in blocks) - 1
        reflow = self.anchor is not None and self.width != area.width
        if self.anchor and reflow:
            index, offset = self.anchor
            top = sum(len(rows) + 2 for rows in blocks[:index])
            self.scroll.top = top + bisect_right(self.messages[index].offsets, offset)
        requested = self.scroll.top
        self.width = area.width
        visible = tui.viewport(area, self.scroll, count, keyboard=True, follow=not reflow)
        if self.scroll.top != requested or self.scroll.top == self.scroll.max_top:
            self.anchor = None
        start = 0
        for index, (message, rows) in enumerate(zip(self.messages, blocks)):
            if start >= visible.stop:
                break
            end = start + len(rows) + 2
            if self.anchor is None and start <= visible.start < end and self.scroll.top < self.scroll.max_top:
                n = visible.start - start - 1
                offset = -1 if n < 0 else message.offsets[n]
                self.anchor = index, offset
            if start in visible:
                tui.line(visible.area, start - visible.start, message.role, message.style)
            first = start + 1
            for line in range(max(first, visible.start), min(end - 1, visible.stop)):
                tui.line(visible.area, line - visible.start, rows[line - first], PLAIN)
            start = end

    def draw(self, tui: slimtui.Context, area: Rect) -> None:
        if tui.global_shortcut(Key.ctrl("q")):
            tui.request_quit()
        if not area.height or not area.width:
            return
        if self.busy and tui.shortcut(Key.escape):
            self.interrupted = True
        body = area.inset_rows(bottom=int(area.height > 1))
        height = min(8, max(1, body.height // 2), len(tui.wrap_text(self.draft, max(1, area.width - 3))))
        prompt = body.take_rows(-height)
        marker, editor = prompt.split_at_column(2 if area.width > 3 else 0)
        tui.line(marker, 0, "›", YOU)
        result = tui.input_text_multiline("prompt", self.draft, editor)
        self.draft = result.value
        if result.submitted and not self.busy and self.draft.strip():
            self.messages.append(Message("You", YOU, self.draft))
            self.requests.put_nowait(self.draft)
            self.draft = ""
            self.busy = True
            self.interrupted = False
            self.scroll.top = self.scroll.max_top
            self.anchor = None
        self.transcript(tui, body.inset_rows(bottom=height + 1))
        if area.height > 1:
            action = "Esc Interrupt" if self.busy else "Enter Send"
            status = "Ready"
            if self.busy:
                status = "Stopping" if self.interrupted else "Working"
            bar = area.last_row()
            keys, state = bar.split_at_column(max(0, bar.width - len(status) - 2))
            hints = f" {action}"
            newline = "Shift+Enter/Ctrl+J Newline" if bar.width >= 90 else "Ctrl+J Newline"
            for hint in ("Ctrl+Q Quit", "Ctrl+C Copy", "Ctrl+X Cut", newline, "PgUp/PgDn Scroll"):
                if len(hints) + 3 + len(hint) <= keys.width:
                    hints += "   " + hint
            tui.line(keys, 0, hints, BAR)
            tui.line(state, 0, f" {status} ", BAR)


async def main() -> None:
    tui = slimtui.Context()
    tui.quit_on_ctrl_c = False
    pane = ChatPane()
    async with asyncio.TaskGroup() as tasks:
        worker = tasks.create_task(pane.serve(tui))
        try:
            await tui.run_async(lambda c: pane.draw(c, c.content_rect()))
        finally:
            worker.cancel()


if __name__ == "__main__":
    asyncio.run(main())
