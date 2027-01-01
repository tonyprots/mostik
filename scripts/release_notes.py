#!/usr/bin/env python3
"""Текст страницы выпуска на GitHub: английский первым и полностью, русский под ним.

    release_notes.py <версия>

Печатает `release/release-notes.md`, подставив версию и «что нового» из её раздела `CHANGELOG.md`.
Раздел — русский текст, затем абзац или список, который начинается с «English:». Нет раздела или
одного из языков — код 1: страница без английского не публикуется.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def whats_new(changelog: str, version: str) -> tuple[str, str]:
    """(английский, русский) из раздела версии."""
    section = re.search(rf"^## \[?{re.escape(version)}\]?(?![\w.]).*?$(.*?)(?=^## |\Z)", changelog, re.M | re.S)
    if not section:
        raise ValueError(f"в CHANGELOG.md нет раздела {version}")
    russian, mark, english = section.group(1).partition("\nEnglish:")
    if not mark or not english.strip():
        raise ValueError(f"в разделе {version} CHANGELOG.md нет английского текста («English: …»)")
    if not russian.strip():
        raise ValueError(f"в разделе {version} CHANGELOG.md нет русского текста")
    return english.strip(), russian.strip()


def render(template: str, changelog: str, version: str) -> str:
    english, russian = whats_new(changelog, version)
    values = {"VERSION": version, "WHATS_NEW_EN": english, "WHATS_NEW_RU": russian}
    return re.sub(r"\{\{(\w+)\}\}", lambda m: values[m.group(1)], template)


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        text = render((ROOT / "release" / "release-notes.md").read_text(encoding="utf-8"),
                      (ROOT / "CHANGELOG.md").read_text(encoding="utf-8"), argv[1])
    except ValueError as error:
        print(f"release_notes: {error}", file=sys.stderr)
        return 1
    sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
