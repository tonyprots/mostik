"""«Кто говорит»: векторы основного прогона (ASR-3), независимая уверенность (ASR-2), лента по репликам
(ASR-7), подсказка числа голосов (ASR-1), отпечаток владельца (ASR-5). Только синтетика."""

from __future__ import annotations

import json
import math
import os
import stat
from pathlib import Path

import pytest

from mostik_engine import meeting as m
from mostik_engine import owner_voice as ov
from mostik_engine import speaker_confidence as sc
from mostik_engine import speaker_timeline as st
from mostik_engine import voice_evidence as ve
from mostik_engine import voices as v


def unit(*values: float) -> list[float]:
    norm = math.sqrt(sum(x * x for x in values))
    return [x / norm for x in values]


A, B, C = unit(1, 0, 0, 0), unit(0, 1, 0, 0), unit(0, 0, 1, 0)


def evidence_file(path: Path, *, segments, centroids, windows) -> Path:
    path.write_text(json.dumps({"schema": ve.SCHEMA, "version": 1, "threshold": 0.7, "centroids": centroids,
                                "segments": segments, "windows": windows}), encoding="utf-8")
    return path


def seg(start, end, text, speakers=None):
    return {"start": start, "end": end, "text": text, "speakers": speakers or []}


# --- voice_evidence ----------------------------------------------------------------------------


def test_load_rejects_foreign_or_broken_file(tmp_path):
    assert ve.load(None) is None
    assert ve.load(tmp_path / "нет.json") is None
    (tmp_path / "x.json").write_text('{"schema": "other"}')
    assert ve.load(tmp_path / "x.json") is None
    (tmp_path / "y.json").write_text("{не json")
    assert ve.load(tmp_path / "y.json") is None


def test_bind_maps_fluid_ids_to_transcriber_labels_by_time(tmp_path):
    path = evidence_file(tmp_path / "e.json",
                         segments=[{"start": 0, "end": 5, "speaker": "S2"}, {"start": 6, "end": 9, "speaker": "S1"}],
                         centroids={"S1": B, "S2": A}, windows=[])
    evidence = ve.load(path)
    diar = [{"start": 0, "end": 5, "speakers": ["speaker_1"]}, {"start": 6, "end": 9, "speakers": ["speaker_2"]}]
    assert evidence.bind(diar) == {"S2": "speaker_1", "S1": "speaker_2"}
    centroids = evidence.label_centroids(diar)
    assert ve.cosine(centroids["speaker_1"], A) > 0.99 and ve.cosine(centroids["speaker_2"], B) > 0.99


def test_vector_for_weights_windows_by_overlap(tmp_path):
    path = evidence_file(tmp_path / "e.json", segments=[], centroids={}, windows=[
        {"start": 0, "end": 4, "speaker": "S1", "vector": A}, {"start": 3, "end": 10, "speaker": "S2", "vector": B}])
    evidence = ve.load(path)
    vector, seconds = evidence.vector_for(0, 3.5)
    assert ve.cosine(vector, A) > ve.cosine(vector, B) and seconds == pytest.approx(4.0)
    assert evidence.vector_for(20, 25) == (None, 0.0)


def test_two_means_separates_two_voices_and_refuses_tiny_sets():
    split = ve.two_means([A, A, unit(1, 0.1, 0, 0), B, B, unit(0.1, 1, 0, 0)])
    assert split is not None
    first, second, groups = split
    assert ve.cosine(first, second) < 0.2 and sorted(groups) == [0, 0, 0, 1, 1, 1]
    assert ve.two_means([A, B, C]) is None


def test_scratch_is_private_and_removed(tmp_path):
    with ve.scratch() as folder:
        assert folder.is_dir() and folder.name.startswith("mostik-voices-")
        assert stat.S_IMODE(folder.stat().st_mode) == 0o700
        assert str(folder) in v._ACTIVE_SCRATCH
        (folder / ve.FILE_NAME).write_text("{}")
    assert not folder.exists() and str(folder) not in v._ACTIVE_SCRATCH


def test_precomputed_embedder_uses_main_run_centroids(tmp_path):
    path = evidence_file(tmp_path / "e.json",
                         segments=[{"start": 0, "end": 5, "speaker": "S1"}, {"start": 6, "end": 9, "speaker": "S2"}],
                         centroids={"S1": A, "S2": B}, windows=[])
    vectors = ve.PrecomputedEmbedder(ve.load(path)).embed(Path("/нет.wav"), {"Собеседник 1": [(0, 5)],
                                                                            "Собеседник 2": [(6, 9)]})
    assert ve.cosine(vectors["Собеседник 1"], A) > 0.99 and ve.cosine(vectors["Собеседник 2"], B) > 0.99


# --- ASR-3: встреча берёт векторы основного прогона ------------------------------------------------


