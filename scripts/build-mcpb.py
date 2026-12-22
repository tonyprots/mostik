#!/usr/bin/env python3
"""Пакет .mcpb для Claude Desktop (решение 9, волна 5): MCP-сервер Mostik только на чтение.

Пакет — zip с manifest.json (спецификация MCPB, manifest_version 0.3), запускалкой
server/mostik-mcp и значком. Сам сервер в пакет не входит: запускалка находит
установленный Mostik.app и запускает его `bin/mostik mcp --read-only`. Список инструментов
берётся из движка (`mcp.tools_for(..., read_only=True)`), поэтому не расходится с сервером.
Пакет не подписан (`mcpb sign` не используем): Claude Desktop ставит и неподписанные,
показывая предупреждение. Подробности — docs/agents-claude.md.

    python3 -I scripts/build-mcpb.py --out dist/Mostik.mcpb [--version 0.1.10]
    python3 -I scripts/build-mcpb.py --manifest-only   # manifest.json в stdout
"""
from __future__ import annotations

import argparse
import json
import plistlib
import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LAUNCHER = ROOT / "integrations" / "claude-desktop" / "server" / "mostik-mcp"
ICON = ROOT / "Resources" / "AppIcon.iconset" / "icon_512x512.png"
# Фиксированное время в zip: пакет из одного коммита собирается в одни и те же байты.
ZIP_TIME = (2026, 1, 1, 0, 0, 0)
# Протокол для списка инструментов: самый полный вид (title, annotations) — в манифест идут name и description.
PROTOCOL = "2025-06-18"


def app_version() -> str:
    with (ROOT / "Resources" / "Info.plist").open("rb") as fh:
        return str(plistlib.load(fh)["CFBundleShortVersionString"])


def first_sentence(text: str) -> str:
    """Первое предложение описания: в манифесте — краткий список, полное описание агент получит от сервера."""
    match = re.match(r"(.+?[.!?])(\s|$)", text.strip())
    return (match.group(1) if match else text.strip())[:300]


def read_only_tools(engine: Path) -> list[dict[str, str]]:
    sys.path.insert(0, str(engine))
    try:
        from mostik_engine import mcp  # noqa: PLC0415 — движок берётся из переданной папки
    finally:
        sys.path.pop(0)
    return [{"name": tool["name"], "description": first_sentence(tool["description"])}
            for tool in mcp.tools_for(PROTOCOL, True)]


def manifest(version: str, tools: list[dict[str, str]], icon: bool = True) -> dict:
    data: dict = {
        "manifest_version": "0.3",
        "name": "mostik",
        "display_name": "Mostik",
        "version": version,
        "description": "Your meetings and glossary from Mostik, the local dictation and meeting recorder: read-only.",
        "long_description": (
            "Search past meetings, open transcripts, summaries and action items, read the glossary and your "
            "calendar brief — all from the Mostik app on this Mac. The server is read-only: it never changes "
            "transcripts and cannot add notes. Mostik itself sends nothing anywhere, but whatever Claude reads "
            "through these tools (transcripts with speaker names, meeting titles, attendees) goes to Anthropic's "
            "cloud model together with your conversation. Requires Mostik.app in /Applications or ~/Applications."
        ),
        "author": {"name": "Mostik"},
        "homepage": "https://github.com/tonyprots/mostik",
        "license": "MIT",
        "keywords": ["meetings", "transcripts", "dictation", "glossary", "calendar"],
        "server": {
            "type": "binary",
            "entry_point": "server/mostik-mcp",
            "mcp_config": {
                "command": "${__dirname}/server/mostik-mcp",
                "args": ["${user_config.mostik_app}"],
                "env": {},
            },
        },
        "tools": tools,
        "tools_generated": False,
        "user_config": {
            "mostik_app": {
                "type": "directory",
                "title": "Mostik.app location",
                "description": "Where Mostik.app is installed. Leave as is if it is in Applications.",
                "required": False,
                "default": "/Applications/Mostik.app",
            },
        },
        "compatibility": {"platforms": ["darwin"]},
    }
    if icon:
        data["icon"] = "icon.png"
    return data


def zip_entry(archive: zipfile.ZipFile, name: str, payload: bytes, mode: int) -> None:
    info = zipfile.ZipInfo(name, date_time=ZIP_TIME)
    info.compress_type = zipfile.ZIP_DEFLATED
    info.external_attr = (0o100000 | mode) << 16
    archive.writestr(info, payload)


def build(out: Path, version: str, engine: Path, icon: Path | None = ICON, launcher: Path = LAUNCHER) -> dict:
    has_icon = icon is not None and icon.is_file()
    data = manifest(version, read_only_tools(engine), icon=has_icon)
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_name(out.name + ".tmp")
    with zipfile.ZipFile(tmp, "w") as archive:
        zip_entry(archive, "manifest.json", (json.dumps(data, ensure_ascii=False, indent=2) + "\n").encode(), 0o644)
        zip_entry(archive, "server/mostik-mcp", launcher.read_bytes(), 0o755)
        if has_icon:
            zip_entry(archive, "icon.png", icon.read_bytes(), 0o644)
    tmp.replace(out)
    return data


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path)
    parser.add_argument("--version", default=None, help="версия пакета; по умолчанию — из Resources/Info.plist")
    parser.add_argument("--engine", type=Path, default=ROOT / "engine")
    parser.add_argument("--manifest-only", action="store_true")
    args = parser.parse_args(argv)
    version = args.version or app_version()
    if args.manifest_only:
        print(json.dumps(manifest(version, read_only_tools(args.engine), icon=ICON.is_file()), ensure_ascii=False, indent=2))
        return 0
    if args.out is None:
        parser.error("--out обязателен без --manifest-only")
    data = build(args.out, version, args.engine)
    print(f"build-mcpb: {args.out} ({len(data['tools'])} tools, version {version})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
