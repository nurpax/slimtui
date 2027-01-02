# Writing a slimtui application in Python

Run `python -m slimtui docs TOPIC` for more detail.

- [layout](layout.md) — rows, sizing, split panes and scrolling
- [widgets](widgets.md) — editing values, stable IDs, lists and dialogs
- [input](input.md) — focus, keyboard shortcuts and clipboard keys
- [styling](styling.md) — themes, rich text and ANSI colors
- [testing](testing.md) — drive the same UI without a terminal

## Start with a draw function

Save this as `counter.py` and run `python counter.py`. Press Space to toggle
the step, Tab to focus Add, Enter to add and q to quit.

```python
import slimtui
from slimtui import Key


class Counter:
    def __init__(self) -> None:
        self.count = 0
        self.fast = False

    def draw(self, tui: slimtui.Context) -> None:
        tui.text(f"Count: {self.count}")
        self.fast = tui.checkbox("Step by ten", self.fast).value
        if tui.button("Add"):
            self.count += 10 if self.fast else 1
        tui.same_line()
        if tui.button("Quit", shortcut=Key.char("q")):
            tui.request_quit()


if __name__ == "__main__":
    slimtui.Context().run(Counter().draw)
```

This is immediate mode. Each call to `draw` describes the whole current UI.
Use ordinary loops and conditionals. To hide a control, skip its call. A
button returns true on activation, so handle the action right there.

Keep one application object and one context across draws. The application
owns values such as the count, field contents and selected row. The context
tracks interactions such as focus, caret position and pointer capture. It
recognizes controls by ID. Use `id="add"` on a button whose label changes
and `with tui.id_scope(record.key):` around controls repeated per record.

## One action can cause several draws

The counter draws the count before checking Add. After the press, slimtui
draws again without delivering the press twice, so the new count appears.
Input targets the last completed layout. A redraw between queued keys lets
the next key reach a newly opened dialog.

Keep side effects behind actions. Starting a job whenever a screen is
visible can start it several times.

```python
# Wrong: starts another job on every draw while the screen is visible.
if self.show_report:
    self.start_export()

# Start once per activation and draw progress as often as needed.
if tui.button("Export"):
    self.start_export()
if self.exporting:
    tui.text("Exporting…")
```

## Let the runner wait

`run` owns the terminal until quit. Keep the draw callback synchronous and
quick. In an existing asyncio loop, use `await tui.run_async(app.draw)`.
Run slow work outside the callback. When a result arrives, update application
state on the UI loop and call `tui.request_redraw()`. A worker thread can
also queue a result and call `request_redraw()` to wake the runner.

For timed updates, use the frame clock in seconds. Renew the wake request
on every draw while active. The earliest deadline in a draw wins.

```python
if self.running:
    tui.text(f"Elapsed: {tui.time - self.started_at:.1f}s")
    tui.wake_after(0.1)
```

## Check the result without a terminal

With the counter saved alongside this script, run the following with Python.
`replay` processes the keys and follow-up draws before returning.

```python
import slimtui
from slimtui import Key
from counter import Counter

app = Counter()
tui = slimtui.Context()
fb = slimtui.Framebuffer(40, 5)
tui.replay(fb, app.draw, [Key.space, Key.tab, Key.enter])
assert app.count == 10
assert fb.row_text(0).rstrip() == "Count: 10"
```

Run `python -m slimtui docs testing` for mouse input, individual frames
and simulated time. For a specific signature, try `help(slimtui.Context.button)`
in Python. The installed package also includes type annotations and stubs.