SEGMENTS = {"mic": [seg(0.0, 3.0, "Начнём.")],
            "system": [seg(4.0, 10.0, "Про сроки релиза.", ["speaker_1"]),
                       seg(12.0, 18.0, "Про бюджет на мониторы.", ["speaker_2"])]}


def _fake_transcriber(windows=True):
    """Как transcriber с `--diarization-embeddings`: пишет векторы в переданный путь."""
    calls = []

    def run_track(command, **kwargs):
        calls.append((command, kwargs))
        if "--diarization-embeddings" in command:
            target = Path(command[command.index("--diarization-embeddings") + 1])
            evidence_file(target, segments=[{"start": 4, "end": 10, "speaker": "S1"},
                                            {"start": 12, "end": 18, "speaker": "S2"}],
                          centroids={"S1": A, "S2": B},
                          windows=[{"start": 4, "end": 10, "speaker": "S1", "vector": A},
                                   {"start": 12, "end": 18, "speaker": "S2", "vector": B}] if windows else [])
    return calls, run_track


def _diarization(out: Path):
    folder = out / "system-transcript"
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "speakers.json").write_text(json.dumps({"turns": [
        {"start": 4, "end": 10, "speakers": ["speaker_1"]}, {"start": 12, "end": 18, "speakers": ["speaker_2"]}]}))


def test_voice_memory_reuses_main_diarization_vectors(tmp_path, monkeypatch, mostik_home):
    calls, run_track = _fake_transcriber()
    out = tmp_path / "2026-12-21-100000"
    _diarization(out)
    monkeypatch.setattr(m, "run_track", run_track)
    monkeypatch.setattr(m, "track_usable", lambda path: (bool(path), 30.0))
    monkeypatch.setattr(m, "load_segments", lambda output: SEGMENTS[output.name.split("-")[0]])
    monkeypatch.setattr(m, "diarization_problem", lambda **kwargs: None)

    def second_run(*args, **kwargs):
        raise AssertionError("вторая диаризация для голосовой памяти")

    monkeypatch.setattr(v.FluidAudioEmbedder, "embed", second_run)
    result = m.run_meeting({"mic": "/m.wav", "system": "/s.wav", "out_dir": str(out), "language": "ru",
                            "voice_memory": True}, lambda event: None)
    data = json.loads(Path(result["transcript_json"]).read_text(encoding="utf-8"))
    assert data["voices"]["pending"] == ["Собеседник 1", "Собеседник 2"]
    system = [command for command, kwargs in calls if kwargs["track"] == "system"][0]
    mic = [command for command, kwargs in calls if kwargs["track"] == "mic"][0]
    target = Path(system[system.index("--diarization-embeddings") + 1])
    assert "--diarization-embeddings" not in mic
    # Векторы — не в папке встречи и не переживают расшифровку.
    assert out not in target.parents and not target.parent.exists()
    assert "vector" not in json.dumps(data)


def test_fallback_embedder_uses_main_threshold_without_forced_count(tmp_path, monkeypatch):
    seen = {}
    binary = tmp_path / "fluidaudiocli"
    binary.write_text("#!/bin/sh\n")

    def fake_run(command, **kwargs):
        seen["command"] = command
        Path(command[command.index("--output") + 1]).write_text(json.dumps({"segments": []}))

    monkeypatch.setattr(v.subprocess, "run", fake_run)
    v.FluidAudioEmbedder(binary=binary).embed(tmp_path / "a.wav", {"Собеседник 1": [(0, 5)]})
    command = seen["command"]
    assert command[command.index("--threshold") + 1] == str(v.MAIN_THRESHOLD)
    assert "--num-speakers" not in command


def test_build_command_passes_max_speakers_and_embeddings(tmp_path):
    command = m.build_command(tmp_path / "s.wav", tmp_path / "o", language="ru", diarize=True, speakers=None,
                              max_speakers=4, embeddings=tmp_path / "e.json")
    assert command[command.index("--max-speakers") + 1] == "4"
    assert command[command.index("--diarization-embeddings") + 1] == str(tmp_path / "e.json")
    exact = m.build_command(tmp_path / "s.wav", tmp_path / "o", language="ru", diarize=True, speakers=2,
                            max_speakers=4)
    assert "--max-speakers" not in exact and exact[exact.index("--expected-speakers") + 1] == "2"
    plain = m.build_command(tmp_path / "s.wav", tmp_path / "o", language="ru", diarize=False, speakers=None,
                            max_speakers=4, embeddings=tmp_path / "e.json")
    assert "--max-speakers" not in plain and "--diarization-embeddings" not in plain


# --- ASR-2: уверенность не только по отрезкам -----------------------------------------------------


def _evidence(windows, centroids, segments):
    return ve.Evidence(centroids, segments, [ve.Window(*w) for w in windows])


