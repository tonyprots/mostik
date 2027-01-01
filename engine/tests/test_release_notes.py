"""Страница выпуска: английский первым и полностью, русский под ним; без английского выпуск не собирается."""

from __future__ import annotations

import importlib.util
import re
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent.parent
_spec = importlib.util.spec_from_file_location("release_notes", REPO / "scripts" / "release_notes.py")
release_notes = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(release_notes)

CHANGELOG = """# Журнал

## Не выпущено

## 1.2.10 — 2027-02-02

### Разное
- Чужая версия.

English: Other version.

## 1.2.1 — 2027-02-01

### Диктовка
- Стало лучше.

English:
- Better.
- Faster.

## 1.2.0 — 2027-01-01

- Без перевода.
"""


def test_page_is_english_first_then_russian():
    template = (REPO / "release" / "release-notes.md").read_text(encoding="utf-8")
    page = release_notes.render(template, CHANGELOG, "1.2.1")
    english, russian = page.split("\n# По-русски\n", 1)
    assert "- Better.\n- Faster." in english and "Стало лучше" not in english
    assert "- Стало лучше." in russian and "Better" not in russian
    assert "1.2.1" in english and "1.2.1" in russian and "{{" not in page and "Чужая" not in page
    # В английской половине по-русски только указатель на вторую половину.
    assert len(re.findall(r"[А-Яа-яЁё]+", english)) <= 3
    # Половины одного состава: команда, шаги установки, разделы.
    for pattern in (r"^## ", r"^\d\. ", r"^```"):
        assert len(re.findall(pattern, english, re.M)) == len(re.findall(pattern, russian, re.M)), pattern


@pytest.mark.parametrize("version", ["1.2.0", "1.2", "9.9.9"])
def test_no_english_or_no_section_stops_release(version):
    with pytest.raises(ValueError):
        release_notes.whats_new(CHANGELOG, version)


def test_privacy_and_security_pages_match_in_structure():
    for name in ("PRIVACY", "SECURITY"):
        ru, en = ((REPO / f"{name}{suffix}.md").read_text(encoding="utf-8") for suffix in (".ru", ""))
        for pattern in (r"^## ", r"^\| ", r"^- "):
            assert len(re.findall(pattern, ru, re.M)) == len(re.findall(pattern, en, re.M)), (name, pattern)
        assert sorted(re.findall(r"`[^`\n]+`", ru)) == sorted(re.findall(r"`[^`\n]+`", en)), name
