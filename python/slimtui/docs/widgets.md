# Widgets and application state

## Keep the returned value

A button returns a boolean. A checkbox returns a named tuple. Testing the
tuple itself succeeds even when the box is unchecked.

```python
# Wrong: discards the new value and always calls save.
if tui.checkbox("Enabled", self.enabled):
    self.save()

# Save only on a change, after updating the application.
result = tui.checkbox("Enabled", self.enabled)
self.enabled = result.value
if result.changed:
    self.save()
```

Text fields return `value`, `changed` and `submitted`. Check the last two
independently. Enter can submit an unchanged value.

```python
query = tui.input_text("Search", self.query, width=24)
self.query = query.value
if query.changed:
    self.filter_rows()
if query.submitted:
    self.open_selection()
```

Use either `width` in editing cells (default 16) or `area` to fill the first
row of a rectangle. `max_bytes` limits encoded size. For multiple lines,
use `tui.input_text_multiline("body", self.body, area)` and keep its value
the same way. Allow one column for the caret. Enter submits and Shift+Enter,
Alt+Enter or Ctrl+J inserts a newline.

## Keep identity stable

A label normally supplies the ID. `Open##left` and `Open##right` both
display Open but have different IDs. With an explicit `id=`, the label is
literal, including any `##`. Give a changing label a fixed identity.

```python
if tui.button(f"Download ({self.pending})", id="download"):
    self.download()
```

For repeated controls, scope by a persistent string or integer such as a
file path. A row index can refer to a different file after sorting.

```python
for path in self.paths:
    with tui.id_scope(str(path)):
        if tui.button("Open"):
            self.open_file(path)
        tui.same_line()
        tui.text(str(path))
```

For duplicate IDs the first registration wins. Check `tui.id_conflicts()`
after the frame and before drawing again.

## Combine a filter and a list

Save the field ID immediately after drawing the field. Pass it to the list
so arrow keys can navigate results while the user types. Here `self.names`
contains unique strings and `self.selected` starts as `None`.

```python
field = tui.input_text("Filter", self.query)
filter_id = tui.get_item_id()
self.query = field.value
matches = [name for name in self.names if self.query in name]
rows = [slimtui.ListRow(name, name) for name in matches]
result = tui.list("matches", tui.available_rect(), rows,
                  None if field.changed else self.selected,
                  navigate_from=filter_id, empty="No matches")
self.selected = result.selected
if result.submitted and self.selected is not None:
    self.open_file(matches[self.selected])
```

Selection is an index into the submitted rows. Remap or clear it when the
rows change. Use `reveal=True` to bring a programmatic selection into view.

## Confirm an action

Open the dialog when the user activates the Delete button. Call `popup_modal()` on
every draw, outside the button branch. Use the same title for both calls.

The title shows the shortcuts. Press `y` to delete or `n` to cancel.
The capital N marks the default choice. Cancel gets focus first, so
pressing Enter when the dialog opens cancels the action.

```python
from slimtui import Key

title = "Delete this file? [y/N]"
with tui.disabled(not self.can_delete):
    if tui.button("Delete"):
        tui.open_popup(title)

with tui.popup_modal(title, width=32, height=3) as opened:
    if opened:
        if tui.button("Cancel", shortcut=Key.char("n")):
            tui.close_current_popup()
        tui.same_line()
        if tui.button("Delete", id="confirm-delete", shortcut=Key.char("y")):
            self.delete_file()
            tui.close_current_popup()
```
