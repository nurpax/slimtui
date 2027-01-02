# Layout

slimtui measures width in terminal columns and height in rows.

## The layout cursor

Each window has a layout cursor. It marks where slimtui will place the
next widget. After drawing a widget, slimtui normally moves the layout
cursor to the row below it. Call `tui.same_line()` to place the next
widget beside the previous one.

```python
tui.text("Project")
tui.same_line()
field = tui.input_text("##project", self.project, width=24)
self.project = field.value
```

Measure labels with `tui.text_width(label)` because a character can occupy
more or less than one column.

To position the next widget yourself, choose a coordinate system.

- `tui.set_cursor_pos(x, y)` uses offsets from the window's outer corner
  before scrolling. Read this position with `tui.cursor_pos()`.
- `tui.set_cursor_screen_pos(x, y)` uses screen coordinates.
  Read this position with `tui.cursor_screen_pos()`.

Both getters return `(x, y)` tuples.

## Draw a row in a rectangle

`tui.line(area, row, text)` draws inside `area` without moving the layout
cursor. Row 0 is the top row of the rectangle. If the row falls outside
the rectangle, slimtui draws nothing.

The width of `area` determines how much text fits. By default, slimtui
starts at the left edge. It fills any unused columns with spaces and
clips text at the right edge. With `right=True`, slimtui aligns the text
to the right and adds spaces or clips text on the left.

This rectangle starts at screen position (2, 0). It has five columns
and four rows. The comments show the text inside the rectangle.

```python
area = slimtui.Rect(2, 0, 5, 4)
tui.line(area, 0, "Hi")                    # "Hi   "
tui.line(area, 1, "Messages")              # "Messa"
tui.line(area, 2, "Hi", right=True)        # "   Hi"
tui.line(area, 3, "Messages", right=True)  # "sages"
```

## Place a header, body and footer

`content_rect()` gives the current window's content area. Use
`available_rect()` for the space remaining at the layout cursor. Rectangles have
`x`, `y`, `width` and `height`. Recompute geometry on each draw so a resize
takes effect immediately.

```python
area = tui.content_rect()
tui.line(area, 0, "Messages")
with tui.child("messages", area=area.inset_rows(1, 1)) as visible:
    if visible:
        for message in self.messages:
            tui.text(message)
tui.line(area.last_row(), 0, "Ctrl+Q Quit")
```

`tui.reserve()` advances the layout cursor without drawing.
For a reserved region or child, a positive dimension requests that many
cells, zero fills available space and a negative value leaves a margin.
For example, `tui.reserve(height=-1)` leaves a footer row. In contrast,
`area.take_rows(-1)` selects the bottom row.

## Split a pane

`split` manages a draggable divider. Use a stable name to retain its
position. The default axis is "x" for side by side. Use "y" for stacked panes.

```python
left, right = tui.split("browser", initial_cells=24, resize="keep_first")
with tui.child("files", area=left, focusable=True) as visible:
    if visible:
        self.draw_files(tui)
with tui.child("preview", area=right) as visible:
    if visible and right.width > 0:
        tui.text_lines(tui.wrap_text(self.preview, right.width))
```

Each child has its own layout and clip. Guard the body with `if visible`
even when the pane is usually on screen. Vertical scrolling is enabled by
default. For a large collection of single-line rows, retain a
`slimtui.Viewport()` on the application and draw only the visible rows.

```python
rows = tui.viewport(tui.available_rect(), self.scroll, len(self.lines),
                    scrollbar="auto")
for i in rows:
    tui.line(rows.area, i - rows.start, self.lines[i])
```

Use `rows.area` to leave space for the scrollbar. To jump to the bottom,
pass `to_end=True` for one draw.

With `follow=True`, the viewport follows new lines only when it is already
at the bottom. If the user scrolls up, new lines no longer move the viewport.
When the user scrolls back to the bottom, the viewport follows new lines again.
