import Foundation

/// Журнал патчей манифеста (ARCH-2): приложение не пишет `manifest.json`, это делает только движок.
///
/// `MeetingFolder.update` дописывает строку `{"id", "patch", "replace", "at"}` в `<папка>/.manifest-outbox.jsonl`
/// под замком манифеста (fsync до возврата) и отдаёт её `sender` — приложение шлёт движку `manifest_patch`.
/// Движок разбирает журнал по порядку, пишет манифест с id применённых патчей (`outbox_applied`) и вычёркивает
/// строки. Движок не запущен — строка ждёт на диске: её разберёт следующая команда этой папки или
/// `meetings_migrate` при старте. Правила слияния и формат — `engine/mostik_engine/manifest_outbox.py`,
/// описание — `docs/meeting-folder.md`, «Кто и как пишет манифест».
///
/// Здесь — только дописывание строк и наложение ждущих патчей для чтения (`overlay`): чтобы список встреч,
/// восстановление брошенных и карточка видели патч сразу, а не после ответа движка.
public enum ManifestOutbox {
    public static let fileName = ".manifest-outbox.jsonl"
    /// Ключ манифеста с id применённых патчей (`APPLIED_KEY` движка).
    public static let appliedKey = "outbox_applied"

    /// Строка журнала: id и JSON строки целиком (его же приложение шлёт движку).
    public struct Entry: Sendable {
        public let id: String
        public let line: Data
    }

    /// Куда отдать записанную строку (приложение: команда `manifest_patch`). nil — только журнал
    /// (тесты, движок не подключён): строку разберёт движок при следующем запуске.
    public static var sender: (@Sendable (URL, Entry) -> Void)? {
        get { senderLock.lock(); defer { senderLock.unlock() }; return storedSender }
        set { senderLock.lock(); storedSender = newValue; senderLock.unlock() }
    }
    private static var storedSender: (@Sendable (URL, Entry) -> Void)?
    private static let senderLock = NSLock()

    /// Вид манифеста, которого ещё нет на диске (запись началась, пока движок не работал): как базовый
    /// манифест движка в полях, по которым приложение решает, — расшифровка ждёт.
    public static let missingManifestView: [String: Any] = [
        "transcript": ["status": "pending", "attempts": 0],
    ]

    public static func url(_ folder: URL) -> URL { folder.appendingPathComponent(fileName) }

