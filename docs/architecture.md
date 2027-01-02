# How slimtui draws a frame

WORK IN PROGRESS

The application owns the values it displays. Each time its draw function runs, it
submits the controls that should exist now. A button returns whether it fired
during this call. The application can act on that result immediately.

[Context](../src/Context.zig) keeps the state needed to interpret the next input,
including focus, pointer capture, hit targets, popup order and scroll positions.
This lets the application rebuild the UI without keeping a tree of widget objects.
See [memory ownership](memory.md) for what survives each frame.

## One frame

The [Zig demo](../examples/demo.zig) uses this loop.

```zig
while (try terminal.nextFrame(&ctx)) {
    demo.draw(&ctx);
    try ctx.endFrame(terminal.framebuffer());
    try terminal.present();
}
```

1. `nextFrame` waits if the UI is idle, collects events and calls `beginFrame`.
   A custom host can call `beginFrame` directly with the size, character width
   policy, time, events and optional clipboard callback.
2. During `demo.draw`, a call like `ctx.button(label)` reserves space, registers
   the button's rectangle for hit testing and returns whether it was activated.
   The draw list keeps a copy of the label until `endFrame` paints it into the
   framebuffer. The application can reuse the buffer for the next button.
3. `endFrame` verifies that the application closed scopes in the reverse order
   they were opened and that the framebuffer size matches the frame. It resolves pending focus
   changes, clears the framebuffer and plays back the root and popup draw lists
   in order. It saves the new targets for the next input.
4. `present` asks libvaxis to send changes to the terminal. A headless host can
   inspect the same framebuffer directly.

For example, if `beginChild` returned true and the application skipped
`endChild`, `endFrame` returns `error.UnbalancedScope` before painting.
If application drawing fails partway through, call `abortFrame`. The Python `frame` context
manager does this on an exception. Both paths preserve the previous image and
restore input routing. Consumed events, application mutations and clipboard
writes have already happened.

## Why drawing can run more than once

Consider a counter with the value **above** its button. By the time the button
increments the counter, the old value is already in the draw list. A follow-up
frame draws the new value without delivering the press again.

```python
import slimtui
from slimtui import Framebuffer, Key

class Counter:
    value = 0

    def draw(self, tui: slimtui.Context) -> None:
        tui.text(f"Count {self.value}")
        if tui.button("Increment"):
            self.value += 1

counter = Counter()
fb = Framebuffer(24, 2)
tui = slimtui.Context()
tui.replay(fb, counter.draw, [Key.enter])
assert counter.value == 1
assert fb.row_text(0).rstrip() == "Count 1"
```

The first draw establishes input targets. After each input transition, the
context schedules a draw without input before routing the next transition. This
lets the application submit the controls and shortcuts for its new state.
For example, if one key opens and focuses an editor, the editor can receive the next key
even when both arrived together. A focused editor can still process several
consecutive edits in one transition.

Submit each batch once. The context queues incoming events even on a redraw.
Use `replay` in Zig or Python to drain immediate work at a fixed time.
A manual host can use `framePending()` to decide when to draw again.
Keep side effects behind actions. Store a transient message and its expiry in
application state if it should stay visible across redraws.

To dismiss a notice on the next input, check `ctx.hadInput()` (Python
`tui.had_input()`) before handling actions that can create a new notice.
It includes edits and popup input, even after a widget consumes them.
A redraw alone leaves the notice in place.

See [testing a UI](testing.md) for examples of replaying input and checking the screen.

## Identity and input routing

Two controls labelled `Open##left` and `Open##right` both display `Open`.
Their full strings contribute to different IDs. An explicit ID makes the label
literal. For repeated controls, scope IDs with a stable string or integer such
as a file path. A row index changes meaning when the list is sorted.

Use `tui.input_text(label, value, id="query")` in Python to keep focus and
caret position when the label changes. Zig accepts `.id` in `inputTextEx`.

The first registration of an ID wins. Inspect `idConflicts()` after the frame
and before the next `beginFrame`. Duplicate IDs are recoverable so a live host
can keep running while the application is being edited.

