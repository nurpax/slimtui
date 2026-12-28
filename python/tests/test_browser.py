"""Replay the Zig browser's navigation and preview cases on the installed wheel."""

from pathlib import Path

from examples.browser import Browser, LIMIT
from slimtui import Context, Event, Framebuffer, Key


def test_relative_start_has_parent_before_and_after_refresh(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    app = Browser(Path("."))
    assert app.entries[0].name == ".."
    app.navigate(".")
    assert app.entries[0].name == ".."


def test_directory_summary_and_parent_navigation(tmp_path):
    sub = tmp_path / "sub"
    (sub / "nested").mkdir(parents=True)
    (sub / "not-a-row").touch()
    app = Browser(tmp_path)
    ctx, fb = Context(), Framebuffer(80, 10)
    ctx.replay(fb, app.draw)
    assert fb.row_text(2).startswith("  .. ")
    assert "│1 directory · 1 file" in fb.row_text(2)
    assert all("not-a-row" not in fb.row_text(i) for i in range(10))
    for back in (Key.left, Key.alt(Key.up)):
        ctx.replay(fb, app.draw, [Key.right])
        assert app.current.name == "nested"
        ctx.replay(fb, app.draw, [back])
        assert app.path == tmp_path
        assert app.current.name == "sub"
    ctx.replay(fb, app.draw, [Key.enter, Key.enter])
    # The second queued Enter targeted the old list. Only a fresh Enter
    # should activate the newly displayed selection.
    assert app.path == sub
    ctx.replay(fb, app.draw, [Key.enter])
    assert app.current is None
    assert "Empty directory" in fb.row_text(1)
    ctx.replay(fb, app.draw, [Key.up, Key.enter])
    assert app.current.name == "nested"


def test_preview_focus_scroll_fullscreen_and_drag(tmp_path):
    (tmp_path / "notes").write_text("".join(f"line {i}\r\n" for i in range(20)))
    app = Browser(tmp_path)
    ctx, fb = Context(), Framebuffer(80, 7)
    ctx.replay(fb, app.draw)
    assert "│line 0" in fb.row_text(1)
    assert fb.row_text(6).endswith("notes  170 bytes")
    ctx.replay(fb, app.draw, [Key.right, Key.down, Key.right])
    assert ctx.is_popup_open("preview-full")
    assert fb.row_text(0).startswith("line 1 ")
    ctx.replay(fb, app.draw, [Key.left, Key.down])
    assert not ctx.is_popup_open("preview-full")
    assert "│line 2" in fb.row_text(1)
    ctx.replay(fb, app.draw, [Key.left, Key.tab, Key.page_down])
    assert app.preview.scroll.top == 7
    ctx.replay(fb, app.draw, [Key.escape, Event.wheel(45, 2, -3)])
    assert app.preview.scroll.top == 4
    ctx.replay(fb, app.draw, [Event.mouse_down(34, 2), Event.mouse_drag(26, 2), Event.mouse_up(26, 2)])
    assert fb.row_text(1)[26] == "│"
    ctx.replay(fb, app.draw, [Event.mouse_down(45, 2), Event.mouse_up(45, 2), Key.enter])
    assert ctx.is_popup_open("preview-full")
    assert fb.row_text(0).startswith("line 4 ")


def test_filter_owns_editing_keys_and_submits_new_selection(tmp_path):
    for name in ("qa", "qb", "ignored"):
        (tmp_path / name).write_text(name)
    app = Browser(tmp_path)
    ctx, fb = Context(), Framebuffer(72, 8)
    ctx.replay(fb, app.draw)
    ctx.replay(fb, app.draw, [Key.ctrl("f")])
    ctx.replay(fb, app.draw, [Event.text("q"), Key.left, Key.right, Key.down])
    assert app.current.name == "qb"
    assert fb.row_text(1).startswith("/ q")
    assert fb.row_text(2).startswith("  qa")
    assert not ctx.quit_requested()
    ctx.replay(fb, app.draw, [Event.text("a"), Key.enter])
    assert ctx.is_popup_open("preview-full") and fb.row_text(0).startswith("qa ")
    ctx.replay(fb, app.draw, [Key.escape, Key.escape])
    assert app.query == ""
    ctx.replay(fb, app.draw, [Key.escape, Key.char("q")])
    assert not ctx.quit_requested()
    ctx.replay(fb, app.draw, [Key.ctrl("f"), Key.ctrl("q")])
    assert ctx.quit_requested()
    assert app.query == ""


def test_queued_text_after_fullscreen_returns_to_filter(tmp_path):
    (tmp_path / "notes").write_text("hello")
    for batches in ([Key.escape, Key.char("q")],), ([Key.escape], [Key.char("q")]):
        app = Browser(tmp_path)
        ctx, fb = Context(), Framebuffer(72, 8)
        ctx.replay(fb, app.draw, [Key.ctrl("f"), Event.text("not"), Key.enter])
        assert ctx.is_popup_open("preview-full")
        for keys in batches:
            ctx.replay(fb, app.draw, keys)
        assert not ctx.quit_requested()
        assert app.query == "notq"


def test_refresh_and_short_frame(tmp_path):
    for name in ("apple", "application"):
        (tmp_path / name).write_text(name)
    app = Browser(tmp_path)
    ctx, fb = Context(), Framebuffer(72, 3)
    ctx.replay(fb, app.draw)
    ctx.replay(fb, app.draw, [Key.char("/")])
    ctx.replay(fb, app.draw, [Event.text("appli"), Key.enter])
    assert app.current.name == "application"
    assert not ctx.is_popup_open("preview-full") and fb.row_text(0).startswith("Resize")
    fb = Framebuffer(72, 4)
    ctx.replay(fb, app.draw)
    assert "application" in fb.row_text(2)
    (tmp_path / "appli").touch()
    ctx.replay(fb, app.draw, [Key.f5])
    assert app.current.name == "application"
    ctx.replay(fb, app.draw, [Key.enter])
    assert ctx.is_popup_open("preview-full")


def test_preview_limits_links_and_failed_navigation(tmp_path):
    folder = tmp_path / "a"
    folder.mkdir()
    (tmp_path / "binary").write_bytes(b"hello\0world")
    (tmp_path / "huge").write_bytes(b"x" * LIMIT + b"hidden")
    (tmp_path / "link").symlink_to(tmp_path / "huge")
    app = Browser(tmp_path)
    ctx, fb = Context(), Framebuffer(80, 8)
    ctx.replay(fb, app.draw)
    folder.rmdir()
    ctx.replay(fb, app.draw, [Key.enter])
    assert app.path == tmp_path and app.message
    ctx.replay(fb, app.draw, [Key.down, Key.enter])
    assert not ctx.is_popup_open("preview-full") and "Binary file" in fb.row_text(1)
    ctx.replay(fb, app.draw, [Key.down])
    assert app.preview.lines == ["x" * LIMIT]
    assert "first 256 KiB" in fb.row_text(7)
    ctx.replay(fb, app.draw, [Key.down, Key.enter])
    assert not ctx.is_popup_open("preview-full") and "Symbolic link" in fb.row_text(1)


def test_footer_reserves_cells_instead_of_utf8_bytes(tmp_path):
    (tmp_path / "aaaaaaa").touch()
    (tmp_path / "ééééééé").touch()
    app = Browser(tmp_path)
    ctx, fb = Context(), Framebuffer(48, 7)
    ctx.replay(fb, app.draw)
    first = fb.row_text(6)
    ctx.replay(fb, app.draw, [Key.down])
    assert fb.row_text(6) == first.replace("aaaaaaa", "ééééééé")


def test_tab_and_enter_reach_an_extra_control(tmp_path):
    (tmp_path / "notes").write_text("hello")
    app = Browser(tmp_path)
    ctx, fb = Context(), Framebuffer(80, 8)
    clicks = 0

    def draw(ui):
        nonlocal clicks
        app.draw(ui)
        ui.set_cursor_screen_pos(68, 0)
        if ui.button("Extra"):
            clicks += 1

    ctx.replay(fb, draw)
    files_id = ctx.focused_id()
    ctx.replay(fb, draw, [Key.tab])
    preview_id = ctx.focused_id()
    ctx.replay(fb, draw, [Key.tab])
    assert ctx.focused_id() not in (files_id, preview_id, None)
    ctx.replay(fb, draw, [Key.enter])
    assert clicks == 1
    assert not ctx.is_popup_open("preview-full")
    ctx.replay(fb, draw, [Key.shift_tab])
    assert ctx.focused_id() == preview_id


def test_modal_restores_filter_caret(tmp_path):
    (tmp_path / "abc").write_text("hello")
    app = Browser(tmp_path)
    ctx, fb = Context(), Framebuffer(80, 8)
    ctx.replay(fb, app.draw, [Key.ctrl("f"), Event.text("ab"), Key.left, Key.enter])
    assert ctx.is_popup_open("preview-full")
    ctx.replay(fb, app.draw, [Key.escape, Event.text("q")])
    assert app.query == "aqb"


def test_filter_highlights_literal_match_after_unicode(tmp_path):
    for name in ("猫.A", "猫.ab", "猫za"):
        (tmp_path / name).touch()
    app = Browser(tmp_path)
    ctx, fb = Context(), Framebuffer(72, 8)
    ctx.replay(fb, app.draw, [Key.ctrl("f"), Event.text(".a")])
    assert [entry.name for entry in app.matches] == ["猫.A", "猫.ab"]
    assert fb.row_text(2).startswith("> 猫.A")
    assert fb.cell(4, 2).underline and fb.cell(5, 2).underline
    assert fb.cell(4, 3).fg == 221 and not fb.cell(6, 3).underline
    ctx.replay(fb, app.draw, [Key.escape])
    assert not fb.cell(4, 3).underline


def test_copy_another_path_keeps_selection_preview_and_filter(tmp_path):
    for name in ("alpha", "beta"):
        (tmp_path / name).write_text(name)
    app = Browser(tmp_path)
    ctx, fb = Context(), Framebuffer(80, 10)
    copies = []
    ctx.replay(fb, app.draw, [Key.ctrl("f"), Event.text("a")])
    preview = app.preview
    focus = ctx.focused_id()
    assert fb.cell(2, 2).fg == 221
    ctx.replay(fb, app.draw, [Event.right_down(5, 3), Event.right_up(5, 3)])
    assert ctx.is_popup_open("copy-path")
    ctx.replay(fb, app.draw, [Key.enter], clipboard=copies.append)
    assert copies == [str(tmp_path.resolve() / "beta")]
    assert app.preview is preview and ctx.focused_id() == focus
    ctx.replay(fb, app.draw, [Event.text("l")])
    assert app.query == "al"
