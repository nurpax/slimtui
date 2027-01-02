# Developing slimtui

Run commands from the repository root with Zig 0.17.1. The Zig library and
examples build independently of Python.

## Zig

```sh
zig fmt --check build.zig build.zig.zon src/*.zig examples/*.zig examples/diff/*.zig
zig build test
```

Run `zig build run` in a terminal to try the interactive counter. Press
Space to change the step, Tab to focus Increment and Enter to add. Press
`q` to quit. The [counter tests](examples/counter_tests.zig) drive the same
draw function without opening a terminal.

To build the smaller examples and run their tests alongside the core tests
without downloading Tree-sitter, use `zig build test install -Ddiff=false`.

Run `zig build test-diff` separately for the diff viewer. Its tests compile
the Tree-sitter grammars, which can take a while on the first build.

## Python bindings

On Apple Silicon, use Apple Clang and Python 3.13 or newer.

```sh
python3.13 -m venv .venv
source .venv/bin/activate
python -m pip install pytest mypy
MACOSX_DEPLOYMENT_TARGET=14.0 python -m pip install .
```

Tests import the installed package. Repeat the last command after editing
the Zig core, native adapter or Python package. Run the checks in the same
environment.

```sh
python -m pytest -q python/tests
python -m mypy --strict -p slimtui
python -m mypy --strict python/tests/check_types.py examples/*.py
```

The [Python wrapper](python/slimtui/__init__.py) adds context managers and
named results to the native API. CMake builds the Zig library and nanobind
adapter. Nanobind generates type stubs during the build. To locate the
installed stub, run

```sh
python -c 'from importlib.resources import files; print(files("slimtui") / "_native.pyi")'
```

## Writing UI tests

Use the application's draw function with a fixed screen size and injected
input. Check the resulting state and screen. For timing-sensitive behavior,
supply a timestamp so tests can advance time without sleeping.

- [Python testing](python/slimtui/docs/testing.md) walks through a checkbox test.
- [Zig testing](docs/testing.md) shows how to replay input in the counter.
- [Architecture](docs/architecture.md) explains when input reaches a widget
  and when drawing updates the framebuffer.
- [Memory ownership](docs/memory.md) describes which values a test can keep
  across frames.
