"""Exercise the chat pane without a terminal."""

import asyncio

from examples.chat import ChatPane, Message, ASSISTANT
from slimtui import Context, Event, Framebuffer, Key, Rect


def replay(ctx, pane, *events, width=60, height=12):
    fb = Framebuffer(width, height)
    ctx.replay(fb, lambda c: pane.draw(c, c.content_rect()), events)
    return [fb.row_text(i).rstrip() for i in range(height)]


def test_prompt_grows_edits_and_keeps_next_draft_during_reply():
    ctx, pane = Context(), ChatPane()
    rows = replay(ctx, pane, Event.paste("猫\r\nnext"), Key.up, Key.home, Event.text("a"))
    assert pane.draft == "a猫\nnext"
    assert rows[-3:-1] == ["› a猫", "  next"]
    replay(
        ctx, pane, Key.enter, Event.text("one"), Key.alt(Key.enter),
        Event.text("two"), Key.shift(Key.enter), Event.text("three"), Key.enter,
    )
    assert pane.requests.get_nowait() == "a猫\nnext"
    assert pane.requests.empty() and pane.busy
    assert pane.draft == "one\ntwo\nthree"
    replay(ctx, pane, Key.escape)
    assert pane.interrupted
    assert pane.draft == "one\ntwo\nthree"


def test_scroll_and_follow_during_stream_and_reflow():
    ctx, pane = Context(), ChatPane()
    message = Message("Bot", ASSISTANT, "\n".join(f"line {i}" for i in range(50)))
    pane.messages.append(message)
    assert "line 49" in replay(ctx, pane)
    rows = replay(ctx, pane, Key.page_up)
    assert pane.scroll.top < pane.scroll.max_top
    message.text += "\nlast"
    assert replay(ctx, pane, Event.text("draft"), width=30)[0] == rows[0]
    assert "last" in replay(ctx, pane, Key.page_down, Key.page_down)
    message.text += "\nmore"
    assert "more" in replay(ctx, pane)
    assert pane.draft == "draft"


def test_tiny_and_embedded():
    ctx, pane = Context(), ChatPane()
    replay(ctx, pane, width=1, height=1)
    fb = Framebuffer(32, 8)
    ctx.replay(fb, lambda c: pane.draw(c, Rect(5, 2, 20, 5)), [Event.text("ok")])
    assert fb.row_text(5).startswith("     › ok")
    assert fb.row_text(7).isspace()


def test_async_interrupt_then_followup(monkeypatch):
    monkeypatch.setattr("examples.chat.scripted_reply", lambda prompt: prompt)

    async def scenario():
        ctx, pane = Context(), ChatPane()
        async with asyncio.TaskGroup() as tasks:
            worker = tasks.create_task(pane.serve(ctx))
            replay(ctx, pane, Event.text("first message"), Key.enter)
            await asyncio.sleep(0)
            assert pane.messages[-1].text == "first"
            replay(ctx, pane, Event.text("second"), Key.escape)
            async with asyncio.timeout(1):
                await pane.requests.join()
                assert pane.messages[-1].text == "first\n[Interrupted]"
                replay(ctx, pane, Key.enter)
                await pane.requests.join()
            assert pane.messages[-1].text == "second" and not pane.busy
            worker.cancel()

    asyncio.run(scenario())


def test_wrapped_anchor_stays_on_screen_across_resizes():
    ctx, pane = Context(), ChatPane()
    pane.messages.append(Message("Bot", ASSISTANT, " ".join(f"word{i}" for i in range(300))))
    replay(ctx, pane)
    before = replay(ctx, pane, Key.page_up, Key.page_up)
    first_word = before[0].split()[0]
    assert first_word in replay(ctx, pane, width=31)[0].split()
    assert first_word in replay(ctx, pane, width=82)[0].split()


def test_exact_width_words_keep_their_source_anchor():
    ctx, pane = Context(), ChatPane()
    pane.messages.append(Message("Bot", ASSISTANT, " ".join(f"w{i:04}" for i in range(100))))
    replay(ctx, pane, width=5)
    before = replay(ctx, pane, Key.page_up, Key.page_up, Key.page_up, width=5)
    assert before[0] == "w0064"
    assert before[0] in replay(ctx, pane, width=12)[0].split()
