"""A local producer sends updates while the counter stays interactive."""

import asyncio

import slimtui

from counter import Counter


class StreamingCounter(Counter):
    def __init__(self) -> None:
        super().__init__()
        self.received = 0

    async def receive(self, tui: slimtui.Context) -> None:
        while True:
            await asyncio.sleep(0.5)
            self.received += 1
            tui.request_redraw()

    def draw(self, tui: slimtui.Context) -> None:
        super().draw(tui)
        tui.reserve()
        tui.text(f"Received: {self.received}")
        tui.text("Tab / arrows move    Space / Enter activate    q quit")


async def main() -> None:
    tui = slimtui.Context()
    app = StreamingCounter()
    async with asyncio.TaskGroup() as tasks:
        producer = tasks.create_task(app.receive(tui))
        try:
            await tui.run_async(app.draw)
        finally:
            producer.cancel()


if __name__ == "__main__":
    asyncio.run(main())
