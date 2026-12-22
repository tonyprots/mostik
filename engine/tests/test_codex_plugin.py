"""Плагин Codex (волна 5): форма файлов плагина, запускалка bin/mostik-app и установка настоящим codex.

Данные синтетические: поддельный Mostik.app во временной папке, CLI — заглушка с echo. Проверка с настоящим
codex идёт только на временной CODEX_HOME и пропускается, если codex не установлен.
"""
from __future__ import annotations

import importlib.util
import json
import os
import plistlib
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
MARKET = ROOT / "integrations" / "codex-plugin"
PLUGIN = MARKET / "mostik"
LAUNCHER = PLUGIN / "bin" / "mostik-app"
SPEC = importlib.util.spec_from_file_location("mostik_check_codex_plugin", ROOT / "scripts" / "check-codex-plugin.py")
check = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(check)


def test_plugin_files_have_the_expected_shape():
    assert check.validate(MARKET) == []


def test_skill_is_the_same_as_the_old_route():
    assert (PLUGIN / "skills" / "mostik" / "SKILL.md").read_bytes() == \
        (ROOT / "integrations" / "codex" / "skills" / "mostik" / "SKILL.md").read_bytes()


def test_validator_catches_broken_copies(tmp_path):
    copy = tmp_path / "codex-plugin"
    shutil.copytree(MARKET, copy)
    mcp = copy / "mostik" / ".mcp.json"
    data = json.loads(mcp.read_text())
    data["mcpServers"]["mostik"]["args"] = ["mcp"]
    mcp.write_text(json.dumps(data))
    manifest = copy / "mostik" / ".codex-plugin" / "plugin.json"
    meta = json.loads(manifest.read_text())
    meta["version"] = "1.0.0"
    meta["hooks"] = "../outside.json"
    manifest.write_text(json.dumps(meta))
    (copy / "mostik" / "bin" / "mostik-app").chmod(0o644)
    errors = "\n".join(check.validate(copy))
    assert "read-only" in errors and "version" in errors and "'hooks'" in errors and "executable" in errors
    assert check.main(["check", str(copy)]) == 1


