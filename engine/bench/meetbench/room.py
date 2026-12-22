"""Очные встречи для замера отпечатка голоса владельца (ASR-5).

В синтетике звонка «Я» на микрофоне — смесь голосов (Common Voice и добивка FLEURS), поэтому
голос владельца на ней не проверить. Очную встречу собираем из уже готовой встречи корпуса:

- микрофон комнаты = её `system.wav` (собеседники звонка, каждый — один голос Common Voice);
- «я» — собеседник с наибольшей речью: его роль в эталоне становится `owner`, речь прежнего
  владельца (её на системной дорожке нет) из эталона убирается;
- «диктовки» для отпечатка — его же записи Common Voice, которых **нет во встрече**, склеенные по
  три с паузой 0,3 с (`enroll-1.wav` …). У голосов тестовой части Common Voice 10–16 записей, и
  встреча обычно берёт все, поэтому записи для отпечатка откладываются: реплики «я», в которых
  звучат только они и которые не накладываются на чужую речь, вырезаются из микрофона (тишина) и
  из эталона (`holdout_plan`). «Я» — собеседник с наибольшей оставшейся речью среди тех, у кого
  удалось отложить `ENROLL_DICTATIONS × CLIPS_PER_DICTATION` записей; таких нет — прежний выбор
  с записями из встречи, это пишется в `room.json` (`enroll_unused_in_meeting`).

В манифесте `capture_mode: room`, дорожки системы нет — движок делит микрофон по голосам, как в
приложении. Звук остаётся в `bench/out/` (gitignore).
"""
from __future__ import annotations

import json
import os
import shutil
from collections import defaultdict
from pathlib import Path
from typing import Callable

import numpy as np

from . import sources

ENROLL_DICTATIONS = 2
CLIPS_PER_DICTATION = 3
GAP_S = 0.3
# Вырезаемая реплика не ближе к чужой речи (с), и «я» остаётся во встрече хотя бы столько секунд.
HOLDOUT_CLEARANCE_S = 0.1
MIN_OWNER_SPEECH_S = 20.0


def _speech(reference: dict, pid: str) -> float:
    return sum(b - a for t in reference["turns"] if t["speaker"] == pid
               for a, b in (t.get("segments") or [[t["start"], t["end"]]]))


def holdout_plan(reference: dict, pid: str, need: int) -> tuple[list[str], list[int]] | None:
    """Какие записи `pid` отложить для отпечатка: (записи, номера вырезаемых реплик эталона) или None.

    Реплику можно вырезать, если она не ближе `HOLDOUT_CLEARANCE_S` к чужой речи. Запись отложена,
    если вырезаны все реплики, где она звучит. Берутся записи с самыми короткими репликами, пока не
    наберётся `need`; во встрече должно остаться не меньше `MIN_OWNER_SPEECH_S` речи «я».
    """
    turns = reference["turns"]
    mine = [i for i, t in enumerate(turns) if t["speaker"] == pid]
    # Речь владельца звонка (`owner`) звучит только на его микрофоне, в `system.wav` её нет.
    others = [t for t in turns if t["speaker"] not in (pid, "owner")]

    def free(turn: dict) -> bool:
        return all(min(turn["end"], o["end"]) - max(turn["start"], o["start"]) < -HOLDOUT_CLEARANCE_S for o in others)

    places: dict[str, set[int]] = defaultdict(set)
    for i in mine:
        for clip in turns[i].get("clips") or []:
            places[clip].add(i)
    cuttable = {i for i in mine if free(turns[i])}
    candidates = sorted((clip for clip, where in places.items() if where <= cuttable),
                        key=lambda clip: (sum(turns[i]["end"] - turns[i]["start"] for i in places[clip]), clip))
    cut: set[int] = set()
    for clip in candidates:
        if len([c for c, where in places.items() if where <= cut]) >= need:
            break
        cut |= places[clip]
    held = sorted(c for c, where in places.items() if where <= cut)
    if len(held) < need:
        return None
    if _speech(reference, pid) - sum(turns[i]["end"] - turns[i]["start"] for i in cut) < MIN_OWNER_SPEECH_S:
        return None
    return held[:need], sorted(cut)


