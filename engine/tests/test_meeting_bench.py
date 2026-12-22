"""Стенд встреч (ASR-8): метрики на ручных случаях с известным ответом и детерминизм сборки."""
from __future__ import annotations

import hashlib
import json
import shutil
import sys
from pathlib import Path

import numpy as np
import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "bench"))

# Стенд — инструмент разработки, scipy нужен только ему; в CI (requirements-test.txt) его нет.
pytest.importorskip("scipy")

from meetbench import reference, render, scenario, score  # noqa: E402


# --- DER ------------------------------------------------------------------------------------


def test_der_perfect_and_label_permutation():
    ref = {"A": [(0, 10)], "B": [(10, 20)]}
    assert score.der(ref, {"x": [(0, 10)], "y": [(10, 20)]}, collar=0).der == 0
    swapped = score.der(ref, {"y": [(0, 10)], "x": [(10, 20)]}, collar=0)
    assert swapped.der == 0 and swapped.mapping == {"y": "A", "x": "B"}


def test_der_miss_false_alarm_confusion():
    ref = {"A": [(0, 10)], "B": [(10, 20)]}
    miss = score.der(ref, {"x": [(0, 10)]}, collar=0)
    assert miss.miss == pytest.approx(10) and miss.der == pytest.approx(0.5)
    one = score.der(ref, {"x": [(0, 20)]}, collar=0)
    assert one.confusion == pytest.approx(10) and one.der == pytest.approx(0.5)
    extra = score.der(ref, {"x": [(0, 10)], "y": [(10, 20)], "z": [(20, 25)]}, collar=0)
    assert extra.false_alarm == pytest.approx(5) and extra.der == pytest.approx(0.25)


def test_der_collar_forgives_boundary_shift():
    ref = {"A": [(0, 10)], "B": [(10, 20)]}
    hyp = {"x": [(0, 10.2)], "y": [(10.2, 20)]}
    assert score.der(ref, hyp, collar=0.25).der == 0
    assert score.der(ref, hyp, collar=0).der == pytest.approx(0.01)


def test_der_counts_overlapped_speech():
    # Наложение 5–10 с: одна метка на двоих — пропуск второго; 10–15 — та же метка у другого.
    ref = {"A": [(0, 10)], "B": [(5, 15)]}
    result = score.der(ref, {"x": [(0, 15)]}, collar=0)
    assert result.total == pytest.approx(20)
    assert result.miss == pytest.approx(5)
    assert result.confusion == pytest.approx(5)
    assert result.der == pytest.approx(0.5)


def test_der_empty_hypothesis_is_all_miss():
    result = score.der({"A": [(0, 4)]}, {}, collar=0)
    assert result.der == pytest.approx(1.0) and result.mapping == {}


# --- cpWER ----------------------------------------------------------------------------------


def test_cpwer_permutation_and_merge():
    ref = {"A": "а бэ вэ", "B": "гэ дэ"}
    assert score.cpwer(ref, {"x": "гэ дэ", "y": "а бэ вэ"})["cpwer"] == 0
    merged = score.cpwer(ref, {"x": "а бэ вэ гэ дэ"})
    # x → A: две вставки; B без пары — два удаления.
    assert merged["errors"] == 4 and merged["words"] == 5 and merged["cpwer"] == pytest.approx(0.8)
    split = score.cpwer({"A": "один два три"}, {"x": "один два", "y": "три"})
    assert split["errors"] == 2  # x → A: удаление «три»; лишний y: вставка


def test_words_normalization():
    assert score.words("Ёлка-палка, ЧТО ж!") == ["елка", "палка", "что", "ж"]
    assert score.wer("Привет, мир.", "привет мир")["wer"] == 0


# --- одна встреча целиком -------------------------------------------------------------------


