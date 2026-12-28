from examples.log import History, Viewer
from slimtui import Context, Event, Framebuffer, Key, Text


def test_chunks_split_color_utf8_and_crlf_and_bound_unterminated_lines():
    h = History(3)
    h.append(b"zero\n\x1b[3")
    h.append(b"1m\xe7\x8c")
    h.append(b"\xab\x1b[0m\r")
    h.append(b"\n\n" + b"x" * 10000)
    h.append(b"discarded\n")
    assert h.total == 4
    assert [(line.number, line.plain) for line in h.lines] == [(2, "猫"), (3, ""), (4, "x" * 8192)]


def test_search_matches_displayed_text_across_colors_and_skips_controls():
    ctx, fb, app = Context(), Framebuffer(84, 6), Viewer()
    raw = "猫\x1b]52;c;ignored\x07 \x1b[31mq\x1b[32muery\x1b[0m query"
    assert Text.from_ansi(raw).plain == "猫 query query"
    assert Text.from_ansi("\x1b[0m").plain == ""
    app.history.append((raw + "\nother\nquery").encode())
    ctx.replay(fb, app.draw)
    ctx.replay(fb, app.draw, [Key.ctrl("f"), Event.text("query"), Key.enter])
    assert app.query == "query" and "F3 next" in fb.row_text(5)
    assert fb.row_text(0).strip() == "猫 query query"
    assert fb.cell(3, 0).fg == 1 and fb.cell(4, 0).fg == 2
    assert fb.cell(3, 0).bg == fb.cell(9, 0).bg == 166
    assert fb.cell(0, 2).bg == 58
    ctx.replay(fb, app.draw, [Key.f3])
    assert app.current == 3
    ctx.replay(fb, app.draw, [Key.ctrl("l")])
    assert fb.row_text(1).strip() == "query"
    ctx.replay(fb, app.draw, [Key.shift(Key.f3)])
    assert app.current == 1
    ctx.replay(fb, app.draw, [Key.escape])
    assert not app.query and not app.filtered and fb.row_text(1).strip() == "other"


def test_follow_rollover_filter_and_cancel():
    ctx, fb, app = Context(), Framebuffer(80, 4), Viewer()
    app.history = History(10)
    app.history.append(b"0\n1\n2\n3 hit\n4\n5\n6 hit\n7\n8\n9\n")
    ctx.replay(fb, app.draw)
    assert fb.row_text(0)[:-1].strip() == "7"
    ctx.replay(fb, app.draw, [Key.page_up])
    app.history.append(b"10\n11\n")
    ctx.replay(fb, app.draw)
    assert fb.row_text(0)[:-1].strip() == "4"
    ctx.replay(fb, app.draw, [Event.text("/"), Event.text("hit")])
    assert app.current == 7
    ctx.replay(fb, app.draw, [Key.escape])
    assert fb.row_text(0)[:-1].strip() == "4"
    ctx.replay(fb, app.draw, [Event.text("/"), Event.text("hit"), Key.enter, Key.ctrl("l")])
    assert app.filtered
    app.history.append(b"12 hit\n")
    ctx.replay(fb, app.draw, [Key.ctrl("l")])
    assert fb.row_text(0)[:-1].strip() == "6 hit"
    ctx.replay(fb, app.draw, [Key.end])
    app.history.append(b"13\n")
    ctx.replay(fb, app.draw)
    assert fb.row_text(2)[:-1].strip() == "13"


def test_filtered_history_anchors_the_same_line_when_old_hits_expire():
    app = Viewer()
    app.history = History(8)
    ctx, fb = Context(), Framebuffer(70, 3)
    app.history.append(b"hit1\nother\nhit2\nhit3\nhit4\nhit5\nhit6\nhit7\n")
    ctx.replay(fb, app.draw)
    ctx.replay(fb, app.draw, [Event.text("/"), Event.text("hit"), Key.enter, Key.ctrl("l"),
                              Key.home, Key.down, Key.down])
    assert fb.row_text(0).startswith("hit3")
    app.history.append(b"other\nhit8\n")
    ctx.replay(fb, app.draw)
    assert fb.row_text(0).startswith("hit3")
    assert not app.scroll.at_end


def test_filter_toggle_keeps_reading_position_after_scrolling_away_from_match():
    ctx, fb, app = Context(), Framebuffer(80, 6), Viewer()
    for i in range(1, 51):
        app.history.append(f"{i} {'hit' if i % 2 else 'other'}\n".encode())
    ctx.replay(fb, app.draw)
    ctx.replay(fb, app.draw, [Key.home, Key.ctrl("f"), Event.text("hit"), Key.enter,
                              Key.ctrl("l"), Key.page_down, Key.page_down])
    assert app.current == 1
    assert fb.row_text(0).startswith("21 hit")
    ctx.replay(fb, app.draw, [Key.ctrl("l")])
    assert fb.row_text(0).startswith("21 hit")
    assert fb.row_text(1).startswith("22 other")
    ctx.replay(fb, app.draw, [Key.down, Key.ctrl("l")])
    assert fb.row_text(0).startswith("23 hit")