def test_two_voices_in_one_label_are_flagged():
    """Диаризация слила два голоса в одну метку: прежняя формула давала 1,0 всем, очередь была пуста."""
    diar = [{"start": 0, "end": 60, "speakers": ["speaker_1"]}]
    windows = [(t, t + 4, "S1", A) for t in range(0, 30, 2)] + [(t, t + 4, "S1", B) for t in range(30, 58, 2)]
    evidence = _evidence(windows, {"S1": unit(1, 1, 0, 0)}, [{"start": 0, "end": 60, "speaker": "S1"}])
    turns = [{"speaker": "Собеседник 1", "label": "Собеседник 1", "source": "system", "start": s, "end": s + 8,
              "text": "…"} for s in (2, 12, 34, 46)]
    flagged = sc.annotate(turns, diar, {"speaker_1": "Собеседник 1"}, evidence=evidence)
    assert flagged >= 1
    assert all(t.get("review_reason") == "two_voices" for t in turns if t.get("review"))
    # Без векторов — прежнее поведение: один голос, путать не с кем.
    plain = [dict(t, review=None) for t in turns]
    for t in plain:
        t.pop("review")
    assert sc.annotate(plain, diar, {"speaker_1": "Собеседник 1"}) == 0


def test_outlier_windows_do_not_hide_two_voices():
    """Два окна-выброса забирают первое деление; без них метка снова делится на два голоса."""
    odd, near_a, near_b = unit(0, 0, 1, 0), unit(1, 0.1, 0, 0), unit(0.1, 1, 0, 0)
    windows = ([(t, t + 4, "S1", near_a) for t in range(0, 30, 2)]
               + [(t, t + 4, "S1", near_b) for t in range(30, 58, 2)]
               + [(58, 59, "S1", odd), (59, 60, "S1", odd)])
    evidence = _evidence(windows, {"S1": unit(1, 1, 0, 0)}, [{"start": 0, "end": 60, "speaker": "S1"}])
    evidence.bind([{"start": 0, "end": 60, "speakers": ["speaker_1"]}])
    assert set(sc.split_labels(evidence, ["speaker_1"])) == {"speaker_1"}


def test_voice_closer_to_other_label_lowers_confidence():
    diar = [{"start": 0, "end": 10, "speakers": ["speaker_1"]}, {"start": 10, "end": 20, "speakers": ["speaker_2"]}]
    evidence = _evidence([(0, 4, "S1", A), (4, 10, "S1", B), (10, 20, "S2", B)], {"S1": A, "S2": B},
                         [{"start": 0, "end": 10, "speaker": "S1"}, {"start": 10, "end": 20, "speaker": "S2"}])
    turns = [{"speaker": "Собеседник 1", "label": "Собеседник 1", "source": "system", "start": 5, "end": 9,
              "text": "…"}]
    sc.annotate(turns, diar, {"speaker_1": "Собеседник 1", "speaker_2": "Собеседник 2"}, evidence=evidence)
    assert turns[0]["review"] and turns[0]["review_reason"] == "voice"
    assert turns[0]["speaker_alternatives"][0]["label"] == "Собеседник 2"


def test_voice_confidence_scale():
    assert sc.voice_confidence(0.9, 0.9) == 0.5
    assert sc.voice_confidence(0.9, 0.9 - sc.VOICE_SCALE) == 1.0
    assert sc.voice_confidence(0.2, 0.9) == 0.0
    assert sc.voice_confidence(0.9, None) is None


# --- ASR-7: лента окна звонка по репликам ------------------------------------------------------------


def _turn(start, end, label, name):
    return {"speaker": name, "label": label, "source": "system", "start": start, "end": end, "text": "…"}


def test_short_turn_moves_to_label_named_by_ribbon():
    names = {"Собеседник 1": "Мария", "Собеседник 2": "Пётр"}
    turns = [_turn(10, 11.5, "Собеседник 1", "Мария")]
    turns[0].update(review=True, review_reason="voice", speaker_alternatives=[{"label": "Собеседник 2", "share": 0}])
    result = st.correct_turns(turns, [st.Interval(9.5, 12, "Пётр")], names)
    assert result == {"moved": 1, "review": 0, "vetoed": 0}
    assert turns[0]["label"] == "Собеседник 2" and turns[0]["speaker"] == "Пётр"
    assert turns[0]["label_diarization"] == "Собеседник 1" and turns[0]["speaker_turn_source"] == "timeline"
    # Перенесённая реплика больше не на проверке — и причины проверки у неё нет.
    assert "review" not in turns[0] and "review_reason" not in turns[0] and "speaker_alternatives" not in turns[0]


