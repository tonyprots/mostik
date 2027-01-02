"""Отбор сомнений на синтетических парах основная/проверяющая."""
from __future__ import annotations

import pytest

from mostik_engine import wordlists
from mostik_engine.doubts import DEFAULT_LIMIT, TermIndex, analyze, rejected_keys, select_doubts

from audio_transcription.glossary import GlossaryEntry
from audio_transcription.models import ReviewItem, Segment


# Вместо /usr/share/dict/words: в Linux его нет, а в macOS он большой.
ENGLISH = frozenset(
    "python parakeet snowman keynote slides slide video alpha beta gamma delta epsilon zeta eta button push pushed the "
    "snapshot news reader scanner".split())


@pytest.fixture(autouse=True)
def english_words(monkeypatch):
    monkeypatch.setattr(wordlists, "_english_words", lambda: ENGLISH)


def seg(text: str, start: float = 0.0, end: float = 5.0) -> Segment:
    return Segment(start, end, text)


def run(primary: list[str], verifier: list[str], **kwargs):
    p = [seg(text, i * 5.0, i * 5.0 + 5.0) for i, text in enumerate(primary)]
    v = [seg(text, i * 5.0, i * 5.0 + 5.0) for i, text in enumerate(verifier)]
    return analyze(p, v, language="ru", **kwargs)


def test_latin_on_verifier_side_is_doubt():
    result = run(["Мы используем паракит для английского."], ["Мы используем Parakeet для английского."])
    assert len(result.doubts) == 1
    doubt = result.doubts[0]
    assert doubt.kind == "latin"
    assert doubt.suggestion == "Parakeet"
    assert "паракит" in doubt.heard


def test_plain_word_disagreement_is_not_doubt():
    result = run(["Вчера мы купили дом у реки."], ["Вчера мы купили том у реки."])
    assert result.doubts == []
    assert result.review_items >= 1


def test_fillers_and_numbers_are_not_doubts():
    result = run(["Ну это стоит двадцать пять рублей."], ["Это стоит 25 рублей."])
    assert result.doubts == []


def test_project_term_ranks_first_and_gives_canonical():
    primary = ["Сервис запускает лончди, а потом пишет в Redis лог."]
    verifier = ["Сервис запускает launch dee, а потом пишет в Redis log."]
    result = run(primary, verifier, project_terms=["launchd"])
    assert result.doubts, "ожидалось сомнение на термине проекта"
    first = result.doubts[0]
    assert first.kind == "project"
    assert first.suggestion == "launchd"


def test_personal_alias_gives_canonical_suggestion():
    notion = GlossaryEntry("Notion", ("ноушн",), auto_apply=False)
    result = run(["Открой наушн и найди страницу."], ["Открой Nation и найди страницу."], personal=[notion])
    assert [d.kind for d in result.doubts] == ["personal"]
    assert result.doubts[0].suggestion == "Notion"


def test_verifier_canonical_becomes_correction_not_doubt():
    claude = GlossaryEntry("Claude", ("клод",), auto_apply=True)
    result = run(["Спроси клот про это."], ["Спроси Claude про это."], personal=[claude])
    assert [(c.before, c.after) for c in result.corrections] == [("клот", "Claude")]
    assert "Claude" in result.segments[0].text
    assert result.doubts == []


def test_primary_already_wrote_canonical_is_not_doubt():
    astra = GlossaryEntry("Искра", ("искра",), auto_apply=True)
    result = run(["Мы ставим Искра на сервер."], ["Мы ставим искрит на сервер."], personal=[astra])
    assert result.doubts == []


def test_proper_noun_only_from_verifier():
    result = run(["Мы были в бразилии летом."], ["Мы были в Бразилии летом."])
    # Регистр не расхождение: нормализация сводит их, спорить не о чем.
    assert result.doubts == []
    # Чужое имя от второй модели — догадка: человеку его не советуем, места разбирает полировщик.
    result = run(["Мы ходили к маше вечером."], ["Мы ходили к Саше вечером."])
    assert result.doubts == []


def test_capital_at_sentence_start_is_not_proper_noun():
    result = run(["Дом стоит у реки."], ["Том стоит у реки."])
    assert result.doubts == []


def test_long_verifier_hallucination_is_dropped():
    result = run(["Э-э."], ["у нас есть activity у нас есть классы у нас есть дел по горло"])
    assert result.doubts == []


