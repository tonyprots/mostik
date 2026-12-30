"""Диктовка и встречи на любом языке списка: модель, склейка, филлеры, инструкции моделям."""
from __future__ import annotations

import json
import re
from pathlib import Path
from types import SimpleNamespace

import pytest

from conftest import FakePool, FakeVerifier, pcm16, tone
from mostik_engine import languages, meeting_ai, meeting_recipes, polish, speech_rules, voice_edit
from mostik_engine.models import ModelPool, RemoteRecognizer, _slot, primary_entry
from mostik_engine.personal_glossary import PersonalGlossary
from mostik_engine.seams import join_windows
from mostik_engine.server import Engine
from mostik_engine.textnorm import question_language
from mostik_engine.whisper_hint import SAMPLE_PHRASES, build_prompt
from test_protocol import Sink

from audio_transcription import catalog  # после mostik_engine: он добавляет копию transcriber в путь
from audio_transcription.fillers import fix_punctuation_spacing, strip_fillers
from audio_transcription.routing import language_route

OTHERS = [code for code in languages.SUPPORTED if code not in ("ru", "en")]
SWIFT = Path(__file__).resolve().parents[2] / "Sources" / "MostikCore" / "DictationLanguages.swift"


def test_codes_from_macos():
    assert [languages.normalize(code) for code in ("de-DE", "nb_NO", "zh-Hans-CN", "fil-PH", "iw", "eo", None)] == [
        "de", "no", "zh", "tl", "he", None, None]


def test_app_and_engine_list_the_same_languages():
    listed = re.findall(r'^\s*\("([a-z]{2})", "', SWIFT.read_text(encoding="utf-8"), re.M)
    assert sorted(listed) == sorted(languages.SUPPORTED)


def _install(hub: Path, entry: catalog.ModelEntry) -> None:
    snapshot = hub / entry.cache_dir / "snapshots" / entry.revision
    snapshot.mkdir(parents=True)
    names = {"parakeet": ("encoder-model.int8.onnx", "decoder_joint-model.int8.onnx"),
             "parakeet-full": ("encoder-model.onnx", "decoder_joint-model.onnx"),
             "whisper-turbo": ("model.safetensors",)}[entry.key]
    for name in names:
        (snapshot / name).write_bytes(b"x")


@pytest.fixture
def hub(tmp_path, monkeypatch) -> Path:
    monkeypatch.setattr(catalog, "hf_cache_dir", lambda: tmp_path / "hub")
    return tmp_path / "hub"


def test_app_and_engine_agree_on_parakeet_languages():
    line = re.search(r"static let parakeet: Set<String> = \[(.*)\]", SWIFT.read_text(encoding="utf-8"))
    assert set(re.findall(r'"([a-z]{2})"', line.group(1))) == catalog.PARAKEET_LANGUAGES
    assert catalog.PARAKEET_LANGUAGES <= set(OTHERS)


def test_parakeet_serves_its_languages_in_dictation_and_meetings(hub):
    _install(hub, catalog.PARAKEET)
    _install(hub, catalog.WHISPER_TURBO)
    for code in catalog.PARAKEET_LANGUAGES:
        assert primary_entry(code) is catalog.PARAKEET
        route = language_route(code)
        assert route.primary == catalog.PARAKEET.spec and route.verifier is None
    assert language_route("en").verifier == catalog.PARAKEET.spec


def test_full_parakeet_installed_before_still_works(hub):
    _install(hub, catalog.PARAKEET_FULL)
    assert primary_entry("de") is catalog.PARAKEET_FULL
    assert language_route("de").primary == language_route("en").verifier == catalog.PARAKEET_FULL.spec
    _install(hub, catalog.PARAKEET)
    assert primary_entry("de") is catalog.PARAKEET


def test_whisper_fills_in_until_parakeet_is_downloaded(hub):
    assert primary_entry("de") is catalog.PARAKEET, "ничего не стоит — просим Parakeet, а не Whisper"
    _install(hub, catalog.WHISPER_TURBO)
    assert primary_entry("de") is catalog.WHISPER_TURBO
    assert language_route("de").primary == catalog.WHISPER_TURBO.spec


def test_whisper_serves_the_other_languages(hub):
    assert primary_entry("ru") is catalog.GIGAAM_RUSSIAN
    assert primary_entry("eo") is None
    for code in set(OTHERS) - catalog.PARAKEET_LANGUAGES:
        assert primary_entry(code) is catalog.WHISPER_TURBO
        assert not ModelPool.silence_safe(code)
        assert language_route(code).primary == catalog.WHISPER_TURBO.spec  # встречи — той же моделью