    /// Записать патч в журнал и отдать движку. Возвращает строку; nil — патч не сериализуется (баг вызывающего).
    @discardableResult
    public static func submit(_ folder: URL, _ patch: [String: Any], replacing: Set<String> = [],
                              now: Date = Date()) -> Entry? {
        let id = UUID().uuidString.lowercased()
        let object: [String: Any] = ["id": id, "patch": patch, "replace": replacing.sorted(), "at": MeetingFolder.iso(now)]
        guard JSONSerialization.isValidJSONObject(object),
              let line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            MeetingFolder.lockLog("Mostik: manifest patch is not JSON; dropped")
            return nil
        }
        let entry = Entry(id: id, line: line)
        if !append(folder, entry) {
            // Журнал не записался (папки нет, диск): движок получит патч командой и применит его один раз по id.
            MeetingFolder.lockLog("Mostik: manifest outbox append failed; sending patch only")
        }
        sender?(folder, entry)
        return entry
    }

    /// Патч только в журнал, без команды движку: папка ещё временная и сменит имя (`MeetingImport`).
    /// Движок разберёт строку с первым `submit` по настоящей папке.
    @discardableResult
    public static func stage(_ folder: URL, _ patch: [String: Any], now: Date = Date()) -> Bool {
        let object: [String: Any] = ["id": UUID().uuidString.lowercased(), "patch": patch, "replace": [String](),
                                     "at": MeetingFolder.iso(now)]
        guard JSONSerialization.isValidJSONObject(object),
              let line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return false }
        return append(folder, Entry(id: object["id"] as? String ?? "", line: line))
    }

    /// Дописать строку под замком манифеста: движок вычёркивает строки под тем же замком.
    static func append(_ folder: URL, _ entry: Entry) -> Bool {
        MeetingFolder.withManifestLock(folder) {
            let file = url(folder)
            var data = entry.line
            data.append(UInt8(ascii: "\n"))
            let fm = FileManager.default
            if !fm.fileExists(atPath: file.path) {
                guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return false }
            }
            guard let handle = try? FileHandle(forUpdating: file) else { return false }
            defer { try? handle.close() }
            do {
                let end = try handle.seekToEnd()
                if end > 0 {
                    // Прошлая запись оборвалась (падение) — новая строка не должна склеиться с обрывком.
                    try handle.seek(toOffset: end - 1)
                    if try handle.read(upToCount: 1) != Data([UInt8(ascii: "\n")]) { data.insert(UInt8(ascii: "\n"), at: 0) }
                    _ = try handle.seekToEnd()
                }
                try handle.write(contentsOf: data)
                try handle.synchronize()
                return true
            } catch {
                return false
            }
        }
    }

    /// Строки журнала по порядку: `(id, patch, replace)`. Оборванные и чужие строки пропускаются.
    public static func entries(_ folder: URL) -> [(id: String, patch: [String: Any], replace: [String])] {
        guard let data = try? Data(contentsOf: url(folder)) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { line in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let id = object["id"] as? String, !id.isEmpty,
                  let patch = object["patch"] as? [String: Any] else { return nil }
            return (id, patch, object["replace"] as? [String] ?? [])
        }
    }

    /// Строки, которых манифест ещё не видел (id нет в `outbox_applied`). Повтор id — один раз.
    public static func pending(_ folder: URL, manifest: [String: Any]?) -> [(id: String, patch: [String: Any], replace: [String])] {
        pending(entries(folder), manifest: manifest)
    }

    /// То же по уже прочитанным строкам (чтение без замка читает журнал раньше манифеста).
    public static func pending(_ entries: [(id: String, patch: [String: Any], replace: [String])],
                               manifest: [String: Any]?) -> [(id: String, patch: [String: Any], replace: [String])] {
        var seen = Set(manifest?[appliedKey] as? [String] ?? [])
        return entries.filter { seen.insert($0.id).inserted }
    }

    // MARK: совместимость со старым движком (протокол 1)

    /// Движок протокола 1 (ручная подмена движка, `projectPath`) не знает `manifest_patch`: отвечает `internal`
    /// с текстом «неизвестная команда 'manifest_patch'».
    public static func isUnknownCommand(code: String, message: String) -> Bool {
        code == "internal" && message.contains("manifest_patch")
    }

    /// Совместимость с движком протокола 1: он журнал не разбирает, а его проверки (`is_sensitive`, облачная
    /// сводка, MCP старой сборки) читают только `manifest.json` — пометка «Только на этом Mac» для него иначе
    /// не существовала бы. Тогда приложение само переносит ждущие строки в файл под замком манифеста, как
    /// писало до протокола 2: слияние то же, что у вида на чтение (`overlay`), id — в `outbox_applied`, строки
    /// вычёркиваются. Служебные поля (`files`, `audio.files`) обновит сам движок при своей записи. Манифеста
    /// ещё нет или он битый — false, строки ждут нового движка.
    @discardableResult
    public static func legacyFlush(_ folder: URL, now: Date = Date()) -> Bool {
        MeetingFolder.withManifestLock(folder) {
            guard let file = MeetingFolder.readManifestFile(folder) else { return false }
            let waiting = pending(folder, manifest: file)
            guard !waiting.isEmpty else { return true }
            var merged = overlay(file, waiting)
            let ids = waiting.map(\.id)
            let applied = (file[appliedKey] as? [String] ?? []).filter { !ids.contains($0) } + ids
            merged[appliedKey] = Array(applied.suffix(max(appliedKeep, ids.count)))
            merged["updated_at"] = MeetingFolder.iso(now)
            guard JSONSerialization.isValidJSONObject(merged),
                  let data = try? JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys]),
                  (try? data.write(to: MeetingFolder.manifestURL(folder), options: .atomic)) != nil else { return false }
            dropApplied(folder, Set(ids))
            return true
        }
    }

    /// Сколько id хранить в `outbox_applied` (`APPLIED_KEEP` движка).
    static let appliedKeep = 256

    /// Вычеркнуть применённые строки (под замком манифеста); пустой журнал удаляется. Чужие и битые строки уходят.
    static func dropApplied(_ folder: URL, _ ids: Set<String>) {
        let file = url(folder)
        guard let data = try? Data(contentsOf: file) else { return }
        let keep = data.split(separator: UInt8(ascii: "\n")).filter { line in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let id = object["id"] as? String, !id.isEmpty, object["patch"] is [String: Any] else { return false }
            return !ids.contains(id)
        }
        if keep.isEmpty {
            try? FileManager.default.removeItem(at: file)
        } else {
            var out = Data()
            for line in keep { out.append(contentsOf: line); out.append(UInt8(ascii: "\n")) }
            try? out.write(to: file, options: .atomic)
        }
    }

    /// Ждущие патчи поверх манифеста — только для чтения. Словари сливаются по ключам, остальное
    /// заменяется; ключи `replace` верхнего уровня заменяются целиком. Запись делает движок.
    public static func overlay(_ manifest: [String: Any], _ pending: [(id: String, patch: [String: Any], replace: [String])]) -> [String: Any] {
        pending.reduce(manifest) { current, entry in
            var base = current
            for key in entry.replace where entry.patch[key] != nil { base.removeValue(forKey: key) }
            return overlayMerge(base, entry.patch)
        }
    }

    /// Слияние для вида на чтение (как `deep_merge` движка).
    public static func overlayMerge(_ base: [String: Any], _ patch: [String: Any]) -> [String: Any] {
        var result = base
        for (key, value) in patch {
            if let sub = value as? [String: Any], let old = result[key] as? [String: Any] {
                result[key] = overlayMerge(old, sub)
            } else {
                result[key] = value
            }
        }
        return result
    }
}
