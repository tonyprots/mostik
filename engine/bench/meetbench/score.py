"""Метрики стенда встреч. Своя реализация, без pyannote.metrics (в venv движка его нет).

DER — по кадрам 10 мс, как md-eval: на каждом кадре `miss = max(0, Nref − Nhyp)`,
`fa = max(0, Nhyp − Nref)`, `confusion = min(Nref, Nhyp) − Ncorrect`; соответствие меток гипотезы
говорящим эталона — один к одному, венгерским алгоритмом по наибольшему общему времени.
Воротник (collar) 0,25 с вокруг каждой границы речи эталона не считается. Наложения речи
считаются (не исключаются). DER = (miss + fa + confusion) / общее время речи эталона.

cpWER — concatenated minimum-permutation WER (CHiME-6): слова каждого говорящего склеиваются по
времени, говорящие гипотезы сопоставляются эталонным перестановкой с наименьшим числом ошибок
(венгерский алгоритм по матрице расстояний Левенштейна; лишние говорящие — против пустой
строки). Знаменатель — число слов эталона. Рядом — обычный WER без говорящих.

Нормализация текста: нижний регистр, ё → е, дефис → пробел, без пунктуации.
"""
from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

import numpy as np
from scipy.optimize import linear_sum_assignment

STEP = 0.01
COLLAR = 0.25
ME = "Я"
_GENERIC = re.compile(r"^(Собеседник \d+|Участники|Interlocutor \d+|Participants)$")
ONE_SPEAKER_SHARE = 0.9
SHORT_BUCKETS = ("lt1", "lt2", "backchannel")
SHORT_COVER = 0.3  # доля кадров короткой реплики: «найдена» и «верный говорящий среди меток»

Spans = Sequence[tuple[float, float]]


# --- DER -------------------------------------------------------------------------------------


def _frames(spans: Spans, n: int) -> np.ndarray:
    out = np.zeros(n, dtype=bool)
    for start, end in spans:
        a, b = max(0, int(round(start / STEP))), min(n, int(round(end / STEP)))
        if b > a:
            out[a:b] = True
    return out


def _merge(spans: Iterable[tuple[float, float]]) -> list[tuple[float, float]]:
    out: list[list[float]] = []
    for start, end in sorted(spans):
        if out and start <= out[-1][1]:
            out[-1][1] = max(out[-1][1], end)
        else:
            out.append([start, end])
    return [(a, b) for a, b in out]


@dataclass
class DER:
    miss: float
    false_alarm: float
    confusion: float
    total: float
    mapping: dict[str, str] = field(default_factory=dict)  # метка гипотезы → говорящий эталона

    @property
    def der(self) -> float | None:
        return (self.miss + self.false_alarm + self.confusion) / self.total if self.total else None

    def to_dict(self) -> dict[str, Any]:
        return {"der": _r(self.der), "miss": round(self.miss, 2), "false_alarm": round(self.false_alarm, 2),
                "confusion": round(self.confusion, 2), "total": round(self.total, 2), "mapping": self.mapping}


