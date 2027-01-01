"""One POSIX terminal on the caller's asyncio loop. No native input worker."""

import asyncio
import os
import signal
import termios
import threading
import time
import tty
from collections.abc import Callable
from typing import TYPE_CHECKING, BinaryIO

from . import _native

if TYPE_CHECKING:
    from . import Context


class Redraw:
    """One deadline per burst, including notifications from other threads."""

    def __init__(self) -> None:
        self.loop = asyncio.get_running_loop()
        self.ready = asyncio.Event()
        self.lock = threading.Lock()
        self.deadline: int | None = None
        self.closed = False

    def request(self) -> None:
        with self.lock:
            if self.closed or self.deadline is not None:
                return
            self.deadline = time.monotonic_ns() + 1_000_000_000 // 60
            self.loop.call_soon_threadsafe(self.ready.set)

    def consume(self) -> None:
        # Clear before drawing. Requests during draw schedule a later frame.
        with self.lock:
            self.deadline = None

    def close(self) -> None:
        with self.lock:
            self.closed = True


class Output:
    """Finish each encoded diff before asking libvaxis for the next one."""

    def __init__(self, fd: int, wake: asyncio.Event) -> None:
        self.fd = fd
        self.loop = asyncio.get_running_loop()
        self.wake = wake
        self.pending = memoryview(b"")
        self.writable = True

    def on_writable(self) -> None:
        self.loop.remove_writer(self.fd)
        self.writable = True
        self.wake.set()

    def flush(self) -> None:
        if not self.pending or not self.writable:
            return
        try:
            n = os.write(self.fd, self.pending)
            self.pending = self.pending[n:]
        except BlockingIOError:
            pass
        if self.pending:
            self.writable = False
            self.loop.add_writer(self.fd, self.on_writable)

    async def finish(self, reset: bytes) -> None:
        # The terminal may have disconnected or stopped accepting bytes.
        try:
            async with asyncio.timeout(0.25):
                for part in (self.pending, memoryview(reset)):
                    self.pending = part
                    while self.pending:
                        self.wake.clear()
                        self.flush()
                        if self.pending:
                            await self.wake.wait()
        except (OSError, TimeoutError):
            pass
        finally:
            self.loop.remove_writer(self.fd)


async def _drive(ctx: "Context", draw: Callable[[], None], fd: int, redraw: Redraw,
                 alternate_screen: bool) -> None:
    loop = redraw.loop
    ready = redraw.ready
    session = _native._Session(alternate_screen)
    output = Output(fd, ready)
    readable = False
    resized = True
    dirty = False

    def on_input() -> None:
        nonlocal readable
        readable = True
        ready.set()

    def on_resize() -> None:
        nonlocal resized
        resized = True
        ready.set()

    # An embedding host may already own SIGWINCH. In that case the host can
    # request a redraw, which also samples the current terminal size.
    own_resize = (threading.current_thread() is threading.main_thread()
                  and signal.getsignal(signal.SIGWINCH) == signal.SIG_DFL)
    loop.add_reader(fd, on_input)
    installed = False
    try:
        if own_resize:
            # Leave any process-wide wakeup fd owned by the host alone.
            signal.signal(signal.SIGWINCH, lambda *_: loop.call_soon_threadsafe(on_resize))
            installed = True

        while not ctx.quit_requested():
            ready.clear()
            data = b""
            if readable and not ctx.has_pending_input():
                readable = False
                try:
                    data = os.read(fd, 4096)
                    if not data:
                        break
                except BlockingIOError:
                    pass

            now = time.monotonic_ns()
            timer = ctx.next_wake_ns()
            external = redraw.deadline
            due = (timer is not None and now >= timer) or (external is not None and now >= external)
            if resized or data or ctx.frame_pending() or due:
                resized = False
                redraw.consume()
                width, height = os.get_terminal_size(fd)
                session.begin(ctx, max(1, width), max(1, height), now, data)
                try:
                    draw()
                except BaseException:
                    ctx.abort_frame()
                    raise
                session.end(ctx)
                dirty = True

            output.flush()
            if dirty and not output.pending:
                output.pending = memoryview(session.output())
                dirty = False
                output.flush()

            if ctx.quit_requested():
                break
            if ctx.frame_pending() or readable:
                # Give streams, cancellation and fd callbacks a turn between frames.
                await asyncio.sleep(0)
                continue
            deadlines = [d for d in (ctx.next_wake_ns(), redraw.deadline) if d is not None]
            alarm = None
            if deadlines:
                delay = (min(deadlines) - time.monotonic_ns()) / 1_000_000_000
                alarm = loop.call_later(max(0.0, delay), ready.set)
            try:
                await ready.wait()
            finally:
                if alarm is not None:
                    alarm.cancel()
    finally:
        loop.remove_reader(fd)
        if installed:
            signal.signal(signal.SIGWINCH, signal.SIG_DFL)
        await output.finish(session.output(reset=True))


def terminal_path() -> str:
    return next((os.ttyname(n) for n in (0, 1, 2) if os.isatty(n)), "/dev/tty")


def screen_output() -> BinaryIO:
    return os.fdopen(os.open(terminal_path(), os.O_WRONLY | os.O_NOCTTY), "wb")


async def run(ctx: "Context", draw: Callable[[], None], redraw: Redraw,
              alternate_screen: bool) -> None:
    # macOS kqueue rejects the /dev/tty proxy. Reopen the actual device so
    # nonblocking mode and the reader registration are private to this runner.
    fd = os.open(terminal_path(), os.O_RDWR | os.O_NONBLOCK | os.O_NOCTTY)
    try:
        saved = tty.setraw(fd, termios.TCSANOW)
        try:
            await _drive(ctx, draw, fd, redraw, alternate_screen)
        finally:
            termios.tcsetattr(fd, termios.TCSANOW, saved)
    finally:
        os.close(fd)
