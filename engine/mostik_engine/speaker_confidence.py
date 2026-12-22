"""Уверенность меток говорящих (M15): какие реплики отдать человеку на проверку.

Диаризация transcriber (Sortformer или FluidAudio) уверенности по репликам не
отдаёт: в `speakers.json` есть только отрезки `{start, end, speakers}`. Поэтому
уверенность считаем сами — по тому, насколько отрезки диаризации покрывают
реплику и насколько назначенный говорящий опережает ближайшего соперника.

Для реплики длиной `d` секунд:

- `ov_A` — сколько секунд реплики покрыто отрезками назначенных говорящих
  (у реплики «Собеседник 1 + Собеседник 2» — объединение обоих);
- `ov_B` — то же для самого заметного *другого* говорящего;
- `share = min(1, ov_A / d)` — доля окна за назначенным;
- `margin = max(0, (ov_A − ov_B) / (ov_A + ov_B))` — зазор до второго, 0 если
  оба нуля;
- `confidence = 0,5 · share + 0,5 · margin`, округление до сотых.

Реплика целиком под одним голосом — 1,0. Наполовину в тишине без соперника —
0,75. Поровну с другим голосом — около 0,2. Реплика, которую transcriber
приписал «ближайшему» говорящему, потому что диаризация её не покрыла, — 0.
Если на всей дорожке диаризация нашла один голос, путать не с кем — 1,0.

Ниже `REVIEW_BELOW` (0,6) — на проверку: `review: true` и альтернативы —
другие говорящие с долей окна, а если в окне никого нет — соседи по времени.
Дорожка микрофона («Я») не оценивается: это всегда владелец.

ASR-2: формула выше смотрит на те же отрезки диаризации, по которым нарезаны окна распознавания,
поэтому почти всегда даёт 1,0 — и ровно 1,0, когда диаризация слила два голоса в одну метку.
Если есть векторы голосов основного прогона (`voice_evidence`), добавляются два независимых
от отрезков сигнала:

- **голос реплики**: вектор реплики (окна FluidAudio, пересекающие её) сравнивается с центром
  своей метки и ближайшей чужой; `voice = 0,5 + (cos_свой − cos_чужой) / (2 · VOICE_SCALE)`,
  в пределах 0…1. Итог — меньшее из двух оценок;
- **два голоса в метке**: векторы окон метки делятся на две группы; если группы далеки друг от
  друга (косинус центров ниже `SPLIT_COS`) и меньшая не мала, реплики, чей голос ближе к меньшей
  группе, идут на проверку с причиной `two_voices`, даже если метка на дорожке одна.

Причина проверки — в `review_reason`: `coverage` (отрезки), `voice` (голос ближе к чужой метке),
`two_voices`, `timeline` (лента окна звонка, `speaker_timeline.correct_turns`). Пороги сверены на
стенде встреч (docs/bench-meetings.md, «ASR-2»).
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any, Callable, Iterable

REVIEW_BELOW = 0.6
MAX_ALTERNATIVES = 3
SEPARATOR = " + "
# ASR-2 (см. докстринг). Зазор косинусов «свой − чужой», при котором голос реплики даёт 1,0.
VOICE_SCALE = 0.4
# Две группы окон одной метки — разные голоса, если косинус их центров ниже, а меньшая группа не меньше
# доли окон метки и не меньше стольких окон.
SPLIT_COS = 0.65
SPLIT_MIN_SHARE = 0.15
SPLIT_MIN_WINDOWS = 8
# Сколько раз отбросить крошечную группу-выброс и поделить заново.
SPLIT_ROUNDS = 3
# Реплика — из меньшей группы, если её голос ближе к ней хотя бы на столько.
SPLIT_LEAN = 0.05
# Голос реплики считается по окнам, если они покрывают хотя бы столько секунд.
VOICE_MIN_SECONDS = 0.5
USE_VOICE = True
USE_SPLIT = True


def load_diarization(output: Path) -> list[dict[str, Any]] | None:
    """Отрезки диаризации из `speakers.json` прогона transcriber; None — диаризации не было."""
    path = Path(output) / "speakers.json"
    if not path.is_file():
        return None
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    turns = []
    for item in payload.get("turns") or []:
        try:
            start, end = float(item["start"]), float(item["end"])
        except (KeyError, TypeError, ValueError):
            continue
        speakers = [str(s) for s in item.get("speakers") or []]
        if end > start and speakers:
            turns.append({"start": start, "end": end, "speakers": speakers})
    return turns


def _overlap(a_start: float, a_end: float, b_start: float, b_end: float) -> float:
    return max(0.0, min(a_end, b_end) - max(a_start, b_start))


def coverage(start: float, end: float, diarization: Iterable[dict[str, Any]]) -> dict[str, float]:
    """Секунды окна `[start, end]` под каждым говорящим диаризации."""
    result: dict[str, float] = {}
    for turn in diarization:
        seconds = _overlap(start, end, turn["start"], turn["end"])
        if seconds <= 0:
            continue
        for speaker in turn["speakers"]:
            result[speaker] = result.get(speaker, 0.0) + seconds
    return result


def _union_overlap(start: float, end: float, diarization: Iterable[dict[str, Any]], speakers: set[str]) -> float:
    """Секунды окна, где говорит хоть кто-то из `speakers` (перекрытия не считаем дважды)."""
    spans = sorted(
        (max(start, turn["start"]), min(end, turn["end"]))
        for turn in diarization
        if speakers.intersection(turn["speakers"]) and _overlap(start, end, turn["start"], turn["end"]) > 0
    )
    total, cursor = 0.0, start
    for left, right in spans:
        left = max(left, cursor)
        if right > left:
            total += right - left
            cursor = right
    return total


def score(start: float, end: float, assigned: set[str], diarization: list[dict[str, Any]]) -> tuple[float, dict[str, float]]:
    """Уверенность по формуле модуля и секунды окна у остальных говорящих."""
    duration = max(end - start, 0.01)
    others = {k: v for k, v in coverage(start, end, diarization).items() if k not in assigned}
    ov_a = _union_overlap(start, end, diarization, assigned)
    ov_b = max(others.values(), default=0.0)
    share = min(1.0, ov_a / duration)
    margin = max(0.0, (ov_a - ov_b) / (ov_a + ov_b)) if ov_a + ov_b > 0 else 0.0
    return round(0.5 * share + 0.5 * margin, 2), others


def _neighbours(start: float, end: float, diarization: list[dict[str, Any]], assigned: set[str]) -> list[str]:
    """Говорящие ближайших отрезков до и после окна — альтернатива, когда в окне никого нет."""
    before = [t for t in diarization if t["end"] <= start]
    after = [t for t in diarization if t["start"] >= end]
    found: list[tuple[float, str]] = []
    if before:
        turn = max(before, key=lambda t: t["end"])
        found += [(start - turn["end"], s) for s in turn["speakers"]]
    if after:
        turn = min(after, key=lambda t: t["start"])
        found += [(turn["start"] - end, s) for s in turn["speakers"]]
    result: list[str] = []
    for _, speaker in sorted(found):
        if speaker not in assigned and speaker not in result:
            result.append(speaker)
    return result


def voice_confidence(cos_own: float, cos_other: float | None) -> float | None:
    """Голос реплики: 0,5 при равенстве своей и чужой метки, 1,0 при зазоре `VOICE_SCALE` и больше."""
    if cos_other is None:
        return None
    return round(max(0.0, min(1.0, 0.5 + (cos_own - cos_other) / (2 * VOICE_SCALE))), 2)


def split_labels(evidence: Any, labels: Iterable[str]) -> dict[str, tuple[list[float], list[float]]]:
    """Метки, где окна делятся на две далёкие группы: `{метка: (центр большей, центр меньшей)}`."""
    from . import voice_evidence

    result = {}
    for label in labels:
        windows = evidence.windows_for_label(label)
        if len(windows) < SPLIT_MIN_WINDOWS:
            continue
        vectors = [w.vector for w in windows]
        found = None
        for _ in range(SPLIT_ROUNDS):
            found = voice_evidence.two_means(vectors)
            if found is None:
                break
            groups = found[2]
            minority = min(sum(groups), len(groups) - sum(groups))
            if minority >= max(2, SPLIT_MIN_SHARE * len(windows)) or len(vectors) - minority < SPLIT_MIN_WINDOWS:
                break
            # Меньшая группа — несколько выбросов (окно на стыке, кашель): без них делим ещё раз.
            small = 1 if sum(groups) <= len(groups) - sum(groups) else 0
            vectors = [v for v, g in zip(vectors, groups) if g != small]
            found = None
        if found is None:
            continue
        first, second, groups = found
        minority = min(sum(groups), len(groups) - sum(groups))
        if minority < max(2, SPLIT_MIN_SHARE * len(windows)) or voice_evidence.cosine(first, second) >= SPLIT_COS:
            continue
        major, minor = (first, second) if len(groups) - sum(groups) >= sum(groups) else (second, first)
        result[label] = (major, minor)
    return result


def _voice_signals(turns: list[dict[str, Any]], diarization: list[dict[str, Any]], raw_by_label: dict[str, str],
                   evidence: Any, track: str) -> dict[int, tuple[float | None, str | None, bool]]:
    """По номеру реплики: (оценка голоса, ближайшая чужая метка, голос из меньшей группы метки)."""
    from . import voice_evidence

    evidence.bind(diarization)
    centroids = evidence.label_centroids(diarization)
    split = split_labels(evidence, centroids) if USE_SPLIT else {}
    result: dict[int, tuple[float | None, str | None, bool]] = {}
    for index, turn in enumerate(turns):
        if turn.get("source") != track:
            continue
        label = str(turn.get("label") or turn.get("speaker") or "")
        assigned = {raw_by_label[part] for part in label.split(SEPARATOR) if part in raw_by_label}
        if not assigned:
            continue
        vector, seconds = evidence.vector_for(float(turn["start"]), float(turn["end"]))
        if vector is None or seconds < min(VOICE_MIN_SECONDS, float(turn["end"]) - float(turn["start"])):
            continue
        own = [voice_evidence.cosine(vector, centroids[raw]) for raw in assigned if raw in centroids]
        others = sorted(((voice_evidence.cosine(vector, c), raw) for raw, c in centroids.items() if raw not in assigned),
                        reverse=True)
        voice = voice_confidence(max(own), others[0][0] if others else None) if own and USE_VOICE else None
        minority = any(raw in split and voice_evidence.cosine(vector, split[raw][1])
                       >= voice_evidence.cosine(vector, split[raw][0]) + SPLIT_LEAN for raw in assigned)
        result[index] = (voice, others[0][1] if others else None, minority)
    return result


def voice_lean(evidence: Any, diarization: list[dict[str, Any]] | None,
               labels: dict[str, str]) -> Callable[[float, float, str, str], float | None] | None:
    """ASR-7: сверка переноса реплики по ленте с голосом.

    Возвращает функцию `(start, end, своя метка, другая метка) → cos(голос, другая) − cos(голос, своя)`
    по векторам основного прогона; метки — «Собеседник N» (`labels` — `{сырой id: метка}`). Голоса
    реплики не хватило или у метки нет центра — None. Нет векторов или диаризации — сама функция None.
    """
    if evidence is None or not diarization:
        return None
    from . import voice_evidence

    evidence.bind(diarization)
    centroids = {labels[raw]: vector for raw, vector in evidence.label_centroids(diarization).items() if raw in labels}

    def lean(start: float, end: float, current: str, target: str) -> float | None:
        if current not in centroids or target not in centroids:
            return None
        vector, seconds = evidence.vector_for(start, end)
        if vector is None or seconds < min(VOICE_MIN_SECONDS, end - start):
            return None
        return voice_evidence.cosine(vector, centroids[target]) - voice_evidence.cosine(vector, centroids[current])

    return lean


def annotate(
    turns: list[dict[str, Any]],
    diarization: list[dict[str, Any]] | None,
    labels: dict[str, str],
    *, track: str = "system",
    evidence: Any = None,
) -> int:
    """Проставить `speaker_confidence`, `review`, `speaker_alternatives` репликам системной дорожки.

    `labels` — `{сырой id диаризации: «Собеседник N»}` из `meeting.speaker_labels`;
    у реплики должна быть исходная метка в `label`. Меняет `turns` на месте и
    возвращает число реплик на проверку. Без диаризации ничего не делает.
    """
    if not diarization:
        return 0
    raw_by_label = {label: raw for raw, label in labels.items()}
    voices = {speaker for turn in diarization for speaker in turn["speakers"]}
    signals = _voice_signals(turns, diarization, raw_by_label, evidence, track) if evidence is not None else {}
    flagged = 0
    for index, turn in enumerate(turns):
        if turn.get("source") != track:
            continue
        label = str(turn.get("label") or turn.get("speaker") or "")
        assigned = {raw_by_label[part] for part in label.split(SEPARATOR) if part in raw_by_label}
        voice, rival, minority = signals.get(index, (None, None, False))
        reason = "coverage"
        if len(voices) <= 1 and assigned:
            confidence, others = 1.0, {}
        elif not assigned:
            # Сегмент без метки диаризации: сравнивать не с чем, сразу на проверку.
            confidence, others = 0.0, coverage(turn["start"], turn["end"], diarization)
        else:
            confidence, others = score(turn["start"], turn["end"], assigned, diarization)
        if voice is not None and voice < confidence:
            confidence, reason = voice, "voice"
            if rival is not None and rival not in others:
                others = {**others, rival: 0.0}
        if minority:
            confidence, reason = min(confidence, round(REVIEW_BELOW - 0.01, 2)), "two_voices"
        turn["speaker_confidence"] = confidence
        if confidence >= REVIEW_BELOW:
            continue
        flagged += 1
        turn["review"] = True
        turn["review_reason"] = reason
        duration = max(turn["end"] - turn["start"], 0.01)
        ranked = [raw for raw, _ in sorted(others.items(), key=lambda kv: (-kv[1], kv[0]))]
        if reason == "voice" and rival in ranked:
            ranked = [rival, *(raw for raw in ranked if raw != rival)]  # голос ближе всего к ней
        if not ranked:
            ranked = _neighbours(turn["start"], turn["end"], diarization, assigned)
        alternatives = []
        for raw in ranked:
            name = labels.get(raw)
            if name and name != label:
                alternatives.append({"label": name, "share": round(min(1.0, others.get(raw, 0.0) / duration), 2)})
            if len(alternatives) == MAX_ALTERNATIVES:
                break
        turn["speaker_alternatives"] = alternatives
    return flagged
