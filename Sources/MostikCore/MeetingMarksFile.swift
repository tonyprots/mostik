import Foundation

/// Пометки, оставленные при записи, и локальный блокнот после встречи. Сохранение
/// заметки и очистка её черновика — одна замена файла. notes.md принадлежит
/// человеку и MCP, поэтому редактор его не перезаписывает.
public enum MeetingMarksFile {
    public struct Note: Equatable, Sendable {
        public var at: Double
        public var text: String
        public init(at: Double, text: String) { self.at = at; self.text = text }
    }

    public struct Notebook: Equatable, Sendable {
        public var draft: Note?
        public var personalNotes: [Note] = []
        public init() {}
    }

    public static let name = "marks.json"
    public static func url(in folder: URL) -> URL { folder.appendingPathComponent(name) }

    private static func read(_ file: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: file)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return root
    }

    private static func document(in folder: URL) throws -> [String: Any] {
        let file = url(in: folder)
        if FileManager.default.fileExists(atPath: file.path) { return try read(file) }
        let transcript = folder.appendingPathComponent("transcript.json")
        guard FileManager.default.fileExists(atPath: transcript.path) else { return ["marks": []] }
        // Старые встречи хранили пометки только в расшифровке; ранние расшифровки
        // без пометок иногда были просто массивом реплик.
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: transcript))
        return ["marks": (raw as? [String: Any])?["marks"] as? [[String: Any]] ?? []]
    }

    private static func write(_ root: [String: Any], in folder: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted])
        try data.write(to: url(in: folder), options: .atomic)
    }

    private static func entry(_ note: Note) -> [String: Any] {
        ["at": (note.at * 10).rounded() / 10, "text": note.text]
    }

    private static func note(_ item: [String: Any]) -> Note? {
        guard let at = (item["at"] as? NSNumber)?.doubleValue, at.isFinite, at >= 0,
              let text = item["text"] as? String else { return nil }
        return Note(at: at, text: text)
    }

    public static func load(from folder: URL) -> [MeetingMarkPayload] {
        let root = try? document(in: folder)
        return (root?["marks"] as? [[String: Any]] ?? []).compactMap(note).filter { !$0.text.isEmpty }
            .map { MeetingMarkPayload(at: $0.at, text: $0.text) }
    }

    public static func save(_ marks: [MeetingMarkPayload], in folder: URL) {
        guard !marks.isEmpty, var root = try? document(in: folder) else { return }
        root["marks"] = marks.map { entry(Note(at: $0.at, text: $0.text)) }
        try? write(root, in: folder)
    }

    public static func notebook(in folder: URL) throws -> Notebook {
        // Без блокнота не нужно читать большую расшифровку при открытии поля.
        guard FileManager.default.fileExists(atPath: url(in: folder).path) else { return Notebook() }
        let root = try read(url(in: folder))
        var book = Notebook()
        book.draft = (root["draft"] as? [String: Any]).flatMap(note)
        book.personalNotes = (root["personalNotes"] as? [[String: Any]] ?? []).compactMap(note)
        return book
    }

    public static func updateDraft(_ draft: Note?, in folder: URL) throws {
        var root = try document(in: folder)
        root["draft"] = draft.map(entry)
        try write(root, in: folder)
    }

    /// Прерывание до записи оставит черновик, после записи — ровно одну пометку.
    public static func submit(_ draft: Note, recording: Bool, in folder: URL) throws {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var root = try document(in: folder)
        let key = recording ? "marks" : "personalNotes"
        var saved = root[key] as? [[String: Any]] ?? []
        saved.append(entry(Note(at: draft.at, text: text)))
        root[key] = saved
        root.removeValue(forKey: "draft")
        try write(root, in: folder)
    }
}
