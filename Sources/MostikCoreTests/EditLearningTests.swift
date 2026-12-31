import Foundation
import MostikCore

/// Обучение на правках (L1): где в поле вставка и во что её превратили; язык диктовки (L5).
func runEditLearningTests() {
    // Одна всплывашка: с сомнениями ведёт плашка, карточка «Слово распознано не так?» молчит.
    check(!LearnPromptPolicy.showsSpellingChip(doubts: 2, corrections: 1), "сомнения — только плашка")
    check(!LearnPromptPolicy.showsSpellingChip(doubts: 0, corrections: 0), "нечего запоминать")
    check(LearnPromptPolicy.showsSpellingChip(doubts: 0, corrections: 1), "правки словаря без сомнений — «поправить слово» в плашке")

    // Карточка — о слове, поправленном сейчас, а не о старом предложении без ответа.
    do {
        let old = GlossarySuggestion(heard: "гигам", canonical: "GigaAM", count: 2)
        let new = GlossarySuggestion(heard: "клод", canonical: "Claude", count: 2)
        equal(LearnPromptPolicy.card(before: [old], after: [old], shown: []), nil, "правка другого слова — молчим")
        equal(LearnPromptPolicy.card(before: [old], after: [new, old], shown: []), new, "вторая такая же правка")
        equal(LearnPromptPolicy.card(before: [], after: [new], shown: [new.id]), nil, "уже показывали")
        var again = old
        again.count = 3
        equal(LearnPromptPolicy.card(before: [old], after: [again], shown: []), again, "поправили ещё раз")
    }

    // MARK: L1 — поиск вставки
    do {
        let value = "Привет. спроси клод про тесты. Пока"
        let inserted = "спроси клод про тесты."
        equal(EditWatch.locate(inserted, in: value, near: 8), 8..<30, "на месте вставки")
        equal(EditWatch.locate(inserted, in: value, near: nil), 8..<30, "без каретки — поиском")
        equal(EditWatch.locate("x", in: "x a x", near: 4), 4..<5, "ближайшее к каретке вхождение")
        equal(EditWatch.locate("нет", in: value, near: 0), nil)
        equal(EditWatch.locate("😀 клод", in: "a 😀 клод", near: 2), 2..<9, "UTF-16")
    }

    // MARK: L1 — правка вставки
    do {
        let after = "Привет. спроси клод про тесты. Пока"
        let range = 8..<30
        equal(EditWatch.edit(after: after, final: "Привет. спроси Claude про тесты. Пока", inserted: range),
              InsertionEdit(before: "спроси клод про тесты.", after: "спроси Claude про тесты."), "замена внутри")
        equal(EditWatch.edit(after: after, final: after, inserted: range), nil, "поле не меняли")
        equal(EditWatch.edit(after: after, final: after + " И ещё строка", inserted: range), nil, "только дописали")
        equal(EditWatch.edit(after: after, final: "Здравствуй. спроси клод про тесты. Пока", inserted: range), nil,
              "правили только чужой текст")
        equal(EditWatch.edit(after: after, final: "Привет. спроси клод про тесты. Пока-пока, до завтра", inserted: range),
              nil, "правка за вставкой")
        // Правка задела слово рядом: кусок расширяется до границ слов.
        equal(EditWatch.edit(after: "Сделай: открой гигам", final: "Сделай: открой GigaAM", inserted: 8..<20),
              InsertionEdit(before: "открой гигам", after: "открой GigaAM"))
        equal(EditWatch.edit(after: "ab спроси клод", final: "ab спроси", inserted: 3..<14),
              InsertionEdit(before: "спроси клод", after: "спроси"), "удаление слова")
        equal(EditWatch.edit(after: "abc", final: "abd", inserted: 0..<9), nil, "диапазон за концом")
        let far = String(repeating: "x", count: 60)
        equal(EditWatch.edit(after: far + " клод", final: "y" + far.dropFirst() + " Claude", inserted: 61..<65), nil,
              "правка далеко за пределами вставки")
    }

    // MARK: L1 — то же поле
    do {
        let record = InsertionRecord(entryID: "e", bundleID: "app", elementToken: 7, engine: .native, insertedText: "x",
                                     rawText: "x")
        check(EditWatch.sameField(FieldSnapshot(bundleID: "app", elementToken: 7, value: "x"), as: record))
        check(!EditWatch.sameField(FieldSnapshot(bundleID: "app", elementToken: 8, value: "x"), as: record), "другой элемент")
        check(!EditWatch.sameField(FieldSnapshot(bundleID: "other", elementToken: 7, value: "x"), as: record))
        check(!EditWatch.sameField(FieldSnapshot(bundleID: "app", elementToken: 7, subrole: "AXSecureTextField"), as: record),
              "пароль не читаем")
        check(!EditWatch.sameField(FieldSnapshot(bundleID: "app", elementToken: 7), as: record), "значение не прочитано")
        var electron = record
        electron.engine = .electron
        check(EditWatch.sameField(FieldSnapshot(bundleID: "app", elementToken: 99, value: "x"), as: electron),
              "Electron пересоздаёт элементы")
    }

    // MARK: L1 — предложения из ответа движка
    do {
        let reply: JSONValue = .array([
            .object(["heard": .string("клод"), "canonical": .string("Claude"), "language": .string("ru"), "count": .number(2)]),
            .object(["heard": .string("x")]),
        ])
        equal(GlossarySuggestion.parse(reply), [GlossarySuggestion(heard: "клод", canonical: "Claude", language: "ru", count: 2)])
        equal(GlossarySuggestion.parse(nil), [])
    }

    // MARK: L5 — язык диктовки
    do {
        equal(LanguageChoice.normalize(["ru-RU", "en-US", "de-DE", "en_GB", "uk", "eo", "nb-NO"]), ["ru", "en", "de", "uk", "no"])
        equal(LanguageChoice.candidates(configured: nil, preferred: ["en-US", "ru-RU"]), ["en", "ru"], "языки Mac")
        equal(LanguageChoice.candidates(configured: ["ru"], preferred: ["en-US", "ru-RU"]), ["ru"], "свой список главнее")
        equal(LanguageChoice.candidates(configured: [], preferred: ["eo"]), [], "ничего поддерживаемого")
        var settings = MostikSettings()
        equal(LanguageChoice.request(settings: settings, preferred: ["ru-RU", "en-US"]), [], "по умолчанию выключено")
        settings.autoLanguage = true
        settings.language = "en"
        equal(LanguageChoice.request(settings: settings, preferred: ["ru-RU", "en-US"]), ["en", "ru"],
              "язык по умолчанию — первым")
        equal(LanguageChoice.request(settings: settings, preferred: ["ru-RU"]), [], "один язык — выбирать не из чего")
        settings.autoLanguages = ["ru", "de"]
        equal(LanguageChoice.request(settings: settings, preferred: ["ru-RU", "en-US"]), [],
              "язык по умолчанию не в списке — не определяем")

        // Основной и второй язык из Настроек.
        LanguageChoice.setMain("de", in: &settings, preferred: [])
        equal(LanguageChoice.used(settings, preferred: []), ["de"], "второго не было — и не появился")
        LanguageChoice.setSecond("en", in: &settings)
        equal(LanguageChoice.request(settings: settings, preferred: []), ["de", "en"])
        LanguageChoice.setMain("en", in: &settings, preferred: [])
        equal(LanguageChoice.used(settings, preferred: []), ["en", "de"], "основным стал второй — меняются местами")
        LanguageChoice.setMain("fr", in: &settings, preferred: [])
        equal(LanguageChoice.used(settings, preferred: []), ["fr", "de"], "второй остаётся")
        LanguageChoice.setSecond(nil, in: &settings)
        equal(LanguageChoice.used(settings, preferred: ["fr", "ru"]), ["fr"], "выключенный второй не берётся из языков Mac")
        equal(Set(DictationLanguages.codes).count, DictationLanguages.all.count, "коды без повторов")
        equal(DictationLanguages.suggested(chosen: ["de"], preferred: ["de-DE", "tr-TR"]), ["de", "tr", "en"])
        check(!DictationLanguages.others(except: ["de"]).contains("de"), "язык не повторяется в меню")
        equal(DictationLanguages.name("de"), "Deutsch")
        for query in ["нем", "Germ", "deu", "DE", " немецкий "] {
            check(DictationLanguages.matching(query, in: DictationLanguages.codes).contains("de"), "поиск языка: \(query)")
        }
        equal(DictationLanguages.matching("espanol", in: DictationLanguages.codes), ["es"], "без диакритики")
        equal(DictationLanguages.matching(" ", in: DictationLanguages.codes), DictationLanguages.codes, "пустой запрос — все языки")
        equal(DictationLanguages.matching("йцукен", in: DictationLanguages.codes), [])

        let decoded = try? JSONDecoder().decode(MostikSettings.self, from: Data("{}".utf8))
        equal(decoded?.learnFromEdits, true, "обучение на правках включено по умолчанию")
        equal(decoded?.autoLanguage, false)
    }
}
