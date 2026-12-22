"""Сборка корпуса: индекс датасетов → голоса → клипы → план → папки встреч с эталоном."""
from __future__ import annotations

import json
import math
from collections import defaultdict
from pathlib import Path
from typing import Callable

import numpy as np

from . import reference, render, scenario, sources

DEFAULT_SEED = 20261221


def _clip_ref(clip: sources.Clip) -> scenario.ClipRef:
    return scenario.ClipRef(clip.key, round(clip.duration, 3), clip.text, clip.short)


def build(out: Path, *, seed: int | str = DEFAULT_SEED, count: int | None = None, cache: Path | None = None,
          only: set[int] | None = None, log: Callable[[str], None] = print,
          echo_profile: str = "normal") -> list[Path]:
    """Собрать корпус в `out/<id встречи>/`; вернуть папки. Повторная сборка с тем же зерном — те же файлы."""
    if not sources.available():
        raise RuntimeError("нет Common Voice 17 ru или FLEURS ru_ru в кэше Hugging Face")
    cache = cache or out.parent / "clips"
    cv = sources.load_cv()
    fleurs = sources.load_fleurs()
    by_client: dict[str, list[sources.Utterance]] = defaultdict(list)
    for item in cv:
        by_client[item.speaker].append(item)
    # Отбор голосов по индексу (до декодирования): ≥10 записей, хотя бы одна в 1–3 слова.
    eligible = sorted(c for c, items in by_client.items()
                      if len(items) >= 10 and any(u.words <= sources.SHORT_WORDS for u in items))
    genders = {c: by_client[c][0].gender for c in eligible}
    all_specs = scenario.specs(seed, count)
    voices = scenario.assign_voices(all_specs, eligible, genders, seed, {c: len(by_client[c]) for c in eligible})

    # Добивка «Я» из FLEURS: длинные фразы того же пола, без повторов между встречами.
    fleurs_by_gender: dict[str, list[sources.Utterance]] = defaultdict(list)
    for item in sorted(fleurs, key=lambda u: u.key):
        fleurs_by_gender[item.gender].append(item)
    rng = scenario.rng_for(seed, "fleurs")
    for items in fleurs_by_gender.values():
        rng.shuffle(items)
    filler: list[list[sources.Utterance]] = []
    for spec, chosen in zip(all_specs, voices):
        need = math.ceil(spec.minutes * 60 * 0.8 * scenario.OWNER_SHARE.get(spec.participants, 0.3) / 18) + 1
        pool = fleurs_by_gender.get(genders[chosen[0]]) or fleurs_by_gender[""]
        filler.append([pool.pop() for _ in range(min(need, len(pool)))])

    selected = [i for i in range(len(all_specs)) if only is None or i in only]
    wanted = [u for i in selected for c in voices[i] for u in by_client[c]] + [u for i in selected for u in filler[i]]
    log(f"клипов к извлечению: {len(wanted)} (кэш {cache})")
    sources.extract(wanted, cache)

    folders = []
    out.mkdir(parents=True, exist_ok=True)
    for i in selected:
        spec = all_specs[i]
        tags = [sources.speaker_tag(c) for c in voices[i]]
        people = scenario.name_people(spec, tags, {sources.speaker_tag(c): genders[c] for c in voices[i]}, seed)
        clips: dict[str, list[scenario.ClipRef]] = {}
        loaded: dict[str, sources.Clip] = {}
        for person, client in zip(people, voices[i]):
            items = [sources.load_clip(cache, u) for u in by_client[client]]
            if person.role == "owner":
                items += [sources.load_clip(cache, u) for u in filler[i]]
            items = [c for c in items if c is not None]
            loaded.update({c.key: c for c in items})
            clips[person.pid] = [_clip_ref(c) for c in sorted(items, key=lambda c: c.key)]
        plan = scenario.plan(spec, people, clips, seed)
        folder = out / spec.meeting_id
        audio_cache: dict[str, np.ndarray] = {}

        def load(key: str) -> np.ndarray:
            if key not in audio_cache:
                audio_cache[key] = sources.read_pcm16(loaded[key].path)
            return audio_cache[key]

        info = render.render(plan, load, folder, seed, echo_profile=echo_profile)
        voice_names = {p.pid: (p.voice + "+fleurs" if p.role == "owner" else p.voice) for p in people}
        ref = reference.from_plan(plan, seed=seed, voices=voice_names)
        if echo_profile != "normal" and spec.echo:
            ref["scenario"]["echo_profile"] = echo_profile
        reference.write(folder, ref)
        (folder / "reference.rttm").write_text(reference.rttm(reference.load(folder)), encoding="utf-8")
        log(f"{spec.meeting_id}: {spec.participants} участн., {info['system_seconds'] / 60:.1f} мин, "
            f"реплик {len(plan.turns)}, эхо {'да' if spec.echo else 'нет'}, лента {spec.ribbon}")
        folders.append(folder)
    (out / "corpus.json").write_text(json.dumps({
        "seed": seed, "meetings": [s.meeting_id for s in all_specs],
        "built": [f.name for f in folders]}, ensure_ascii=False, indent=2), encoding="utf-8")
    return folders
