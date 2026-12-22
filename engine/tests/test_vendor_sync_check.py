"""ARCH-7: scripts/vendor-sync-check.py на синтетическом «transcriber» во временной папке."""
from __future__ import annotations

import subprocess
import sys
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "vendor-sync-check.py"
PREFIX = "skills/transcriber/scripts"


def _git(repo: Path, *args: str) -> str:
    return subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True, text=True).stdout.strip()


def _commit(repo: Path, files: dict[str, str], message: str) -> str:
    for name, text in files.items():
        path = repo / PREFIX / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
    _git(repo, "add", "-A")
    _git(repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", message)
    return _git(repo, "rev-parse", "HEAD")


def _setup(tmp_path: Path) -> tuple[Path, Path, str]:
    source = tmp_path / "transcriber"
    source.mkdir()
    _git(source, "init", "-q")
    pin = _commit(source, {"transcribe.py": "print(1)\n", "audio_transcription/a.py": "A = 1\n",
                           "audio_transcription/b.py": "B = 1\n"}, "pin")
    vendored = tmp_path / "vendor_transcriber"
    (vendored / "audio_transcription").mkdir(parents=True)
    (vendored / "transcribe.py").write_text("print(1)\n", encoding="utf-8")
    (vendored / "audio_transcription" / "a.py").write_text("A = 1  # правка Mostik\n", encoding="utf-8")
    (vendored / "SOURCE.md").write_text(f"- Коммит: {pin} («pin»).\n", encoding="utf-8")
    (vendored / "LICENSE").write_text("MIT\n", encoding="utf-8")
    return source, vendored, pin


def _run(*args) -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, "-I", str(SCRIPT), *map(str, args)], capture_output=True, text=True)


def test_in_sync_copy(tmp_path):
    source, vendored, _ = _setup(tmp_path)
    result = _run("--source", source, "--vendored", vendored, "--strict")
    assert result.returncode == 0, result.stdout
    assert "после него в источнике 0 коммитов" in result.stdout
    assert "audio_transcription/b.py" in result.stdout, "модуль источника не в копии"
    assert "правки Mostik" in result.stdout and "audio_transcription/a.py" in result.stdout


def test_lagging_copy_is_warning_unless_strict(tmp_path):
    source, vendored, _ = _setup(tmp_path)
    _commit(source, {"audio_transcription/a.py": "A = 2\n"}, "fix a")
    _commit(source, {"README.md": "x\n"}, "docs")
    result = _run("--source", source, "--vendored", vendored)
    assert result.returncode == 0
    assert "после него в источнике 2 коммитов, из них трогают взятые файлы: 1" in result.stdout
    assert "изменились в источнике (1): audio_transcription/a.py" in result.stdout
    assert "копия отстала" in result.stdout
    assert _run("--source", source, "--vendored", vendored, "--strict").returncode == 1


def test_missing_source_is_note_not_error(tmp_path):
    _, vendored, _ = _setup(tmp_path)
    result = _run("--source", tmp_path / "нет", "--vendored", vendored, "--strict")
    assert result.returncode == 0 and "сверка пропущена" in result.stdout


def test_release_calls_check_without_failing():
    release = (SCRIPT.parent / "release.sh").read_text(encoding="utf-8")
    line = next(line for line in release.splitlines() if "vendor-sync-check.py" in line and "python3" in line)
    assert "||" in line and "die" not in line, "отставание копии — предупреждение, выпуск не останавливается"