def _reference():
    return {
        "schema": "mostik.bench.reference", "version": 1, "meeting": "m",
        "speakers": [{"id": "owner", "name": "Алексей Соколов", "role": "owner"},
                     {"id": "r1", "name": "Мария Волкова", "role": "remote"},
                     {"id": "r2", "name": "Игорь Зайцев", "role": "remote"}],
        "turns": [
            {"speaker": "owner", "name": "Алексей Соколов", "start": 1.0, "end": 6.0, "text": "начнём с бюджета сегодня"},
            {"speaker": "r1", "name": "Мария Волкова", "start": 7.0, "end": 12.0, "text": "расходы выросли на треть"},
            {"speaker": "r2", "name": "Игорь Зайцев", "start": 13.0, "end": 13.8, "text": "согласен"},
            {"speaker": "r1", "name": "Мария Волкова", "start": 15.0, "end": 20.0, "text": "предлагаю урезать подписки"},
            {"speaker": "r2", "name": "Игорь Зайцев", "start": 21.0, "end": 27.0, "text": "подписки оставим до весны"},
        ],
    }


def _hyp(turns, sources=None, diarization=None):
    return {"transcript": {"turns": turns, "speaker_name_sources": sources or {}}, "diarization": diarization}


def test_score_meeting_perfect_hypothesis():
    turns = [
        {"speaker": "Я", "source": "mic", "start": 1.0, "end": 6.0, "text": "Начнём с бюджета сегодня."},
        {"speaker": "Мария", "label": "Собеседник 1", "source": "system", "start": 7.0, "end": 12.0,
         "text": "Расходы выросли на треть."},
        {"speaker": "Игорь Зайцев", "label": "Собеседник 2", "source": "system", "start": 13.0, "end": 13.8,
         "text": "Согласен."},
        {"speaker": "Мария", "label": "Собеседник 1", "source": "system", "start": 15.0, "end": 20.0,
         "text": "Предлагаю урезать подписки."},
        {"speaker": "Игорь Зайцев", "label": "Собеседник 2", "source": "system", "start": 21.0, "end": 27.0,
         "text": "Подписки оставим до весны."},
    ]
    diar = [{"start": 7.0, "end": 12.0, "speakers": ["s1"]}, {"start": 13.0, "end": 13.8, "speakers": ["s2"]},
            {"start": 15.0, "end": 20.0, "speakers": ["s1"]}, {"start": 21.0, "end": 27.0, "speakers": ["s2"]}]
    row = score.score_meeting(_reference(), _hyp(turns, {"Собеседник 1": "zoom", "Собеседник 2": "calendar"}, diar))
    assert row["der_system"]["der"] == 0 and row["der_merged"]["der"] == 0
    assert row["cpwer"]["cpwer"] == 0 and row["wer"]["wer"] == 0
    # «Мария» — то же лицо, что «Мария Волкова» (только имя на плитке).
    assert row["names"]["accuracy"] == 1.0 and row["names"]["precision"] == 1.0
    assert set(row["names"]["by_source"]) == {"zoom", "calendar"}
    assert row["owner"]["accuracy"] == 1.0
    assert row["short_turns"]["lt1"] == {"count": 1, "correct": 1, "found": 1}
    assert row["short_turns"]["backchannel"]["count"] == 0
    assert row["echo"]["leak_rate"] == 0 and row["echo"]["echo_turns"] == 0
    assert row["speakers"]["one_speaker_for_all"] is False


