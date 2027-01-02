"""Drive the installed wheel through an isolated pseudo-terminal."""

import os
import select
import signal
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path

import pytest

termios = pytest.importorskip("termios")
ROOT = Path(__file__).resolve().parents[2]


def tty_mode(fd):
    mode = termios.tcgetattr(fd)
    # Darwin sets PENDIN when TCSANOW switches back to canonical mode.
    mode[3] &= ~getattr(termios, "PENDIN", 0)
    return mode


class Screen:
    def __init__(self, fd, process):
        self.fd = fd
        self.process = process

    def send(self, data):
        os.write(self.fd, data)

    def until(self, text):
        data = bytearray()
        deadline = time.monotonic() + 5
        while text not in data:
            if self.process.poll() is not None and not select.select([self.fd], [], [], 0)[0]:
                pytest.fail(f"terminal exited early: {data[-300:]!r} {self.process.returncode!r}")
            if time.monotonic() >= deadline:
                pytest.fail(f"missing {text!r} in {data[-350:]!r}")
            if select.select([self.fd], [], [], 0.1)[0]:
                data.extend(os.read(self.fd, 65536))
        return bytes(data)


@contextmanager
def terminal(*args, piped=False):
    master, slave = os.openpty()
    try:
        termios.tcsetwinsize(slave, (16, 90))
        original = tty_mode(slave)
        with tempfile.TemporaryFile() as errors, subprocess.Popen(
            [sys.executable, *args], cwd=ROOT, start_new_session=True,
            stdin=subprocess.PIPE if piped else slave, stdout=slave, stderr=errors,
        ) as process:
            try:
                yield Screen(master, process)
                process.wait(timeout=4)
                errors.seek(0)
                stderr = errors.read()
                assert process.returncode == 0 and not stderr, stderr
                assert tty_mode(slave) == original
            except BaseException:
                errors.seek(0)
                print(errors.read().decode(errors="replace")[-1200:])
                raise
            finally:
                if process.poll() is None:
                    process.kill()
    finally:
        os.close(slave)
        os.close(master)


def test_blocking_counter_keyboard_mouse_resize_and_idle():
    with terminal("examples/counter.py") as screen:
        screen.until(b"Value")
        screen.send(b" \t\r")
        screen.until(b"4;8H10")
        termios.tcsetwinsize(screen.fd, (12, 72))
        screen.process.send_signal(signal.SIGWINCH)
        screen.until(b"Counter")
        screen.send(b"\x1b[<0;4;3M\x1b[<0;4;3m")
        screen.until(b"2\x1b[?2026l")
        assert not select.select([screen.fd], [], [], 0.12)[0]
        screen.send(b"q")
        screen.until(b"\x1b[?1049l")


def test_async_counter_and_ctrl_c():
    with terminal("examples/streaming_counter.py") as screen:
        screen.until(b"Received")
        screen.until(b"7;11H1")
        screen.send(b"\t\r")
        screen.until(b"4;8H1")
        screen.send(b"\x03")
        screen.until(b"\x1b[?1049l")


def test_ctrl_c_can_be_ignored_or_bound_per_context():
    with terminal("-c", """
from slimtui import Context, Key

ctx = Context()
assert ctx.quit_on_ctrl_c
ctx.quit_on_ctrl_c = False
assert not ctx.quit_on_ctrl_c and Context().quit_on_ctrl_c
enabled = False
seen = 0

def draw(ui):
    global enabled, seen
    if ui.shortcut(Key.char("a")):
        enabled = True
    if enabled and ui.shortcut(Key.ctrl("c")):
        seen += 1
    ui.text(("AAAA", "BBBB", "CCCC")[seen] if enabled else "Ready")
    if ui.shortcut(Key.char("q")):
        ui.request_quit()

ctx.run(draw)
""") as screen:
        screen.until(b"Ready")
        screen.send(b"\x03a")
        screen.until(b"AAAA")
        screen.send(b"\x03")
        screen.until(b"BBBB")
        screen.send(b"\x1b[99;5u")
        screen.until(b"CCCC")
        screen.send(b"q")
        screen.until(b"\x1b[?1049l")


def test_interactive_browser(tmp_path):
    (tmp_path / "notes").write_text("First line\nSecond line\n")
    with terminal("examples/browser.py", str(tmp_path)) as screen:
        screen.until(b"notes")
        screen.send(b"\x06\x1b[200~not")
        screen.send(b"es\x1b[201~\r")
        screen.until(b"First")
        screen.send(b"\x11")  # Ctrl+Q
        screen.until(b"\x1b[?1049l")


