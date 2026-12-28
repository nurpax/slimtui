# slimtui

slimtui is a terminal UI library for Python and Zig, inspired by immediate mode GUI frameworks such as [Dear ImGui](https://github.com/ocornut/imgui).

Example:

```python
import slimtui

enabled = False


def draw(tui: slimtui.Context) -> None:
    global enabled

    enabled = tui.checkbox("Enable greeting", enabled).value

    if enabled:
        tui.text("Hello, world!")

    if tui.button("Quit"):
        tui.request_quit()


slimtui.Context().run(draw)
```

**Development status:** Work in progress.

**Terminal support:** Tested only on Ghostty and Rex. slimtui is unlikely to work on older terminals.

**LLM usage:** Primarily developed using LLMs, with human-directed design, architecture, and code review.

## Try it in Zig

With Zig 0.17.1, run the feature demo from the repository root.

```sh
zig build demo
```

Press 2 to edit a color with the RGB sliders. Press F2 to switch themes
or Ctrl+Q to quit. The demo needs at least 54 columns and 13 rows.

The first Zig build downloads Tree-sitter and its language grammars for
syntax highlighting. Only the diff viewer and its tests compile them.
The Python build skips the download.

## Try it in Python

The Python package uses a native extension. Building from this checkout on
Apple Silicon requires Python 3.13 or newer, Apple Clang and Zig 0.17.1.
You can write the application entirely in Python.

```sh
python3.13 -m venv .venv
source .venv/bin/activate
MACOSX_DEPLOYMENT_TARGET=14.0 python -m pip install .
python examples/todos.py
```

Select a task with ↑ or ↓, press Space to toggle it or Enter to edit it.
Resize the terminal to see the titles wrap. Ctrl+Q quits. Changes stay
in memory.

## Examples

| Example | Showcases | Source |
| --- | --- | --- |
| Counter | Buttons, checkboxes and application state | [Zig](examples/counter.zig) · [Python](examples/counter.py) |
| Todo list | Selectable rows with checkboxes, wrapped titles and colored tags | [Python](examples/todos.py) |
| Color picker | Custom sliders with mouse and keyboard controls | [Python](examples/colors.py) · [Zig](examples/demo.zig) |
| File browser | Split panes, filtering and a scrollable preview | [Python](examples/browser.py) · [Zig](examples/browser.zig) |
| Log viewer | Streaming output, ANSI colors and automatic scrolling | [Python](examples/log.py) · [Zig](examples/log.zig) |
| Diff viewer | A file tree, syntax highlighting and search | [Zig](examples/diff/main.zig) |

[Run the examples](examples/README.md) · [Use the diff viewer](examples/diff/README.md)

## Documentation

[Styled text and ANSI colors](docs/text.md) · [Development guide](DEVELOPMENT.md) · [Architecture](docs/architecture.md) · [Memory ownership](docs/memory.md)

## Feedback

Please use issues for bug reports and suggestions. I don’t review or accept pull requests.

## License

[MIT](LICENSE)