def test_same_time_written_differently():
    result = run(["Встреча в 8:00 утра."], ["Встреча в 8 утра."])
    assert result.doubts == []


def test_limit_and_ranking_by_weight():
    primary = [f"Подключи сервис номер {name} сегодня." for name in ("элфа", "бэта", "гэмма", "дэльта", "эпсайлон", "зэта", "иэта")]
    verifier = [f"Подключи сервис номер {name} сегодня." for name in ("Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta")]
    result = run(primary, verifier)
    assert len(result.doubts) == DEFAULT_LIMIT
    assert result.candidates == 7
    limited = run(primary, verifier, limit=2)
    assert len(limited.doubts) == 2


def test_no_verifier_means_no_doubts():
    result = analyze([seg("Привет, мир.")], None, language="ru")
    assert result.doubts == [] and result.corrections == []
    assert result.segments[0].text == "Привет, мир."


def test_term_index_phonetic_and_exact():
    index = TermIndex(["Parakeet", "launchd", "VAD"], [GlossaryEntry("Obsidian", ("обсидиан",))])
    assert index.match("пара кит").canonical == "Parakeet"
    assert index.match("vad").canonical == "VAD"
    hit = index.match("обсидиан")
    assert hit.canonical == "Obsidian" and hit.source == "personal"
    assert index.match("корова") is None


def test_select_doubts_dedupes_and_skips_empty_suggestion():
    item = ReviewItem(
        start=0.0, end=1.0, readable_text="про Python тут", comparison_text="про ∅ тут",
        similarity=0.0, differing_tokens=(), reason="", weight=1, kind="substantive",
        primary_span="Python", verifier_span="",
    )
    doubts, total = select_doubts([item, item], TermIndex())
    assert doubts == [] and total == 0
    twin = ReviewItem(
        start=0.0, end=1.0, readable_text="про пайтон тут", comparison_text="про Python тут",
        similarity=0.2, differing_tokens=(), reason="", weight=1, kind="substantive",
        primary_span="пайтон", verifier_span="Python",
    )
    doubts, total = select_doubts([twin, twin], TermIndex())
    assert len(doubts) == 1 and total == 1
    assert doubts[0].to_dict()["heard"] == "пайтон"


def test_select_doubts_skips_rejected_pairs():
    """C5: отклонённая пара «услышано → вариант» больше не становится сомнением, другие — да."""
    twin = ReviewItem(
        start=0.0, end=1.0, readable_text="про пайтон тут", comparison_text="про Python тут",
        similarity=0.2, differing_tokens=(), reason="", weight=1, kind="substantive",
        primary_span="пайтон", verifier_span="Python",
    )
    assert len(select_doubts([twin], TermIndex())[0]) == 1
    rejected = rejected_keys([("Пайтон", "python")])
    assert select_doubts([twin], TermIndex(), rejected=rejected) == ([], 0)
    other = rejected_keys([("пайтон", "Pyton")])
    assert len(select_doubts([twin], TermIndex(), rejected=other)[0]) == 1


def test_english_by_ear_takes_verifier_english():
    result = run(["Тут написано Push the Bataun, это можно убрать."],
                 ["Тут написано Pushed the button, это можно убрать."])
    assert "Pushed the button" in result.segments[0].text
    assert "Bataun" not in result.segments[0].text
    assert result.corrections and {c.rule for c in result.corrections} == {"verifier_latin"}
    assert result.doubts == []


def test_cyrillic_verifier_does_not_replace_latin():
    result = run(["Открой Zoom и подключись."], ["Открой зум и подключись."])
    assert "Zoom" in result.segments[0].text
    assert not [c for c in result.corrections if c.rule == "verifier_latin"]


def test_latin_glossary_term_on_primary_side_stays():
    result = run(["Обнови parakeet_tdt в движке."], ["Обнови parakeet tet в движке."],
                 project_terms=["parakeet_tdt"])
    assert "parakeet_tdt" in result.segments[0].text


def test_english_replacement_only_for_russian():
    p = [seg("Push the Bataun here.")]
    v = [seg("Pushed the button here.")]
    result = analyze(p, v, language="en")
    assert "Bataun" in result.segments[0].text