def test_long_turn_only_goes_to_review_with_alternative():
    names = {"Собеседник 1": "Мария", "Собеседник 2": "Пётр"}
    turns = [_turn(10, 16, "Собеседник 1", "Мария")]
    result = st.correct_turns(turns, [st.Interval(9, 17, "Пётр")], names)
    assert result == {"moved": 0, "review": 1, "vetoed": 0}
    assert turns[0]["label"] == "Собеседник 1" and turns[0]["review"] and turns[0]["review_reason"] == "timeline"
    assert turns[0]["speaker_alternatives"][0] == {"label": "Собеседник 2", "share": 1.0, "source": "timeline"}
    # Уже на проверке по голосу: причина остаётся той, что подняла реплику, лента — первая альтернатива.
    voiced = [{**_turn(10, 16, "Собеседник 1", "Мария"), "review": True, "review_reason": "voice"}]
    assert st.correct_turns(voiced, [st.Interval(9, 17, "Пётр")], names)["review"] == 0
    assert voiced[0]["review_reason"] == "voice" and voiced[0]["speaker_alternatives"][0]["source"] == "timeline"


def test_ribbon_agreeing_weak_or_unknown_changes_nothing():
    names = {"Собеседник 1": "Мария Волкова", "Собеседник 2": "Пётр"}
    same = [_turn(10, 11, "Собеседник 1", "Мария Волкова")]
    assert st.correct_turns(same, [st.Interval(9, 12, "Мария")], names) == {"moved": 0, "review": 0, "vetoed": 0}
    weak = [_turn(10, 11.5, "Собеседник 1", "Мария Волкова")]
    assert st.correct_turns(weak, [st.Interval(11.2, 12, "Пётр")], names) == {"moved": 0, "review": 0, "vetoed": 0}
    unnamed = [_turn(10, 11, "Собеседник 3", "Собеседник 3")]
    assert st.correct_turns(unnamed, [st.Interval(9, 12, "Анна")], names) == {"moved": 0, "review": 0, "vetoed": 0}
    overlap = [_turn(10, 11, "Собеседник 1 + Собеседник 2", "Мария + Пётр")]
    assert st.correct_turns(overlap, [st.Interval(9, 12, "Пётр")], names) == {"moved": 0, "review": 0, "vetoed": 0}


def test_ribbon_name_without_label_flags_review_without_alternative():
    names = {"Собеседник 1": "Мария"}
    turns = [_turn(10, 11, "Собеседник 1", "Мария")]
    assert st.correct_turns(turns, [st.Interval(9, 12, "Анна")], names) == {"moved": 0, "review": 1, "vetoed": 0}
    assert turns[0]["review"] and turns[0]["speaker_alternatives"] == [] and turns[0]["review_reason"] == "timeline"


def test_short_turn_is_not_moved_when_voice_disagrees():
    """«Липкая» подсветка: лента ещё показывает Петра, а голос реплики — Марии. Не переносим, а на проверку."""
    names = {"Собеседник 1": "Мария", "Собеседник 2": "Пётр"}
    seen = []

    def voice(start, end, current, target):
        seen.append((current, target))
        return leans[0]

    for lean, moved in ((-0.7, False), (-0.3, True), (0.2, True), (None, True)):
        leans = [lean]
        turns = [_turn(10, 11.5, "Собеседник 1", "Мария")]
        result = st.correct_turns(turns, [st.Interval(9.5, 12, "Пётр")], names, voice=voice)
        assert result["moved"] == int(moved) and result["vetoed"] == int(not moved)
        if moved:
            assert turns[0]["label"] == "Собеседник 2"
        else:
            assert turns[0]["label"] == "Собеседник 1" and turns[0]["review"]
            assert turns[0]["review_reason"] == "timeline"
            assert turns[0]["speaker_alternatives"][0]["label"] == "Собеседник 2"
    assert seen[0] == ("Собеседник 1", "Собеседник 2")
    # Без подъёма длинных на проверку голос-«против» всё равно поднимает короткую реплику.
    leans = [-0.7]
    turns = [_turn(10, 11.5, "Собеседник 1", "Мария")]
    assert st.correct_turns(turns, [st.Interval(9.5, 12, "Пётр")], names, voice=voice, review_long=False)["review"] == 1


def test_voice_lean_compares_turn_voice_with_both_labels():
    diar = [{"start": 0, "end": 20, "speakers": ["speaker_1"]}, {"start": 20, "end": 40, "speakers": ["speaker_2"]}]
    windows = [(t, t + 2, "S1", A) for t in range(0, 20, 2)] + [(t, t + 2, "S2", B) for t in range(20, 40, 2)]
    evidence = _evidence(windows, {"S1": A, "S2": B}, [{"start": 0, "end": 20, "speaker": "S1"},
                                                        {"start": 20, "end": 40, "speaker": "S2"}])
    lean = sc.voice_lean(evidence, diar, {"speaker_1": "Собеседник 1", "speaker_2": "Собеседник 2"})
    assert lean(4, 5.5, "Собеседник 1", "Собеседник 2") < -0.9  # голос — первой метки
    assert lean(24, 25.5, "Собеседник 1", "Собеседник 2") > 0.9  # голос — второй
    assert lean(4, 5.5, "Собеседник 1", "Собеседник 9") is None  # у метки нет центра
    assert lean(50, 51, "Собеседник 1", "Собеседник 2") is None  # окон нет
    assert sc.voice_lean(None, diar, {}) is None and sc.voice_lean(evidence, [], {}) is None


