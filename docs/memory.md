# Memory ownership

WORK IN PROGRESS

The application supplies the backing allocator and keeps it alive through teardown. The C binding uses Zig’s `std.heap.c_allocator`. In Zig, `gpa` supports individual frees, `arena` means bulk cleanup, and `allocator` accepts either policy. An arena can back an `ArrayList`. The arena decides when to release memory, while the list decides how elements grow.

## Ownership tree

```text
Application
├── Context                                      deinit()
│   ├── gpa
│   │   ├── hit targets and shortcut bindings     swapped on successful endFrame
│   │   ├── retained popup stack                  copied on successful endFrame
│   │   ├── child, split and focus-once maps      keyed by scoped ID
│   │   └── event queue and text/paste bytes      freed during compaction or teardown
│   └── scratch arena                             reset at beginFrame
│       ├── windows, child frames and draw lists
│       ├── commands, text runs, edits and wrapped rows
│       └── scopes, clip values, split geometry and ID diagnostics
├── Headless Framebuffer                         deinit()
│   ├── screen cells                              replaced on resize
│   └── storage arena for grapheme bytes          reset on clear
├── Terminal or HostedTerminal                   deinit()
│   ├── libvaxis driver                           owns screen cells
│   ├── target framebuffer                        borrows cells, owns grapheme arena
│   └── input and output buffers                  see below
├── TextBuilder                                  deinit(allocator)
│   └── reusable byte and style buffers           borrowed by TextView
└── Text                                         deinit(allocator) or owner arena teardown
    ├── sanitized UTF-8 bytes
    └── style changes with inherited attributes
```

A framebuffer always owns its grapheme storage. A headless framebuffer also owns the screen and stores its allocator. With `Framebuffer.initBorrowed`, the caller owns the cell array and handles resizing. After framebuffer teardown, clear or overwrite the cells before reading or rendering them again.

## Crossing a frame boundary

Application strings can be reused as soon as the widget call returns. During `endFrame`, the framebuffer copies the text it displays into its own storage. You can still read its cells after `ctx.deinit()`.

- [Context](../src/Context.zig) copies text and paste events at `beginFrame`. Events can wait several frames. The queue releases consumed payloads when it compacts, after the previous draw finishes.
- The optional clipboard callback borrows its host from `beginFrame` until `endFrame` or `abortFrame`. The host consumes the bytes during the call. Formatted copies use frame scratch space. Aborting a frame cannot retract a write. Python holds a reference to the native terminal session through frame completion or cancellation.
- A `TextBuilder.view()` expires on the next builder mutation or teardown. When a list row uses a view, keep the builder unchanged through the list call. Never append a slice from the same builder, since growing a buffer can invalidate the source. `toOwnedText(allocator)` transfers the buffers and leaves the builder empty on success. On failure it retains the contents.
- A widget or drawing call borrows arguments for the call. A Zig `ListRow` stores its label and ID by reference where applicable, so keep their bytes and spans alive through `ctx.list`. A `TextBufferView` borrows the application's buffer and length for the edit. The application owns the resulting contents.
- Public drawing calls copy the text they need. The internal `DrawList.record` skips this copy for sanitized bytes already guaranteed to live through `endFrame`. Giving it a local formatting buffer would leave a dangling slice.
- In Zig, `try ctx.wrapTextAlloc(allocator, bytes, width)` returns a `WrappedText` that owns its normalized text and row descriptors. Each row slices that text. The input and context can be released immediately. Call `wrapped.deinit(allocator)` once or release the owning arena. Rewrap when width or character width policy changes.
- Input results, conflict diagnostics and both the rows and text from `ctx.wrapText()` borrow frame storage until the next `beginFrame` or context teardown. Copy them sooner to keep them. Draw lists are usable only during their frame. A Python draw list raises `RuntimeError` on use after its frame ends.
- A successful `endFrame` clears the target and replays [draw list commands](../src/DrawList.zig). The [framebuffer](../src/grid.zig) copies graphemes, so its cells survive context teardown. A failed or aborted draw leaves the previous image intact. Read cells before the target is painted again, cleared, resized or destroyed. Free `rowText` with its supplied allocator. A `capture` owns its own cells and bytes and needs `deinit()`.
- [Zig Text](../src/rich_text.zig) owns its input independently of the context. Passing it by value copies slice descriptors. Only the owner frees the backing allocations. Python rows retain their label, and Python strings and cell snapshots are independent of frame storage. The [C header](../include/slimtui.h) pairs owning handles with destroy functions. Release `st_row_text` results with `st_free_text`.

## Stable addresses and storage reuse

The [Python adapter](../python/adapter.cpp) shares native style storage between a context, its theme and saved entries. An entry identifies a field in that storage, so assigning a new theme keeps saved entries live. Holding an entry keeps the style data alive without retaining the context. Use `.copy()` for an independent value. Supplying an explicit style to a Python list row snapshots its value at construction.

An `Item` returned by `lastItem` or embedded in an `Interaction` borrows the
context for this draw. Its index stays valid as more controls are submitted.
Ending or aborting the frame expires the handle. Python raises `RuntimeError`
on expired method calls. Only IDs and keys are retained for shortcut routing.

[Windows](../src/window.zig) and [child frames](../src/child.zig) link to parents. The context keeps child pointers for focus reveal after layout. The frame arena keeps those addresses stable even as the list of pointers grows. Draw commands use indices for late focus styling. Saved clips live inline on the scope stack and reuse slots on pop. Avoid retaining pointers into any growing list across append.

[Terminal](../src/Terminal.zig) stays at a fixed address for the input loop and resize handler. It owns queued and lookahead paste buffers and clipboard replies. A paste borrows its text from the buffer or clipboard reply until the next wait or teardown. Stop producers before freeing the terminal. [HostedTerminal](../src/HostedTerminal.zig) also needs a stable address. Its input list retains incomplete sequences, its parser owns pending paste bytes and its scratch arena holds decoded events until the next decode. It copies plain text into that arena before releasing the clipboard reply. Copy output before the next session operation. Only the terminal owner may resize or destroy the borrowed target.

Resets normally retain capacity. A large frame can leave a high watermark. `ctx.stats().?.frame_arena_capacity` measures reserved context scratch space after a successful frame. It excludes the framebuffer, queues, retained maps, backend and application caches. New child, split and focus-once IDs can grow the maps until context destruction. Reuse stable IDs.

## Example lifetimes

The [browser](../examples/browser.zig) releases directory rows on rescan and resets preview storage on selection changes. The [log viewer](../examples/log.zig) reuses a bounded ring of growable row buffers. The caller passes the same allocator to `History.append` and `History.deinit`.

The [diff viewer](../examples/diff/main.zig) holds the old snapshot while building the next one.

```text
App
├── treesitter_cache            compiled queries reused across refreshes
└── Snapshot
    ├── arena                   file tree, documents, source bytes and tokens
    ├── style_arena             styled lines for the current theme
    ├── search                  owns match counts, borrows document rows
    └── context_menu            borrows the current copy target
```

A theme change clears cached pointers into `style_arena` before resetting it. The next draw rebuilds visible styled lines from the existing tokens. A refresh builds a new snapshot, restores the selection by path while the old tree is still readable, then destroys the old snapshot. Each snapshot stays at a fixed address because the allocators stored in its tree and documents point back into it.
