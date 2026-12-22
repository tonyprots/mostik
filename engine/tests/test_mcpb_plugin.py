"""Волна 5, решения 7 и 9: настройка allow_notes плагина Claude Code и пакет .mcpb для Claude Desktop.

Данные синтетические: поддельный Mostik.app во временной папке, CLI — заглушка с echo.
"""
from __future__ import annotations

import importlib.util
import json
import os
import plistlib
import subprocess
import zipfile
from pathlib import Path

import pytest

from mostik_engine import cli, mcp

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("mostik_build_mcpb", ROOT / "scripts" / "build-mcpb.py")
build_mcpb = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(build_mcpb)
LAUNCHER = ROOT / "integrations" / "claude-desktop" / "server" / "mostik-mcp"
PLUGIN = ROOT / "integrations" / "claude-plugin" / "mostik"


@pytest.mark.parametrize(("read_only", "allow", "expected"), [
    (False, None, False),          # прежний `mostik mcp` без ключей — с записью
    (True, None, True),
    (False, "true", False),        # плагин: allow_notes включён явно
    (False, " TRUE ", False),
    (False, "false", True),
    (False, "", True),
    (False, "${user_config.allow_notes}", True),  # старый Claude Code не подставил — только чтение
    (True, "true", True),          # --read-only сильнее
])
def test_mcp_read_only_from_flags(read_only, allow, expected):
    assert cli.mcp_read_only(read_only, allow) is expected


def test_parser_accepts_allow_notes():
    args = cli.build_parser().parse_args(["mcp", "--allow-notes", "false"])
    assert args.allow_notes == "false" and args.read_only is False
    assert cli.mcp_read_only(args.read_only, args.allow_notes) is True


@pytest.mark.parametrize(("allow", "notes"), [("false", False), ("${user_config.allow_notes}", False), ("true", True)])
def test_plugin_args_combine_proposals_and_allow_notes(tmp_path, monkeypatch, allow, notes):
    """Аргументы плагина: заметки — только по allow_notes, предложения — при настройке и в режиме чтения."""
    monkeypatch.setenv("MOSTIK_HOME", str(tmp_path))
    (tmp_path / "settings.json").write_text(json.dumps({"agentContext": {"proposals": True}}), encoding="utf-8")
    args = cli.build_parser().parse_args(["mcp", "--proposals", "--allow-notes", allow])
    read_only = cli.mcp_read_only(args.read_only, args.allow_notes)
    assert read_only is (not notes) and args.proposals is True
    names = {tool["name"] for tool in mcp.tools_for(build_mcpb.PROTOCOL, read_only, args.proposals)}
    assert mcp.PROPOSAL_TOOLS <= names
    assert ("add_note" in names) is notes


def test_plugin_mcp_passes_the_option_and_declares_it():
    server = json.loads((PLUGIN / ".mcp.json").read_text())["mcpServers"]["mostik"]
    # После слияния с w5-agent-ux плагин ещё и видит очередь предложений (`--proposals`, по настройке).
    assert server["args"] == ["mcp", "--proposals", "--allow-notes", "${user_config.allow_notes}"]
    option = json.loads((PLUGIN / ".claude-plugin" / "plugin.json").read_text())["userConfig"]["allow_notes"]
    assert option["type"] == "boolean" and option["default"] is False


def test_manifest_lists_exactly_the_read_only_tools():
    tools = build_mcpb.read_only_tools(ROOT / "engine")
    assert [t["name"] for t in tools] == [t["name"] for t in mcp.tools_for(build_mcpb.PROTOCOL, True)]
    assert "add_note" not in {t["name"] for t in tools}
    # Пакет Desktop предложений не получает (docs/agents-claude.md): ни propose_*, ни list_proposals.
    assert not {t["name"] for t in tools} & {"list_proposals"}
    assert not any(t["name"].startswith("propose_") for t in tools)
    assert all(t["description"] and len(t["description"]) <= 300 for t in tools)


