"""Голос среди других подсказок имени: отпечаток, подтверждение, отказ, прежняя модель.

Имена здесь придуманы, звук — синтетический шум.
"""
from __future__ import annotations

import json
import sys
import types
import wave

import numpy as np
import pytest

from mostik_engine import meeting_speakers as ms
from mostik_engine import model_store, name_evidence as ne
from mostik_engine import voice_print as vp
from mostik_engine import voices as v

NEW, OLD = vp.MODEL_ID, "fluidaudio-wespeaker-v2-256"
ONE = "Собеседник 1"


def vec(cosine: float) -> list[float]:
    """Вектор с заданной похожестью на [1, 0]."""
    return [cosine, (1 - cosine * cosine) ** 0.5]


def heard(cosine: float, *, seconds: float = 60, model: str = NEW) -> v.Heard:
    return v.Heard("2026-10-11-100000", model, clusters={ONE: {"vector": vec(cosine), "seconds": seconds}})


@pytest.fixture
def store(tmp_path) -> v.VoiceStore:
    return v.VoiceStore(tmp_path / "voices")


def teach(store: v.VoiceStore, name: str = "Иван Петров", *, samples: int = 2, model: str = NEW) -> None:
    for index in range(samples):
        store.add_sample(name, vec(1), model=model, seconds=60, meeting=f"m{index}")


def decide(voice: v.Heard, store: v.VoiceStore, *others: ne.NameEvidence) -> ne.Decision:
    return ne.decide([*others, *v.clues(voice, others, store)])


def seen(name: str = "Иван Петров", confidence: float = 0.95) -> ne.NameEvidence:
    return ne.evidence(ONE, name, "window", confidence, "окно звонка")


# --- голос и другие источники -------------------------------------------------


def test_voice_alone_only_suggests(store):
    teach(store)
    voice = heard(0.95)
    assert ONE not in decide(voice, store).named
    assert voice.suggestions[ONE]["name"] == "Иван Петров"


def test_voice_confirms_and_repeats_nobody(store):
    teach(store)
    voice = heard(v.PRINT_LIMITS.agree + 0.02)  # ниже порога подсказки, но имя уже назвали
    clues = v.clues(voice, [seen()], store)
    assert [(c.name, c.denies) for c in clues] == [("Иван Петров", False)] and not voice.suggestions


def test_other_voice_removes_guess_and_seen_name(store):
    teach(store)
    guess = ne.evidence(ONE, "Иван Петров", "calendar")
    assert ONE in ne.decide([guess]).named
    assert ONE not in decide(heard(0.0), store, guess).named
    assert ONE not in decide(heard(0.0), store, seen()).named


def test_one_sample_does_not_overrule_the_call_window(store):
    teach(store, samples=1)
    assert decide(heard(0.0), store, seen()).named[ONE].name == "Иван Петров"
    assert ONE not in decide(heard(0.0), store, ne.evidence(ONE, "Иван Петров", "calendar")).named


def test_short_speech_and_unsure_score_do_not_deny(store):
    teach(store)
    assert v.clues(heard(0.0, seconds=6), [seen()], store) == []
    middle = (v.PRINT_LIMITS.deny + v.PRINT_LIMITS.agree) / 2
    assert v.clues(heard(middle), [seen()], store) == []


def test_unknown_name_gets_no_verdict(store):
    teach(store)
    assert v.clues(heard(0.0), [seen("Мария Котова")], store) == []


# --- запись --------------------------------------------------------------------


def test_listening_and_comparing_write_nothing(store):
    teach(store)
    before = sorted(store.root.rglob("*")), store.people()
    v.clues(heard(0.95), [seen()], store)
    assert (sorted(store.root.rglob("*")), store.people()) == before


def test_name_from_the_call_teaches_nobody(store):
    """Согласие обещает: отпечаток появляется, только когда говорящего назвал пользователь."""
    teach(store)
    voice = heard(0.95)
    decision = decide(voice, store, seen())
    block = v.keep(voice, store, named=decision.named)
    assert [(p["name"], p["samples"]) for p in store.people()] == [("Иван Петров", 2)]
    assert block["pending"] == [ONE] and block["suggestions"] == []  # имя уже стоит — не спрашиваем