def test_counting_from_raz_matches_digits():
    # «Раз, два, … десять» против «1, 2, … 10» — один и тот же счёт, а не расхождение.
    junk = GlossaryEntry("5,", ("тут пять,",), auto_apply=True)
    result = run(["Раз, два, три, четыре, пять, шесть, семь, восемь, девять, десять."],
                 ["1, 2, 3, 4, 5, 6, 7, 8, 9, 10."], personal=[junk])
    assert result.doubts == []


def test_raz_outside_counting_stays_a_word():
    result = run(["Сделай это ещё раз и всё."], ["Сделай это ещё 1 и всё."])
    assert "ещё раз" in result.segments[0].text
    assert result.doubts == []  # цифра против слова — не вопрос пользователю


def test_number_spelling_is_not_a_doubt():
    # Примеры: проверяющая пишет число цифрами, основная — словами. Это решает правило
    # «числа цифрами», а не пользователь.
    for primary, verifier in [("тринадцать, четырнадцать, пятнадцать.", "13, 13, 15."),
                              ("Тринадцатый нормально, четырнадцатый", "13 нормальный, 14"),
                              ("Двадцать первый", "21"), ("Тридцать второго", "до 2-3"),
                              ("6 000", "шести тысяч"), ("Главное, семей два", "угол на 7-2,")]:
        assert select_doubts([_item(primary, verifier)], TermIndex())[0] == [], primary


def test_term_hit_replaces_only_its_piece():
    # Термин совпал в двух словах длинного расхождения: заменять их, а не весь фрагмент.
    notion = GlossaryEntry("Notion", ("ноушн",), auto_apply=False)
    result = run(["Вчера мы открыли наушн и долго искали нужную страницу там."],
                 ["Вчера в открытом Nation долго искали страничку."], personal=[notion])
    assert [(d.heard, d.suggestion) for d in result.doubts] == [("наушн", "Notion")]


def test_verifier_only_term_in_long_span_is_dropped():
    # Термин только у проверяющей, а основная разошлась на всю фразу: точного места нет.
    claude = GlossaryEntry("Claude", (), auto_apply=False)
    items = [ReviewItem(0.0, 5.0, "x", "x", 0.2, (), "r", primary_span="мы потом все вместе пошли домой ужинать",
                        verifier_span="Claude")]
    assert select_doubts(items, TermIndex((), [claude]))[0] == []


def test_verifier_only_term_in_short_span_is_kept():
    claude = GlossaryEntry("Claude", (), auto_apply=False)
    items = [ReviewItem(0.0, 5.0, "x", "x", 0.2, (), "r", primary_span="клот", verifier_span="Claude")]
    doubts, _ = select_doubts(items, TermIndex((), [claude]))
    assert [(d.heard, d.suggestion) for d in doubts] == [("клот", "Claude")]


def _item(primary: str, verifier: str) -> ReviewItem:
    return ReviewItem(0.0, 5.0, "x", "x", 0.2, (), "r", primary_span=primary, verifier_span=verifier)


def test_primary_wrote_term_inside_long_span_is_not_doubt():
    # Основная уже написала «Короче», а сомнение предлагало заменить им весь фрагмент.
    items = [_item("CRM. Короче, CRM API, Plint and Run, SDK", "CRM, короче, CRM, API, Flint and Run")]
    assert select_doubts(items, TermIndex(["Короче", "API"]))[0] == []


def test_verifier_only_term_does_not_swallow_neighbours():
    # «не вар четыре» → WorkSpace съел бы «четыре»; «истории про отпуск годовых» → History — полфразы.
    items = [_item("не вар четыре.", "Workspace четыре."),
             _item("истории про отпуск годовых", "история про отпуск, годовых")]
    assert select_doubts(items, TermIndex(["WorkSpace", "History"]))[0] == []


def test_same_term_on_both_sides_replaces_primary_piece():
    items = [_item("Slids. Восемнадцатый, семнадцатый, шестнадцатый", "Slides 18, 17, 16")]
    doubts, _ = select_doubts(items, TermIndex(["Slides"]))
    assert [(d.heard, d.suggestion) for d in doubts] == [("Slids", "Slides")]