Input is routed against the last completed layout. That is the layout the user
saw, and it lets a control return its interaction before later controls run.

- A pointer press can focus a control and give it ownership of a drag through
  release, even outside its rectangle. Hover alone leaves focus unchanged.
- The focused control gets its editing or activation keys first. Enter in a
  text field can submit it even if an earlier button also binds Enter.
- For other keys, the focused item's `item.shortcut` has priority, followed
  by the innermost child containing focus, its ancestors and the layer root.
  `ctx.shortcut`, button shortcuts and checkbox shortcuts belong to the child
  where they are submitted. A child can contain focus through a descendant
  even if the child itself is not focusable. Within one scope the first match wins.
- Local shortcuts stay in the active popup layer. Move a binding to the
  root for an application fallback that stops working while a popup is open.
- To keep Ctrl+Q working even when the preview is open, the browser checks
  `ctx.globalShortcut(.ctrl('q'))` once at the start of drawing.
  Python uses `tui.global_shortcut(Key.ctrl("q"))`.
- Both terminal runners quit on Ctrl+C by default. Set `ctx.quit_on_ctrl_c = false`
  in Zig or `tui.quit_on_ctrl_c = False` in Python to route Ctrl+C like any
  other shortcut. An unclaimed Ctrl+C then leaves the application running.
- Directional focus navigation waits until frame completion so a shortcut
  later in the draw function can claim the arrow. Tab follows submission order.

Register shortcuts on input-free draws too. Wrapping them in `hadInput()`
would hide them when the context establishes priority for the next key.
Ordinary `if`/`else if` and short-circuit `or` work because the redraw
checks every alternative when none fires. A new binding can claim an
unclaimed key. If a matched item or child disappears or skips its binding
during dispatch, the key is discarded.

```zig
if (ctx.shortcut(.left)) previousPage();
const item = ctx.invisibleButton("Volume", .{});
if (item.shortcut(.left)) volume -|= 1;
if (item.shortcut(.right)) volume +|= 1;
```

The focused slider gets Left even though the page checks it first. Enter
and Space still set `item.activated`. See the [Python sliders](../examples/colors.py)
for the same pattern with `item.shortcut(Key.left)`.

For toolbar buttons, checkboxes and invisible buttons, set `tab_stop` to
false to leave keyboard focus in the current field or list. Tab, Shift+Tab
and arrows skip these controls. Clicks and explicit shortcuts still work.

```zig
if (ctx.buttonEx("Save", .{ .shortcut = .ctrl('s'), .tab_stop = false })) try save();
```

```python
if tui.button("Save", shortcut=Key.ctrl("s"), tab_stop=False):
    save()
```

For custom drawing, use `invisibleButton` (Python `invisible_button`) with
the same option. Bind the key with `ctx.shortcut` since `item.shortcut`
requires the item to have focus.

## Editing text

Hold Shift with Left, Right, Home or End to select text. Multiline fields
also support Shift+Up and Shift+Down. Up and Down remember the preferred
column across short rows. Home and End move within the visible wrapped row.
In multiline fields, Ctrl+Home and Ctrl+End jump to the beginning and end
of the entire field. Hold Shift to extend the selection to either boundary.
Typing or pasting replaces the selection. Backspace and Delete remove it.
Selected text uses `input_selection`, including a highlighted cell for a
selected newline. Copy preserves explicit line breaks and omits visual wraps.

Use your terminal’s Paste command (usually Cmd+V on macOS or Ctrl+Shift+V
on Linux). Both runners enable bracketed paste, so the terminal sends the
clipboard text directly to the focused editor.

Ctrl+V asks the terminal to read the clipboard using OSC 52. The terminal
may prompt for permission or ignore the request. The selection stays intact
until text arrives. The reply is an ordinary paste event, so it goes to
the editor focused when the reply arrives. Hosts without `requestPaste`
ignore the request. Disabling the `paste` binding leaves terminal Paste working.

Both editors share these configurable bindings.

