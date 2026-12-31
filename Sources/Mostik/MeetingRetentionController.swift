import AppKit
import Foundation
import MostikCore
import MostikKit
import MostikUI

/// Срок хранения встреч: проверка раз в час и при запуске, вопрос перед первым удалением.
/// Что вышло по сроку, решает `MeetingRetention` (MostikCore); здесь — чтение папок и Корзина.
@MainActor
final class MeetingRetentionController {
    private let model: AppModel
    /// Встреча пишется, расшифровывается, сжимается, или по ней идёт команда.
    var inUse: (AppModel.MeetingItem) -> Bool = { _ in true }
    var trashAudio: (AppModel.MeetingItem) -> Void = { _ in }
    var trashMeetings: ([AppModel.MeetingItem]) -> Void = { _ in }

    init(model: AppModel) {
        self.model = model
        model.onChooseMeetingKeep = { [weak self] kind, days in self?.choose(kind, days) }
    }

    /// Убрать вышедшее по сроку. Сроков нет — папки даже не читаются.
    func sweep() {
        guard model.settings.meetingAudioDays != nil || model.settings.meetingDays != nil else { return }
        Task {
            let facts = await facts()
            // Сроки — на момент удаления: пока читали папки, их могли сменить.
            apply(plan(facts, model.settings))
        }
    }

    private func choose(_ kind: AppModel.MeetingKeep, _ days: Int?) {
        Task {
            let facts = await facts()
            var new = model.settings
            switch kind {
            case .audio: new.meetingAudioDays = days
            case .meeting: new.meetingDays = days
            }
            let plan = plan(facts, new)
            guard plan.isEmpty || confirm(plan, kind) else {
                model.objectWillChange.send()  // меню вернётся к прежнему сроку
                return
            }
            model.onUpdateSettings(new)
            apply(plan)
        }
    }

    private func plan(_ facts: [MeetingRetention.Meeting], _ settings: MostikSettings) -> MeetingRetention.Plan {
        let busy = Set(model.meetings.filter { inUse($0) }.map(\.id))
        let known = Set(model.meetings.map(\.id))
        return MeetingRetention.plan(facts.filter { known.contains($0.id) }, audioDays: settings.meetingAudioDays,
                                     meetingDays: settings.meetingDays, now: Date(), busy: busy)
    }

    private func apply(_ plan: MeetingRetention.Plan) {
        guard !plan.isEmpty else { return }
        let audio = Set(plan.audio), whole = Set(plan.meetings)
        model.meetings.filter { audio.contains($0.id) }.forEach(trashAudio)
        let meetings = model.meetings.filter { whole.contains($0.id) }
        if !meetings.isEmpty { trashMeetings(meetings) }
        AppLog.shared.event("meeting", "retention: \(meetings.count) meeting(s), audio of \(audio.count) moved to Trash")
    }

    private func facts() async -> [MeetingRetention.Meeting] {
        let items = model.meetings.map { ($0.id, $0.folder, $0.startedAt) }
        return await Task.detached(priority: .utility) {
            items.map { id, folder, startedAt in
                let created = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? startedAt
                let transcript = folder.appendingPathComponent(MeetingFolder.transcriptName)
                return MeetingRetention.Meeting(id: id, since: max(startedAt, created),
                                                transcribed: FileManager.default.fileExists(atPath: transcript.path),
                                                hasAudio: !MeetingFolder.audioFiles(folder).isEmpty)
            }
        }.value
    }

    /// Срок уже вышел у части встреч: сказать, сколько уйдёт, до того как они уйдут.
    private func confirm(_ plan: MeetingRetention.Plan, _ kind: AppModel.MeetingKeep) -> Bool {
        let alert = NSAlert()
        let count = kind == .audio ? plan.audio.count : plan.meetings.count
        // Этот срок ничего не убирает, а второй и так действует: спрашивать не о чем.
        guard count > 0 else { return true }
        let what = UIText.plural(count, ru: "встреча", "встречи", "встреч", en: "meeting", "meetings")
        alert.messageText = kind == .audio
            ? UIText.pick("Убрать в Корзину звук старых встреч?", "Move audio of older meetings to the Trash?")
            : UIText.pick("Убрать старые встречи в Корзину?", "Move older meetings to the Trash?")
        alert.informativeText = kind == .audio
            ? UIText.pick("Срок уже вышел: \(what). Расшифровки останутся.", "Already past this period: \(what). Transcripts stay.")
            : UIText.pick("Срок уже вышел: \(what). Уйдут звук, расшифровки и сводки.", "Already past this period: \(what). Audio, transcripts and summaries go.")
        alert.addButton(withTitle: UIText.pick("Отмена", "Cancel"))
        alert.addButton(withTitle: UIText.pick("Убрать в Корзину", "Move to Trash"))
        return alert.runModal() == .alertSecondButtonReturn
    }
}