# --- ASR-1: подсказка числа голосов ----------------------------------------------------------------


def _event(at, count=None, present=(), active=(), own=("Антон",)):
    return {"at": at, "active": list(active), "unmuted": [], "self": list(own), "present": list(present),
            "count": count, "title": None, "source": "zoom"}


def test_one_on_one_needs_calendar_and_ribbon_together():
    pair = [_event(0, count=2, present=["Антон", "Мария"]), _event(5, count=2, active=["Мария"])]
    assert st.speaker_count_hint(pair, ["Мария"], own=["Антон"]) == {"speakers": 1}
    # Только счётчик без имён (настольный Телемост): застрявший на двух счётчик не отличить от 1:1.
    counter = [_event(0, count=2), _event(5, count=2)]
    assert st.speaker_count_hint(counter, ["Мария"], own=["Антон"]) == {}
    # Календарь на одного, счётчик отстаёт, но плитки показали третьего — не 1:1.
    lagging = [_event(0, count=2, present=["Антон", "Мария"]), _event(5, count=2, active=["Пётр"])]
    assert st.speaker_count_hint(lagging, ["Мария"], own=["Антон"]) == {}
    # Только лента, без календаря — нет (так прошлая версия ошибалась на группах).
    assert st.speaker_count_hint(pair, [], own=["Антон"]) == {}
    # Календарь на одного, а в звонке трое — группа, подсказки 1:1 нет.
    group = [_event(0, count=2), _event(5, count=3)]
    assert st.speaker_count_hint(group, ["Мария"], own=["Антон"]) == {}
    # Без ленты — тоже нет.
    assert st.speaker_count_hint([], ["Мария"], own=["Антон"]) == {}


def test_group_gets_upper_bound_not_exact_count():
    assert st.speaker_count_hint([], ["Мария", "Пётр"], own=["Антон"]) == {"max_speakers": 2}
    # Лента видела больше людей, чем приглашено (пришёл без приглашения) — граница по ленте.
    seen = [_event(0, present=["Мария", "Пётр", "Анна", "Антон"])]
    assert st.speaker_count_hint(seen, ["Мария", "Пётр"], own=["Антон"]) == {"max_speakers": 3}


def test_run_meeting_applies_hint_only_when_enabled(tmp_path, monkeypatch):
    calls = []
    monkeypatch.setattr(m, "track_usable", lambda path: (bool(path), 30.0))
    monkeypatch.setattr(m, "run_track", lambda command, **kwargs: calls.append((command, kwargs)))
    monkeypatch.setattr(m, "load_segments", lambda output: [])
    monkeypatch.setattr(m, "diarization_problem", lambda **kwargs: None)
    payload = {"mic": "/m.wav", "system": "/s.wav", "language": "ru", "attendees": ["Мария", "Пётр"]}
    m.run_meeting({**payload, "out_dir": str(tmp_path / "a"), "speaker_hint": True}, lambda event: None)
    system = [c for c, k in calls if k["track"] == "system"][-1]
    assert system[system.index("--max-speakers") + 1] == "2"
    calls.clear()
    m.run_meeting({**payload, "out_dir": str(tmp_path / "b"), "speaker_hint": False}, lambda event: None)
    system = [c for c, k in calls if k["track"] == "system"][-1]
    assert "--max-speakers" not in system


# --- ASR-5: отпечаток голоса владельца -----------------------------------------------------------


def _pcm(seconds: float) -> bytes:
    return b"\x01\x00" * int(16000 * seconds)


def _fluid(vector, seconds=6.0):
    return lambda wav: {"segments": [{"startTimeSeconds": 0, "endTimeSeconds": seconds, "speakerId": "S1",
                                      "embedding": vector},
                                     {"startTimeSeconds": 6, "endTimeSeconds": 7, "speakerId": "S2",
                                      "embedding": B}]}


def test_owner_voice_learns_privately_and_forgets(tmp_path):
    root = tmp_path / "voices"
    assert ov.learn_from_pcm(_pcm(2), root=root, embed=_fluid(A)) is None  # короткая диктовка
    assert not ov.store_path(root).exists()
    status = ov.learn_from_pcm(_pcm(8), root=root, embed=_fluid(A), now=1000.0)
    assert status["samples"] == 1 and status["seconds"] == 6.0
    assert stat.S_IMODE(ov.store_path(root).stat().st_mode) == 0o600
    assert ov.vector(root) is None  # 6 с речи — отпечаток ещё не устоялся (`MIN_PRINT_SECONDS`)
    assert ve.cosine(ov.vector(root, min_seconds=0), A) > 0.99
    ov.learn_from_pcm(_pcm(30), root=root, embed=_fluid(A, seconds=12.0), now=2000.0)
    assert ve.cosine(ov.vector(root), A) > 0.99
    assert not ov.due(root, now=2000.0 + 10) and ov.due(root, now=2000.0 + ov.LEARN_EVERY_S)
    assert ov.forget(root) and ov.vector(root) is None and not ov.forget(root)