def der(reference: Mapping[str, Spans], hypothesis: Mapping[str, Spans], *, collar: float = COLLAR) -> DER:
    """DER эталона `{говорящий: [(start, end)]}` против гипотезы того же вида."""
    ref = {k: _merge(v) for k, v in reference.items() if v}
    hyp = {k: _merge(v) for k, v in hypothesis.items() if v}
    end = max([b for spans in (*ref.values(), *hyp.values()) for _, b in spans] or [0.0])
    n = int(np.ceil(end / STEP)) + 1
    ref_ids, hyp_ids = sorted(ref), sorted(hyp)
    R = np.array([_frames(ref[k], n) for k in ref_ids], dtype=bool).reshape(len(ref_ids), n)
    H = np.array([_frames(hyp[k], n) for k in hyp_ids], dtype=bool).reshape(len(hyp_ids), n)
    scored = np.ones(n, dtype=bool)
    if collar > 0:
        width = int(round(collar / STEP))
        for spans in ref.values():
            for start, stop in spans:
                for edge in (start, stop):
                    c = int(round(edge / STEP))
                    scored[max(0, c - width):min(n, c + width)] = False
    R &= scored
    H &= scored
    mapping: dict[str, str] = {}
    correct = np.zeros(n, dtype=np.int32)
    if ref_ids and hyp_ids:
        overlap = (R[:, None, :] & H[None, :, :]).sum(axis=2) if n * len(ref_ids) * len(hyp_ids) < 5e8 else \
            np.array([[int((R[i] & H[j]).sum()) for j in range(len(hyp_ids))] for i in range(len(ref_ids))])
        rows, cols = linear_sum_assignment(-overlap)
        for i, j in zip(rows, cols):
            if overlap[i, j] > 0:
                mapping[hyp_ids[j]] = ref_ids[i]
                correct += (R[i] & H[j]).astype(np.int32)
    nref = R.sum(axis=0) if ref_ids else np.zeros(n, dtype=np.int64)
    nhyp = H.sum(axis=0) if hyp_ids else np.zeros(n, dtype=np.int64)
    miss = np.maximum(0, nref - nhyp).sum() * STEP
    fa = np.maximum(0, nhyp - nref).sum() * STEP
    conf = (np.minimum(nref, nhyp) - correct).sum() * STEP
    return DER(float(miss), float(fa), float(conf), float(nref.sum() * STEP), mapping)


# --- WER и cpWER -----------------------------------------------------------------------------


def words(text: str | None) -> list[str]:
    if not text:
        return []
    text = text.lower().replace("ё", "е").replace("-", " ")
    return re.findall(r"[\w]+", text)


def edit_distance(a: Sequence[str], b: Sequence[str]) -> int:
    if not a:
        return len(b)
    if not b:
        return len(a)
    previous = list(range(len(b) + 1))
    for i, x in enumerate(a, start=1):
        current = [i] + [0] * len(b)
        for j, y in enumerate(b, start=1):
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x != y))
        previous = current
    return previous[-1]


def cpwer(reference: Mapping[str, str], hypothesis: Mapping[str, str]) -> dict[str, Any]:
    """`{говорящий: текст}` эталона и гипотезы → ошибки, слова, cpWER и пары говорящих."""
    ref = {k: words(v) for k, v in reference.items()}
    hyp = {k: words(v) for k, v in hypothesis.items()}
    ref_ids, hyp_ids = sorted(ref), sorted(hyp)
    size = max(len(ref_ids), len(hyp_ids))
    cost = np.zeros((size, size), dtype=np.int64)
    for i in range(size):
        for j in range(size):
            r = ref[ref_ids[i]] if i < len(ref_ids) else []
            h = hyp[hyp_ids[j]] if j < len(hyp_ids) else []
            cost[i, j] = edit_distance(r, h)
    rows, cols = linear_sum_assignment(cost) if size else ([], [])
    errors = int(sum(cost[i, j] for i, j in zip(rows, cols)))
    total = sum(len(v) for v in ref.values())
    pairs = {hyp_ids[j]: ref_ids[i] for i, j in zip(rows, cols) if i < len(ref_ids) and j < len(hyp_ids)}
    return {"errors": errors, "words": total, "cpwer": _r(errors / total) if total else None, "pairs": pairs}


def wer(reference: str, hypothesis: str) -> dict[str, Any]:
    r, h = words(reference), words(hypothesis)
    errors = edit_distance(r, h)
    return {"errors": errors, "words": len(r), "wer": _r(errors / len(r)) if r else None}


# --- разбор гипотезы движка ------------------------------------------------------------------


def turn_speakers(turn: Mapping[str, Any]) -> list[str]:
    return [part.strip() for part in str(turn.get("speaker") or "").split(" + ") if part.strip()]


def is_name(speaker: str) -> bool:
    return speaker != ME and not _GENERIC.match(speaker)


def same_name(hyp: str, ref: str) -> bool:
    if " ".join(hyp.split()).casefold() == " ".join(ref.split()).casefold():
        return True
    try:
        from mostik_engine.speaker_timeline import same_person
    except Exception:  # noqa: BLE001
        return False
    return same_person(hyp, ref)