def build(corpus: Path, out: Path, *, cache: Path, min_participants: int = 3,
          log: Callable[[str], None] = print) -> list[Path]:
    cv = sources.load_cv()
    by_tag: dict[str, list[sources.Utterance]] = defaultdict(list)
    for item in cv:
        by_tag[sources.speaker_tag(item.speaker)].append(item)
    folders = []
    for folder in sorted(p for p in Path(corpus).iterdir() if (p / "reference.json").is_file()):
        reference = json.loads((folder / "reference.json").read_text(encoding="utf-8"))
        if (reference.get("scenario") or {}).get("participants", 0) < min_participants:
            continue
        remotes = [s for s in reference["speakers"] if s["role"] == "remote"]
        need = ENROLL_DICTATIONS * CLIPS_PER_DICTATION
        plans = {s["id"]: holdout_plan(reference, s["id"], need) for s in remotes}

        def left(s: dict) -> float:
            cut = plans[s["id"]][1] if plans[s["id"]] else []
            return _speech(reference, s["id"]) - sum(reference["turns"][i]["end"] - reference["turns"][i]["start"]
                                                    for i in cut)

        able = [s for s in remotes if plans[s["id"]]]
        me = max(able, key=left) if able else max(remotes, key=lambda s: _speech(reference, s["id"]))
        plan = plans[me["id"]]
        cut = set(plan[1]) if plan else set()
        original = reference["turns"]
        reference = {**reference, "turns": [t for i, t in enumerate(original) if i not in cut]}
        used = {clip for t in reference["turns"] if t["speaker"] == me["id"] for clip in t.get("clips") or []}
        pool = sorted(u.key for u in by_tag.get(me["voice"], []) if sources.clip_path(cache, u.key).is_file())
        fresh = [key for key in pool if key not in used]
        chosen = (fresh + [key for key in pool if key in used])[:need]
        target = Path(out) / folder.name
        if target.exists():
            shutil.rmtree(target)
        target.mkdir(parents=True)
        if cut:
            audio = sources.read_pcm16(folder / "system.wav").copy()
            for i in cut:
                audio[int(original[i]["start"] * sources.RATE):int(original[i]["end"] * sources.RATE) + 1] = 0.0
            sources.write_pcm16(target / "mic.wav", audio)
        else:
            os.link(folder / "system.wav", target / "mic.wav")
        manifest = json.loads((folder / "manifest.json").read_text(encoding="utf-8"))
        manifest["capture_mode"] = "room"
        manifest["recording"]["segments"] = [{"track": "mic", "file": "mic.wav", "offset_seconds": 0}]
        manifest["audio"]["files"] = ["mic.wav"]
        manifest["attendees"] = [{"name": s["name"], "self": s["id"] == me["id"]}
                                 for s in reference["speakers"] if s["role"] == "remote"]
        (target / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
        speakers = [{**s, "role": "owner" if s["id"] == me["id"] else "remote"}
                    for s in reference["speakers"] if s["role"] == "remote"]
        turns = [t for t in reference["turns"] if t["speaker"] != "owner"]
        room_ref = {**reference, "speakers": speakers, "turns": turns,
                    "scenario": {**reference.get("scenario", {}), "room": True, "ribbon": None}}
        (target / "reference.json").write_text(json.dumps(room_ref, ensure_ascii=False, indent=1), encoding="utf-8")
        for index in range(ENROLL_DICTATIONS):
            keys = chosen[index * CLIPS_PER_DICTATION:(index + 1) * CLIPS_PER_DICTATION]
            if not keys:
                break
            gap = np.zeros(int(GAP_S * sources.RATE), dtype=np.float32)
            parts = []
            for key in keys:
                parts += [sources.read_pcm16(sources.clip_path(cache, key)), gap]
            sources.write_pcm16(target / f"enroll-{index + 1}.wav", np.concatenate(parts))
        (target / "room.json").write_text(json.dumps({
            "owner": me["id"], "voice": me["voice"], "enroll_clips": len(chosen),
            "enroll_unused_in_meeting": len([k for k in chosen if k not in used]),
            "turns_cut": len(cut), "owner_speech_s": round(_speech(reference, me["id"]), 1)},
            ensure_ascii=False), encoding="utf-8")
        log(f"{folder.name}: очная, «я» = {me['id']}, записей для отпечатка {len(chosen)} "
            f"(не из встречи {len([k for k in chosen if k not in used])}), вырезано реплик {len(cut)}")
        folders.append(target)
    return folders