| Action | Default | Effect |
| --- | --- | --- |
| `copy` | Ctrl+C | Copy the selection. Set `quit_on_ctrl_c` to false first. |
| `cut` | Ctrl+X | Copy the selection and remove it after a successful write. |
| `paste` | Ctrl+V | Request clipboard text from the terminal. |
| `word_left`, `word_right` | Ctrl+Left, Ctrl+Right | Move to the previous word start or next word end. |
| `select_word_left`, `select_word_right` | Ctrl+Shift+Left, Ctrl+Shift+Right | Extend the selection to the same boundaries. |
| `delete_word_left`, `delete_word_right` | Ctrl+Backspace, Ctrl+Delete | Delete the selection or skip adjacent whitespace and delete one word or punctuation run. |
| `line_start`, `line_end` | Ctrl+A, Ctrl+E | Move to the start or end of the logical line, across soft wraps. |
| `delete_to_start`, `delete_to_end` | Ctrl+U, Ctrl+K | Delete the selection or delete to that logical line boundary. |

Use distinct shortcuts. The first matching action in the table wins.
Bindings take effect at the start of the next frame. An application can
release a shortcut for its own use or assign another key.

```zig
ctx.quit_on_ctrl_c = false;
ctx.edit_bindings.delete_to_start = null;
ctx.edit_bindings.delete_word_left = .ctrl('w');
```

```python
tui.quit_on_ctrl_c = False
tui.set_edit_binding("delete_to_start", None)
tui.set_edit_binding("delete_word_left", Key.ctrl("w"))
```

Copy and cut do nothing without a selection. On a missing clipboard or a
failed write, Zig returns `clipboard_error` in the edit result and Python
raises an exception. The terminal decides whether to accept OSC 52 writes.
A successful write cannot confirm that the system clipboard changed.
Headless Python tests can pass `clipboard=copies.append` to `frame` or `replay`.
The [chat example](../examples/chat.py) uses Ctrl+C to copy and Ctrl+Q to quit.

## Layout, windows and custom controls

Geometry uses signed terminal cells. Use `ctx.setCursorScreenPos(x, y)` for
screen coordinates or `ctx.setCursorPos(x, y)` for offsets from the window's
outer corner before scrolling. Both cursor getters return a `Point`.

For requested sizes, positive means exact, zero fills the remaining space
and negative leaves a margin. For example, `.height = -1` leaves room for a footer.
`rect.takeRows(-1)` instead selects the last row of an existing rectangle.

Choose a primitive according to what the region needs.

| Need | Primitive |
| --- | --- |
| Space for custom drawing | `reserve(.{})` advances by one full-width row by default |
| A custom control | `invisibleButton` reserves space and returns focusable pointer and keyboard interaction |
| Two resizable rectangles | `split` manages the divider and returns geometry |
| Independent layout, scrolling and focus within a pane | `beginChild` establishes a child scope inside a rectangle |
| A layer above the current UI | `openPopup` and `beginPopupModal` give the popup its own draw list and input layer |

A focusable child is itself an item. Call `const child = ctx.lastItem();`
(Python `child = tui.last_item()`) immediately after entering it.
`child.mousePress()` and `child.rightClick()` return screen coordinates
when the child receives the event. Controls inside the child take priority.
Use `child.contextRequest()` to include Shift+F10. The Python methods are
`mouse_press()`, `right_click()` and `context_request()`.

Only end a scope that opened successfully. Put `defer ctx.endChild();` inside
the successful `if` branch. A child shares its parent's drawing layer.
Use `isWindowFocused()` to draw a focus indicator for the whole pane. See [windows](../examples/windows.zig) for pane composition and the
[demo](../examples/demo.zig) for controls built from interaction and drawing.

## Inline modal editors

Open the modal once with `openPopup` (Python `open_popup`). Pass its outer
rectangle in screen cells to `beginPopupModal` or `popup_modal` each draw.
For example, reserve the bottom rows for an editor while the list above
continues to reflow and reveal the selection.

