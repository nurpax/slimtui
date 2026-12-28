# Examples

Run these commands from the [repository root](../README.md). For Python,
activate the environment where you installed slimtui.

## Zig

| Command | Try this |
| --- | --- |
| [`zig build run`](counter.zig) | Toggle Step by ten, then press Tab and Enter to increment. |
| [`zig build find`](find.zig) | Type `apple` and press Enter repeatedly to cycle through matches. |
| [`zig build demo`](demo.zig) | Press 3 to start exploring the progress bar or 5 to browse the demo's source in the [hex viewer](DemoHex.zig). |
| [`zig build splits`](splits.zig) | Tab between panes and use the arrow keys to move the nearest divider. Press `b` to change the borders. |
| [`zig build windows`](windows.zig) | Press 2 to scroll the preview, then 1 to return to the same checkbox in Settings. |
| [`zig build browser -- .`](browser.zig) | [Browse files](#file-browser) in the current directory. |
| [`zig build log`](log.zig) | Scroll up to pause following new lines. Press End to resume. |
| [`zig build diff`](diff/README.md) | Review unstaged changes in a Git repository. Press `?` for help. |

Press Ctrl+C to quit. Each command installs its executable in `zig-out/bin/`.
To build without launching, use `zig build` for everything except the diff
viewer or `zig build install-examples` to include it.

## Python

| Command | Try this |
| --- | --- |
| [`python examples/counter.py`](counter.py) | Compare the checkbox and button calls with the Zig counter. |
| [`python examples/streaming_counter.py`](streaming_counter.py) | Use the controls while an asyncio task updates the message count. |
| [`python examples/todos.py`](todos.py) | Resize the terminal to wrap long titles. Press Enter to edit one. |
| [`python examples/colors.py`](colors.py) | Drag an RGB slider, right-click for presets or press F2 to switch themes. |
| [`python examples/browser.py .`](browser.py) | Filter filenames, then right-click a row to copy its path. |
| [`python examples/log.py`](log.py) | Search a stream of colored log messages with Ctrl+F. |

## File browser

Both browsers are read-only. Use ↑ and ↓ to select an entry. Press → to
enter a directory or focus the preview. Enter on a file opens it fullscreen.
Press ← to go back or Alt+↑ to move to the parent directory.

Press Ctrl+F or `/` to filter filenames. While typing, use ↑ and ↓ to
select a match. Esc clears the filter. F5 refreshes the listing. Ctrl+Q quits.

## Log viewers

The Zig viewer follows a regular file. Run `zig build log -- /path/to/file.log`.
It checks the open file's size every 250 ms. Reopen after rotation or a
same-size replacement. Initial reads and large bursts use the last 1 MiB,
so the first line can be partial.

The Python viewer reads standard input and stays open at EOF.

```sh
git log --oneline --color=always | python examples/log.py
```

Press `/` to search, F3 or Shift+F3 to move between matching lines and
Ctrl+L to show only matches. Both viewers keep up to 4,096 lines and the
first 8 KiB of each line. See [ANSI colors](../docs/text.md#decode-ansi-colors)
for how they handle styled output.
