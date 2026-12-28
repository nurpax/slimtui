"""Editable style values. The native defaults come from Zig's tui.Style."""

from __future__ import annotations

from collections.abc import Generator
from contextlib import contextmanager
from enum import Flag
from typing import TypedDict

from . import _native
from ._native import CellStyle, Color

type ColorValue = int | tuple[int, int, int] | Color


class Attr(Flag):
    """Selected row attributes that take precedence over explicit span styling."""
    fg = 1
    bg = 2
    bold = 4
    dim = 8
    italic = 16
    underline = 32
    strikethrough = 64
    reverse = 128


class _Fields(TypedDict, total=False):
    fg: ColorValue
    bg: ColorValue | None
    bold: bool
    dim: bool
    italic: bool
    underline: bool
    strikethrough: bool
    reverse: bool


@contextmanager
def _override(style: CellStyle, fields: _Fields) -> Generator[None]:
    if unknown := fields.keys() - _Fields.__annotations__.keys():
        raise TypeError(f"Unknown CellStyle field: {min(unknown)}")
    previous = {key: getattr(style, key) for key in fields}
    try:
        for key, value in fields.items():
            setattr(style, key, value)
        yield
    finally:
        for key, value in previous.items():
            setattr(style, key, value)


class Style(_native._Style):
    """Independent theme values. Assigning a theme or cell style copies it."""

    def copy(self) -> Style:
        result = Style()
        result._assign(self)
        return result

    @property
    def list_selected_overrides(self) -> Attr:
        return Attr(self._mask)

    @list_selected_overrides.setter
    def list_selected_overrides(self, mask: Attr) -> None:
        self._mask = mask.value