def test_owner_voice_keeps_no_audio(tmp_path):
    seen = []

    def embed(wav):
        seen.append(wav)
        assert wav.is_file()
        return _fluid(A)(wav)

    ov.learn_from_pcm(_pcm(8), root=tmp_path / "voices", embed=embed)
    assert seen and not seen[0].exists() and not seen[0].parent.exists()
    assert [p.name for p in (tmp_path / "voices").iterdir()] == ["owner.json"]


def test_owner_voice_samples_are_capped(tmp_path):
    for index in range(ov.MAX_SAMPLES + 3):
        ov.learn_from_pcm(_pcm(8), root=tmp_path, embed=_fluid(A), now=float(index))
    assert ov.status(tmp_path)["samples"] == ov.MAX_SAMPLES


def test_owner_voice_sample_is_dropped_after_wipe(tmp_path):
    """«Стереть отпечатки» пришло, пока считался вектор: образец не пишется."""
    root = tmp_path / "voices"
    since = v.epoch()

    def embed(wav):
        v.revoke()  # стирание во время расчёта
        return _fluid(A)(wav)

    assert ov.learn_from_pcm(_pcm(8), root=root, embed=embed, since=since) is None
    assert not ov.store_path(root).exists()
    assert ov.learn_from_pcm(_pcm(8), root=root, embed=_fluid(A), since=v.epoch())["samples"] == 1


def test_owner_voice_due_survives_broken_timestamp(tmp_path):
    ov.add_sample(A, 6.0, tmp_path)
    data = json.loads(ov.store_path(tmp_path).read_text(encoding="utf-8"))
    data["learned_at"] = "x"
    ov.store_path(tmp_path).write_text(json.dumps(data), encoding="utf-8")
    assert ov.due(tmp_path) is True


def test_match_label_needs_threshold_and_margin():
    assert ov.match_label({"Собеседник 1": A, "Собеседник 2": B}, A)[0] == "Собеседник 1"
    assert ov.match_label({"Собеседник 1": A, "Собеседник 2": B}, C) is None
    # Обе метки одинаково похожи — зазора нет, «Я» не ставим.
    assert ov.match_label({"Собеседник 1": unit(1, 0.1, 0, 0), "Собеседник 2": unit(1, -0.1, 0, 0)}, A) is None
    assert ov.match_label({}, A) is None and ov.match_label({"Собеседник 1": A}, None) is None


def test_mark_room_owner_turns_label_into_me():
    diar = [{"start": 0, "end": 5, "speakers": ["speaker_1"]}, {"start": 6, "end": 9, "speakers": ["speaker_2"]}]
    evidence = _evidence([], {"S1": A, "S2": B}, [{"start": 0, "end": 5, "speaker": "S1"},
                                                    {"start": 6, "end": 9, "speaker": "S2"}])
    turns = [{"speaker": "Собеседник 1", "label": "Собеседник 1", "source": "mic", "start": 0, "end": 5},
             {"speaker": "Собеседник 2", "label": "Собеседник 2", "source": "mic", "start": 6, "end": 9}]
    mark = ov.mark_room_owner(turns, evidence, diar, {"speaker_1": "Собеседник 1", "speaker_2": "Собеседник 2"}, B)
    assert mark["label"] == "Собеседник 2"
    assert [t["speaker"] for t in turns] == ["Собеседник 1", "Я"] and turns[1]["label"] == "Собеседник 2"
    assert ov.mark_room_owner(turns, evidence, diar, {"speaker_1": "Собеседник 1"}, None) is None


def test_mark_room_owner_clears_review_reason_and_names_overlaps():
    diar = [{"start": 0, "end": 5, "speakers": ["speaker_1"]}, {"start": 6, "end": 9, "speakers": ["speaker_2"]}]
    evidence = _evidence([], {"S1": A, "S2": B}, [{"start": 0, "end": 5, "speaker": "S1"},
                                                    {"start": 6, "end": 9, "speaker": "S2"}])
    turns = [{"speaker": "Собеседник 2", "label": "Собеседник 2", "source": "mic", "start": 6, "end": 9,
              "review": True, "review_reason": "voice", "speaker_alternatives": []},
             {"speaker": "Собеседник 1 + Собеседник 2", "label": "Собеседник 1 + Собеседник 2", "source": "mic",
              "start": 9, "end": 10, "review": True, "review_reason": "coverage"}]
    ov.mark_room_owner(turns, evidence, diar, {"speaker_1": "Собеседник 1", "speaker_2": "Собеседник 2"}, B)
    assert turns[0]["speaker"] == "Я" and "review" not in turns[0] and "review_reason" not in turns[0]
    assert turns[1]["speaker"] == "Собеседник 1 + Я" and turns[1]["review_reason"] == "coverage"