def test_score_meeting_one_speaker_wrong_name_and_echo():
    turns = [
        {"speaker": "Я", "source": "mic", "start": 1.0, "end": 6.0, "text": "начнём с бюджета сегодня"},
        # Эхо: речь Марии вернулась в микрофон и осталась как «Я».
        {"speaker": "Я", "source": "mic", "start": 7.1, "end": 12.0, "text": "расходы выросли на треть"},
        {"speaker": "Игорь Зайцев", "label": "Собеседник 1", "source": "system", "start": 7.0, "end": 27.0,
         "text": "расходы выросли на треть согласен предлагаю урезать подписки подписки оставим до весны"},
    ]
    diar = [{"start": 7.0, "end": 27.0, "speakers": ["s1"]}]
    row = score.score_meeting(_reference(), _hyp(turns, {"Собеседник 1": "zoom"}, diar))
    assert row["speakers"]["one_speaker_for_all"] is True
    assert row["names"]["accuracy"] < 0.5  # вся речь Марии подписана «Игорь Зайцев»
    assert row["echo"]["echo_turns"] == 1
    assert row["echo"]["leaked_words"] == 3  # «расходы», «выросли», «треть» (короткие не считаются)
    assert row["der_system"]["confusion"] > 0


def test_short_turn_backchannel_over_long_turn_counts_with_perfect_hypothesis():
    # «Угу» Марии поверх длинной реплики «Я»: голосованием кадров длинная реплика перевешивала.
    ref = {
        "meeting": "bc",
        "speakers": [{"id": "owner", "name": "Алексей Соколов", "role": "owner"},
                     {"id": "r1", "name": "Мария Волкова", "role": "remote"}],
        "turns": [
            {"speaker": "owner", "name": "Алексей Соколов", "start": 5.0, "end": 20.0,
             "text": "рассказываю про план на квартал подробно", "kind": "long"},
            {"speaker": "r1", "name": "Мария Волкова", "start": 10.0, "end": 10.6, "text": "угу", "kind": "backchannel"},
        ],
    }
    turns = [
        {"speaker": "Я", "source": "mic", "start": 5.0, "end": 20.0, "text": "рассказываю про план на квартал подробно"},
        {"speaker": "Мария Волкова", "label": "Собеседник 1", "source": "system", "start": 10.0, "end": 10.6,
         "text": "угу"},
    ]
    row = score.score_meeting(ref, _hyp(turns))
    assert row["der_merged"]["der"] == 0 and row["cpwer"]["cpwer"] == 0
    assert row["short_turns"]["lt1"] == {"count": 1, "correct": 1, "found": 1}
    assert row["short_turns"]["backchannel"] == {"count": 1, "correct": 1, "found": 1}
    # Поддакивание, подписанное «Я» (эхо или пропуск), — ошибка.
    wrong = score.score_meeting(ref, _hyp(turns[:1]))
    assert wrong["short_turns"]["backchannel"] == {"count": 1, "correct": 0, "found": 1}
    agg = score.aggregate([row, wrong])
    assert agg["short_turns"]["backchannel"]["accuracy"] == 0.5


def test_report_formats_shares_by_type_not_size():
    from meetbench import report

    assert report.fmt(1.62) == "162.0 %"
    assert report.fmt(0.05) == "5.0 %"
    assert report.fmt(3, share=False) == "3"
    assert report.fmt(None) == "—"
    good = score.score_meeting(_reference(), _hyp([
        {"speaker": "Я", "source": "mic", "start": 1.0, "end": 6.0, "text": "начнём с бюджета сегодня"}]))
    agg = score.aggregate([good])
    bad = json.loads(json.dumps(agg))
    bad["der_system"]["der"] = (agg["der_system"]["der"] or 0) + 1.2
    text = report.compare({"label": "база", "groups": {"все": agg}}, {"label": "кандидат", "groups": {"все": bad}})
    der_line = next(line for line in text.splitlines() if line.startswith("| DER системной дорожки"))
    assert "+120.0 п.п. хуже" in der_line and " %" in der_line.split("|")[3]


def test_aggregate_weights_by_time_and_words():
    good = score.score_meeting(_reference(), _hyp([
        {"speaker": "Я", "source": "mic", "start": 1.0, "end": 6.0, "text": "начнём с бюджета сегодня"}]))
    agg = score.aggregate([good, good])
    assert agg["meetings"] == 2
    assert agg["der_merged"]["der"] == good["der_merged"]["der"]
    groups = score.groups([good])
    assert "все" in groups


