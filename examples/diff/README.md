# Diff viewer

Review changes alongside the rest of a Git repository. The file tree opens
on the first changed file. The preview shows the full file with additions
and deletions inline. Select an unchanged file to read it in the same pane.

From the slimtui repository root, run `zig build diff` to review local changes.
`zig build install-diff` installs the viewer at `zig-out/bin/diff-viewer`.
To install the viewer in another location, use `--prefix`.

```sh
zig build install-diff -Doptimize=fast --prefix ~/.local
```

This installs `~/.local/bin/diff-viewer`. To choose the exact destination
directory, use `--prefix-exe-dir` instead of `--prefix`.

## Choose what to review

| Command | Opens |
| --- | --- |
| `diff-viewer` | Unstaged changes relative to the index and non-ignored untracked files |
| `diff-viewer --staged` | The index compared with HEAD |
| `diff-viewer HEAD` | The latest commit compared with its first parent |
| `diff-viewer -C ../other HEAD~1` | A commit in another repository (`-C` is short for `--repo`) |
| `diff-viewer --patch changes.patch` | A unified patch from disk |
| `git show HEAD \| diff-viewer -` | A local commit if the header resolves, otherwise the supplied patch |

A resolvable commit header opens the **entire commit**, even if you piped
only part of it. To view exactly the supplied changes, save the patch to a
file and use `--patch`. Standalone patches have no surrounding project tree.

Press `r` to refresh working-tree or staged changes after you edit or stage a
file. Untracked files appear as additions marked `?`. Renames appear as a
deletion and an addition.

## Read the code

- Click a pane or press Tab to switch between the tree and preview. Press
  `a` to switch between all files and changed files.
- Press `f` to see only the changed hunks. Press `s` for clean source near
  the current hunk, or the parent version of a deleted file.
- Jump between hunks with `n` and `p`. In the preview, use `[` and `]` to
  visit the previous and next changed files.
- Press F2 to switch themes, `?` for keyboard help and Ctrl+Q to quit.

## Search and copy

Ctrl+F or `/` starts a case-sensitive literal search in the current preview.
Reopening search selects the query. Type to replace it or use Shift with
Left, Right, Home or End to adjust the selection.
In hunks mode, only lines in the patch participate. F3 and Shift+F3 cycle
through matches. While editing, Esc returns to the original position. Enter
keeps the new position and highlights. Press Esc after Enter to clear the
highlights. Switching files keeps the query without jumping to a match.

Right-click a tree entry to copy its relative path. Right-click a numbered
line to copy `path:line: text`, including indentation and offscreen columns.
Deleted lines use the old line number and a `[deleted]` marker. Shift+F10
targets the selected entry or the first visible source line. The terminal
must allow OSC 52 clipboard writes.

## Limits

Patch input and individual Git command outputs are limited to 32 MiB.
Syntax highlighting applies to supported Git blobs up to 1 MiB.
