import Foundation

/// Отмена расшифровки встречи (ARCH-4): что делать приложению после ответа движка на `meeting_cancel`.
public enum MeetingCancel {
    /// Код ошибки отменённой встречи — в событии `error` и в `manifest.transcript.code`.
    public static let code = "cancelled"

    public enum Outcome: Equatable {
        /// Движок отменяет сам и пришлёт `error` с кодом `cancelled` и id задания — ждём его.
        case awaitEngine
        /// Движок о встрече не знает (перезапустился, процесса нет): снять задание у себя.
        case dropLocally
    }

    /// `reply` — поле `cancelled` ответа («running», «queued», «none») или nil, если ответа нет.
    public static func outcome(reply: String?) -> Outcome {
        switch reply {
        case "running", "queued": return .awaitEngine
        default: return .dropLocally
        }
    }

    /// Статус расшифровки отменённой встречи в манифесте (решение 6, манифест версии 2).
    public static let status = "cancelled"

    /// Патч манифеста, как `transcript_cancelled` движка: свой статус, а не сбой. Восстановление брошенных
    /// встреч (`MeetingRecovery`) его не подхватывает; снимок прежней расшифровки (`previous`) остаётся.
    public static func manifestPatch(now: Date) -> [String: Any] {
        ["transcript": ["status": status, "error": NSNull(), "code": NSNull(),
                        "cancelled_at": MeetingFolder.iso(now), "finished_at": MeetingFolder.iso(now)]]
    }

    /// «Вернуть прежнюю расшифровку» после отмены: блок `transcript` заменяется снимком `previous` целиком
    /// (`replacing: ["transcript"]`). Снимка нет (отмена из очереди или после «Продолжить запись» в прошлой сборке) —
    /// блок собирается из текущего: статус `done`, без ошибки и кода, `speakers` — число голосов из `transcript.json`.
    /// nil — расшифровка не отменена или `transcript.json` уже не лежит в папке.
    public static func restorePatch(manifest: [String: Any]?, transcriptExists: Bool, speakers: Int? = nil,
                                    now: Date) -> [String: Any]? {
        guard transcriptExists, let block = manifest?["transcript"] as? [String: Any],
              MeetingFolder.Summary(manifest: manifest ?? [:]).cancelled else { return nil }
        var previous: [String: Any]
        if let snapshot = block["previous"] as? [String: Any], snapshot["status"] as? String == "done" {
            previous = snapshot
        } else {
            previous = block
            for key in ["previous", "cancelled_at", "started_at"] { previous.removeValue(forKey: key) }
            previous["status"] = "done"
            previous["error"] = NSNull()
            previous["code"] = NSNull()
            if let speakers, speakers > 0 { previous["speaker_count"] = speakers }
        }
        previous.removeValue(forKey: "previous")
        previous["restored_at"] = MeetingFolder.iso(now)
        return ["transcript": previous]
    }

    /// Вернуть прежнюю расшифровку в папке встречи. false — нечего возвращать.
    @discardableResult
    public static func restorePrevious(_ folder: URL, now: Date = Date()) -> Bool {
        let json = folder.appendingPathComponent(MeetingFolder.transcriptName)
        let exists = FileManager.default.fileExists(atPath: json.path)
        let speakers = Set(MeetingTranscriptFile.lines(json: json).map(\.speaker)
            .filter { !$0.isEmpty && $0 != MeetingTranscriptFile.markSpeaker }).count
        guard let patch = restorePatch(manifest: MeetingFolder.readManifest(folder), transcriptExists: exists,
                                       speakers: speakers, now: now) else {
            return false
        }
        MeetingFolder.update(folder, patch, replacing: ["transcript"], now: now)
        return true
    }

    /// Какое задание очереди закрывает `meeting_done` (`commands` — id команд в порядке очереди).
    /// Есть id — только задание с ним: снятое отменой задание чужой итог не забирает. Нет id (старый
    /// движок) — первое, как раньше. nil — задания нет, событие пропустить.
    public static func jobIndex(commands: [Int], eventID: Int?) -> Int? {
        guard let eventID else { return commands.isEmpty ? nil : 0 }
        return commands.firstIndex(of: eventID)
    }

    /// Встречи, у которых показывать «Отменить расшифровку»: задание уже в очереди движка (не «Сохраняю
    /// звук») и отмена ещё не идёт.
    public static func cancellable(queued: [String], cancelling: Set<String>) -> Set<String> {
        Set(queued).subtracting(cancelling)
    }

    /// Подпись строки встречи, пока движок останавливает transcriber.
    public static var cancellingLabel: String { UIText.pick("Отменяю расшифровку…", "Cancelling transcription…") }
}
