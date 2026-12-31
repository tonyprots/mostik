import AppKit
import Foundation
import MostikCore
import MostikKit
import MostikUI

/// REC-8: сжатие звука встреч после расшифровки и разовое «Сжать старые записи».
/// Решения — `MeetingAudioStorage` (MostikCore), кодек — `MeetingAudioCodec` (MostikKit), здесь связка.
/// Живёт внутри `MeetingLiveController`: тот знает, какая папка сейчас пишется, и когда «только текст»
/// уже затёр свои отрезки.
@MainActor
final class MeetingAudioStorageController {
    private let model: AppModel
    private var storage: MeetingAudioStorageModel { model.audioStorage }
    /// Папка идущей записи: её не трогаем.
    var recordingFolder: () -> URL? = { nil }
    /// Встреча в очереди расшифровки (повтор, дорасшифровка): движок может держать путь к её WAV.
    var meetingQueued: (String) -> Bool = { _ in false }
    /// Идёт «Команда после встречи» по этой папке: скрипт может читать WAV.
    var hookRunning: (URL) -> Bool = { _ in false }
    /// Дождаться хуков папки (transcript, summary).
    var hooksFinished: (URL) async -> Void = { _ in }
    /// Папки, которые сейчас сжимаются, — чтобы две задачи не взялись за одну.
    private var busy: Set<String> = []
    private var stopRequested = false
    private var sweptPartials = false

    init(model: AppModel) {
        self.model = model
        storage.onRefresh = { [weak self] in self?.refreshBacklog() }
        storage.onCompressOld = { [weak self] in self?.compressOld() }
        storage.onStop = { [weak self] in self?.stopRequested = true }
    }

    private var format: MeetingAudioFormat { MeetingAudioFormat.setting(model.settings.meetingAudioStorage) }

    /// Расшифровка готова и «только текст» затёр своё — звук можно сжимать.
    func transcriptSettled(folder: URL) {
        let format = format
        guard format != .wav else { return }
        Task {
            // Замену отложили: пока шло кодирование, по папке запустили хук сводки. Дождаться его и повторить.
            // Повтор расшифровки сам вызовет сюда после своего `meeting_done` — его не ждём.
            for _ in 0..<3 {
                guard let result = await compress(folder, format: format), !result.deferred.isEmpty,
                      !meetingQueued(folder.lastPathComponent) else { return }
            }
        }
    }

    /// Папка занята и для того, кто её удаляет: по ней идёт запись, расшифровка, команда или сжатие.
    func inUse(_ folder: URL) -> Bool { folderInUse(folder) || busy.contains(folder.standardizedFileURL.path) }

    /// Папку сейчас нельзя трогать: пишется, стоит в очереди расшифровки или по ней идёт хук.
    private func folderInUse(_ folder: URL) -> Bool {
        recordingFolder()?.standardizedFileURL.path == folder.standardizedFileURL.path
            || meetingQueued(folder.lastPathComponent) || hookRunning(folder)
    }

    /// Последняя проверка перед заменой WAV — на главном потоке, где ставятся повтор и дорасшифровка
    /// (`MeetingPipeline`), запускаются хуки и Корзина после сводки: между проверкой и заменой никто из них
    /// не вклинится. Манифест перечитывается: расшифровку могли начать заново, звук — убрать.
    nonisolated private func gate(_ folder: URL, format: MeetingAudioFormat) -> MeetingAudioCodec.Gate {
        { [weak self] replace in
            try DispatchQueue.main.sync {
                try MainActor.assumeIsolated {
                    guard let self, !self.folderInUse(folder),
                          MeetingAudioStorage.block(manifest: MeetingFolder.readManifest(folder),
                                                    wavFiles: MeetingAudioStorage.wavFiles(MeetingFolder.audioFiles(folder)),
                                                    format: format, recording: false) == nil else { return false }
                    try replace()
                    return true
                }
            }
        }
    }