# --- эталон из ручной разметки -------------------------------------------------------------


def test_reference_from_tsv(tmp_path):
    (tmp_path / "reference.tsv").write_text(
        "start\tend\trole\tname\ttext\n"
        "0:01.5\t0:04\towner\tАнтон\tпривет всем\n"
        "4.2\t6.0\tremote\tМария Волкова\t?\n"
        "6.5\t9\tremote\tмария  волкова\tначнём\n", encoding="utf-8")
    data = reference.load(tmp_path)
    assert [t["speaker"] for t in data["turns"]] == ["owner", "r1", "r1"]
    assert data["turns"][0]["start"] == 1.5 and data["turns"][1]["text"] is None
    assert [s["role"] for s in data["speakers"]] == ["owner", "remote"]
    (tmp_path / "bad").mkdir()
    (tmp_path / "bad" / "reference.tsv").write_text("1\t0.5\tremote\tX\n", encoding="utf-8")
    with pytest.raises(ValueError):
        reference.load(tmp_path / "bad")


# --- план встречи: детерминизм --------------------------------------------------------------


def _fake_clips(voice: str, n: int = 14, n_short: int = 3) -> list[scenario.ClipRef]:
    rnd = __import__("random").Random(voice)
    long = [scenario.ClipRef(f"{voice}:{i}", round(rnd.uniform(2.5, 6.0), 3), f"фраза {voice} номер {i}", False)
            for i in range(n)]
    short = [scenario.ClipRef(f"{voice}:s{i}", round(rnd.uniform(0.6, 1.8), 3), "да", True) for i in range(n_short)]
    return long + short


def _plans(seed):
    out = []
    for spec in scenario.specs(seed):
        voices = [f"v{spec.index}-{i}" for i in range(spec.participants)]
        people = scenario.name_people(spec, voices, {}, seed)
        clips = {p.pid: _fake_clips(p.voice, n=24 if p.role == "owner" else 14) for p in people}
        out.append(scenario.plan(spec, people, clips, seed))
    return out


def test_plan_is_deterministic_by_seed():
    first = [json.dumps(p.to_dict(), ensure_ascii=False, sort_keys=True) for p in _plans(7)]
    again = [json.dumps(p.to_dict(), ensure_ascii=False, sort_keys=True) for p in _plans(7)]
    other = [json.dumps(p.to_dict(), ensure_ascii=False, sort_keys=True) for p in _plans(8)]
    assert first == again
    assert first != other


def test_plan_shape():
    plans = _plans(11)
    assert [p.spec.participants for p in plans] == [2] * 4 + [3] * 4 + [5] * 4
    assert sum(p.spec.echo for p in plans) == 6
    kinds = {t.kind for p in plans for t in p.turns}
    assert {"long", "short"} <= kinds
    for plan in plans:
        # Никто не перебивает сам себя.
        by: dict[str, float] = {}
        for turn in sorted(plan.turns, key=lambda t: t.start):
            assert turn.start >= by.get(turn.speaker, -1.0)
            by[turn.speaker] = turn.end
        assert plan.attendees[0]["self"] is True
        names = [p.name for p in plan.people]
        assert len(set(names)) == len(names)
        if plan.spec.ribbon == "none":
            assert plan.ribbon == []
        elif plan.spec.ribbon == "telemost-desktop":
            assert all(e["count"] == plan.spec.participants and not e["active"] for e in plan.ribbon)
        else:
            ats = [e["at"] for e in plan.ribbon]
            assert ats == sorted(ats) and any(e["active"] for e in plan.ribbon)
    # Наложения и перебивания встречаются.
    overlaps = sum(1 for p in plans for a, b in zip(p.turns, p.turns[1:]) if b.start < a.end)
    assert overlaps > 5