def test_manifest_shape():
    data = build_mcpb.manifest("1.2.3", [{"name": "x", "description": "y"}])
    for key in ("manifest_version", "name", "version", "description", "author", "server"):
        assert data[key]
    server = data["server"]
    assert server["type"] == "binary" and server["entry_point"] == "server/mostik-mcp"
    assert server["mcp_config"]["command"] == "${__dirname}/server/mostik-mcp"
    assert server["mcp_config"]["args"] == ["${user_config.mostik_app}"]
    assert set(data["user_config"]) == {"mostik_app"}
    assert data["compatibility"]["platforms"] == ["darwin"]
    # Честно о приватности: что прочитано через инструменты, уходит в облако модели Claude Desktop.
    assert "cloud" in data["long_description"] and "read-only" in data["long_description"]


def test_build_is_reproducible_and_executable(tmp_path):
    first, second = tmp_path / "a.mcpb", tmp_path / "b.mcpb"
    build_mcpb.build(first, "1.0.0", ROOT / "engine")
    build_mcpb.build(second, "1.0.0", ROOT / "engine")
    assert first.read_bytes() == second.read_bytes()
    with zipfile.ZipFile(first) as archive:
        names = archive.namelist()
        assert names[0] == "manifest.json" and "server/mostik-mcp" in names
        mode = archive.getinfo("server/mostik-mcp").external_attr >> 16
        assert mode & 0o111, "запускалка исполняемая"
        assert json.loads(archive.read("manifest.json"))["version"] == "1.0.0"


def _fake_app(where: Path, bundle_id: str = "app.mostik.mac") -> Path:
    app = where / "Mostik.app"
    (app / "Contents" / "Resources" / "bin").mkdir(parents=True)
    (app / "Contents" / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": bundle_id}))
    cli_stub = app / "Contents" / "Resources" / "bin" / "mostik"
    cli_stub.write_text('#!/bin/bash\necho "ran $0 $*"\n')
    cli_stub.chmod(0o755)
    return app


def _launch(arg: str, home: Path, dirs: str | None = None) -> subprocess.CompletedProcess:
    # Настоящий /Applications не просматривается: список папок задан явно, только временные.
    env = {"HOME": str(home), "PATH": "/usr/bin:/bin", "MOSTIK_APP_DIRS": dirs if dirs is not None else str(home / "Applications")}
    return subprocess.run(["/bin/bash", str(LAUNCHER), arg], capture_output=True, text=True, env=env, timeout=20,
                          stdin=subprocess.DEVNULL)


def test_launcher_runs_the_app_cli_read_only(tmp_path):
    app = _fake_app(tmp_path / "custom")
    result = _launch(str(app), tmp_path / "home")
    assert result.returncode == 0
    assert result.stdout.strip().endswith("bin/mostik mcp --read-only")  # без --proposals — так задумано


def test_launcher_falls_back_to_user_applications(tmp_path):
    home = tmp_path / "home"
    _fake_app(home / "Applications")
    result = _launch(str(tmp_path / "missing" / "Mostik.app"), home, dirs=f"{tmp_path / 'empty'}:{home / 'Applications'}")
    assert result.returncode == 0 and str(home) in result.stdout


def test_launcher_refuses_a_foreign_bundle(tmp_path):
    app = _fake_app(tmp_path / "custom", bundle_id="com.example.other")
    result = _launch(str(app), tmp_path / "home")
    assert "ran" not in result.stdout
    assert result.returncode == 1 and "not found" in result.stderr


def test_launcher_default_dirs_are_applications():
    text = LAUNCHER.read_text()
    assert "${MOSTIK_APP_DIRS:-/Applications:$HOME/Applications}" in text
    assert "mdfind" not in text.replace("(mdfind)", "")


def test_launcher_is_tracked_executable():
    assert os.access(LAUNCHER, os.X_OK)
