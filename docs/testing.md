# Testing a UI without a terminal

Pass the same draw function you use interactively to `Context.replay`.
A framebuffer supplies the screen size and holds the result. Keep the same
context across steps so focus and scroll positions carry over.

## Check the result of an interaction

This test checks both an application value and what the user sees.

```python
import slimtui
from slimtui import Framebuffer, Key


def test_greeting():
    enabled = False

    def draw(tui: slimtui.Context) -> None:
        nonlocal enabled
        enabled = tui.checkbox("Enable greeting", enabled).value
        if enabled:
            tui.text("Hello, world!")

    tui = slimtui.Context()
    fb = Framebuffer(32, 2)
    tui.replay(fb, draw)
    assert fb.row_text(1).isspace()

    tui.replay(fb, draw, [Key.space])
    assert enabled
    assert fb.row_text(1).rstrip() == "Hello, world!"

    click = tui.click_widget(tui.get_id("Enable greeting"))
    tui.replay(fb, draw, click)
    assert not enabled
    assert fb.row_text(1).isspace()
```

Use `row_text(y)` for text assertions. It preserves trailing spaces. Use
`cell(x, y)` for individual graphemes, widths, colors and attributes.

## Choose the input

- Pass keys in order. Use `Event.text("apple")` for typing and `Event.paste(text)`
  for a paste. Send `Key.enter` separately to submit a field.
- To click a nested widget, save `tui.get_item_id()` immediately after drawing
  it. After the frame, `tui.click_widget(id)` generates a press and release
  at the center of the visible bounds. Check `tui.id_conflicts()` if an ID
  is ambiguous.
- To test hit boundaries, pass `Event.mouse_down(x, y)` and
  `Event.mouse_up(x, y)` directly. For context menus use `Event.right_down`
  and `Event.right_up`. Pass `clipboard=copies.append` to replay to capture
  writes in a list.

## Control frames and time

`replay` drains the input and follow-up draws at one instant. To inspect an
intermediate state such as a held button, use `with tui.frame(fb, events):`
and call your draw function once inside the block. Submit each event only once.
For a fresh context with a button, two queued Enter presses produce five draws
in order — initial, press, redraw, press, redraw. Use `frame_pending()` to
include the final redraw even after the input queue empties.

For timers, pass `now_ns` to either API. If `tui.next_wake_ns()` returns a
deadline, use that value as the next `now_ns` to advance directly to it.
The Python draw callback sees time in seconds.

## Zig replay

Pass the application and its draw function to `ctx.replay`. For example,
the [counter tests](../examples/counter_tests.zig) enable stepping by ten,
move focus to Increment and press Enter twice.

```zig
try ctx.replay(&fb, &app, Counter.draw, .{
    .events = &.{ .press(.space), .press(.tab), .press(.enter), .press(.enter) },
});
try std.testing.expectEqual(20, app.value);
```

The callback receives `(app, ctx)` and returns `void` or `!void`. Set `.now`
in nanoseconds to control time and `.clipboard` to supply a clipboard host.
Use `beginFrame` and `endFrame` to inspect [individual frames](architecture.md#one-frame).