def test_ribbon_covers_remote_speech_under_own_tile():
    # Лента окна звонка должна покрывать речь собеседника его плиткой: заложены 5 % пропусков
    # и 6 % чужих плиток, Zoom ещё теряет наложения. Округление точек разреза отдельно от границ
    # пометок раньше съедало половину пометок (покрытие 20–60 %).
    from mostik_engine import speaker_timeline

    shares = []
    for plan in _plans(11):
        if plan.spec.ribbon in ("none", "telemost-desktop"):
            continue
        owner = next(p for p in plan.people if p.role == "owner")
        spans = speaker_timeline.intervals(plan.ribbon, own=[owner.ribbon_name], end=plan.length)
        for person in plan.people:
            if person.role != "remote":
                continue
            speech = scenario.speech_spans(plan.turns, person.pid)
            total = sum(b - a for a, b in speech)
            covered = sum(max(0.0, min(b, s.end) - max(a, s.start))
                          for a, b in speech for s in spans if s.name == person.ribbon_name)
            shares.append(covered / total)
    assert shares and min(shares) >= 0.65
    assert sum(shares) / len(shares) >= 0.8


def test_voice_assignment_unique_and_rich_for_one_on_one():
    specs = scenario.specs(3)
    voices = [f"v{i}" for i in range(60)]
    sizes = {v: (16 if i % 3 == 0 else 10) for i, v in enumerate(voices)}
    genders = {v: "male" for v in voices}
    chosen = scenario.assign_voices(specs, voices, genders, 3, sizes)
    flat = [v for meeting in chosen for v in meeting]
    assert len(flat) == len(set(flat))
    for spec, meeting in zip(specs, chosen):
        assert len(meeting) == spec.participants
        if spec.participants == 2:
            assert sizes[meeting[1]] >= scenario.RICH_CLIPS


# --- звук: часы и синхронизация -------------------------------------------------------------


def test_sync_lines_let_engine_recover_drift():
    from mostik_engine import track_sync

    drift = 0.3 / 3600  # 0,3 с в час
    lines = render.sync_lines(16000 * 300, 16000 * 300, drift, 0.05, "s")
    marks = track_sync.parse(json.dumps(line) for line in lines)
    align = track_sync.fit(track_sync.pairs(marks))
    assert align is not None
    assert align.slope == pytest.approx(1 / (1 + drift), abs=1e-7)
    assert align.offset == pytest.approx(0.05, abs=1e-3)


def test_resample_clock_maps_world_time():
    world = np.zeros(16000 * 20, dtype=np.float32)
    world[16000 * 10] = 1.0  # щелчок на 10-й секунде мира
    drift, offset = 0.001, 0.25
    mic = render.resample_clock(world, drift, offset)
    peak = int(np.argmax(mic))
    # Секунда мира t приходится на сэмпл (t − offset) · RATE · (1 + drift).
    assert peak == pytest.approx((10 - offset) * 16000 * (1 + drift), abs=2)


def _tone_plan(echo: bool) -> tuple[scenario.Plan, dict[str, np.ndarray]]:
    spec = scenario.specs(5)[1 if echo else 0]
    people = scenario.name_people(spec, ["a", "b"], {"a": "male", "b": "female"}, 5)
    rate = 16000
    t = np.arange(int(1.5 * rate)) / rate
    audio = {"a:0": (0.2 * np.sin(2 * np.pi * 220 * t)).astype(np.float32),
             "b:0": (0.2 * np.sin(2 * np.pi * 330 * t)).astype(np.float32)}
    turns = [scenario.Turn("owner", [scenario.Placement("a:0", 1.0, 1.5, "раз")], "long"),
             scenario.Turn("r1", [scenario.Placement("b:0", 3.0, 1.5, "два")], "long")]
    title, attendees = scenario.plan_calendar(spec, people, 5)
    plan = scenario.Plan(spec, people, turns, 6.0, title, attendees,
                         scenario.plan_ribbon(spec, people, turns, 6.0, title, 5))
    return plan, audio


