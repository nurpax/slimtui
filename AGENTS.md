# Working on slimtui

Read [architecture](docs/architecture.md) before changing frame behavior and
[memory ownership](docs/memory.md) before changing lifetimes or storage.
The [README](README.md) lists the examples and installation steps.

## Python documentation and release notes

When writing or reviewing release notes, `python/slimtui/docs/*.md` or
the README's offline Python guide section, use the
[STE80 Humanizer skill](https://github.com/Dodaios/ste80-humanizer).
Read its [SKILL.md](https://github.com/Dodaios/ste80-humanizer/blob/main/SKILL.md)
and apply both passes to the prose. Preserve API names, code examples,
commands and the conditions that govern each behavior.

## Validation

Follow the [development guide](DEVELOPMENT.md) for build and test commands.
Keep the Zig build independent of Python. Run the Zig tests before
committing. For binding changes, reinstall the package before
running pytest and mypy. Exercise changed controls in a live example when
appearance or terminal behavior matters.

## API changes

- Keep examples on the public API. Use `const tui = @import("slimtui");` and
  `ctx: *tui.Context` in Zig, and `import slimtui` and `tui: slimtui.Context`
  in Python.
- Before the first release, update callers, examples, tests and docs directly
  when changing an API. Remove obsolete names without compatibility aliases.
- Check Zig exports in `src/root.zig`. Mark cross-file helpers that require
  Zig visibility but are outside the public API with `/// Internal only.`.
- Keep `include/slimtui.h` and `src/c_api.zig` in sync. Use `St` for C types,
  `st_` for functions and `ST_` for constants. Keep C++ private to the binding.
- For Python, check `python/adapter.cpp`, the wrappers in `python/slimtui/` and
  `python/tests/check_types.py`. Nanobind generates `_native.pyi` at build time.
  Fix signatures in the adapter or `python/stubs.pattern` and inspect the
  installed stub.

## Behavior to preserve

- Keep widget state in the context or application. Use stable IDs. Allow
  multiple independent contexts and headless operation without a terminal.
- Preserve input order. A draw can run again without input. Test interactions
  through the application's draw path with injected events and time.
  Use individual frames for transitions and replay for the settled result.
- Keep scope errors recoverable and duplicate IDs diagnosable in release builds.
  Ordinary widget calls treat internal allocation failure as fatal.
- Copy any temporary label bytes needed after a widget call. Document who owns
  each returned slice and which operation invalidates it.

## Zig conventions

- Use `self: *const Type` for read-only methods and `self: *Type` for methods that mutate the instance. Pass `self` by value only when the method specifically needs value semantics.

- In doc comments, use backticks for field names, function names and other
  code identifiers, such as `text` and `deinit`.
- Use `TitleCase.zig` for files with top-level fields, such as `Context.zig`,
  and `snake_case.zig` for namespaces, such as `text_input.zig`.
- Prefer `var ctx: tui.Context = .init(gpa);`. Keep `.init(...)` when the type
  is clear from a typed collection or an obvious field like `.arena = .init(gpa)`.
  Otherwise name it at the call site, as in `child.row = tui.ListRow.init(...);`.
- Choose concrete allocators at application, test or binding entry points.
  Pass them down even for temporary storage. Back local arenas with the
  supplied allocator. Avoid selecting `std.heap.page_allocator` in leaf code.
- Use `gpa` for individual frees, `arena` for bulk cleanup and `allocator` when
  either works. For a local arena use `const arena = arena_instance.allocator();`.
  Put the matching `defer` immediately after allocation. Use `errdefer` when
  ownership transfers on success.
- Use signed coordinates and dimensions. Reserve `u16` for concrete storage
  or backend constraints. Prefer a named local such as
  `const row_offset: i32 = @intCast(i);` over nested casts in arithmetic.
