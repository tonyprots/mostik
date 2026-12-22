"""Эталон встречи: кто, когда и что сказал — на шкале системной дорожки (как у движка).

`reference.json`:

    {"schema": "mostik.bench.reference", "version": 1, "meeting": "<id>", "origin": "synthetic" | "staged",
     "speakers": [{"id": "owner", "name": "Алексей Соколов", "role": "owner"},
                  {"id": "r1", "name": "Мария Волкова", "role": "remote"}],
     "turns": [{"speaker": "r1", "name": "Мария Волкова", "start": 3.21, "end": 7.9,
                "text": "…", "kind": "long", "segments": [[3.21, 5.4], [5.7, 7.9]]}],
     "scenario": {...}}   # у синтетики — параметры звонка (кодек, эхо, уход часов, лента)

`segments` — отрезки речи внутри реплики (паузы между ними — не речь); нет поля — вся реплика речь.
`text: null` — текст неизвестен, реплика не входит в cpWER (но входит в DER и имена).

Ручная разметка постановочного звонка — TSV (`reference.tsv`, см. docs/bench-meetings.md):
`start  end  role  name  text`, время в секундах или `мм:сс.с`, `role` — `owner` или `remote`.
"""
from __future__ import annotations

import csv
import json
from pathlib import Path
from typing import Any

from . import REFERENCE_SCHEMA, scenario

FILE = "reference.json"
TSV = "reference.tsv"


def from_plan(plan: scenario.Plan, *, seed: int | str, voices: dict[str, str]) -> dict[str, Any]:
    names = {p.pid: p.name for p in plan.people}
    turns = []
    for turn in plan.turns:
        spans: list[list[float]] = []
        for p in sorted(turn.placements, key=lambda p: p.start):
            spans.append([round(p.start, 3), round(p.end, 3)])
        turns.append({"speaker": turn.speaker, "name": names[turn.speaker], "start": round(turn.start, 3),
                      "end": round(turn.end, 3), "text": turn.text, "kind": turn.kind, "segments": spans,
                      "clips": [p.clip for p in turn.placements]})
    return {
        "schema": REFERENCE_SCHEMA, "version": 1, "meeting": plan.spec.meeting_id, "origin": "synthetic",
        "seed": seed,
        "speakers": [{"id": p.pid, "name": p.name, "ribbon_name": p.ribbon_name, "role": p.role,
                      "voice": voices.get(p.pid, p.voice)} for p in plan.people],
        "turns": turns,
        "scenario": {"participants": plan.spec.participants, "minutes": plan.spec.minutes,
                     "echo": plan.spec.echo, "ribbon": plan.spec.ribbon, "app": plan.spec.app,
                     "codec_kbps": plan.spec.codec_kbps, "agc_db": plan.spec.agc_db,
                     "drift_s_per_hour": plan.spec.drift_s_per_hour, "mic_offset_s": plan.spec.mic_offset_s,
                     "echo_delay_ms": plan.spec.echo_delay_ms if plan.spec.echo else None,
                     "echo_atten_db": plan.spec.echo_atten_db if plan.spec.echo else None,
                     "calendar_quirk": plan.spec.calendar_quirk, "title": plan.title, "length": plan.length},
    }


def load(folder: Path) -> dict[str, Any]:
    folder = Path(folder)
    path = folder / FILE
    if not path.is_file() and (folder / TSV).is_file():
        return from_tsv(folder / TSV, meeting=folder.name)
    data = json.loads(path.read_text(encoding="utf-8"))
    if data.get("schema") != REFERENCE_SCHEMA:
        raise ValueError(f"{path}: не эталон стенда")
    return data


def parse_time(raw: str) -> float:
    raw = raw.strip().replace(",", ".")
    if ":" in raw:
        total = 0.0
        for part in raw.split(":"):
            total = total * 60 + float(part)
        return total
    return float(raw)


def from_tsv(path: Path, *, meeting: str) -> dict[str, Any]:
    """Ручная разметка → эталон. Пустой текст или «?» — текст неизвестен."""
    turns: list[dict[str, Any]] = []
    speakers: dict[str, dict[str, Any]] = {}
    with Path(path).open(encoding="utf-8", newline="") as handle:
        rows = [row for row in csv.reader(handle, delimiter="\t") if row and not row[0].startswith("#")]
    if rows and rows[0][0].strip().lower() == "start":
        rows = rows[1:]
    for number, row in enumerate(rows, start=1):
        if len(row) < 4:
            raise ValueError(f"{path}:{number}: нужно минимум 4 колонки (start, end, role, name)")
        start, end = parse_time(row[0]), parse_time(row[1])
        role, name = row[2].strip(), " ".join(row[3].split())
        if role not in ("owner", "remote") or not name or end <= start:
            raise ValueError(f"{path}:{number}: неверная строка")
        text = row[4].strip() if len(row) > 4 else ""
        key = "owner" if role == "owner" else name.casefold()
        if key not in speakers:
            sid = "owner" if role == "owner" else f"r{sum(1 for s in speakers.values() if s['role'] == 'remote') + 1}"
            speakers[key] = {"id": sid, "name": name, "role": role}
        turns.append({"speaker": speakers[key]["id"], "name": speakers[key]["name"], "start": start, "end": end,
                      "text": None if text in ("", "?") else text,
                      "kind": "short" if end - start < 2.0 else "long"})
    turns.sort(key=lambda t: t["start"])
    return {"schema": REFERENCE_SCHEMA, "version": 1, "meeting": meeting, "origin": "staged",
            "speakers": list(speakers.values()), "turns": turns, "scenario": {}}


def write(folder: Path, data: dict[str, Any]) -> None:
    (Path(folder) / FILE).write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")


def rttm(data: dict[str, Any]) -> str:
    """Тот же эталон в RTTM — для сторонних инструментов (pyannote.metrics, dscore)."""
    lines = []
    for turn in data["turns"]:
        for start, end in turn.get("segments") or [[turn["start"], turn["end"]]]:
            lines.append(f"SPEAKER {data['meeting']} 1 {start:.3f} {end - start:.3f} <NA> <NA> {turn['speaker']} <NA> <NA>")
    return "\n".join(lines) + "\n"