    /// Сжать звук одной папки, если правила позволяют. nil — не сжимали.
    private func compress(_ folder: URL, format: MeetingAudioFormat) async -> MeetingAudioCodec.Result? {
        let key = folder.standardizedFileURL.path
        guard busy.insert(key).inserted else { return nil }
        defer { busy.remove(key) }
        // «Команда после встречи» получает дорожки такими, какими они были при расшифровке.
        await hooksFinished(folder)
        guard !folderInUse(folder) else {
            AppLog.shared.event("audio", "compress skipped: meeting busy")
            return nil
        }
        let gate = gate(folder, format: format)
        return await Task.detached(priority: .utility) { () -> MeetingAudioCodec.Result? in
            let wav = MeetingAudioStorage.wavFiles(MeetingFolder.audioFiles(folder))
            if let block = MeetingAudioStorage.block(manifest: MeetingFolder.readManifest(folder), wavFiles: wav,
                                                     format: format, recording: false) {
                if block != .formatIsWAV && block != .nothingToCompress {
                    AppLog.shared.event("audio", "compress skipped: \(block.rawValue)")
                }
                return nil
            }
            let result = MeetingAudioCodec.compress(folder: folder, format: format,
                                                    log: { AppLog.shared.event("audio", $0) }, gate: gate)
            if !result.converted.isEmpty {
                MeetingFolder.update(folder, MeetingAudioStorage.manifestPatch(
                    format: format, originalBytes: result.originalBytes, storedBytes: result.storedBytes, date: Date()))
                AppLog.shared.event("audio", "compressed \(result.converted.count) file(s) to \(format.rawValue): "
                                    + "\(result.originalBytes) → \(result.storedBytes) bytes")
            }
            return result
        }.value
    }

    // MARK: старые записи

    /// Встречи с готовой расшифровкой, звук которых ещё в WAV, — для оценки и сжатия.
    private func candidates(format: MeetingAudioFormat) async -> [(URL, Int64)] {
        let folders = model.meetings.filter { $0.state == .done }.map(\.folder).filter { !folderInUse($0) }
        return await Task.detached(priority: .utility) { () -> [(URL, Int64)] in
            folders.compactMap { folder in
                let wav = MeetingAudioStorage.wavFiles(MeetingFolder.audioFiles(folder))
                guard MeetingAudioStorage.block(manifest: MeetingFolder.readManifest(folder), wavFiles: wav, format: format,
                                                recording: false) == nil else { return nil }
                let bytes = wav.reduce(Int64(0)) { sum, name in
                    sum + Int64(((try? FileManager.default.attributesOfItem(
                        atPath: folder.appendingPathComponent(name).path))?[.size] as? Int) ?? 0)
                }
                return (folder, bytes)
            }
        }.value
    }

    /// Один раз за запуск, когда список встреч загружен: убрать недописанные копии, брошенные прошлым запуском
    /// посреди сжатия. В этом запуске сжатие ещё не начиналось — чужого недописанного здесь нет.
    func meetingsLoaded(_ meetings: [AppModel.MeetingItem]) {
        guard !sweptPartials, !meetings.isEmpty, busy.isEmpty else { return }
        sweptPartials = true
        let folders = meetings.map(\.folder)
        Task.detached(priority: .utility) {
            let removed = folders.reduce(0) { $0 + MeetingAudioCodec.removeAbandonedPartials(folder: $1).count }
            if removed > 0 { AppLog.shared.event("audio", "removed \(removed) abandoned partial file(s)") }
        }
    }

    func refreshBacklog() {
        let format = format
        guard format != .wav else {
            storage.backlog = nil
            return
        }
        Task {
            let list = await candidates(format: format)
            storage.backlog = .init(meetings: list.count, wavBytes: list.reduce(0) { $0 + $1.1 })
        }
    }

    private func compressOld() {
        let format = format
        guard format != .wav, storage.progress == nil else { return }
        stopRequested = false
        storage.result = nil
        Task {
            let list = await candidates(format: format)
            storage.progress = .init(done: 0, total: list.count)
            var meetings = 0
            var saved: Int64 = 0
            var failed = 0
            for (index, item) in list.enumerated() {
                if stopRequested { break }
                if let result = await compress(item.0, format: format) {
                    if !result.converted.isEmpty { meetings += 1 }
                    saved += max(0, result.originalBytes - result.storedBytes)
                    failed += result.failed.isEmpty && result.deferred.isEmpty ? 0 : 1
                }
                storage.progress = .init(done: index + 1, total: list.count)
            }
            storage.progress = nil
            let freed = ModelCatalog.size(saved, russian: L10n.isRussian)
            var text = L10n.isRussian
                ? "Сжато: \(UIText.plural(meetings, ru: "встреча", "встречи", "встреч", en: "meeting", "meetings")), освобождено \(freed)."
                : "Compressed \(UIText.plural(meetings, ru: "встреча", "встречи", "встреч", en: "meeting", "meetings")), freed \(freed)."
            if failed > 0 {
                text += L10n.isRussian ? " Не удалось у \(failed) — их звук остался в WAV, подробности в журнале."
                                       : " Failed for \(failed) — their audio stays WAV; details in the log."
            }
            storage.result = text
            refreshBacklog()
        }
    }
}
