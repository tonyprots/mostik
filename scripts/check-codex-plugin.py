#!/usr/bin/env python3
"""Проверка плагина Codex в integrations/codex-plugin: форма маркетплейса, plugin.json, .mcp.json и хука.

Запускают тесты движка (engine/tests/test_codex_plugin.py) и bundle.sh — на копии в собранном приложении.
Печатает найденные ошибки и выходит с кодом 1; без ошибок молчит и выходит с 0.

    python3 -I scripts/check-codex-plugin.py [путь к codex-plugin]
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULT = ROOT / "integrations" / "codex-plugin"
NAME = "mostik"
LAUNCHER = "./bin/mostik-app"


def _load(path: Path, errors: list[str]) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        errors.append(f"{path}: not readable JSON ({error})")
        return {}
    if not isinstance(data, dict):
        errors.append(f"{path}: not a JSON object")
        return {}
    return data


def _inside(root: Path, relative: str) -> Path | None:
    """Путь манифеста: начинается с ./ и не выходит из корня."""
    if not isinstance(relative, str) or not relative.startswith("./"):
        return None
    target = (root / relative).resolve()
    return target if target == root.resolve() or root.resolve() in target.parents else None


def validate(market: Path = DEFAULT) -> list[str]:
    errors: list[str] = []
    catalog = _load(market / ".agents" / "plugins" / "marketplace.json", errors)
    if catalog.get("name") != NAME:
        errors.append("marketplace.json: name must be 'mostik'")
    plugins = catalog.get("plugins")
    if not isinstance(plugins, list) or len(plugins) != 1:
        errors.append("marketplace.json: exactly one plugin expected")
        return errors
    entry = plugins[0]
    source = entry.get("source") if isinstance(entry, dict) else None
    if not isinstance(entry, dict) or entry.get("name") != NAME:
        errors.append("marketplace.json: plugin name must be 'mostik'")
        return errors
    if not isinstance(source, dict) or source.get("source") != "local" or source.get("path") != f"./{NAME}":
        errors.append("marketplace.json: source must be {source: local, path: ./mostik}")
    for key in ("policy", "category"):
        if key not in entry:
            errors.append(f"marketplace.json: plugin entry needs '{key}'")
    policy = entry.get("policy") or {}
    if policy.get("installation") not in {"AVAILABLE", "INSTALLED_BY_DEFAULT"}:
        errors.append("marketplace.json: policy.installation must allow installing")

    plugin = market / NAME
    manifest = _load(plugin / ".codex-plugin" / "plugin.json", errors)
    if manifest.get("name") != NAME:
        errors.append("plugin.json: name must be 'mostik'")
    if "version" in manifest:
        # Без версии Codex кладёт копию в папку `local`: путь копии (и доверие к хуку) не меняется от выпуска к выпуску.
        errors.append("plugin.json: no 'version' — the cache folder must stay 'local'")
    if not str(manifest.get("description", "")).strip():
        errors.append("plugin.json: description is empty")
    if not isinstance(manifest.get("author"), dict) or not manifest["author"].get("name"):
        errors.append("plugin.json: author.name is required")
    interface = manifest.get("interface")
    if not isinstance(interface, dict) or not interface.get("displayName"):
        errors.append("plugin.json: interface.displayName is required")
    elif "Write" in (interface.get("capabilities") or []):
        errors.append("plugin.json: the plugin is read-only, no 'Write' capability")
    for key in ("skills", "mcpServers", "hooks"):
        target = _inside(plugin, manifest.get(key, ""))
        if target is None or not target.exists():
            errors.append(f"plugin.json: '{key}' must be a ./ path inside the plugin that exists")

    if not (plugin / "skills" / NAME / "SKILL.md").is_file():
        errors.append("skills/mostik/SKILL.md is missing")

    servers = _load(plugin / ".mcp.json", errors).get("mcpServers")
    if not isinstance(servers, dict) or set(servers) != {NAME}:
        errors.append(".mcp.json: exactly one server 'mostik' expected")
    else:
        server = servers[NAME]
        if server.get("command") != LAUNCHER:
            errors.append(f".mcp.json: command must be {LAUNCHER}")
        if server.get("args") != ["mcp", "--read-only", "--proposals"]:
            errors.append(".mcp.json: args must be ['mcp', '--read-only', '--proposals'] — the plugin's MCP is read-only "
                          "(proposals only with the user's setting)")
        if server.get("cwd") != ".":
            errors.append(".mcp.json: cwd must be '.' (the plugin root)")
        if "env" in server:
            errors.append(".mcp.json: no env — nothing personal goes into the plugin")

    hooks = _load(plugin / "hooks" / "hooks.json", errors).get("hooks")
    if not isinstance(hooks, dict) or set(hooks) != {"SessionStart"}:
        errors.append("hooks.json: only SessionStart expected")
    else:
        groups = hooks["SessionStart"]
        group = groups[0] if isinstance(groups, list) and len(groups) == 1 else {}
        items = group.get("hooks") if isinstance(group, dict) else None
        item = items[0] if isinstance(items, list) and len(items) == 1 else {}
        if group.get("matcher") != "startup":
            errors.append("hooks.json: matcher must be 'startup'")
        if item.get("type") != "command" or item.get("command") != '"${PLUGIN_ROOT}"/bin/mostik-app hook session-start':
            errors.append("hooks.json: command must run the launcher from ${PLUGIN_ROOT} with 'hook session-start'")
        if not isinstance(item.get("timeout"), int) or not 0 < item["timeout"] <= 10:
            errors.append("hooks.json: timeout must be a few seconds")

    launcher = plugin / LAUNCHER
    if not launcher.is_file() or not os.access(launcher, os.X_OK):
        errors.append(f"{LAUNCHER} must exist and be executable")
    return errors


def main(argv: list[str]) -> int:
    market = Path(argv[1]) if len(argv) > 1 else DEFAULT
    errors = validate(market)
    for error in errors:
        print(f"check-codex-plugin: {error}", file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