def test_developer_terms_swap_only_two_files(monkeypatch, hub, mostik_home):
    """«IT-термины»: файлы v4 плюс декодер и joint GigaAM-Dev; без них и без настройки — обычная v4."""
    import mostik_engine.models as models

    v4 = hub / catalog.GIGAAM_RUSSIAN.cache_dir / "snapshots" / catalog.GIGAAM_RUSSIAN.revision
    v4.mkdir(parents=True)
    for name in ("v4_rnnt_encoder.onnx", *models.DEV_PARTS.values()):
        (v4 / name).write_text("v4")
    loaded: list[dict] = []

    def load_model(_name, path, **_kwargs):
        loaded.append({item.name: item.read_text() for item in Path(path).iterdir()})
        return object()

    monkeypatch.setattr(models, "_local_path", lambda _entry: v4)
    monkeypatch.setitem(__import__("sys").modules, "onnx_asr", SimpleNamespace(load_model=load_model))
    pool = ModelPool()
    try:
        models.set_developer_terms(True)
        assert primary_entry("ru") is catalog.GIGAAM_RUSSIAN, "не скачана — диктовка идёт через v4"
        pool.primary("ru")
        dev = hub / models.GIGAAM_DEV.cache_dir / "snapshots" / models.GIGAAM_DEV.revision
        dev.mkdir(parents=True)
        for name in models.DEV_PARTS:
            (dev / name).write_text("dev")
        assert primary_entry("ru") is models.GIGAAM_DEV and not pool.has_primary("ru")
        pool.primary("ru")
        assert pool.loaded() == ["GigaAM-Dev"], "прежняя модель выгружена"
        assert loaded[1] == {"v4_rnnt_encoder.onnx": "v4", **dict.fromkeys(models.DEV_PARTS.values(), "dev")}
        assert primary_entry("en") is catalog.WHISPER_TURBO
        assert language_route("ru").primary == catalog.GIGAAM_RUSSIAN.spec, "встречи — на v4"
        models.set_developer_terms(False)
        pool.primary("ru")
        assert pool.loaded() == [catalog.GIGAAM_RUSSIAN.label]
    finally:
        models.set_developer_terms(False)


def test_developer_terms_in_settings_snapshot():
    from mostik_engine import engine_protocol, model_store
    from mostik_engine.models import DEV_PARTS, GIGAAM_DEV

    assert engine_protocol.parse_settings({"developer_terms": True}) == {"developer_terms": True}
    assert engine_protocol.parse_settings({"developer_terms": "да"}) == {}
    spec = next(item for item in model_store.load_manifest() if item.key == GIGAAM_DEV.key)
    assert (spec.repo, spec.revision, spec.required) == (GIGAAM_DEV.repo, GIGAAM_DEV.revision, False)
    assert {item.path for item in spec.files} == set(DEV_PARTS)


def test_whisper_languages_share_one_recognizer(monkeypatch, hub):
    """Второй RemoteRecognizer над общим процессом забрал бы ответы первого."""
    import mostik_engine.models as models

    made: list[object] = []

    class Remote:
        def __init__(self, *_args, **_kwargs):
            made.append(self)

        def load(self):
            pass

    monkeypatch.setattr(models, "RemoteRecognizer", Remote)
    monkeypatch.setattr(models, "is_cached", lambda _entry: True)
    pool = ModelPool()
    assert pool.primary("uk") is pool.primary("en") is pool.primary("ja")
    assert len(made) == 1 and pool.has_primary("tr") and not pool.has_primary("ru")
    assert pool.loaded() == [catalog.WHISPER_TURBO.label]
    assert _slot("ru") != _slot("de")


def test_dictation_in_german_runs_without_second_model(tmp_path):
    sink = Sink()
    pool = FakePool()
    pool.recognize = lambda *_args, **_kwargs: "Treffen um 8 Uhr."
    engine = Engine(sink, pool=pool, verifier=FakeVerifier(), personal=PersonalGlossary(tmp_path / "g.yaml"))
    session = engine._new_session("s", {"language": "de-DE"}, verify=True)
    assert session.language == "de" and session.verifier is None
    session.append(pcm16(tone(1.5)))
    result = session.finish()
    assert result["text"] == "Treffen um 8 Uhr." and result["language"] == "de" and result["verifier"] == "off" and result["doubts"] == []
    with pytest.raises(Exception, match="не поддерживается"):
        engine._new_session("x", {"language": "eo"}, verify=True)


def test_second_language_gets_its_verifier(tmp_path):
    engine = Engine(Sink(), pool=FakePool(), verifier=FakeVerifier(), personal=PersonalGlossary(tmp_path / "g.yaml"))
    engine._whisper_client = lambda: SimpleNamespace(submit_detect=lambda *_args: None)
    for wanted in (True, False):
        session = engine._new_session("s", {"language": "de", "languages": ["de", "en"]}, verify=wanted)
        assert session.verifier is None
        session.language = "en"  # определился второй язык
        session.on_language(session)
        assert (session.verifier is not None) == wanted