def test_room_meeting_marks_owner_only_when_enabled(tmp_path, monkeypatch, mostik_home):
    ov.add_sample(B, 30.0)
    room = {"mic": [seg(0, 5, "Привет.", ["speaker_1"]), seg(6, 9, "Здравствуйте.", ["speaker_2"])]}

    def run_track(command, **kwargs):
        if "--diarization-embeddings" in command:
            evidence_file(Path(command[command.index("--diarization-embeddings") + 1]),
                          segments=[{"start": 0, "end": 5, "speaker": "S1"}, {"start": 6, "end": 9, "speaker": "S2"}],
                          centroids={"S1": A, "S2": B}, windows=[])

    monkeypatch.setattr(m, "run_track", run_track)
    monkeypatch.setattr(m, "track_usable", lambda path: (bool(path), 30.0))
    monkeypatch.setattr(m, "load_segments", lambda output: room["mic"])
    monkeypatch.setattr(m, "diarization_problem", lambda **kwargs: None)
    for name, enabled in (("on", True), ("off", False)):
        out = tmp_path / name
        (out / "mic-transcript").mkdir(parents=True)
        (out / "mic-transcript" / "speakers.json").write_text(json.dumps({"turns": [
            {"start": 0, "end": 5, "speakers": ["speaker_1"]}, {"start": 6, "end": 9, "speakers": ["speaker_2"]}]}))
        (out / "manifest.json").write_text(json.dumps({"schema": "mostik.meeting", "version": 1, "id": name,
                                                       "capture_mode": "room"}))
        result = m.run_meeting({"mic": "/m.wav", "out_dir": str(out), "language": "ru", "owner_voice": enabled},
                               lambda event: None)
        data = json.loads(Path(result["transcript_json"]).read_text(encoding="utf-8"))
        speakers = [t["speaker"] for t in data["turns"]]
        if enabled:
            assert speakers == ["Собеседник 1", "Я"] and data["owner_voice"]["label"] == "Собеседник 2"
            # Решение записано в имена меток: в окне встречи метка — «Я», а не безымянный собеседник.
            assert data["speaker_names"]["Собеседник 2"] == "Я"
            assert data["speaker_name_sources"]["Собеседник 2"] == "owner_voice"
            from mostik_engine import meeting_speakers as ms

            ms.rename(out, "Собеседник 1", "Борис")  # имя соседней метки «Я» не трогает
            data = json.loads(Path(result["transcript_json"]).read_text(encoding="utf-8"))
            assert [t["speaker"] for t in data["turns"]] == ["Борис", "Я"]
            ms.unname(out, "Собеседник 2")  # «это не я» — снимается как любое имя
            data = json.loads(Path(result["transcript_json"]).read_text(encoding="utf-8"))
            assert [t["speaker"] for t in data["turns"]] == ["Борис", "Собеседник 2"]
        else:
            assert "Я" not in speakers and "owner_voice" not in data


# --- движок: настройка ---------------------------------------------------------------------------


def test_settings_snapshot_carries_owner_voice():
    from mostik_engine import engine_protocol

    assert engine_protocol.parse_settings({"owner_voice": True}) == {"owner_voice": True}
    assert engine_protocol.parse_settings({"owner_voice": "да"}) == {}


def test_vendor_worker_writes_compact_private_embeddings(tmp_path):
    from audio_transcription import diarization_worker as dw

    exported = tmp_path / "fluidaudio-embeddings.json"
    exported.write_text(json.dumps([{"embedding256": [1, 0], "cluster": 1, "startTime": 1.0, "endTime": 3.0},
                                    {"embedding256": [0, 1], "cluster": None}]))
    target = tmp_path / "out" / "e.json"
    dw.write_embeddings(target, {"segments": [{"speakerId": "S2", "startTimeSeconds": 1, "endTimeSeconds": 3,
                                               "embedding": [1, 0], "qualityScore": 1}]}, exported, 0.7)
    data = json.loads(target.read_text())
    assert data["schema"] == ve.SCHEMA and data["centroids"] == {"S2": [1.0, 0.0]}
    assert data["windows"] == [{"start": 1.0, "end": 3.0, "speaker": "S2", "vector": [1.0, 0.0]}]
    assert stat.S_IMODE(os.stat(target).st_mode) == 0o600 and not exported.exists()
    assert ve.load(target) is not None


# --- сервер: отпечаток владельца после диктовки ----------------------------------------------------


def _server(tmp_path):
    from conftest import FakePool, FakeVerifier
    from test_protocol import Sink

    from mostik_engine.personal_glossary import PersonalGlossary
    from mostik_engine.server import Engine

    sink = Sink()
    return Engine(sink, pool=FakePool(), verifier=FakeVerifier(),
                  personal=PersonalGlossary(tmp_path / "glossary.yaml", import_transcriber=False)), sink