def _fake_app(where: Path, bundle_id: str = "app.mostik.mac") -> Path:
    app = where / "Mostik.app"
    (app / "Contents" / "Resources" / "bin").mkdir(parents=True)
    (app / "Contents" / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": bundle_id}))
    cli_stub = app / "Contents" / "Resources" / "bin" / "mostik"
    cli_stub.write_text('#!/bin/bash\necho "ran $0 $* stdin=$(cat)"\n')
    cli_stub.chmod(0o755)
    return app


def _launch(args: list[str], home: Path, dirs: str, stdin: str = "") -> subprocess.CompletedProcess:
    # Настоящий /Applications не просматривается: список папок задан явно, только временные.
    env = {"HOME": str(home), "PATH": "/usr/bin:/bin", "MOSTIK_APP_DIRS": dirs}
    return subprocess.run(["/bin/bash", str(LAUNCHER), *args], capture_output=True, text=True, env=env, timeout=20,
                          input=stdin)


def test_launcher_runs_the_app_mcp_read_only(tmp_path):
    _fake_app(tmp_path / "apps")
    result = _launch(["mcp", "--read-only"], tmp_path / "home", f"{tmp_path / 'empty'}:{tmp_path / 'apps'}")
    assert result.returncode == 0
    assert "Mostik.app/Contents/Resources/bin/mostik mcp --read-only" in result.stdout


def test_launcher_runs_the_app_mcp_with_proposals(tmp_path):
    """После слияния с w5-agent-ux MCP плагина идёт с `--proposals`; прежняя копия плагина — без него."""
    _fake_app(tmp_path / "apps")
    result = _launch(["mcp", "--read-only", "--proposals"], tmp_path / "home", str(tmp_path / "apps"))
    assert result.returncode == 0
    assert "Mostik.app/Contents/Resources/bin/mostik mcp --read-only --proposals" in result.stdout
    args = json.loads((PLUGIN / ".mcp.json").read_text())["mcpServers"]["mostik"]["args"]
    assert args == ["mcp", "--read-only", "--proposals"]


def test_launcher_passes_the_hook_payload(tmp_path):
    _fake_app(tmp_path / "apps")
    result = _launch(["hook", "session-start"], tmp_path / "home", str(tmp_path / "apps"),
                     stdin='{"source": "startup", "cwd": "/tmp"}')
    assert result.returncode == 0
    assert 'hook session-start stdin={"source": "startup", "cwd": "/tmp"}' in result.stdout


def test_launcher_runs_nothing_else(tmp_path):
    _fake_app(tmp_path / "apps")
    for args in (["mcp"], ["meetings", "list"], ["mcp", "--read-only", "--allow-notes", "true"], ["mcp", "--proposals"],
                 ["mcp", "--read-only", "--proposals", "--allow-notes", "true"], []):
        result = _launch(args, tmp_path / "home", str(tmp_path / "apps"))
        assert result.returncode == 2 and "ran" not in result.stdout, args


def test_launcher_without_the_app(tmp_path):
    _fake_app(tmp_path / "apps", bundle_id="com.example.other")
    mcp = _launch(["mcp", "--read-only"], tmp_path / "home", str(tmp_path / "apps"))
    assert mcp.returncode == 1 and "not found" in mcp.stderr and "ran" not in mcp.stdout
    # Хук без Mostik молчит и не мешает старту сессии Codex.
    hook = _launch(["hook", "session-start"], tmp_path / "home", str(tmp_path / "apps"), stdin="{}")
    assert hook.returncode == 0 and hook.stdout == "" and hook.stderr == ""


def test_launcher_default_dirs_are_applications():
    text = LAUNCHER.read_text()
    assert "${MOSTIK_APP_DIRS:-/Applications:$HOME/Applications}" in text
    assert "mdfind" not in text.replace("(mdfind)", "")


CODEX = shutil.which("codex") or next((p for p in (Path.home() / ".local/bin/codex",) if p.exists()), None)


@pytest.mark.skipif(CODEX is None, reason="codex CLI is not installed")
def test_real_codex_installs_the_plugin_in_a_temporary_home(tmp_path):
    """Настоящий codex на временной CODEX_HOME: маркетплейс из папки, плагин, список и копия в кэше."""
    home = tmp_path / "codex-home"
    home.mkdir()
    legacy = ('model = "gpt-5"\n# my servers\n[mcp_servers.github]\ncommand = "gh"\n\n'
              "# Mostik: MCP-сервер встреч и словаря (добавлено приложением Mostik)\n"
              '[mcp_servers.mostik]\ncommand = "/Applications/Mostik.app/Contents/Resources/bin/mostik"\n'
              'args = ["mcp", "--read-only"]\n')
    (home / "config.toml").write_text(legacy)
    env = {**os.environ, "CODEX_HOME": str(home)}

    def codex(*args: str) -> subprocess.CompletedProcess:
        return subprocess.run([str(CODEX), *args], capture_output=True, text=True, env=env, timeout=60,
                              stdin=subprocess.DEVNULL, cwd=tmp_path)

    assert codex("plugin", "marketplace", "add", str(MARKET)).returncode == 0
    assert codex("plugin", "add", "mostik@mostik").returncode == 0
    listed = codex("plugin", "list", "--marketplace", "mostik")
    assert listed.returncode == 0 and "mostik@mostik" in listed.stdout and "installed, enabled" in listed.stdout
    cache = home / "plugins" / "cache" / "mostik" / "mostik" / "local"
    assert (cache / ".codex-plugin" / "plugin.json").read_bytes() == (PLUGIN / ".codex-plugin" / "plugin.json").read_bytes()
    assert os.access(cache / "bin" / "mostik-app", os.X_OK)
    config = (home / "config.toml").read_text()
    # Codex дописал свои таблицы, а прежний блок Mostik и чужое оставил байт в байт — его снимет переход.
    assert config.startswith(legacy)
    assert '[plugins."mostik@mostik"]' in config and "[marketplaces.mostik]" in config
    assert codex("plugin", "remove", "mostik@mostik").returncode == 0
    assert codex("plugin", "marketplace", "remove", "mostik").returncode == 0
    assert not cache.exists()
    assert (home / "config.toml").read_text().startswith(legacy)