def load_hypothesis(run_dir: Path) -> dict[str, Any]:
    """Из папки прогона: transcript.json и сырые отрезки диаризации системной дорожки."""
    run_dir = Path(run_dir)
    transcript = json.loads((run_dir / "transcript.json").read_text(encoding="utf-8"))
    diar_path = run_dir / "system-transcript" / "speakers.json"
    diarization = None
    if diar_path.is_file():
        diarization = [t for t in json.loads(diar_path.read_text(encoding="utf-8")).get("turns") or []]
    return {"transcript": transcript, "diarization": diarization}


# --- одна встреча ----------------------------------------------------------------------------


def _ref_spans(turn: Mapping[str, Any]) -> list[tuple[float, float]]:
    return [(float(a), float(b)) for a, b in (turn.get("segments") or [[turn["start"], turn["end"]]])]


def score_meeting(reference: Mapping[str, Any], hypothesis: Mapping[str, Any], *, collar: float = COLLAR) -> dict[str, Any]:
    transcript = hypothesis["transcript"]
    turns = transcript.get("turns") or []
    speakers = {s["id"]: s for s in reference["speakers"]}
    owner_id = next((s["id"] for s in reference["speakers"] if s["role"] == "owner"), None)
    remote_ids = [s["id"] for s in reference["speakers"] if s["role"] == "remote"]
    ref_spans: dict[str, list[tuple[float, float]]] = {}
    for turn in reference["turns"]:
        ref_spans.setdefault(turn["speaker"], []).extend(_ref_spans(turn))

    # Слитная шкала: все говорящие, гипотеза — видимые имена реплик расшифровки.
    hyp_spans: dict[str, list[tuple[float, float]]] = {}
    for turn in turns:
        for who in turn_speakers(turn):
            hyp_spans.setdefault(who, []).append((float(turn["start"]), float(turn["end"])))
    merged = der(ref_spans, hyp_spans, collar=collar)

    # Системная дорожка: собеседники против сырых меток диаризации (или меток реплик).
    remote_ref = {k: v for k, v in ref_spans.items() if k in remote_ids}
    if hypothesis.get("diarization") is not None:
        diar: dict[str, list[tuple[float, float]]] = {}
        for item in hypothesis["diarization"]:
            for who in item.get("speakers") or []:
                diar.setdefault(str(who), []).append((float(item["start"]), float(item["end"])))
        diar_source = "speakers.json"
    else:
        diar = {}
        for turn in turns:
            if turn.get("source") == "system":
                diar.setdefault(str(turn.get("label") or turn.get("speaker")), []).append(
                    (float(turn["start"]), float(turn["end"])))
        diar_source = "turns"
    system = der(remote_ref, diar, collar=collar)

    # Тексты для cpWER: эталон — по говорящим, гипотеза — по видимым именам.
    ref_text: dict[str, list[str]] = {}
    for turn in sorted(reference["turns"], key=lambda t: t["start"]):
        if turn.get("text"):
            ref_text.setdefault(turn["speaker"], []).append(turn["text"])
    hyp_text: dict[str, list[str]] = {}
    for turn in sorted(turns, key=lambda t: float(t["start"])):
        hyp_text.setdefault(str(turn.get("speaker") or ""), []).append(str(turn.get("text") or ""))
    cp = cpwer({k: " ".join(v) for k, v in ref_text.items()}, {k: " ".join(v) for k, v in hyp_text.items()})
    # WER по дорожкам: моя речь против реплик микрофона, собеседники — против системной дорожки.
    # Ошибки распознавания отдельно от ошибок «кто сказал».
    def _join(items: Iterable[Mapping[str, Any]]) -> str:
        return " ".join(str(t.get("text") or "") for t in sorted(items, key=lambda t: float(t["start"])))

    own_ref = _join(t for t in reference["turns"] if t["speaker"] == owner_id and t.get("text"))
    rem_ref = _join(t for t in reference["turns"] if t["speaker"] != owner_id and t.get("text"))
    own_hyp = _join(t for t in turns if t.get("source") == "mic")
    rem_hyp = _join(t for t in turns if t.get("source") != "mic")
    w_own, w_rem = wer(own_ref, own_hyp), wer(rem_ref, rem_hyp)
    plain = {"errors": w_own["errors"] + w_rem["errors"], "words": w_own["words"] + w_rem["words"]}
    plain["wer"] = _r(plain["errors"] / plain["words"]) if plain["words"] else None
    plain["owner"], plain["remote"] = w_own["wer"], w_rem["wer"]
    plain["owner_errors"], plain["owner_words"] = w_own["errors"], w_own["words"]
    plain["remote_errors"], plain["remote_words"] = w_rem["errors"], w_rem["words"]

    # Покадровая разметка для имён, коротких реплик и эха (без воротника).
    end = max([b for spans in (*ref_spans.values(), *hyp_spans.values()) for _, b in spans] or [0.0])
    n = int(np.ceil(end / STEP)) + 1
    ref_frames = {k: _frames(_merge(v), n) for k, v in ref_spans.items()}
    hyp_frames = {k: _frames(_merge(v), n) for k, v in hyp_spans.items()}
    owner_f = ref_frames.get(owner_id, np.zeros(n, dtype=bool))
    me_f = hyp_frames.get(ME, np.zeros(n, dtype=bool))

    # Имена: доля речи собеседника (один говорит, не я), подписанная его именем.
    sources = transcript.get("speaker_name_sources") or {}
    label_of: dict[str, str] = {}
    for turn in turns:
        if turn.get("source") == "system" and turn.get("label"):
            label_of.setdefault(str(turn.get("speaker")), str(turn["label"]))
    names_total = names_correct = names_named = 0.0
    by_source: dict[str, dict[str, float]] = {}
    count = sum(ref_frames.get(k, np.zeros(n, dtype=bool)).astype(np.int8) for k in speakers)
    for rid in remote_ids:
        solo = ref_frames.get(rid, np.zeros(n, dtype=bool)) & (count == 1)
        seconds = float(solo.sum() * STEP)
        if not seconds:
            continue
        names_total += seconds
        for hyp_name, frames in hyp_frames.items():
            if not is_name(hyp_name):
                continue
            shared = float((solo & frames).sum() * STEP)
            if not shared:
                continue
            names_named += shared
            ok = same_name(hyp_name, speakers[rid]["name"])
            if ok:
                names_correct += shared
            label = label_of.get(hyp_name, hyp_name)
            src = sources.get(label) or "unknown"
            bucket = by_source.setdefault(src, {"seconds": 0.0, "correct": 0.0})
            bucket["seconds"] += shared
            bucket["correct"] += shared if ok else 0.0
    owner_solo = owner_f & (count == 1)
    owner_total = float(owner_solo.sum() * STEP)
    owner_ok = float((owner_solo & me_f).sum() * STEP)

    # Эхо по словам: слова реплики «Я», которые есть в речи собеседников рядом по времени (±2 с)
    # и которых нет в моей речи там же, — это звук собеседника, расшифрованный как мой.
    # Время реплик расшифровки грубое (склейка через паузы до 2 с), слова — нет.
    leaked = 0
    echo_turns = 0
    remote_words = 0
    for turn in reference["turns"]:
        if turn["speaker"] != owner_id:
            remote_words += len(words(turn.get("text")))
    for turn in turns:
        if ME not in turn_speakers(turn):
            continue
        a, b = float(turn["start"]) - 2.0, float(turn["end"]) + 2.0
        near = [t for t in reference["turns"] if t["end"] >= a and t["start"] <= b and t.get("text")]
        mine = {w for t in near if t["speaker"] == owner_id for w in words(t["text"])}
        theirs = {w for t in near if t["speaker"] != owner_id for w in words(t["text"])}
        said = words(turn.get("text"))
        hits = sum(1 for w in said if w in theirs and w not in mine and len(w) > 2)
        leaked += hits
        if said and hits / len(said) >= 0.5:
            echo_turns += 1

    # Короткие реплики: есть ли среди меток гипотезы на кадрах реплики верный говорящий
    # (соответствие — из слитного DER). Голосование большинством не годится: поддакивание
    # лежит поверх чужой длинной реплики, и та перевешивает даже при идеальной гипотезе.
    # Поддакивания поверх чужой речи — отдельной строкой.
    to_ref = dict(merged.mapping)
    to_ref[ME] = owner_id or ME
    short = {b: {"count": 0, "correct": 0, "found": 0} for b in SHORT_BUCKETS}
    for turn in reference["turns"]:
        spans = _ref_spans(turn)
        speech = sum(b - a for a, b in spans)
        backchannel = turn.get("kind") == "backchannel"
        if speech >= 2.0 and not backchannel:
            continue
        mask = _frames(spans, n)
        frames_total = int(mask.sum()) or 1
        covered_any = np.zeros(n, dtype=bool)
        right = 0
        for hyp_name, frames in hyp_frames.items():
            hit = mask & frames
            if not hit.any():
                continue
            covered_any |= hit
            if to_ref.get(hyp_name, f"?{hyp_name}") == turn["speaker"]:
                right = max(right, int(hit.sum()))
        found = int(covered_any.sum()) / frames_total >= SHORT_COVER
        correct = found and right / frames_total >= SHORT_COVER
        for bucket, hit_bucket in (("lt1", speech < 1.0), ("lt2", speech < 2.0), ("backchannel", backchannel)):
            if hit_bucket:
                short[bucket]["count"] += 1
                short[bucket]["found"] += int(found)
                short[bucket]["correct"] += int(correct)

    # Очередь на проверку (ASR-2): реплика системной дорожки «неверна», если больше всего её времени
    # говорит другой собеседник эталона, чем тот, кому соответствует её видимое имя (слитный DER).
    # Полнота — доля неверных реплик с `review`, точность — доля верно поднятых среди поднятых.
    review = {"turns": 0, "wrong": 0, "flagged": 0, "flagged_wrong": 0, "wrong_seconds": 0.0,
              "flagged_wrong_seconds": 0.0, "flagged_seconds": 0.0}
    remote_frames = {k: ref_frames[k] for k in remote_ids if k in ref_frames}
    for turn in turns:
        if turn.get("source") != "system":
            continue
        a, b = max(0, int(round(float(turn["start"]) / STEP))), min(n, int(round(float(turn["end"]) / STEP)))
        if b <= a or not remote_frames:
            continue
        heard = {k: int(v[a:b].sum()) for k, v in remote_frames.items()}
        who, frames = max(heard.items(), key=lambda kv: kv[1])
        if not frames:
            continue
        seconds = (b - a) * STEP
        mapped = {to_ref.get(name) for name in turn_speakers(turn)}
        wrong = who not in mapped
        flagged = bool(turn.get("review"))
        review["turns"] += 1
        review["wrong"] += int(wrong)
        review["flagged"] += int(flagged)
        review["flagged_wrong"] += int(wrong and flagged)
        review["wrong_seconds"] += seconds if wrong else 0.0
        review["flagged_seconds"] += seconds if flagged else 0.0
        review["flagged_wrong_seconds"] += seconds if wrong and flagged else 0.0
    review = {k: (round(v, 2) if isinstance(v, float) else v) for k, v in review.items()}

    # «Один собеседник на всех»: эталон — двое и больше, а метка одна на ≥90 % речи системы.
    system_seconds: dict[str, float] = {k: sum(b - a for a, b in _merge(v)) for k, v in diar.items()}
    total_sys = sum(system_seconds.values())
    top_share = max(system_seconds.values()) / total_sys if total_sys else None
    remote_present = [k for k in remote_ids if sum(b - a for a, b in ref_spans.get(k, [])) >= 5.0]
    one_speaker = bool(len(remote_present) >= 2 and top_share is not None and top_share >= ONE_SPEAKER_SHARE)

    return {
        "meeting": reference.get("meeting"),
        "scenario": reference.get("scenario") or {},
        "der_system": {**system.to_dict(), "source": diar_source},
        "der_merged": merged.to_dict(),
        "cpwer": cp,
        "wer": plain,
        "names": {"total": round(names_total, 2), "correct": round(names_correct, 2), "named": round(names_named, 2),
                  "accuracy": _r(names_correct / names_total) if names_total else None,
                  "named_share": _r(names_named / names_total) if names_total else None,
                  "precision": _r(names_correct / names_named) if names_named else None,
                  "by_source": {k: {"seconds": round(v["seconds"], 2), "correct": round(v["correct"], 2)}
                                for k, v in sorted(by_source.items())}},
        "owner": {"total": round(owner_total, 2), "correct": round(owner_ok, 2),
                  "accuracy": _r(owner_ok / owner_total) if owner_total else None},
        "short_turns": short,
        "echo": {"leaked_words": leaked, "remote_words": remote_words,
                 "leak_rate": _r(leaked / remote_words) if remote_words else None, "echo_turns": echo_turns},
        "review": review,
        "speakers": {"reference_remote": len(remote_present), "hypothesis_system": len(diar),
                     "top_label_share": _r(top_share), "one_speaker_for_all": one_speaker},
        "track_sync": transcript.get("track_sync"),
        "echo_dropped": transcript.get("echo_dropped"),
    }


