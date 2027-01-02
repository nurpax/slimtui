"""Read the Python guide bundled with this installation."""

import argparse
import sys
from importlib.resources import files


def main() -> None:
    parser = argparse.ArgumentParser(prog="python -m slimtui")
    commands = parser.add_subparsers(required=True)
    docs = commands.add_parser("docs", help="Print the Python guide or a topic as Markdown")
    topics = {
        page.name.removesuffix(".md"): page
        for page in (files("slimtui") / "docs").iterdir()
        if page.name.endswith(".md")
    }
    docs.add_argument("topic", nargs="?", choices=sorted(topics), default="guide")
    args = parser.parse_args()
    sys.stdout.write(topics[args.topic].read_text(encoding="utf-8"))


if __name__ == "__main__":
    main()