@pytest.mark.skipif(shutil.which("ffmpeg") is None, reason="нет ffmpeg")
def test_render_is_deterministic(tmp_path):
    def digest(folder: Path) -> dict[str, str]:
        return {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(folder.iterdir())}

    for echo in (False, True):
        plan, audio = _tone_plan(echo)
        render.render(plan, audio.__getitem__, tmp_path / f"a{echo}", 5)
        render.render(plan, audio.__getitem__, tmp_path / f"b{echo}", 5)
        assert digest(tmp_path / f"a{echo}") == digest(tmp_path / f"b{echo}")
        manifest = json.loads((tmp_path / f"a{echo}" / "manifest.json").read_text(encoding="utf-8"))
        assert manifest["schema"] == "mostik.meeting" and manifest["attendees"][0]["self"] is True
        assert [s["track"] for s in manifest["recording"]["segments"]] == ["mic", "system"]


@pytest.mark.skipif(shutil.which("ffmpeg") is None, reason="нет ffmpeg")
def test_render_echo_leaks_system_into_mic(tmp_path):
    from meetbench.sources import read_pcm16

    plan, audio = _tone_plan(True)
    plan.spec.echo_atten_db = 12.0
    render.render(plan, audio.__getitem__, tmp_path / "e", 5)
    mic = read_pcm16(tmp_path / "e" / "mic.wav")
    system = read_pcm16(tmp_path / "e" / "system.wav")
    window = slice(int(3.5 * 16000), int(4.2 * 16000))  # говорит только собеседник
    assert np.sqrt(np.mean(system[window] ** 2)) > 0.02
    assert np.sqrt(np.mean(mic[window] ** 2)) > 10 ** (-40 / 20)  # эхо громче шума комнаты (−58 дБFS)


# --- сборка на настоящих датасетах ----------------------------------------------------------


@pytest.mark.slow
def test_build_from_datasets_is_deterministic(tmp_path):
    from meetbench import build, sources

    if not sources.available():
        pytest.skip("нет Common Voice 17 ru или FLEURS ru_ru в кэше Hugging Face")
    cache = Path(__file__).resolve().parent.parent / "bench" / "out" / "meeting-bench" / "clips"
    first = build.build(tmp_path / "a", seed=99, only={0}, cache=cache, log=lambda _: None)
    second = build.build(tmp_path / "b", seed=99, only={0}, cache=cache, log=lambda _: None)
    for a, b in zip(first, second):
        for name in ("mic.wav", "system.wav", "reference.json", "sync.jsonl", "manifest.json"):
            assert (a / name).read_bytes() == (b / name).read_bytes(), name
    ref = reference.load(first[0])
    assert {s["role"] for s in ref["speakers"]} == {"owner", "remote"}
    assert all(t["text"] for t in ref["turns"])


# --- прогон: ключ кэша ---------------------------------------------------------------------


def test_runner_reuses_mic_only_from_same_audio(tmp_path):
    from meetbench import runner

    sibling = tmp_path / "none" / "m"
    sibling.mkdir(parents=True)
    assert not runner.sibling_matches(sibling, "v1-aaa")
    (sibling / ".bench-done").write_text("v1-aaa-cmd1")
    assert runner.sibling_matches(sibling, "v1-aaa")
    assert not runner.sibling_matches(sibling, "v1-bbb")  # тот же код, другой звук
    assert not runner.sibling_matches(sibling, "v1-aa")


def test_runner_code_version_includes_bench_code(tmp_path, monkeypatch):
    from meetbench import runner

    assert Path(runner.__file__).resolve() in runner.BENCH_FILES
    fake = tmp_path / "runner.py"
    fake.write_text("a")
    monkeypatch.setattr(runner, "BENCH_FILES", (fake,))
    first = runner.code_version(None)
    fake.write_text("b")  # другой состав команды — другая версия
    assert runner.code_version(None) != first


