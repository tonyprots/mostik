import Foundation

/// Встречи под понятными именами для Finder: `meetings-by-title/2026-12-29 — Синк по бюджету` ведёт
/// в `meetings/2026-12-29-171200`. Сами папки встреч не переименовываются: имя папки — это id, по нему
/// встречу находят поиск, память голосов, CLI, MCP и команда после встречи. Название же появляется
/// и меняется после записи, поэтому меняется только ссылка.
public enum MeetingTitleLinks {
    public struct Item: Equatable, Sendable {
        public var id: String
        /// `nil` — названия ещё нет: вместо него «Встреча 17.12».
        public var title: String?
        public var startedAt: Date
        public init(id: String, title: String?, startedAt: Date) {
            self.id = id; self.title = title; self.startedAt = startedAt
        }
    }

    /// Имя файла в APFS — до 255 байт UTF-8; остаток — на дату, время и id.
    static let titleBytes = 160
    static let titleCharacters = 80

    /// Название, пригодное для имени файла: без `/` и `:`, в одну строку, не длиннее предела.
    public static func clean(_ title: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in title.unicodeScalars {
            switch scalar {
            case "/", "\\": scalars.append("-")
            case ":": scalars.append(".")
            // Знаки направления текста могут показать имя задом наперёд.
            case "\u{202A}"..."\u{202E}", "\u{2066}"..."\u{2069}", "\u{200E}", "\u{200F}", "\u{FEFF}": continue
            default:
                switch scalar.properties.generalCategory {
                case .control, .lineSeparator, .paragraphSeparator: scalars.append(" ")
                default: scalars.append(scalar)
                }
            }
        }
        let line = String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var result = ""
        var bytes = 0
        for (count, character) in line.enumerated() {
            let size = character.utf8.count
            guard count < titleCharacters, bytes + size <= titleBytes else {
                return result.trimmingCharacters(in: .whitespaces) + "…"
            }
            result.append(character)
            bytes += size
        }
        return result
    }

    /// Имена ссылок по id. Одинаковые дата и название различаются временем, а если совпало и оно — id.
    public static func names(_ items: [Item]) -> [String: String] {
        let day = formatter("yyyy-MM-dd"), time = formatter("HH.mm")
        var names: [String: String] = [:]
        for item in items {
            let title = clean(item.title ?? "")
            let label = title.isEmpty ? "\(UIText.pick("Встреча", "Meeting")) \(time.string(from: item.startedAt))" : title
            names[item.id] = "\(day.string(from: item.startedAt)) — \(label)"
        }
        for suffix in [{ time.string(from: $0.startedAt) }, { $0.id }] as [(Item) -> String] {
            let counts = Dictionary(names.values.map { (key($0), 1) }, uniquingKeysWith: +)
            for item in items {
                guard let name = names[item.id], counts[key(name), default: 0] > 1 else { continue }
                names[item.id] = "\(name) (\(suffix(item)))"
            }
        }
        return names
    }

    /// Привести папку ссылок к списку встреч. Трогает только свои ссылки (ведут в `../meetings/`);
    /// сами встречи и чужие файлы в этой папке не меняет.
    public static func sync(_ items: [Item], paths: MostikPaths) throws {
        let fm = FileManager.default
        let root = paths.meetingsByTitle
        let existing = items.filter { fm.fileExists(atPath: paths.meetings.appendingPathComponent($0.id).path) }
        if (try? fm.attributesOfItem(atPath: root.path)) == nil {
            guard !existing.isEmpty else { return }
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        // Вместо папки ссылка или файл — это не наше, внутрь не пишем.
        guard try fm.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType == .typeDirectory else { return }

        let wanted = names(existing)
        var taken: Set<String> = []
        var kept: Set<String> = []
        for name in try fm.contentsOfDirectory(atPath: root.path) {
            let path = root.appendingPathComponent(name).path
            guard let id = ownedTarget(path) else { taken.insert(key(name)); continue }
            if let want = wanted[id], want == name, !kept.contains(id) {
                kept.insert(id)
                taken.insert(key(name))
            } else {
                // `unlink` снимает только саму ссылку и никогда — папку, даже если её подменили.
                unlink(path)
            }
        }
        for item in existing where !kept.contains(item.id) {
            guard var name = wanted[item.id] else { continue }
            if taken.contains(key(name)) { name += " (\(item.id))" }
            guard taken.insert(key(name)).inserted else { continue }
            try fm.createSymbolicLink(atPath: root.appendingPathComponent(name).path,
                                      withDestinationPath: prefix + item.id)
        }
    }

    /// Что показать в Finder вместо папки встречи: её ссылку с понятным именем, а если ссылки нет — саму папку.
    public static func reveal(_ url: URL, paths: MostikPaths) -> URL {
        guard url.deletingLastPathComponent().standardizedFileURL.path == paths.meetings.standardizedFileURL.path else { return url }
        let root = paths.meetingsByTitle
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        guard let name = names.first(where: { ownedTarget(root.appendingPathComponent($0).path) == url.lastPathComponent })
        else { return url }
        return root.appendingPathComponent(name, isDirectory: false)
    }

    private static let prefix = "../meetings/"

    private static func ownedTarget(_ path: String) -> String? {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path), target.hasPrefix(prefix) else { return nil }
        let id = String(target.dropFirst(prefix.count))
        return id.isEmpty || id.contains("/") ? nil : id
    }

    /// APFS не различает регистр и форму записи «й».
    private static func key(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil)
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }
}
