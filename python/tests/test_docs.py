"""Exercise the documentation from the installed wheel outside the checkout."""

from pathlib import Path
import re
import subprocess
import sys


def docs(directory: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, "-I", "-m", "slimtui", "docs", *args],
        cwd=directory, capture_output=True, text=True, timeout=10,
    )


def python_blocks(markdown: str) -> list[str]:
    return re.findall(r"```python\n(.*?)```", markdown, re.DOTALL)


def test_topics(tmp_path: Path) -> None:
    guide = docs(tmp_path)
    guide.check_returncode()
    assert guide.stdout.startswith("# Writing a slimtui application")
    assert not guide.stderr
    topics = re.findall(r"\]\((\w+)\.md\)", guide.stdout)
    assert set(topics) >= {"layout", "widgets", "input", "styling", "testing"}
    for topic in topics:
        page = docs(tmp_path, topic)
        page.check_returncode()
        assert page.stdout.startswith("# ")
        assert "\x1b" not in page.stdout
        assert not page.stderr
        for block in python_blocks(page.stdout):
            compile(block, topic, "exec")


def test_unknown_topic(tmp_path: Path) -> None:
    result = docs(tmp_path, "../__init__")
    assert result.returncode == 2
    assert not result.stdout
    assert "layout" in result.stderr


def test_guide_counter(tmp_path: Path) -> None:
    guide = docs(tmp_path)
    guide.check_returncode()
    blocks = python_blocks(guide.stdout)
    counter, = (block for block in blocks if "class Counter:" in block)
    check, = (block for block in blocks if "from counter import Counter" in block)
    (tmp_path / "counter.py").write_text(counter, encoding="utf-8")
    (tmp_path / "check.py").write_text(check, encoding="utf-8")
    subprocess.run([sys.executable, "-E", "-s", "check.py"], cwd=tmp_path, check=True, timeout=10)


def test_greeting_example(tmp_path: Path) -> None:
    page = docs(tmp_path, "testing")
    page.check_returncode()
    example, = (block for block in python_blocks(page.stdout) if "def test_greeting(" in block)
    subprocess.run(
        [sys.executable, "-I", "-c", example + "\ntest_greeting()"],
        cwd=tmp_path, check=True, timeout=10,
    )