def test_owner_voice_failure_does_not_fail_delivered_dictation(tmp_path, mostik_home):
    import time as _time

    engine, sink = _server(tmp_path)
    delivered, failed = [], []
    session = engine._new_session("o1", {}, False)
    session.finish = lambda wait, at, on_wait=None: {"text": "готово"}
    engine._deliver_result = lambda *args: delivered.append(args)
    engine._session_failed = lambda *args: failed.append(args)

    def broken(_session):
        raise ValueError("owner.json испорчен")

    engine._learn_owner_voice = broken
    engine._finish(session, 0, _time.monotonic(), 3)
    assert delivered and not failed


def test_owner_voice_learning_respects_wipe_and_switch(tmp_path, mostik_home, monkeypatch):
    engine, _ = _server(tmp_path)
    queued = []
    engine.submit = lambda priority, job: queued.append(job)
    monkeypatch.setattr(ov, "fluid_embed", _fluid(A))
    monkeypatch.setattr(ov.learn_from_pcm, "__kwdefaults__", {**ov.learn_from_pcm.__kwdefaults__, "embed": _fluid(A)})
    from types import SimpleNamespace

    session = SimpleNamespace(cancelled=False, samples=16000 * 8, _pcm=lambda start: _pcm(8))
    engine._learn_owner_voice(session)
    assert not queued  # опция выключена по умолчанию
    engine.cmd_owner_voice_config({"id": 1, "enabled": True})
    engine._learn_owner_voice(session)
    v.VoiceStore().forget_all()  # «Стереть отпечатки» до того, как очередь дошла до расчёта
    queued.pop()()
    assert not ov.store_path().exists()
    engine._learn_owner_voice(session)
    queued.pop()()
    assert ov.status()["samples"] == 1
    engine.cmd_owner_voice_config({"id": 2, "enabled": False})
    assert not ov.store_path().exists()


# --- запасные векторы, если дорожка взята из прошлой попытки -------------------------------------------


def test_recompute_evidence_writes_private_file(tmp_path, monkeypatch):
    monkeypatch.setattr(v.FluidAudioEmbedder, "_resolve", lambda self: (Path("/bin/true"), ""))
    target = tmp_path / ve.FILE_NAME
    seen = {}

    def run(command, env, timeout):
        seen["command"] = command
        out = Path(command[command.index("--output") + 1])
        out.write_text(json.dumps({"segments": [{"startTimeSeconds": 0, "endTimeSeconds": 5, "speakerId": "1",
                                                 "embedding": A}]}))
        Path(command[command.index("--export-embeddings") + 1]).write_text(json.dumps(
            [{"startTime": 0, "endTime": 5, "cluster": 0, "embedding256": A}]))

    evidence = ve.recompute(tmp_path / "s.wav", target, run=run)
    assert evidence is not None and evidence.windows and "1" in evidence.centroids
    assert stat.S_IMODE(target.stat().st_mode) == 0o600
    assert sorted(p.name for p in tmp_path.iterdir()) == [ve.FILE_NAME]  # промежуточное убрано
    assert "--threshold" in seen["command"]

    def fail(command, env, timeout):
        raise RuntimeError("fluid упал")

    assert ve.recompute(tmp_path / "s.wav", tmp_path / "other.json", run=fail) is None


def test_reused_track_recomputes_evidence_or_says_voice_was_not_used(tmp_path, monkeypatch):
    system = [seg(0, 5, "Привет.", ["speaker_1"]), seg(6, 9, "Здравствуйте.", ["speaker_2"])]
    monkeypatch.setattr(m, "track_usable", lambda path: (bool(path), 30.0))
    monkeypatch.setattr(m, "load_segments", lambda output: system if "system" in str(output) else [])
    monkeypatch.setattr(m, "diarization_problem", lambda **kwargs: None)
    monkeypatch.setattr(m, "finished_track", lambda *args: True)  # обе дорожки — из прошлой попытки
    for name, works in (("ok", True), ("fail", False)):
        out = tmp_path / name
        (out / "system-transcript").mkdir(parents=True)
        (out / "system-transcript" / "speakers.json").write_text(json.dumps({"turns": [
            {"start": 0, "end": 5, "speakers": ["speaker_1"]}, {"start": 6, "end": 9, "speakers": ["speaker_2"]}]}))
        calls = []

        def recompute(audio, target, works=works, calls=calls):
            calls.append(audio)
            if not works:
                return None
            evidence_file(target, segments=[{"start": 0, "end": 5, "speaker": "S1"},
                                            {"start": 6, "end": 9, "speaker": "S2"}],
                          centroids={"S1": A, "S2": B}, windows=[])
            return ve.load(target)

        monkeypatch.setattr(ve, "recompute", recompute)
        result = m.run_meeting({"mic": "/m.wav", "system": "/s.wav", "out_dir": str(out), "language": "ru"},
                               lambda event: None)
        data = json.loads(Path(result["transcript_json"]).read_text(encoding="utf-8"))
        assert calls == [Path("/s.wav")]
        assert data["speaker_review_voice"] is works
