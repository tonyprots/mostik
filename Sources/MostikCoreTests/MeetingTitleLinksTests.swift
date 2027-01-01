import Foundation
import MostikCore

func runMeetingTitleLinksTests() {
    let fm = FileManager.default
    typealias Item = MeetingTitleLinks.Item
    func item(_ id: String, _ title: String?) -> Item {
        Item(id: id, title: title, startedAt: MeetingFolder.folderDate(id)!)
    }

    // Имя файла из названия
    equal(MeetingTitleLinks.clean(" План/факт: Q1\n итоги "), "План-факт. Q1 итоги", "разделители пути и переносы")
    equal(MeetingTitleLinks.clean("Демо 👩‍💻 готово"), "Демо 👩‍💻 готово", "составной эмодзи цел")
    equal(MeetingTitleLinks.clean("\u{202E}abc"), "abc", "без знаков направления")
    let long = MeetingTitleLinks.clean(String(repeating: "👩‍👩‍👧‍👦", count: 300))
    check(long.hasSuffix("…") && long.utf8.count < 200, "длинное название влезает в имя файла")

    // Повторы и встречи без названия
    let a = "2026-11-03-090507", b = "2026-11-03-150000", c = "2026-11-03-150010", d = "2026-11-04-120000"
    let names = MeetingTitleLinks.names([item(a, "Синк"), item(b, "синк"), item(c, "Синк"), item(d, nil)])
    equal(names[a], "2026-11-03 — Синк (09.05)", "повтор — со временем")
    equal(names[b], "2026-11-03 — синк (15.00) (\(b))", "совпала и минута — с id")
    equal(names[c], "2026-11-03 — Синк (15.00) (\(c))")
    equal(names[d], "2026-11-04 — Встреча 12.00", "без названия")

    // Папка ссылок
    let paths = MostikPaths(root: fm.temporaryDirectory.appendingPathComponent("mostik-title-links-\(UUID().uuidString)"))
    defer { try? fm.removeItem(at: paths.root) }
    let links = paths.meetingsByTitle
    func listing() -> [String] { ((try? fm.contentsOfDirectory(atPath: links.path)) ?? []).sorted() }
    func sync(_ items: [Item]) {
        do { try MeetingTitleLinks.sync(items, paths: paths) } catch { check(false, "sync: \(error)") }
    }
    for id in [a, d] {
        let folder = paths.meetings.appendingPathComponent(id)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(id.utf8).write(to: folder.appendingPathComponent("notes.md"))
    }
    sync([])
    check(!fm.fileExists(atPath: links.path), "встреч нет — папки нет")
    sync([item(a, "Синк"), item(d, "Демо"), item(b, "Папки ещё нет")])
    equal(listing(), ["2026-11-03 — Синк", "2026-11-04 — Демо"], "ссылки только на существующие папки")
    equal(try? String(contentsOf: links.appendingPathComponent("2026-11-03 — Синк/notes.md"), encoding: .utf8), a, "ссылка ведёт во встречу")
    equal(MeetingTitleLinks.reveal(paths.meetings.appendingPathComponent(a), paths: paths).lastPathComponent,
          "2026-11-03 — Синк", "«Показать в Finder» — по понятному имени")
    equal(MeetingTitleLinks.reveal(paths.meetings.appendingPathComponent(b), paths: paths).lastPathComponent, b, "ссылки нет — сама папка")
    equal(MeetingTitleLinks.reveal(paths.glossary, paths: paths), paths.glossary, "не встреча — как есть")

    // Переименование, чужие файлы, удаление
    try? Data("моё".utf8).write(to: links.appendingPathComponent("2026-11-03 — План"))
    try? fm.createDirectory(at: links.appendingPathComponent("Моя папка"), withIntermediateDirectories: true)
    try? fm.createSymbolicLink(atPath: links.appendingPathComponent("чужая").path, withDestinationPath: "/tmp")
    sync([item(a, "План"), item(d, "ДЕМО")])
    equal(listing(), ["2026-11-03 — План", "2026-11-03 — План (\(a))", "2026-11-04 — ДЕМО", "Моя папка", "чужая"],
          "имя занято чужим файлом — с id; смена регистра видна")
    sync([])
    equal(listing(), ["2026-11-03 — План", "Моя папка", "чужая"], "сняты только свои ссылки")
    for id in [a, d] {
        equal(try? String(contentsOf: paths.meetings.appendingPathComponent("\(id)/notes.md"), encoding: .utf8), id, "встреча \(id) не тронута")
    }

    // Вместо папки ссылок — ссылка на другое место: внутрь не пишем
    try? fm.removeItem(at: links)
    let elsewhere = paths.root.appendingPathComponent("elsewhere")
    try? fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try? fm.createSymbolicLink(at: links, withDestinationURL: elsewhere)
    sync([item(a, "Синк")])
    equal((try? fm.contentsOfDirectory(atPath: elsewhere.path)) ?? ["?"], [], "в чужую папку ничего не записано")
}