```python
screen = tui.content_rect()
height = editor_height if tui.is_popup_open("Edit") else 0
draw_list(tui, screen.inset_rows(0, height))
with tui.popup_modal("Edit", area=screen.take_rows(-height),
                     title_bar=False, border=False) as opened:
    if opened:
        draw_editor(tui, tui.content_rect())
```

The area overrides the opening anchor. An empty area keeps the modal open.
Leave the list enabled. The modal blocks background clicks, wheel input and
ordinary shortcuts. Explicit global shortcuts still apply. Closing the modal
restores the previous focus if the control is still present.

## Scrolling

Pass `wheel_area` to `viewport` to include a header in the scroll target
while drawing rows only in the body. Set `to_end` for one draw to jump to
the bottom. Set `follow` to keep following new rows while at the bottom.

For a custom scrollable region, call `scrollWheel(area, top, max_top)`
(Python `scroll_wheel`) before handling the enclosing region. It returns
the new top row and leaves the event for the parent at a scroll limit.
Use `wheel(area)` to consume the signed line count directly.

## Drawing and clipping

[DrawList](../src/DrawList.zig) records text, geometry and style edits in
submission order. The context clip affects painting and pointer hit testing.
A draw-list clip affects painting alone. Clips intersect by default. A command
keeps the clip in effect when submitted, so popping the clip before playback
is safe. A shortcut can still fire when its button is clipped.

[Text](../src/rich_text.zig) stores sanitized UTF-8 and changes in style.
The ANSI decoder converts supported SGR sequences into text styles. Raw input escapes never go
straight to the terminal. The [grid](../src/grid.zig) places graphemes using
the frame's width policy. An omitted background preserves the cell background.
An explicit terminal default replaces it.

The [diff viewer](../examples/diff/Search.zig) draws syntax-highlighted rows,
then records style edits over matching columns. At playback those edits change
only the specified attributes of existing cells. Search can highlight text
without rebuilding syntax spans or reading a half-painted framebuffer.

## Waiting and presentation

`wakeAt` and `wakeAfter` request a draw on the host's monotonic clock in
nanoseconds. `nextWake()` reports the earliest request from the completed
frame. Request it again while a timer or animation remains active. With no
pending work or deadline the host can sleep indefinitely.

- [Terminal](../src/Terminal.zig) runs the Zig input loop with libvaxis.
  The [log viewer](../examples/log.zig) wakes the loop from a worker thread
  when the file size changes.
- The [Python runner](../python/slimtui/_terminal.py) uses asyncio and
  `/dev/tty`, leaving stdin available for piped data. [HostedTerminal](../src/HostedTerminal.zig)
  parses terminal bytes across reads. Draw callbacks run synchronously.
  External producers can call `request_redraw()`. Repeated requests coalesce.
- Encoding a frame advances libvaxis's record of the previous screen. If a
  write stalls, the runner must finish sending those bytes before encoding
  another frame. While it waits, newer draws can replace the pending image.

### Sharing the alternate screen

By default, Python's `run()` and `run_async()` enter the alternate screen and
return to the shell screen on exit. To keep the same screen across runs, let
the outer block manage it. Each runner still restores the terminal's input
settings before the next program starts.

```python
with slimtui.alternate_screen():
    await slimtui.Context().run_async(draw, alternate_screen=False)
    subprocess.run(["flow", "--no-alternate", filename], check=True)
    await slimtui.Context().run_async(draw, alternate_screen=False)
```

The block restores the shell screen even if the editor fails. An editor that
switches screens itself can expose the shell early. Pass `alternate_screen=False`
only when the caller already has an alternate screen active.

Zig hosts can use `session.initWithOptions(gpa, .{ .alternate_screen = false })`
on a `HostedTerminal` to manage screen switching themselves.

## Language boundaries

[Zig exports](../src/root.zig) define the native API. The [C implementation](../src/c_api.zig)
exposes a [binding ABI](../include/slimtui.h). The private [nanobind adapter](../python/adapter.cpp)
and [Python package](../python/slimtui/__init__.py) add Python values, exceptions
and context managers. All hosts use the same Zig routing and rendering code.

See the [development guide](../DEVELOPMENT.md) for build and test commands.
