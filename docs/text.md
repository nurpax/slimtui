# Styled text

Use a plain string for a single style. To emphasize part of a label, combine
spans in Python or Zig. These examples draw a filename in bold after a directory.

```python
from slimtui import Span, Text

title = Text("src/", Span("main.zig", fg=221, bold=True))
tui.text(title)
```

```zig
ctx.text(tui.rich(&.{
    .{ .text = "src/" },
    .{ .text = "main.zig", .fg = .{ .index = 221 }, .bold = true },
}));
```

Omitted attributes inherit the surrounding style. For example, on a blue
button the filename keeps the blue background. Set `bold=False` in Python
or `.bold = false` in Zig to turn off inherited bold. Use `Color.default`
or `.default` to request the terminal's default color.

## Measuring and drawing rows

`tui.text_width(title)` in Python and `ctx.textWidth(title)` in Zig measure
terminal columns. When a grapheme spans two styles, its first byte determines
the style for the whole grapheme.

Use `text` for normal layout. To paint a specific row of a rectangle without
moving the layout cursor, use `line`. It clips and pads the row to the rectangle.
For horizontal scrolling, skip columns from the left with
`tui.line_from_column(area, row, title, column=offset)` or
`ctx.lineFromColumn(area, row, title, .{}, offset)`. Both return true when
more text remains to the right.

## Keeping styled text

Python `Text` values are immutable. Reuse them across draws or combine them
with other spans, as in `Text("Opening ", title)`.

Zig's `tui.rich` borrows the spans and their strings through the widget call.
To keep text after those buffers change, make an owned copy.

```zig
var title: tui.Text = try .init(allocator, &.{
    .{ .text = "src/" },
    .{ .text = "main.zig", .fg = .{ .index = 221 }, .bold = true },
});
defer title.deinit(allocator);
```

## Decode ANSI colors

`Text.from_ansi` in Python and `Text.fromAnsi` in Zig convert a single line
of ANSI-colored text into a `Text` value. Styles do not carry over between calls.

```python
from slimtui import Text

line = Text.from_ansi("Build \x1b[31mfailed\x1b[0m after 3s")
tui.text(line)
```

```zig
var line = try tui.Text.fromAnsi(gpa, "Build \x1b[31mfailed\x1b[0m after 3s");
defer line.deinit(gpa);
ctx.text(line);
```

Both examples display “failed” in red. The plain text, `Build failed after 3s`,
is available as `line.plain` in Python and `line.bytes` in Zig.

### Reuse a buffer in Zig

The [Zig log viewer](../examples/log.zig) uses one `TextBuilder` for all
visible lines to avoid allocating a new `Text` for each one.

```zig
var builder: tui.TextBuilder = .empty;
defer builder.deinit(gpa);
for (lines, 0..) |raw, i| {
    try builder.setAnsi(gpa, raw);
    ctx.line(area, i, builder.view(), .{});
}
```

`setAnsi` replaces the contents while retaining capacity. The view expires
on the next mutation, so draw it before calling `setAnsi` again. To keep a
row, `try builder.toOwnedText(gpa)` transfers the contents to a new `Text`
and leaves the builder empty.

## Supported escape sequences

Only SGR sequences of the form `ESC [ … m` affect styling. Separate parameters
with semicolons. Empty parameters and 0 restore the surrounding style.

| Operation | Parameters |
|---|---|
| Bold, dim, italic, underline, reverse, strike | 1, 2, 3, 4, 7, 9 |
| Restore intensity, italic, underline, reverse, strike | 22, 23, 24, 27, 29 |
| Foreground / background, basic and bright | 30–37, 90–97 / 40–47, 100–107 |
| Indexed or RGB color | 38 or 48 followed by `5;n` or `2;r;g;b`, each component 0–255 |
| Restore foreground / background | 39 / 49 |

An unknown or malformed parameter invalidates the entire SGR sequence.
The decoder ignores other escape sequences, including cursor movement and
OSC strings, and drops incomplete escapes at the end of the row. Plain
strings passed directly to widgets or drawing functions do not interpret ANSI.
