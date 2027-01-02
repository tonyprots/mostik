#!/usr/bin/env python3
"""Список основ русских слов для `wordlists.is_russian_word` из словаря орфографии LibreOffice.

    python3 scripts/build_ru_stems.py <папка с ru_RU.dic и ru_RU.aff> engine/mostik_engine/lexicon/ru_stems.gz

Источник: https://github.com/LibreOffice/dictionaries/tree/master/ru_RU (А. И. Лебедев, BSD;
лицензия — engine/mostik_engine/lexicon/LICENSE-ru_RU.txt). Каждое слово разворачивается во все
формы, формы сводятся к основе тем же стеммером, что в движке. Слова с заглавной (имена, города,
сокращения) не берутся: имя, похожее на слух, может быть ошибкой распознавания.
"""
from __future__ import annotations

import gzip
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "engine"))
from mostik_engine.textnorm import stem_ru  # noqa: E402


def main(source: Path, target: Path) -> None:
    rules: dict[str, list[tuple[str, str, re.Pattern]]] = {}
    for line in (source / "ru_RU.aff").read_text(encoding="utf-8").splitlines():
        parts = line.split()
        if len(parts) >= 5 and parts[0] == "SFX":
            strip, add = ("" if part == "0" else part.split("/")[0] for part in parts[2:4])
            rules.setdefault(parts[1], []).append((strip, add, re.compile(f"(?:{parts[4]})$")))
    stems: set[str] = set()
    for line in (source / "ru_RU.dic").read_text(encoding="utf-8").splitlines()[1:]:
        word, _, flags = line.strip().partition("/")
        if not re.fullmatch("[а-яё]+", word):
            continue
        stems.add(stem_ru(word))
        for flag in flags:
            for strip, add, condition in rules.get(flag, ()):
                if condition.search(word):
                    stems.add(stem_ru(word[: len(word) - len(strip)] + add))
    text = "\n" + "\n".join(sorted(stems)) + "\n"
    target.write_bytes(gzip.compress(text.encode(), 9, mtime=0))
    print(f"{len(stems)} основ, {target.stat().st_size} байт")


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]))
