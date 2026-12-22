#!/usr/bin/env python3
"""Насколько копия transcriber в engine/vendor_transcriber отстала от источника (ARCH-7).

    python3 scripts/vendor-sync-check.py [--source <репозиторий transcriber>] [--vendored <папка копии>] [--strict]

Только читает: копию и репозиторий transcriber (через `git log` и `git show`), ничего не меняет.
Источник ищется так: `--source`, переменная `MOSTIK_TRANSCRIBER_REPO`, соседняя с основным
репозиторием Mostik папка `transcriber` (как в `engine/vendor_transcriber/SOURCE.md`: `../transcriber`;
из рабочей копии в `.worktrees/` — рядом с основным деревом). Нет источника — заметка и код 0:
на машине без transcriber сверять не с чем, и это не ошибка.

Что печатает: закреплённый коммит из SOURCE.md, сколько коммитов источника после него и сколько
из них трогают взятые файлы, какие взятые файлы изменились в источнике, какие модули источника
не взяты, какие файлы копии отличаются от закреплённого коммита (правки Mostik — их переносить
при обновлении). Код выхода 0; с `--strict` — 1, если копия отстала.
"""
from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_VENDORED = ROOT / "engine" / "vendor_transcriber"
SCRIPTS_PREFIX = "skills/transcriber/scripts"
# Не код копии: описание источника и лицензия.
NOT_CODE = {"SOURCE.md", "LICENSE"}


def git(repo: Path, *args: str) -> str | None:
    """Вывод git или None (нет репозитория, нет коммита)."""
    try:
        result = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return result.stdout if result.returncode == 0 else None


def pinned_commit(vendored: Path) -> str | None:
    try:
        text = (vendored / "SOURCE.md").read_text(encoding="utf-8")
    except OSError:
        return None
    match = re.search(r"Коммит:\s*`?([0-9a-f]{40})\b", text)
    return match[1] if match else None


def find_source(explicit: str | None) -> Path | None:
    candidates: list[Path] = []
    if explicit:
        candidates.append(Path(explicit).expanduser())
    elif os.environ.get("MOSTIK_TRANSCRIBER_REPO"):
        candidates.append(Path(os.environ["MOSTIK_TRANSCRIBER_REPO"]).expanduser())
    else:
        # Основное дерево Mostik: у рабочей копии в .worktrees общий каталог .git — родитель у него тот же.
        common = git(ROOT, "rev-parse", "--path-format=absolute", "--git-common-dir")
        main_root = Path(common.strip()).parent if common else ROOT
        candidates += [main_root.parent / "transcriber", ROOT.parent / "transcriber"]
    for candidate in candidates:
        if (candidate / SCRIPTS_PREFIX).is_dir() and git(candidate, "rev-parse", "HEAD") is not None:
            return candidate.resolve()
    return None


def vendored_files(vendored: Path) -> list[str]:
    names = []
    for path in sorted(vendored.rglob("*")):
        rel = path.relative_to(vendored).as_posix()
        if path.is_file() and rel not in NOT_CODE and "__pycache__" not in rel and not rel.endswith(".pyc"):
            names.append(rel)
    return names


def check(source: Path, vendored: Path, pin: str) -> dict:
    """Сводка расхождений. Чистая по отношению к файлам: только git log/show/diff и чтение копии."""
    files = vendored_files(vendored)
    paths = [f"{SCRIPTS_PREFIX}/{name}" for name in files]
    head = (git(source, "rev-parse", "HEAD") or "").strip()
    known = git(source, "cat-file", "-e", f"{pin}^{{commit}}") is not None
    report: dict = {"source_head": head, "pin": pin, "pin_known": known, "files": len(files)}
    if not known:
        return report
    report["behind"] = int((git(source, "rev-list", "--count", f"{pin}..HEAD") or "0").strip() or 0)
    report["behind_touching"] = int(
        (git(source, "rev-list", "--count", f"{pin}..HEAD", "--", *paths) or "0").strip() or 0)
    changed = git(source, "diff", "--name-only", pin, "HEAD", "--", *paths) or ""
    report["changed_upstream"] = sorted(line[len(SCRIPTS_PREFIX) + 1:] for line in changed.splitlines() if line)
    removed = [name for name in files if git(source, "cat-file", "-e", f"HEAD:{SCRIPTS_PREFIX}/{name}") is None]
    report["removed_upstream"] = removed
    listing = git(source, "ls-tree", "-r", "--name-only", "HEAD", "--", f"{SCRIPTS_PREFIX}/audio_transcription") or ""
    upstream_modules = {line[len(SCRIPTS_PREFIX) + 1:] for line in listing.splitlines() if line.endswith(".py")}
    report["not_vendored"] = sorted(upstream_modules - set(files))
    local = []
    for name in files:
        original = git(source, "show", f"{pin}:{SCRIPTS_PREFIX}/{name}")
        try:
            ours = (vendored / name).read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        if original is not None and original != ours:
            local.append(name)
    report["local_edits"] = local
    return report


def render(report: dict, source: Path) -> str:
    lines = [f"vendor-sync: источник {source}, HEAD {report['source_head'][:12]}",
             f"vendor-sync: копия снята с {report['pin'][:12]}, файлов в копии: {report['files']}"]
    if not report["pin_known"]:
        lines.append("vendor-sync: закреплённого коммита нет в источнике — обновите transcriber (git fetch) или SOURCE.md")
        return "\n".join(lines)
    lines.append(f"vendor-sync: после него в источнике {report['behind']} коммитов, "
                 f"из них трогают взятые файлы: {report['behind_touching']}")
    for key, title in (("changed_upstream", "изменились в источнике"),
                       ("removed_upstream", "нет в источнике"),
                       ("not_vendored", "модули источника не в копии"),
                       ("local_edits", "правки Mostik против закреплённого коммита (перенести при обновлении)")):
        items = report.get(key) or []
        if items:
            shown = ", ".join(items[:12]) + (f" и ещё {len(items) - 12}" if len(items) > 12 else "")
            lines.append(f"vendor-sync: {title} ({len(items)}): {shown}")
    if report.get("behind_touching"):
        lines.append("vendor-sync: копия отстала — как обновить, см. engine/vendor_transcriber/SOURCE.md")
    else:
        lines.append("vendor-sync: копия совпадает с источником по взятым файлам")
    return "\n".join(lines)


def lagging(report: dict) -> bool:
    return not report.get("pin_known") or bool(report.get("behind_touching"))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("--source")
    parser.add_argument("--vendored", default=str(DEFAULT_VENDORED))
    parser.add_argument("--strict", action="store_true", help="код 1, если копия отстала")
    args = parser.parse_args(argv)
    vendored = Path(args.vendored)
    pin = pinned_commit(vendored)
    if pin is None:
        print(f"vendor-sync: в {vendored / 'SOURCE.md'} нет строки «Коммит: <40 знаков>» — сверять не с чем")
        return 1 if args.strict else 0
    source = find_source(args.source)
    if source is None:
        print("vendor-sync: репозитория transcriber рядом нет (--source или MOSTIK_TRANSCRIBER_REPO) — сверка пропущена")
        return 0
    report = check(source, vendored, pin)
    print(render(report, source))
    return 1 if args.strict and lagging(report) else 0


if __name__ == "__main__":
    sys.exit(main())
