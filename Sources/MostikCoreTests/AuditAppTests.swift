import Foundation
import MostikCore

/// Аудит 2026-11-14: пометки встречи переживают падение и выход (`MeetingMarksFile`).
func runAuditAppTests() {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-marks-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    equal(MeetingMarksFile.load(from: folder), [], "нет файла — пусто")
    MeetingMarksFile.save([], in: folder)
    check(!FileManager.default.fileExists(atPath: MeetingMarksFile.url(in: folder).path), "пустой набор файл не создаёт")

    let marks = [MeetingMarkPayload(at: 12.34, text: "решили про бюджет"), MeetingMarkPayload(at: 61, text: "«кавычки» и\nперенос")]
    MeetingMarksFile.save(marks, in: folder)
    let loaded = MeetingMarksFile.load(from: folder)
    equal(loaded.count, 2)
    equal(loaded.first?.at, 12.3, "время — до десятых, как в команде движку")
    equal(loaded.last?.text, "«кавычки» и\nперенос")

    do {
        let long = String(repeating: "Длинная пометка\n", count: 60)
        let draft = MeetingMarksFile.Note(at: 3.4, text: long)
        try MeetingMarksFile.updateDraft(draft, in: folder)
        MeetingMarksFile.save(marks, in: folder) // между вводом и остановкой добавилась пометка повестки
        let restored = try MeetingMarksFile.notebook(in: folder)
        equal(restored.draft, draft, "перезапуск восстанавливает и весь ввод, и привязку")
        try MeetingMarksFile.submit(draft, recording: false, in: folder)
        let finished = try MeetingMarksFile.notebook(in: folder)
        equal(finished.draft, nil, "сохранённая заметка больше не черновик")
        equal(finished.personalNotes.first?.at, draft.at)
        equal(finished.personalNotes.first?.text, long.trimmingCharacters(in: .whitespacesAndNewlines))
        equal(MeetingMarksFile.load(from: folder), loaded, "дописанное после встречи отделено от исходных пометок")
        try MeetingMarksFile.updateDraft(draft, in: folder)
        try MeetingMarksFile.submit(draft, recording: true, in: folder)
        equal(MeetingMarksFile.load(from: folder).last?.at, draft.at, "пометка попадёт в расшифровку у выбранной реплики")
        let written = try MeetingMarksFile.notebook(in: folder)
        equal(written.personalNotes, finished.personalNotes)
        equal(written.draft, nil)
    } catch { check(false, "сохранение и восстановление заметок: \(error)") }

    try? Data("{\"marks\": [{\"at\": \"x\", \"text\": \"a\"}, {\"at\": 5, \"text\": \"\"}, {\"at\": 7, \"text\": \"ок\"}]}".utf8)
        .write(to: MeetingMarksFile.url(in: folder))
    equal(MeetingMarksFile.load(from: folder), [MeetingMarkPayload(at: 7, text: "ок")], "битые записи пропускаются")
    try? Data("не json".utf8).write(to: MeetingMarksFile.url(in: folder))
    equal(MeetingMarksFile.load(from: folder), [], "нечитаемый файл — пусто")
}
