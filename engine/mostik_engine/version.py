"""Версия Mostik для движка: та же, что у приложения (`CFBundleShortVersionString`).

Единственный источник правды — `Info.plist` приложения: `scripts/release.sh` ставит в него
версию выпуска. В `.app` движок лежит в `Contents/Resources/engine`, рядом с ним
`Contents/Info.plist`; в репозитории — `Resources/Info.plist` у корня.
"""
from __future__ import annotations

import functools
import plistlib
from pathlib import Path

from .paths import ENGINE_DIR

UNKNOWN = "0.0.0+unknown"


def _candidates(engine_dir: Path) -> list[Path]:
    return [engine_dir.parent.parent / "Info.plist",  # Mostik.app/Contents/Info.plist
            engine_dir.parent / "Resources" / "Info.plist"]  # репозиторий


def read_version(engine_dir: Path = ENGINE_DIR) -> str:
    for path in _candidates(engine_dir):
        try:
            with path.open("rb") as handle:
                info = plistlib.load(handle)
        except (OSError, plistlib.InvalidFileException, ValueError):
            continue
        version = info.get("CFBundleShortVersionString") if isinstance(info, dict) else None
        if isinstance(version, str) and version.strip():
            return version.strip()
    return UNKNOWN


@functools.lru_cache(maxsize=1)
def app_version() -> str:
    return read_version()
