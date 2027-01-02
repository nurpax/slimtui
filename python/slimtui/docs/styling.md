# Styling controls and text

Use the context's style for a theme, a scoped override for a few calls
and spans for emphasis within a label.

## Themes and temporary changes

Configure the theme once before running. Keep keyboard focus distinct
from the pressed state.

```python
import slimtui

tui = slimtui.Context()
theme = slimtui.Style()
theme.button = slimtui.CellStyle(fg=252, bg=238)
theme.button_focused = slimtui.CellStyle(fg=16, bg=(197, 173, 255), bold=True)
theme.button_active = slimtui.CellStyle(fg=16, bg=221)
tui.style = theme
```

Assignment copies a theme or cell style. Edit `tui.style` to change the
active theme. Use `tui.style.copy()` for an independent snapshot.

```python
with tui.style.text.override(bold=True):
    tui.text("Build report")
tui.text("Details")
```

The previous bold setting returns at the end of the block.

## Keep text colors on the selected row

Wrap the entire `tui.list()` call in one `tui.list_selection()` block.
Pass all rows as usual. slimtui applies the selection style only to the
selected row.

```python
with tui.list_selection(overrides=slimtui.Attr.bg):
    result = tui.list("Files", tui.available_rect(), self.rows, self.selected)
self.selected = result.selected
```

With `Attr.bg`, slimtui uses the selection background for the entire
selected row. The text keeps its original foreground colors.

## Mix styles in a label

```python
from slimtui import Span, Text

title = Text("src/", Span("main.py", fg=221, bold=True))
tui.text(title)
```

Omitted attributes inherit the surrounding style. On a blue button the
filename keeps the blue background. Set `bold=False` to turn off inherited
bold. Colors accept an index from 0 to 255, an RGB triple or
`slimtui.Color.default` for the terminal default.

`Text` values are immutable. Reuse them across draws or combine them with
other spans, as in `Text("Opening ", title)`. Use `tui.text_width(title)`
to measure terminal columns. For horizontal scrolling,
`tui.line_from_column(area, row, title, column=offset)` returns true
when more text remains to the right.

## Decode ANSI colors

Plain strings do not interpret escape sequences. Decode each line of
colored output separately. SGR styling resets to the surrounding style
and does not carry over to the next call.

```python
from slimtui import Text

line = Text.from_ansi("Build \x1b[31mfailed\x1b[0m after 3s")
assert line.plain == "Build failed after 3s"
tui.text(line)
```
