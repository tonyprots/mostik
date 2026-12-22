import Foundation
import MostikCore
import MostikKit

/// Сохраняет изменения в порядке действий пользователя. Снимок после уборки
/// публикуется, только когда включает все правки, уже показанные в окне.
@MainActor
final class AppHistory {
    private let store: HistoryStore
    private let io = DispatchQueue(label: "mostik.history.io", qos: .utility)
    private var revision = 0
    private var refreshID = 0

    init(file: URL, audio: URL) { store = HistoryStore(fileURL: file, audioRoot: audio) }

    @discardableResult
    func record(_ entry: HistoryEntry) -> HistoryEntry {
        revision += 1
        io.async { [store] in
            do { try store.append(entry) }
            catch { AppLog.shared.error("history", "append failed: \(LogLine.diagnostic(error.localizedDescription))") }
        }
        return SecureDictation.forHistory(entry)
    }

    /// Esc принят до того, как Core Audio отдал хвост. Очередь хранения переживёт
    /// следующую диктовку, а flush при выходе дождётся закрытия именно этого WAV.
    /// `keepAudio: false` — звук диктовок не хранится (Настройки): WAV удаляется, в истории только текст.
    func recordCancelled(_ entry: HistoryEntry, after stop: RecordingStop, keepAudio: Bool = true,
                         publish: @escaping @MainActor (HistoryEntry?, Bool) -> Void) {
        revision += 1
        io.async { [store] in
            var saved = entry
            if saved.isCancelled, saved.cancelledAt == nil { saved.cancelledAt = Date() }
            if let file = stop.wait() {
                saved.audioSeconds = file.seconds
                if keepAudio { saved.audioPath = file.retryPath } else { try? FileManager.default.removeItem(at: file.url) }
            }
            guard saved.audioPath != nil || !saved.text.isEmpty else {
                DispatchQueue.main.async { publish(nil, false) }
                return
            }
            let final = saved
            do {
                try store.append(final)
                DispatchQueue.main.async { publish(final, true) }
            } catch {
                AppLog.shared.error("history", "append failed: \(LogLine.diagnostic(error.localizedDescription))")
                DispatchQueue.main.async { publish(final, false) }
            }
        }
    }

    func remove(id: String, onFailure: @escaping @MainActor () -> Void) {
        revision += 1
        io.async { [store] in
            do { try store.remove(id: id) }
            catch {
                AppLog.shared.error("history", "delete failed: \(LogLine.diagnostic(error.localizedDescription))")
                DispatchQueue.main.async { onFailure() }
            }
        }
    }

    func refresh(days: Int, publish: @escaping @MainActor ([HistoryEntry]) -> Void) {
        refreshID += 1
        let request = refreshID
        let version = revision
        io.async { [store] in
            do {
                // Решение 6: отменённые диктовки живут не дольше `cancelledDictationDays` (и не дольше истории).
                let snapshot = try store.pruneAndLoad(retention: Double(max(1, days)) * 86_400,
                    audioRetention: Double(MostikSettings.dictationAudioDays) * 86_400,
                    cancelledRetention: Double(min(max(1, days), MostikSettings.cancelledDictationDays)) * 86_400)
                DispatchQueue.main.async {
                    self.publishLatest(snapshot.entries, request: request, version: version, publish: publish)
                }
            } catch {
                AppLog.shared.error("history", "prune failed: \(LogLine.diagnostic(error.localizedDescription))")
            }
        }
    }

    private func publishLatest(_ entries: [HistoryEntry], request: Int, version: Int,
                               publish: @escaping @MainActor ([HistoryEntry]) -> Void) {
        guard request == refreshID else { return }
        guard version != revision else { publish(entries); return }
        let latest = revision
        io.async { [store] in
            let updated = store.load()
            DispatchQueue.main.async { self.publishLatest(updated, request: request, version: latest, publish: publish) }
        }
    }

    func flush() { io.sync {} }
}