def test_async_burst_deadline_cancellation_and_draw_error():
    with terminal("-c", """
import asyncio, termios
from slimtui import Context

async def main():
    def mode():
        attrs = termios.tcgetattr(0)
        attrs[3] &= ~getattr(termios, "PENDIN", 0)
        return attrs
    before = mode()
    ctx = Context()
    draws = []
    def draw(ui):
        draws.append(ui.time)
        ui.text("running")
        if len(draws) == 2:
            ui.wake_after(0.025)
    task = asyncio.create_task(ctx.run_async(draw))
    await asyncio.sleep(.03)
    assert len(draws) == 1, draws
    for _ in range(100):
        ctx.request_redraw()
    await asyncio.sleep(.12)
    assert len(draws) == 3, draws
    assert draws[2] - draws[1] >= .025 - .000001
    task.cancel()
    try:
        await task
    except asyncio.CancelledError:
        pass
    assert mode() == before
    def fail(ui):
        raise ValueError("draw failed")
    try:
        await ctx.run_async(fail)
    except ValueError as exc:
        assert str(exc) == "draw failed"
    else:
        raise AssertionError("exception swallowed")
    assert mode() == before
    asyncio.get_running_loop().call_later(.01, ctx.request_quit)
    await ctx.run_async(lambda ui: ui.text("waiting"))
    assert mode() == before
    print("restored", flush=True)

asyncio.run(main())
""") as screen:
        screen.until(b"restored")


def test_slow_reader_does_not_block_input_or_stream(tmp_path):
    progress = tmp_path / "progress"
    with terminal("-c", """
import asyncio, sys
from pathlib import Path
from slimtui import Context, Key

async def main():
    marker = Path(sys.argv[1])
    ctx = Context()
    updates = 0
    confirmed = False
    def draw(ui):
        nonlocal confirmed
        if ui.shortcut(Key.char("x")):
            confirmed = True
        for _ in range(14):
            ui.text(("a" if updates % 2 else "b") * 88)
        if confirmed:
            ui.text("ACKNOWLEDGED")
    async def stream():
        nonlocal updates
        for i in range(80):
            updates += 1
            ctx.request_redraw()
            await asyncio.sleep(.02)
            if i == 30:
                marker.write_text("ready")
            if confirmed:
                marker.write_text("processed")
                return

    async with asyncio.TaskGroup() as group:
        group.create_task(stream())
        await ctx.run_async(draw)

asyncio.run(main())
""", str(progress)) as screen:
        # Let the PTY fill without reading any output, then send a shortcut.
        limit = time.monotonic() + 4
        while not progress.exists() and time.monotonic() < limit:
            time.sleep(.01)
        assert progress.exists()
        screen.send(b"x")
        while progress.read_text() != "processed" and time.monotonic() < limit:
            time.sleep(.01)
        assert progress.read_text() == "processed"
        screen.until(b"ACKNOWLEDGED")
        screen.send(b"\x03")
        screen.until(b"\x1b[?1049l")


def test_external_worker_wake_and_host_signal_handler():
    with terminal("-c", """
import asyncio, signal, threading
from slimtui import Context

def host_handler(*args):
    pass

async def main():
    ctx = Context()
    ui_thread = threading.get_ident()
    signal.signal(signal.SIGWINCH, host_handler)
    draws = 0
    def draw(ui):
        nonlocal draws
        assert threading.get_ident() == ui_thread
        draws += 1
        if draws == 2:
            ui.request_quit()
    try:
        ctx.run(draw)
    except RuntimeError as error:
        assert "run_async" in str(error)
    else:
        raise AssertionError("blocking run nested a loop")
    worker = threading.Timer(.08, ctx.request_redraw)
    worker.start()
    try:
        await asyncio.wait_for(ctx.run_async(draw), timeout=2)
    finally:
        worker.join()
    assert draws == 2
    assert signal.getsignal(signal.SIGWINCH) is host_handler
    ctx.request_redraw()
    print("done", flush=True)

asyncio.run(main())
""") as screen:
        screen.until(b"done")


def test_chat_ctrl_v_requests_clipboard_and_replaces_selection():
    with terminal("examples/chat.py") as screen:
        screen.until(b"Ready")
        screen.send(b"draft")
        screen.until(b"draft")
        screen.send(b"\x1b[1;2H\x16")
        screen.until(b"\x1b]52;c;?\x1b\\")
        screen.send(b"\x1b]52;c;cGFzdGVk\x1b\\")
        screen.until(b"pasted")
        screen.send(b"\x1b[1;2H\x03")
        screen.until(b"\x1b]52;c;cGFzdGVk\x1b\\")
        screen.send(b"\x11")


def test_chat_stream_and_multiline_prompt():
    with terminal("examples/chat.py") as screen:
        assert b"\x1b[>1u" in screen.until(b"Ready")
        screen.send(b"first\x1b[13;2usecond\nthird\r")
        screen.until(b"line")
        screen.send(b"draft")
        screen.until(b"draft")
        screen.send(b"\x1b")
        screen.until(b"Interrupted")
        screen.send(b"\x1b[1;2H\x03")
        screen.until(b"\x1b]52;c;ZHJhZnQ=\x1b\\")  # draft
        screen.send(b"\x18")
        screen.until(b"\x1b]52;c;ZHJhZnQ=\x1b\\")
        screen.send(b"\x11")
        assert b"\x1b[<u" in screen.until(b"\x1b[?1049l")