# --- «Запомнить голос» ---------------------------------------------------------------


def offered(voice: v.Heard, store: v.VoiceStore, *others: ne.NameEvidence) -> list[str]:
    decision = decide(voice, store, *others)
    return v.keep(voice, store, named=decision.named)["offer"]


def test_offer_for_a_named_speaker_with_unknown_voice(store):
    assert offered(heard(0.9), store, seen()) == [ONE]
    assert offered(heard(0.9), store) == []  # имени нет — запоминать некого


def test_no_offer_for_a_known_or_doubted_voice(store):
    teach(store)
    assert offered(heard(0.9), store, seen()) == []
    assert offered(heard(0.9), store, seen("Мария Котова")) == []  # голос похож на Ивана, а имя другое


def test_pressing_the_offer_teaches_the_voice(tmp_path, mostik_home):
    store, folder = v.VoiceStore(), tmp_path / "2026-10-11-100000"
    folder.mkdir()
    voice = heard(0.9)
    decision = decide(voice, store, seen())
    block = v.keep(voice, store, named=decision.named)
    (folder / "transcript.json").write_text(json.dumps({
        "id": folder.name, "speaker_names": {ONE: "Иван Петров"}, "speaker_name_sources": {ONE: "window"}, "voices": block,
        "turns": [{"id": 0, "speaker": "Иван Петров", "label": ONE, "source": "system", "start": 0, "end": 9, "text": "Да."}],
    }, ensure_ascii=False), encoding="utf-8")
    assert store.people() == []
    result = ms.rename(folder, ONE, "Иван Петров", remember=True)  # то же имя: это и шлёт кнопка
    assert result["person"]["name"] == "Иван Петров" and store.people()[0]["samples"] == 1
    saved = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    assert saved["speaker_name_sources"] == {ONE: "manual"}


def test_wipe_removes_the_offer(tmp_path):
    path = tmp_path / "m" / "transcript.json"
    path.parent.mkdir()
    path.write_text(json.dumps({"voices": {"suggestions": [], "pending": [ONE], "offer": [ONE]}}), encoding="utf-8")
    assert v.drop_person_suggestions(tmp_path) == 1
    assert json.loads(path.read_text(encoding="utf-8"))["voices"]["offer"] == []


@pytest.mark.parametrize("merge", [False, True])
def test_forget_after_rename_finds_old_clues(store, tmp_path, merge):
    teach(store)
    if merge:
        store.add_sample("Иван Сидоров", vec(0.2), model=NEW, seconds=60, meeting="x")
    person = next(p for p in store.people() if p["name"] == "Иван Петров")
    path = tmp_path / "m" / "transcript.json"
    path.parent.mkdir()
    voice = heard(0.95)
    clues = v.clues(voice, [], store)
    path.write_text(json.dumps({"voices": v.keep(voice, store), "speaker_evidence": [c.to_dict() for c in clues]}), encoding="utf-8")
    result = store.rename(person["id"], "Иван Сидоров")
    v.rename_person_suggestions(tmp_path, person["id"], "Иван Петров", result["person_id"], result["name"])
    v.drop_person_suggestions(tmp_path, result["person_id"], result["name"])
    document = json.loads(path.read_text(encoding="utf-8"))
    assert document["voices"]["suggestions"] == [] and document["speaker_evidence"] == []


# --- прежняя модель --------------------------------------------------------------


def test_people_of_the_old_model_are_still_recognised(store):
    teach(store, model=OLD)
    voice = heard(0.1)
    assert v.suggest(voice, store) == {}
    voice.old_model, voice.old = OLD, {ONE: vec(0.9)}
    assert v.suggest(voice, store)[ONE]["name"] == "Иван Петров"
    v.keep(voice, store)
    assert store.load_pending(voice.meeting)["model"] == NEW  # прежние векторы на диск не идут


def test_old_samples_do_not_matter_once_there_are_new(store):
    teach(store, samples=1)
    store.add_sample("Иван Петров", vec(1), model=OLD, seconds=60, meeting="old")
    voice = heard(0.0)
    voice.old_model, voice.old = OLD, {ONE: vec(1)}
    assert v.suggest(voice, store) == {} and not store.only_old(NEW)