def test_room_holdout_keeps_enrollment_clips_out_of_the_meeting():
    """ASR-5: записи для отпечатка не должны звучать во встрече, иначе стенд мерит узнавание той же записи."""
    from meetbench import room

    def turn(speaker, start, end, clips):
        return {"speaker": speaker, "start": start, "end": end, "clips": clips}

    reference = {"speakers": [], "turns": [
        turn("r1", 0, 3, ["a"]), turn("r1", 10, 13, ["b", "c"]), turn("r1", 20, 23, ["a"]),
        turn("r1", 30, 60, ["d"]),  # длинная: остаётся во встрече
        turn("r2", 12, 14, ["x"]),  # накладывается на реплику r1 с b и c — её не вырезать
        turn("owner", 1, 2, ["me"]),  # речь владельца звонка в system.wav не звучит
        turn("r1", 70, 72, ["e"]), turn("r1", 80, 82, ["f"]),
    ]}
    clips, cut = room.holdout_plan(reference, "r1", 3)
    assert clips == ["a", "e", "f"] and cut == [0, 2, 6, 7]
    kept = {c for i, t in enumerate(reference["turns"]) if i not in cut and t["speaker"] == "r1" for c in t["clips"]}
    assert not kept & set(clips)
    assert room.holdout_plan(reference, "r1", 5) is None  # b, c нельзя: рядом чужая речь
    reference["turns"][3]["end"] = 40  # во встрече осталось бы меньше MIN_OWNER_SPEECH_S
    assert room.holdout_plan(reference, "r1", 3) is None


# --- REC-4: профили эха и готовые дорожки ---------------------------------------------------


def test_echo_profiles_change_only_the_leak():
    spec = scenario.specs(5)[1]
    spec.echo_delay_ms, spec.echo_atten_db = 50.0, 12.0
    rng_system = np.random.default_rng(3)
    system = (rng_system.standard_normal(16000 * 4) * 0.1).astype(np.float32)
    leaks, after = {}, {}
    for profile in render.ECHO_PROFILES:
        rng = np.random.default_rng(7)
        leaks[profile] = render.echo_leak(system, spec, rng, profile, 5)
        after[profile] = rng.standard_normal(4)  # что достанется следующим шагам сборки
    assert not leaks["off"].any()
    assert np.allclose(after["off"], after["normal"])  # контроль не сдвигает остальной звук
    # У «жёсткого» эха свой генератор: основной после него не тронут (остальной звук от профиля не зависит).
    assert np.allclose(after["hard"], np.random.default_rng(7).standard_normal(4))
    assert np.sqrt(np.mean(leaks["hard"] ** 2)) > np.sqrt(np.mean(leaks["normal"] ** 2))
    assert np.abs(render.loudspeaker(np.array([0.9], dtype=np.float32), 2.0)).max() < 0.9  # насыщение


def test_runner_reuses_tracks_only_with_same_audio(tmp_path):
    from meetbench import runner

    folder, source, run_dir = tmp_path / "meeting", tmp_path / "source", tmp_path / "run"
    for path in (folder, run_dir):
        path.mkdir()
    (folder / "system.wav").write_bytes(b"system")
    (folder / "mic.wav").write_bytes(b"mic-new")
    for track, audio in (("system", b"system"), ("mic", b"mic-old")):
        (source / f"{track}-transcript").mkdir(parents=True)
        (source / f"{track}-transcript" / "manifest.json").write_text(
            json.dumps({"source": {"sha256": hashlib.sha256(audio).hexdigest()}}), encoding="utf-8")
    assert runner._reuse_tracks(source, run_dir, folder) == ["system-transcript"]
    assert (run_dir / "system-transcript").is_dir() and not (run_dir / "mic-transcript").exists()


def test_runner_options_parse_json_values():
    from meetbench import runner

    assert runner.parse_options(["echo_cancel=false", 'echo_cancel2="mask"', "x=abc"]) == {
        "echo_cancel": False, "echo_cancel2": "mask", "x": "abc"}