def test_queued_keys_reach_the_focused_child():
    with terminal("-c", """
from slimtui import Context, Key
moved = False
def draw(ctx):
    global moved
    ctx.text("Ready")
    if ctx.shortcut(Key.end):
        ctx.text("Root")
    with ctx.child("list", focusable=True):
        if ctx.shortcut(Key.down):
            moved = True
        elif ctx.shortcut(Key.end) and moved:
            ctx.text("Child")
Context().run(draw)
""") as screen:
        screen.until(b"Ready")
        screen.send(b"\x1b[B\x1b[F")
        screen.until(b"Child")
        screen.send(b"\x03")
        screen.until(b"\x1b[?1049l")


def test_modified_keys_reach_python_shortcuts():
    with terminal("-c", """
from slimtui import Context, Key
seen = []
def draw(ctx):
    ctx.text("Ready")
    if ctx.shortcut(Key.alt("q")):
        seen.append("Alternate")
    if ctx.shortcut(Key.char("s", ctrl=True, shift=True)):
        seen.append("Combined")
    if ctx.shortcut(Key.up.with_mods(alt=True, ctrl=True)):
        seen.append("Arrow")
    if ctx.shortcut(Key.shift(Key.f12)):
        seen.append("Function")
    for label in seen:
        ctx.text(label)
Context().run(draw)
""") as screen:
        screen.until(b"Ready")
        for raw, expected in [
            (b"\x1b[113;3u", b"Alternate"),
            (b"\x1b[115;6u", b"Combined"),
            (b"\x1b[1;7A", b"Arrow"),
            (b"\x1b[24;2~", b"Function"),
        ]:
            screen.send(raw)
            screen.until(expected)
        screen.send(b"\x03")
        screen.until(b"\x1b[?1049l")


def test_browser_right_click_copies_path_through_osc52(tmp_path):
    import base64

    (tmp_path / "alpha").write_text("First")
    (tmp_path / "beta").write_text("Second")
    with terminal("examples/browser.py", str(tmp_path)) as screen:
        screen.until(b"beta")
        screen.send(b"\x1b[<2;6;5M\x1b[<2;6;5m")
        screen.until(b"Copy path..")
        screen.send(b"\x1b[<0;8;6M\x1b[<0;8;6m")
        path = os.fsencode(tmp_path.resolve() / "beta")
        payload = b"\x1b]52;c;" + base64.b64encode(path) + b"\x1b\\"
        assert screen.until(payload).count(payload) == 1
        screen.send(b"\x11")
        screen.until(b"\x1b[?1049l")


def test_log_pipe_keeps_keyboard_separate_and_stays_open_after_eof():
    with terminal("examples/log.py", piped=True) as screen:
        pipe = screen.process.stdin
        screen.until(b"Waiting")
        pipe.write(b"\x1b[31mfirst\x1b[0m\n")
        pipe.flush()
        screen.until(b"first")
        screen.send(b"/")
        screen.until(b"Find")
        pipe.write(b"second\n")
        pipe.close()
        screen.until(b"second")
        screen.send(b"second\r")
        screen.until(b"EOF")
        screen.send(b"q")


def test_log_quits_while_waiting_for_more_input():
    with terminal("examples/log.py", piped=True) as screen:
        screen.until(b"Waiting")
        screen.send(b"q")


def test_shared_alternate_screen_across_runs():
    script = """
import asyncio
import subprocess
import termios
import slimtui

def draw(ui):
    ui.text(f"PageWidth{ui.content_rect().width}")
    ui.request_quit()

with slimtui.alternate_screen():
    slimtui.Context().run(draw, alternate_screen=False)
    assert termios.tcgetattr(1)[3] & termios.ICANON
    subprocess.run(["echo", "Editor"], check=True)
    termios.tcsetwinsize(1, (12, 72))
    asyncio.run(slimtui.Context().run_async(draw, alternate_screen=False))
print("Done", flush=True)
"""
    with terminal("-c", script, piped=True) as screen:
        data = screen.until(b"Done")
        assert data.count(b"\x1b[?1049h") == data.count(b"\x1b[?1049l") == 1
        before, after = data.split(b"Editor")
        assert before.index(b"\x1b[?1049h") < before.index(b"PageWidth90")
        assert after.index(b"PageWidth72") < after.index(b"\x1b[?1049l")
        for part in (before, after):
            cleanup = part[part.index(b"PageWidth"):]
            assert b"\x1b[<u" in cleanup
            assert b"\x1b[?1002;1003;1004;1006;1016l" in cleanup
            assert b"\x1b[?2004l" in cleanup
            assert b"\x1b[?25h" in cleanup
            assert b"\x1b[J" not in cleanup


def test_shared_alternate_screen_restored_on_error():
    script = """
import slimtui

def draw(ui):
    raise ValueError("failed draw")

try:
    with slimtui.alternate_screen():
        slimtui.Context().run(draw, alternate_screen=False)
except ValueError:
    print("Recovered", flush=True)
"""
    with terminal("-c", script) as screen:
        data = screen.until(b"Recovered")
        assert data.startswith(b"\x1b[?1049h\x1b[?1049lRecovered")
