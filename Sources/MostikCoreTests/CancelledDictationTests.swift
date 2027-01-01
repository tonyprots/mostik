import Foundation
import MostikCore

/// Решение 6: отменённая диктовка не пропадает — Esc и «Отмена» во время записи дают отдельный эффект,
/// в истории запись «отменена» живёт ограниченно и возвращается в обычную историю.
func runCancelledDictationTests() {
    // Машина: отмена идущей записи — `cancelRecording` (черновик сохранит контроллер), случайный тап — `discardRecording`.
    do {
        var m = DictationMachine(makeSessionID: { "c1" })
        _ = m.handle(.holdBegan(at: 0))
        equal(m.handle(.abort), [.cancelRecording(session: "c1")], "Esc во время записи")
        _ = m.handle(.togglePressed(at: 10))
        equal(m.handle(.cancel), [.cancelRecording(session: "c1")], "⌥+буква во время записи")
        _ = m.handle(.holdBegan(at: 20))
        equal(m.handle(.holdEnded(at: 20.1)), [.discardRecording(session: "c1")], "короткий тап — без следа, как раньше")
        _ = m.handle(.holdBegan(at: 30))
        _ = m.handle(.holdEnded(at: 32))
        equal(m.handle(.abort), [.abandonTranscription(session: "c1")], "Esc в расшифровке — как раньше, текст в историю")
    }

    // Короткая диктовка без черновика: текст распознаётся после отмены, случайное нажатие следа не оставляет.
    do {
        check(CancelledDictation.keeps(draft: "", seconds: 1), "секунда речи без черновика — сохраняем")
        check(!CancelledDictation.keeps(draft: " \n", seconds: 0.9), "⌥+буква — без следа")
        check(CancelledDictation.keeps(draft: "слово", seconds: 0.5), "черновик есть — сохраняем всегда")
        equal(CancelledDictation.outcome(recognized: "полный текст", current: "полный"), .update, "текст по файлу полнее черновика")
        equal(CancelledDictation.outcome(recognized: " ", current: "черновик"), .keepText, "пустой итог черновик не затирает")
        equal(CancelledDictation.outcome(recognized: "", current: ""), .drop, "тишина — в истории не остаётся")
    }

    // Слов не нашлось: длинная запись остаётся со звуком, короткая и немой микрофон — нет.
    do {
        check(EmptyDictation.keepsAudio(seconds: 5, silentInput: false), "длинная запись без слов — звук в истории")
        check(!EmptyDictation.keepsAudio(seconds: 4.9, silentInput: false), "короткая тишина — без следа")
        check(!EmptyDictation.keepsAudio(seconds: 60, silentInput: true), "микрофон молчал — хранить нечего")
    }

    // История: отменённые живут не дольше своего срока, восстановленные — как обычные.
    do {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("mostik-cancelled-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let store = HistoryStore(fileURL: dir.appendingPathComponent("history.jsonl"))
        let now = Date()
        let day: TimeInterval = 86_400
        var old = HistoryEntry(id: "old", createdAt: now.addingTimeInterval(-8 * day), text: "старая отмена",
                               outcome: HistoryEntry.cancelledOutcome, verifier: "off")
        old.cancelledAt = old.createdAt
        var fresh = HistoryEntry(id: "fresh", createdAt: now.addingTimeInterval(-2 * day), text: "свежая отмена",
                                 outcome: HistoryEntry.cancelledOutcome, verifier: "off")
        fresh.cancelledAt = fresh.createdAt
        let restored = old.restoredFromCancel()
        let normal = HistoryEntry(id: "normal", createdAt: now.addingTimeInterval(-8 * day), text: "вставлено")
        for entry in [old, fresh, normal] { try? store.append(entry) }
        var restoredOther = restored
        restoredOther.id = "restored"
        try? store.append(restoredOther)
        let result = try? store.pruneAndLoad(retention: 30 * day, cancelledRetention: Double(MostikSettings.cancelledDictationDays) * day,
                                             now: now)
        equal(Set(result?.entries.map(\.id) ?? []), ["fresh", "normal", "restored"], "отменённая старше 7 дней ушла, остальные на месте")
        equal(result?.removed, 1)
        // Без срока для отменённых — прежнее поведение.
        try? store.append(old)
        equal(try? store.pruneAndLoad(retention: 30 * day, now: now).entries.count, 4, "без cancelledRetention ничего не меняется")
        equal(MostikSettings.cancelledDictationDays, 7, "срок отменённых — неделя")
    }

    // Записи «отменено» из версий до решения 6 (без `cancelledAt`) обновление задним числом не удаляет.
    do {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("mostik-cancelled-legacy-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("history.jsonl")
        let day: TimeInterval = 86_400
        let now = Date()
        let legacyDate = ISO8601DateFormatter().string(from: now.addingTimeInterval(-20 * day))
        // Строка, как её писала прошлая сборка: без поля cancelledAt.
        let legacy = #"{"agent":false,"agentMisread":false,"appName":"","audioSeconds":0,"corrections":[],"createdAt":"\#(legacyDate)","doubts":[],"id":"legacy","insertedText":"","language":"ru","latencyMs":0,"outcome":"cancelled","text":"старая H2","verifier":"off"}"#
        try? Data((legacy + "\n").utf8).write(to: file)
        let store = HistoryStore(fileURL: file)
        equal(store.load().first?.cancelledAt, nil, "старая запись читается, отметки нет")
        let result = try? store.pruneAndLoad(retention: 30 * day, cancelledRetention: 7 * day, now: now)
        equal(result?.entries.map(\.id), ["legacy"], "живёт обычный срок истории (30 дней), а не 7")
        // Новая отмена получает отметку при записи.
        let stored = store.record(HistoryEntry(id: "new", text: "черновик", outcome: HistoryEntry.cancelledOutcome, verifier: "off"))
        check(stored.cancelledAt != nil, "новая отменённая — с отметкой")
        check(store.load().first { $0.id == "new" }?.cancelledAt != nil, "и в файле")
        check(stored.restoredFromCancel().cancelledAt == nil, "возврат в историю снимает отметку")
    }

    // Запись: «Восстановить в историю» и текст для «Вставить».
    do {
        let entry = HistoryEntry(id: "e", text: "черновик", insertedText: "", outcome: HistoryEntry.cancelledOutcome, verifier: "off")
        check(entry.isCancelled, "отменена")
        var missed = HistoryEntry(id: "missed", text: "текст")
        check(!missed.notDelivered, "вставленная — без пометки «не вставлено»")
        missed.pasteCheck = PasteCheck.notInserted.rawValue
        check(missed.notDelivered, "проверка не нашла текст в поле — «не вставлено»")
        missed.outcome = HistoryEntry.cancelledOutcome
        check(!missed.notDelivered, "у отменённой одна пометка: «отменена»")
        check(HistoryEntry(id: "failed", text: "текст", outcome: "failed").notDelivered, "сорвавшаяся — «не вставлено»")
        equal(entry.deliverableText, "черновик", "вставляется текст записи")
        let back = entry.restoredFromCancel()
        equal(back.outcome, HistoryEntry.restoredOutcome, "вернули в историю")
        check(!back.isCancelled, "больше не отменена — срок истории обычный")
        let inserted = HistoryEntry(id: "i", text: "a", insertedText: "b")
        equal(inserted.restoredFromCancel().outcome, "inserted", "обычную запись не трогает")
        equal(inserted.deliverableText, "b", "вставленный текст важнее")
        equal(HistoryEntry(id: "j", text: "a", insertedText: " a").deliverableText, "a", "без пробела на стыке с прежним местом")
        equal(HistoryEntry(id: "k", text: "a", insertedText: "Сделай.\n\n[Слова под вопросом: «a»?]", agent: true).deliverableText,
              "Сделай.", "без блока слов под вопросом у старых записей агентам")
    }

    // «Скопировать» на плашке отмены: черновик не отдаём за полный текст.
    do {
        equal(CancelledDictation.copyStep(text: "готово", recognizing: false), .now)
        equal(CancelledDictation.copyStep(text: "черновик", recognizing: true), .whenReady, "ждём полный текст")
        equal(CancelledDictation.copyStep(text: "", recognizing: true), .whenReady)
        equal(CancelledDictation.copyStep(text: nil, recognizing: false), .whenReady, "файл ещё закрывается")
        equal(CancelledDictation.copyStep(text: " ", recognizing: false), .nothing, "копировать нечего")
    }
}
