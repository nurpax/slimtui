# slimtui

slimtui is a terminal UI library for Python and Zig, inspired by immediate mode GUI frameworks such as [Dear ImGui](https://github.com/ocornut/imgui).

[Code example](#code-example) · [Examples](#examples) · [Gallery](#gallery)

<img src="docs/images/showcase.gif" width="904" alt="Slideshow of the slimtui feature demo, todo list and diff viewer">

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

## Try it in Python

Requires Python 3.13 or newer. [PyPI](https://pypi.org/project/slimtui/)
provides wheels for macOS 14+ (Apple Silicon) and Linux (x86-64 and ARM64).

```sh
pip install slimtui
```

Save the Python example below as `counter.py` and run `python counter.py`.

### Offline Python guide

Run `python -m slimtui docs` for the [programming guide](python/slimtui/docs/guide.md)
and topic index bundled with your installed version. For example,
`python -m slimtui docs layout` prints the layout guide as Markdown.

For coding agents, add this to your application’s `AGENTS.md`.

```markdown
Run `python -m slimtui docs` in the project environment before editing the UI.
Read individual topics with `python -m slimtui docs TOPIC`.
Run `python -m slimtui docs testing` for instructions on testing the
application without a terminal.
```

## Code example

You write the UI using ordinary code, drawing widgets and handling user input right where you define them, with direct access to your application's state.

<img src="docs/images/counter.png" width="440" alt="Counter at 42 with Step by ten checked and Increment focused">

**Python** ([examples/counter.py](examples/counter.py))

```python
import slimtui
from slimtui import Key


class Counter:
    def __init__(self) -> None:
        self.value = 0
        self.step_by_ten = False

    def draw(self, tui: slimtui.Context) -> None:
        tui.text("Counter")
        self.step_by_ten = tui.checkbox("Step by ten", self.step_by_ten).value
        step = 10 if self.step_by_ten else 1
        if tui.button("Increment"):
            self.value += step
        tui.same_line()
        if tui.button("Decrement"):
            self.value -= step
        tui.text(f"Value: {self.value}")
        if tui.button("Quit", shortcut=Key.char("q")):
            tui.request_quit()


slimtui.Context().run(Counter().draw)
```

**Zig** ([examples/counter.zig](examples/counter.zig))

Run the counter from the repository root with `zig build run`.

```zig
const std = @import("std");
const tui = @import("slimtui");

pub const std_options: std.Options = .{ .log_level = .warn };

pub const Counter = struct {
    value: i64 = 0,
    step_by_ten: bool = false,

    pub fn draw(self: *Counter, ctx: *tui.Context) void {
        ctx.text("Counter");
        _ = ctx.checkbox("Step by ten", &self.step_by_ten);
        const step: i64 = if (self.step_by_ten) 10 else 1;
        if (ctx.button("Increment")) self.value += step;
        ctx.sameLine();
        if (ctx.button("Decrement")) self.value -= step;
        ctx.textFmt("Value: {d}", .{self.value});
        if (ctx.buttonEx("Quit", .{ .shortcut = .char('q') })) ctx.requestQuit();
    }
};

pub fn main(process: std.process.Init) !void {
    const terminal = try tui.Terminal.init(process);
    defer terminal.deinit();
    var ctx: tui.Context = .init(process.gpa);
    defer ctx.deinit();
    var app: Counter = .{};

    while (try terminal.nextFrame(&ctx)) {
        app.draw(&ctx);
        try ctx.endFrame(terminal.framebuffer());
        try terminal.present();
    }
}
```

## Examples

Run these commands from the repository root. For Python, activate the
environment where you installed slimtui.

| Example | Python | Zig |
| --- | --- | --- |
| Counter | [`python examples/counter.py`](examples/counter.py) | [`zig build run`](examples/counter.zig) |
| Streaming counter | [`python examples/streaming_counter.py`](examples/streaming_counter.py) | |
| Todo list | [`python examples/todos.py`](examples/todos.py) | |
| Color picker | [`python examples/colors.py`](examples/colors.py) | [`zig build demo`](examples/demo.zig) (press 2) |
| Find | | [`zig build find`](examples/find.zig) |
| Split panes | | [`zig build splits`](examples/splits.zig) |
| Child windows | | [`zig build windows`](examples/windows.zig) |
| File browser | [`python examples/browser.py .`](examples/browser.py) | [`zig build browser -- .`](examples/browser.zig) |
| Log viewer | [`python examples/log.py`](examples/log.py) | [`zig build log`](examples/log.zig) |
| [Diff viewer](examples/diff/README.md) | | [`zig build diff`](examples/diff/main.zig) |

To paste into a text field, use your terminal’s Paste command (usually
Cmd+V on macOS or Ctrl+Shift+V on Linux). Ctrl+V also works if your terminal
allows OSC 52 clipboard reads. See
[editing shortcuts](docs/architecture.md#editing-text).

Press Ctrl+C to quit a Zig example. Zig installs the executables in
`zig-out/bin/`. To build without launching,
run `zig build` for everything except the diff viewer or
`zig build install-examples` to include it.

<details>
<summary>Things to try</summary>

- **Counter** — Toggle Step by ten, then press Tab and Enter to increment.
- **Streaming counter** — Use the controls while an asyncio task updates the message count.
- **Todo list** — Select a task with ↑ or ↓, press Space to toggle it or Enter to edit it.
- **Color picker** — Drag an RGB slider or press F2 to switch themes. In Python, right-click for presets.
- **Find** — Type `apple` and press Enter repeatedly to cycle through matches.
- **Split panes** — Tab between panes and use the arrow keys to move the nearest divider. Press `b` to change the borders.
- **Child windows** — Press 2 to scroll the preview, then 1 to return to the same checkbox in Settings.

</details>

<details>
<summary>File browser controls</summary>

Both browsers are read-only. Use ↑ and ↓ to select an entry. Press → to
enter a directory or focus the preview. Enter on a file opens it fullscreen.
Press ← to go back or Alt+↑ to move to the parent directory.

Press Ctrl+F or `/` to filter filenames. While typing, use ↑ and ↓ to
select a match. Esc clears the filter. F5 refreshes the listing.
In Python, right-click a row to copy its path. Ctrl+Q quits.

</details>

<details>
<summary>Log viewer input and controls</summary>

To follow a file in Zig, run `zig build log -- /path/to/file.log`.
The viewer checks the open file's size every 250 ms. Reopen after rotation or a
same-size replacement. Initial reads and large bursts use the last 1 MiB,
so the first line can be partial.

The Python viewer reads standard input and stays open at EOF.

```sh
git log --oneline --color=always | python examples/log.py
```

Scroll up to pause automatic scrolling and press End to resume.
In Python, press `/` to search, F3 or Shift+F3 to move between matching
lines and Ctrl+L to show only matches.

Both viewers keep up to 4,096 lines and the
first 8 KiB of each line. See [ANSI colors](docs/text.md#decode-ansi-colors)
for how they handle styled output.

</details>

## Gallery

### Diff viewer

Browse a Git commit with a file tree and inline changes. Press `?` for shortcuts.<br>
For more details, see: [examples/diff/README.md](examples/diff/README.md)<br>
Source code: [examples/diff/main.zig](examples/diff/main.zig)

<img src="docs/images/diff-viewer.gif" width="904" alt="The slimtui diff viewer showing a Git commit in the Flow repository">

### Feature demo

Press 3 to explore the progress bar or 5 to inspect the demo's own source in the hex viewer.<br>
Source code: [examples/demo.zig](examples/demo.zig), [examples/DemoHex.zig](examples/DemoHex.zig)

<img src="docs/images/feature-demo.png" width="880" alt="The slimtui feature demo showing a color palette and RGB sliders">

### Todo list

Edit tasks in place and resize the terminal to see long titles wrap
alongside checkboxes and colored tags.<br>
Source code: [examples/todos.py](examples/todos.py)

<img src="docs/images/todos.png" width="880" alt="A todo list with checkboxes and colored tags">

## Documentation

[Styled text and ANSI colors](docs/text.md) · [Development guide](DEVELOPMENT.md) · [Architecture](docs/architecture.md) · [Memory ownership](docs/memory.md)

## Feedback

Please use issues for bug reports and suggestions. I don’t review or accept pull requests.

## License

[MIT](LICENSE)