TURNS = [{"label": ONE, "speaker": ONE, "track": "system", "start": 0.0, "end": 20.0, "text": "Да."}]


@pytest.mark.parametrize("broken", [False, True])
def test_listen_uses_the_print_and_falls_back(tmp_path, monkeypatch, store, broken):
    def embed(path, audio, spans):
        if broken:
            raise ValueError("дорожка не PCM16")
        return {label: vec(1) for label in spans}

    monkeypatch.setattr(vp, "model_path", lambda: tmp_path / "b3.onnx")
    monkeypatch.setattr(vp, "embed", embed)
    stub = v.StubEmbedder({ONE: "иван"})
    turns = [{**TURNS[0], "source": "system"}]
    result = v.listen("m", tmp_path / "s.wav", turns, embedder=stub, store=store)
    assert list(result.clusters) == [ONE]
    assert result.model == (stub.model_id if broken else NEW) and result.old == {}


# --- отпечаток --------------------------------------------------------------------


def write(path, samples, rate=vp.RATE, channels=1):
    with wave.open(str(path), "wb") as handle:
        handle.setnchannels(channels)
        handle.setsampwidth(2)
        handle.setframerate(rate)
        handle.writeframes((np.clip(samples, -1, 1) * 32767).astype("<i2").tobytes())
    return path


def noise(seconds, level=0.1):
    return np.random.default_rng(1).normal(0, level, int(seconds * vp.RATE)).astype(np.float32)


def test_speech_drops_silence_and_is_capped(tmp_path):
    audio = write(tmp_path / "a.wav", np.concatenate([noise(5), np.zeros(5 * vp.RATE), noise(5), noise(100)]))
    assert len(vp.speech(audio, [(0, 15)])) == pytest.approx(10 * vp.RATE, rel=0.01)
    assert len(vp.speech(audio, [(15, 115)])) == int(vp.MAX_CHUNKS * vp.CHUNK_S * vp.RATE)
    assert len(vp.speech(audio, [(5, 10)])) == 0 and len(vp.speech(audio, [(500, 510)])) == 0


def test_speech_refuses_other_formats(tmp_path):
    with pytest.raises(ValueError):
        vp.speech(write(tmp_path / "a.wav", noise(1), rate=48_000), [(0, 1)])


def test_chunks_keep_only_long_enough_tail():
    assert [len(c) / vp.RATE for c in vp.chunks(noise(15))] == [6, 6, 3]
    assert [len(c) / vp.RATE for c in vp.chunks(noise(14))] == [6, 6]


def test_center_ignores_a_stray_chunk():
    vectors = np.array([[1, 0], [2, 0.1], [1, -0.1], [-0.2, 1]], dtype=np.float32)
    assert vp.center(vectors)[0] > 0.999


def test_embed_runs_the_model_on_every_label(tmp_path, monkeypatch):
    class Session:
        def __init__(self, *args, **kwargs): ...
        def get_inputs(self):
            return [types.SimpleNamespace(name="pcm")]
        def run(self, _, feed):
            assert feed["pcm"].shape == (1, 6 * vp.RATE) and feed["pcm"].dtype == np.float32
            return [np.array([[3.0, 4.0]], dtype=np.float32)]

    monkeypatch.setitem(sys.modules, "onnxruntime",
                        types.SimpleNamespace(SessionOptions=types.SimpleNamespace, InferenceSession=Session))
    audio = write(tmp_path / "a.wav", noise(12))
    result = vp.embed(tmp_path / "b3.onnx", audio, {ONE: [(0, 12)], "Собеседник 2": [(0, 1)]})
    assert list(result) == [ONE] and result[ONE] == pytest.approx([0.6, 0.8])


def test_manifest_pins_the_model():
    spec = next(s for s in model_store.load_manifest() if s.key == vp.KEY)
    assert (spec.repo, spec.revision, spec.purpose, spec.required) == (vp.REPO, vp.REVISION, "voice", False)
    assert [f.path for f in spec.files] == [vp.FILE]