def test_russian_word_is_not_a_plain_english_project_word():
    # «видео» → video: русское слово, а не ошибка термина. Латинская опечатка того же слова — сомнение.
    index = TermIndex(["video", "slides"])
    assert index.match("видео") is None
    assert select_doubts([_item("видео,", "video,")], index)[0] == []
    assert index.match("Slids") is not None


# Пары того же рода, что на записи 2026-10-20: проверяющая сдвинулась по фразе и выдала непохожие слова.
NOISE_PAIRS = [
    ("выходятся", "Jira"),
    ("минут. Потом", "на ветку ореху. Про Dashboard"),
    ("Сначала я проверяю, ты", "Дверь открывали"),
    ("Деплойнг.", "API Deploying, деплой"),
    ("Cloud Storage.", "клауд-сторадж."),
    ("CRM.", "ЦРМ,"),
    ("подрядчика нормально.", "подрядчики нормальные. Про Риту."),
]


def test_unlike_sounding_pairs_are_not_doubts():
    for primary, verifier in NOISE_PAIRS:
        assert select_doubts([_item(primary, verifier)], TermIndex())[0] == [], (primary, verifier)


# Мусор в сомнениях — выдуманные примеры по образцу типовых сбоев.

def test_empty_heard_is_never_a_doubt():
    android = GlossaryEntry("Android", (), auto_apply=False)
    for heard in ("", " ", "—"):
        assert select_doubts([_item(heard, "Android")], TermIndex((), [android]))[0] == [], heard
    assert select_doubts([_item("", "Триональю")], TermIndex())[0] == []


def test_verifier_only_term_must_sound_alike():
    # «История» → «Искра»: термин только у проверяющей, а по звучанию не похоже — сдвиг пары.
    astra = GlossaryEntry("Искра", ("искро",), auto_apply=False)
    assert select_doubts([_item("История", "Искра")], TermIndex((), [astra]))[0] == []


def test_fillers_on_edges_are_trimmed():
    # «Мммм... Rubook» — междометие проверяющей не входит в вариант; «… Угу» — в услышанное.
    doubts, _ = select_doubts([_item("Рубук", "Мммм... Rubook")], TermIndex(["Rubook"]))
    assert [(d.heard, d.suggestion) for d in doubts] == [("Рубук", "Rubook")]
    doubts, _ = select_doubts([_item("Сноумен. Угу", "Snowman.")], TermIndex())
    assert [d.heard for d in doubts] == ["Сноумен."]


def test_number_against_number_is_not_a_doubt():
    # «шестидесятый» → «шести тысяч»: спор о числе, даже если число совпало со словарём по звучанию.
    entry = GlossaryEntry("шести тысяч", (), auto_apply=False)
    assert select_doubts([_item("шестидесятый", "шести тысяч")], TermIndex((), [entry]))[0] == []


def test_same_word_beside_a_number_is_not_a_doubt():
    # «Итерациях» → «Итерация 310,»: то же слово в другой форме, рядом число.
    assert select_doubts([_item("Итерациях", "Итерация 310,")], TermIndex())[0] == []


def test_function_word_is_not_a_proper_noun():
    item = ReviewItem(0.0, 5.0, "сказал но потом", "сказал На потом", 0.2, (), "r",
                      primary_span="но", verifier_span="На")
    assert select_doubts([item], TermIndex())[0] == []


def test_one_suggestion_once_per_dictation():
    # Один термин в двух местах диктовки — один вопрос: ответ на него решает оба.
    items = [_item("Рубук", "Rubook"), _item("Рубука.", "Rubook,")]
    doubts, _ = select_doubts(items, TermIndex(["Rubook"]))
    assert [d.suggestion for d in doubts] == ["Rubook"]


def test_real_mishearings_survive_the_cleanup():
    for heard, suggestion in [("Сноумен", "Snowman"), ("снэпшот", "Snapshot"), ("ньюс ридер", "news reader")]:
        assert len(select_doubts([_item(heard, suggestion)], TermIndex())[0]) == 1, heard
    claude = GlossaryEntry("Claude", (), auto_apply=False)
    assert len(select_doubts([_item("клот", "Claude")], TermIndex((), [claude]))[0]) == 1


