import AppKit
import Foundation
import MostikCore
import MostikKit
import MostikUI

/// Импорт записей во «Встречи»: «Расшифровать запись» или перетаскивание файлов в список.
/// Файлы готовятся по одному (`AudioFileImporter`), готовая встреча уходит в общую очередь
/// расшифровки — с той же дорасшифровкой после перезапуска, что у записанных (M12).
/// Правила папки и манифеста — `MeetingImport` в MostikCore.
@MainActor
final class MeetingImportController {
    private let model: AppModel
    private let root: URL
    /// Поставить готовую встречу в очередь расшифровки.
    var enqueue: (_ folder: URL, _ title: String) -> Void = { _, _ in }

    private struct Job {
        var source: URL
        var id: String
        var title: String
        var started: Date
    }

    private var waiting: [Job] = []
    private var current: Task<Void, Never>?

    /// Файлы в работе и в очереди импорта — для вопроса при выходе (`QuitGuard`).
    var active: Int { waiting.count + (current == nil ? 0 : 1) }

    init(model: AppModel, root: URL) {
        self.model = model
        self.root = root
        model.onPickMeetingFiles = { [weak self] in self?.pick() }
        model.onImportMeetingFiles = { [weak self] urls in self?.add(urls) }
    }

    /// Прерванный импорт прошлого запуска — во временной папке; уносим её в Корзину.
    func sweepStale() {
        let root = self.root
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
            for name in names where name.hasPrefix(MeetingImport.tempPrefix) {
                try? fm.trashItem(at: root.appendingPathComponent(name, isDirectory: true), resultingItemURL: nil)
            }
        }
    }

    func pick() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio, .audiovisualContent]
        panel.prompt = L10n.isRussian ? "Расшифровать" : "Transcribe"
        panel.message = L10n.isRussian
            ? "Запись встречи, диктофона или звонка — аудио или видео. Расшифровка идёт на этом Mac; из видео сохраняется только звук."
            : "A meeting, voice memo or call recording — audio or video. Transcribed on this Mac; only the sound is kept from video."
        MenuBarPanel.activateApp()
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
    }

    func add(_ urls: [URL]) {
        let candidates = urls.filter(MeetingImport.isCandidate)
        let skipped = urls.count - candidates.count
        model.meetingImportNote = skipped > 0
            ? (L10n.isRussian ? "Пропущено файлов без звука и видео: \(skipped)." : "Skipped files that aren’t audio or video: \(skipped).")
            : nil
        guard !candidates.isEmpty else { return }
        var taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []))
            .union(model.meetings.map(\.id)).union(waiting.map(\.id))
        var first: String?
        for url in candidates {
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            let started = MeetingImport.recordedAt(created: values?.creationDate, modified: values?.contentModificationDate)
            let id = MeetingImport.folderName(started: started, existing: taken)
            taken.insert(id)
            let job = Job(source: url, id: id, title: MeetingImport.title(for: url), started: started)
            waiting.append(job)
            first = first ?? id
            let item = AppModel.MeetingItem(id: id, title: job.title, startedAt: started, duration: 0,
                                            state: .processing(L10n.isRussian ? "Ждёт импорта" : "Waiting to import"),
                                            folder: root.appendingPathComponent(id, isDirectory: true))
            model.meetings.append(item)
        }
        model.meetings.sort { $0.startedAt > $1.startedAt }
        // Импортированная запись могла лечь глубоко в список (записана давно) — открыть её.
        if let first { model.meetingFocus = MeetingFocus(meeting: first, at: 0) }
        AppLog.shared.event("meeting", "import queued \(candidates.count)")
        next()
    }

    private func next() {
        guard current == nil, !waiting.isEmpty else { return }
        let job = waiting.removeFirst()
        current = Task { [weak self] in
            await self?.run(job)
            self?.current = nil
            self?.next()
        }
    }

    private func run(_ job: Job) async {
        let temp = root.appendingPathComponent(MeetingImport.tempPrefix + UUID().uuidString, isDirectory: true)
        let final = root.appendingPathComponent(job.id, isDirectory: true)
        update(job.id) {
            $0.state = .processing(L10n.isRussian ? "Подготовка звука" : "Preparing audio")
            $0.progress = 0
        }
        do {
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let id = job.id
            let seconds = try await AudioFileImporter.convert(job.source, to: temp.appendingPathComponent(MeetingImport.track)) { share in
                Task { @MainActor [weak self] in self?.update(id) { $0.progress = share } }
            }
            // Папка сменит имя: патч кладём в журнал, движок получит его уже по настоящей папке.
            guard ManifestOutbox.stage(temp, MeetingImport.manifestPatch(title: job.title, file: job.source.lastPathComponent,
                                                                         started: job.started, duration: seconds)) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try FileManager.default.moveItem(at: temp, to: final)
            MeetingFolder.update(final, [:])  // движок разбирает журнал; id в манифесте — по имени папки
            update(job.id) {
                $0.duration = seconds
                $0.progress = nil
                $0.state = .processing(L10n.isRussian ? "В очереди" : "Queued")
            }
            AppLog.shared.event("meeting", "import ready \(Int(seconds))s")
            enqueue(final, job.title)
        } catch {
            try? FileManager.default.trashItem(at: temp, resultingItemURL: nil)
            model.meetings.removeAll { $0.id == job.id }
            let reason = (error as? MeetingImport.Failure)?.text
                ?? (error is CancellationError ? (L10n.isRussian ? "Импорт остановлен" : "Import stopped") : error.localizedDescription)
            model.meetingImportNote = "«\(job.source.lastPathComponent)»: \(reason)"
            AppLog.shared.event("meeting", "import failed \(type(of: error))")
        }
    }

    private func update(_ id: String, _ change: (inout AppModel.MeetingItem) -> Void) {
        guard let i = model.meetings.firstIndex(where: { $0.id == id }) else { return }
        change(&model.meetings[i])
    }
}