def test_translation_from_hieroglyphs_is_not_suspicious():
    chinese = "请在星期五之前把合同发给王经理，并告诉他会议改到下周二上午十点举行。"
    english = ("Please send the contract to Manager Wang by Friday, and let him know that the meeting "
               "has been moved to next Tuesday at ten in the morning.")
    assert polish.plausible(chinese, english, "plain")
    assert not polish.plausible(chinese, english * 3, "plain")
    assert not polish.plausible("Договор готов.", "Договор готов. " * 10, "plain")


def test_real_words_are_not_fillers():
    for code, text in (("de", "Wir treffen uns um 8 Uhr."), ("pt", "Um dia, um amigo ligou."), ("bg", "И ам, и не ам.")):
        assert strip_fillers(text, code) == (text, 0)
    assert strip_fillers("Hmm, wir gehen.", "de")[0] == "Wir gehen."
    assert strip_fillers("Um, we go.", "en")[0] == "We go."


def test_foreign_punctuation_stays():
    assert fix_punctuation_spacing("Er sagte »Hallo« leise", "de") == "Er sagte »Hallo« leise"
    assert fix_punctuation_spacing("好——我们走", "zh") == "好——我们走"
    assert fix_punctuation_spacing("пункт— про", "ru") == "пункт — про"


def test_windows_join_by_language():
    assert join_windows(["Gracias.", "No quiero nada."], "es") == "Gracias. No quiero nada."
    assert join_windows(["今日は晴れです。", "明日は雨です。"], "ja") == "今日は晴れです。明日は雨です。"
    assert join_windows(["Только у Acme.", "И у Globex."], "ru") == "Только у Acme и у Globex."


def test_speech_rules_skip_other_languages():
    rules = {"commands": True, "scratch": True, "lists": True, "numbers": True}
    text = "Hand one new line zwei"
    assert speech_rules.apply(text, "de", rules) == (text, [])
    assert polish.resolve_self_corrections("um 6 no 8", "de") == "um 6 no 8"
    request = polish.PolishRequest("x", language="de", rules=rules)
    assert polish.finish_text("Ich habe two hundred", request) == "Ich habe two hundred"


@pytest.mark.parametrize("code", OTHERS)
def test_prompts_ask_for_the_spoken_language(code):
    name = languages.NAMES[code]
    pack = polish.StylePack("p", "P", "Be kind")
    prompts = [polish.system_prompt(code, "plain"), polish.pack_prompt(code, pack),
               meeting_ai.map_system(code, "detailed"), meeting_ai.reduce_system(code, "brief")]
    for prompt in prompts:
        assert f"in {name}" in prompt and "Write in English." not in prompt
        assert "расшифровк" not in prompt


def test_russian_and_english_prompts_have_no_extra_rule():
    for code in ("ru", "en"):
        assert languages.localize("Write in English.", code) == "Write in English."
        assert "Language: the source" not in polish.system_prompt(code, "plain")


def test_translation_from_other_languages_goes_to_english_without_russian():
    prompt = polish.translate_prompt("fr", "en")
    assert "transcript in French" in prompt and "written English" in prompt
    assert not re.search("[А-Яа-яЁё]", prompt)
    assert "русск" not in polish.translate_prompt("fr", "ru")  # русский цель только у русского и английского
    assert "Russian" in polish.translate_prompt("ru", "en")


def test_meeting_summary_language(tmp_path):
    def load(text: str, language=None, asked=None) -> str:
        data = {"turns": [{"speaker": "A", "start": 0, "end": 1, "text": text}], "language": language}
        (tmp_path / "transcript.json").write_text(json.dumps(data), encoding="utf-8")
        return meeting_ai.load_transcript(tmp_path, asked).language

    assert load("Hola a todos", "es") == "es"
    assert load("Hola a todos", "es", "de-DE") == "de"
    assert load("今日は", "auto") == "en"  # язык неизвестен и не русский — без русских заголовков
    assert load("Привет всем", "auto") == "ru"


def test_recipe_and_edit_prompts():
    assert "Write in Spanish." in languages.localize(meeting_recipes._SYSTEM["en"], "es")
    assert voice_edit.system_prompt("es") == voice_edit.system_prompt("en")


def test_question_language_never_russian_for_others():
    assert question_language("Що вирішили про бюджет і терміни?") == "en"
    assert question_language("予算はどうなりましたか") == "en"
    assert question_language("Что решили по бюджету?") == "ru"


def test_hint_keeps_the_language_of_speech():
    assert set(SAMPLE_PHRASES) <= set(languages.SUPPORTED)
    assert build_prompt("de", ["Kubernetes"]).startswith("Kubernetes. Gut,")
    assert build_prompt("kn", ["Kubernetes"]) is None
    assert build_prompt(None, ["Kubernetes"]) == "Kubernetes."


def test_warmup_without_second_model(tmp_path):
    sink = Sink()
    engine = Engine(sink, pool=FakePool(), verifier=FakeVerifier(), personal=PersonalGlossary(tmp_path / "g.yaml"))
    assert not engine.verifier_allowed("es") and engine.verifier_allowed("en")
