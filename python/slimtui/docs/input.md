# Keyboard input and focus

Import `Key` with `from slimtui import Key`. Use `Key.char("q")` for a
printable key, `Key.enter` for a named key and `Key.shift(Key.f3)` or
`Key.ctrl("s")` for combinations.

## Where does a shortcut work?

An ordinary shortcut (`tui.shortcut`) works in the window where you
define it. Button and checkbox shortcuts follow the same rules.

- In the main window, the shortcut works while no popup is open.
- In a popup, it works while that popup is on top.
- Inside a child window, it also requires focus in that child or one of
  its descendants.

A global shortcut (`tui.global_shortcut`) works anywhere in the application,
regardless of which child has focus or which popup is open. Use it for
actions you want to keep available in every window, such as quitting.

```python
if tui.global_shortcut(Key.ctrl("q")):
    tui.request_quit()

if tui.button("Save", shortcut=Key.ctrl("s"), tab_stop=False):
    self.save()

with tui.child("preview", focusable=True) as visible:
    if visible:
        if tui.shortcut(Key.f3):
            self.next_match()
        self.draw_preview(tui)
```

Here, F3 works only when the preview has focus. Ctrl+S works anywhere
in the main window, including the preview. If you open a dialog, Ctrl+S
and F3 stop working, but Ctrl+Q can still quit the application.

## Which shortcut wins?

Making a shortcut global gives it no extra priority. When several actions
use the same key, slimtui uses the last completed draw to route it.

1. The focused widget gets its editing and activation keys first. For
   example, Enter can submit a text input even if a button binds Enter.
2. For other keys, slimtui checks the focused item's `item.shortcut(key)`,
   then the shortcuts in each enclosing child window, innermost first.
3. If the key is still available, the first matching call wins. This
   includes global shortcuts and ordinary shortcuts at the top level
   of the active popup or, when no popup is open, the main window.

If you change the preview shortcut from F3 to Ctrl+Q, pressing Ctrl+Q
in the focused preview goes to the next match. The global quit shortcut
still appears first in the code.

Register shortcuts on every draw, including redraws without input.
A clipped button can still receive its shortcut. Omit or disable it
when the action is unavailable.

## Move focus deliberately

Tab follows submission order and Shift+Tab goes back. Unclaimed arrows can
move focus. A toolbar control with `tab_stop=False` skips keyboard traversal
and keeps focus in the editor when clicked. Its shortcut still works.

## Focus a text input

Call `focus_next_item()` just before the widget you want to focus.
Calling it on every draw takes focus away from other controls. Here,
Ctrl+F moves focus to the search input. The application stores the
search text in `self.query`.

```python
import slimtui
from slimtui import Key


class Search:
    def __init__(self) -> None:
        self.query = ""

    def draw(self, tui: slimtui.Context) -> None:
        if tui.shortcut(Key.ctrl("f")):
            tui.focus_next_item()
        field = tui.input_text("Search", self.query)
        self.query = field.value
        if tui.button("Clear"):
            self.query = ""
```

By default, `tui.input_text` selects all the text when you move focus to
the input with the keyboard or `focus_next_item()`. Pass
`select_all_on_focus=False` to opt out. A click places the caret.
To select all the text in an input that already has focus, pass
`select_all=True` for one draw.

## Let editors use Ctrl+C

The live runner quits on Ctrl+C by default. To allow copying a selection,
configure the context before running and provide a separate quit action
such as Ctrl+Q above.

```python
tui = slimtui.Context()
tui.quit_on_ctrl_c = False
tui.run(app.draw)
```

Ctrl+X cuts a selection. Ctrl+V requests clipboard text from the terminal.
The reply can arrive later and goes to the editor focused at that time.