# --- свод по набору встреч ---------------------------------------------------------------------


def aggregate(rows: Sequence[Mapping[str, Any]]) -> dict[str, Any]:
    """Сумма числителей и знаменателей: встречи весят по времени речи и числу слов."""
    def ratio(num: float, den: float) -> float | None:
        return _r(num / den) if den else None

    sums: dict[str, float] = {}

    def add(key: str, value: Any) -> None:
        sums[key] = sums.get(key, 0.0) + float(value or 0.0)

    sources: dict[str, dict[str, float]] = {}
    for row in rows:
        for part in ("der_system", "der_merged"):
            for key in ("miss", "false_alarm", "confusion", "total"):
                add(f"{part}.{key}", row[part][key])
        add("cp.errors", row["cpwer"]["errors"])
        add("cp.words", row["cpwer"]["words"])
        add("wer.errors", row["wer"]["errors"])
        add("wer.words", row["wer"]["words"])
        for side in ("owner", "remote"):
            add(f"wer.{side}.errors", row["wer"].get(f"{side}_errors"))
            add(f"wer.{side}.words", row["wer"].get(f"{side}_words"))
        for key in ("total", "correct", "named"):
            add(f"names.{key}", row["names"][key])
        for src, value in row["names"]["by_source"].items():
            bucket = sources.setdefault(src, {"seconds": 0.0, "correct": 0.0})
            bucket["seconds"] += value["seconds"]
            bucket["correct"] += value["correct"]
        add("owner.total", row["owner"]["total"])
        add("owner.correct", row["owner"]["correct"])
        for bucket in SHORT_BUCKETS:
            for key in ("count", "correct", "found"):
                add(f"short.{bucket}.{key}", (row["short_turns"].get(bucket) or {}).get(key))
        add("echo.leak", row["echo"]["leaked_words"])
        add("echo.remote", row["echo"]["remote_words"])
        add("echo.turns", row["echo"]["echo_turns"])
        add("one_speaker", int(row["speakers"]["one_speaker_for_all"]))
        rv = row.get("review") or {}
        for key in ("turns", "wrong", "flagged", "flagged_wrong", "wrong_seconds", "flagged_seconds",
                    "flagged_wrong_seconds"):
            add(f"review.{key}", rv.get(key))
        # Голоса слились (меток меньше, чем собеседников), а очередь пуста — то, чего быть не должно.
        merged_voices = row["speakers"]["hypothesis_system"] < row["speakers"]["reference_remote"]
        add("merged_meetings", int(merged_voices))
        add("merged_silent", int(merged_voices and not rv.get("flagged")))
        add("count_exact", int(row["speakers"]["hypothesis_system"] == row["speakers"]["reference_remote"]))

    def der_of(part: str) -> dict[str, Any]:
        total = sums.get(f"{part}.total", 0.0)
        return {"der": ratio(sum(sums.get(f"{part}.{k}", 0.0) for k in ("miss", "false_alarm", "confusion")), total),
                "miss": ratio(sums.get(f"{part}.miss", 0.0), total),
                "false_alarm": ratio(sums.get(f"{part}.false_alarm", 0.0), total),
                "confusion": ratio(sums.get(f"{part}.confusion", 0.0), total)}

    return {
        "meetings": len(rows),
        "der_system": der_of("der_system"),
        "der_merged": der_of("der_merged"),
        "cpwer": ratio(sums.get("cp.errors", 0), sums.get("cp.words", 0)),
        "wer": ratio(sums.get("wer.errors", 0), sums.get("wer.words", 0)),
        "wer_owner": ratio(sums.get("wer.owner.errors", 0), sums.get("wer.owner.words", 0)),
        "wer_remote": ratio(sums.get("wer.remote.errors", 0), sums.get("wer.remote.words", 0)),
        "names": {"accuracy": ratio(sums.get("names.correct", 0), sums.get("names.total", 0)),
                  "named_share": ratio(sums.get("names.named", 0), sums.get("names.total", 0)),
                  "precision": ratio(sums.get("names.correct", 0), sums.get("names.named", 0)),
                  "by_source": {k: {"seconds": round(v["seconds"], 1), "precision": ratio(v["correct"], v["seconds"]),
                                    "share_of_remote": ratio(v["seconds"], sums.get("names.total", 0))}
                                for k, v in sorted(sources.items())}},
        "owner_accuracy": ratio(sums.get("owner.correct", 0), sums.get("owner.total", 0)),
        "short_turns": {b: {"count": int(sums.get(f"short.{b}.count", 0)),
                            "accuracy": ratio(sums.get(f"short.{b}.correct", 0), sums.get(f"short.{b}.count", 0)),
                            "found": ratio(sums.get(f"short.{b}.found", 0), sums.get(f"short.{b}.count", 0))}
                        for b in SHORT_BUCKETS},
        "echo": {"leak_rate": ratio(sums.get("echo.leak", 0), sums.get("echo.remote", 0)),
                 "echo_turns": int(sums.get("echo.turns", 0))},
        "one_speaker_for_all": int(sums.get("one_speaker", 0)),
        "review": {"turns": int(sums.get("review.turns", 0)), "wrong": int(sums.get("review.wrong", 0)),
                   "flagged": int(sums.get("review.flagged", 0)),
                   "recall": ratio(sums.get("review.flagged_wrong", 0), sums.get("review.wrong", 0)),
                   "precision": ratio(sums.get("review.flagged_wrong", 0), sums.get("review.flagged", 0)),
                   "recall_seconds": ratio(sums.get("review.flagged_wrong_seconds", 0),
                                           sums.get("review.wrong_seconds", 0)),
                   "flagged_share": ratio(sums.get("review.flagged", 0), sums.get("review.turns", 0)),
                   "merged_meetings": int(sums.get("merged_meetings", 0)),
                   "merged_silent": int(sums.get("merged_silent", 0))},
        "speaker_count_exact": ratio(sums.get("count_exact", 0), len(rows)),
    }


def groups(rows: Sequence[Mapping[str, Any]]) -> dict[str, dict[str, Any]]:
    out = {"все": aggregate(rows)}
    by: dict[str, list[Mapping[str, Any]]] = {}
    for row in rows:
        sc = row.get("scenario") or {}
        if sc.get("participants"):
            by.setdefault(f"{sc['participants']} участника" if sc["participants"] < 5 else "5 участников", []).append(row)
        if "echo" in sc:
            by.setdefault("с эхом" if sc["echo"] else "без эха", []).append(row)
        if sc.get("ribbon"):
            by.setdefault(f"лента: {sc['ribbon']}", []).append(row)
    for key in sorted(by):
        out[key] = aggregate(by[key])
    return out


def _r(value: float | None, digits: int = 4) -> float | None:
    return None if value is None else round(float(value), digits)