@pytest.mark.parametrize("heard, suggestion, why", [
    ("редис", "Redis", "обычное русское слово, хоть термин и есть в словаре"),
    ("ворон", "Voron", "обычное слово на слух близко к термину"),
    ("новые виджеты", "Widgets", "рядом обычное слово — место неточное"),
    ("сканер,", "scanner", "перевод, а не ошибка"),
    ("берёзке", "Берёзка", "та же основа"),
    ("Ты", "Тая", "имя вместо местоимения"),
    ("Зелёнкин", "Зеленский", "русская догадка второй модели"),
    ("фурбикс", "Furbix", "английское написание, которого никто не знает"),
    ("ВТО", "VTO", "та же аббревиатура латиницей"),
    ("Parser", "Parcer", "латиница на незнакомую латиницу"),
    ("снэпшот. Потом", "Snapshot", "внутри точка: это два места"),
])
def test_noise_never_becomes_advice(heard, suggestion, why):
    terms = TermIndex(["Voron", "Тая", "Widgets"], [GlossaryEntry("Redis", (), auto_apply=True)])
    assert select_doubts([_item(heard, suggestion)], terms)[0] == [], why


def test_russian_lexicon_knows_forms_but_not_loan_names():
    for word in ("редис", "редисом", "ворон", "сканеры", "Берёзы"):
        assert wordlists.is_russian_word(word), word
    for word in ("снэпшот", "гитхаб", "клод", "parser", ""):
        assert not wordlists.is_russian_word(word), word


def test_russian_word_near_personal_english_term_is_translation():
    # «продукте» → product: по звучанию близко, но обе модели слышали русское слово.
    product = GlossaryEntry("product", (), auto_apply=False)
    assert select_doubts([_item("продукте", "продукты")], TermIndex((), [product]))[0] == []
    # Алиас кириллицей, заведённый самим пользователем, остаётся вопросом.
    notion = GlossaryEntry("Notion", ("ноушн",), auto_apply=False)
    assert len(select_doubts([_item("ноушн", "наушн")], TermIndex((), [notion]))[0]) == 1


def test_names_already_written_by_primary_are_not_doubts():
    item = ReviewItem(0.0, 5.0, "Летали в Лиссабон, Оренбург, потом домой", "Летали в Лиссабонс, Арендук, потом домой",
                      0.2, (), "r", primary_span="Лиссабон, Оренбург,", verifier_span="Лиссабонс, Арендук,")
    assert select_doubts([item], TermIndex())[0] == []
    item = ReviewItem(0.0, 5.0, "Говорили с Гленом Гульдом, долго", "Говорили Гленном Гульдам, долго",
                      0.2, (), "r", primary_span="с Гленом Гульдом,", verifier_span="Гленном Гульдам,")
    assert select_doubts([item], TermIndex())[0] == []


def test_disputes_hold_ordinary_words_both_models_heard():
    """Обычное слово — не сомнение для человека, но спорное место для полировщика: решает смысл."""
    result = run(["Мастер возился с ржавой отчилкой весь день."], ["Мастер возился с ржавой точилкой весь день."])
    assert result.doubts == [] and result.disputes == [("отчилкой", "точилкой")]


def test_disputes_skip_spelling_numbers_and_ambiguous_places():
    assert run(["Ёлка стоит во дворе."], ["Елка стоит во дворе."]).disputes == []
    assert run(["Встреча в девять утра."], ["Встреча в 9 утра."]).disputes == []
    assert run(["Встреча в девять утра."], ["Встреча в десять утра."]).disputes == []
    assert run(["Дом у леса, а дом у реки."], ["Дым у леса, а дом у реки."]).disputes == []
    assert run(["Кот спит, и кот ест."], ["Кот спит, и код ест."]).disputes == []


def test_disputes_never_carry_unspoken_glossary_terms():
    """Вариант — услышанное второй моделью: полировщик бывает облачным, словарь туда не уходит."""
    result = run(["Запусти пара кит сейчас."], ["Запусти паракит сейчас."], project_terms=["Parakeet"])
    assert all("Parakeet" not in pair for pair in result.disputes)


def test_disputes_respect_rejected_pairs():
    pair = ("отчилкой", "точилкой")
    result = run(["Возился с отчилкой весь день."], ["Возился с точилкой весь день."], rejected=rejected_keys([pair]))
    assert result.disputes == []


def test_english_number_words_are_not_disputes():
    result = analyze([seg("The meeting has fifteen people today.")], [seg("The meeting has fifty people today.")], language="en")
    assert result.disputes == []
