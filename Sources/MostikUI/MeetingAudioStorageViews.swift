import SwiftUI
import MostikCore

/// REC-8: «Формат звука встреч» в «Приватность и данные → Хранение»: в каком виде лежит звук встречи
/// после расшифровки, и разовое сжатие старых записей с оценкой места.
struct MeetingAudioStorageRow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var storage: MeetingAudioStorageModel

    init(model: AppModel) {
        self.model = model
        self.storage = model.audioStorage
    }

    private var format: MeetingAudioFormat { MeetingAudioFormat.setting(model.settings.meetingAudioStorage) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FormRow(title: L("Формат звука встреч", "Meeting audio format"),
                    hint: hint,
                    details: L("Встреча записывается в WAV. Когда расшифровка готова, звук перекодируется: сначала рядом пишется новый файл, Mostik проверяет, что он читается и совпадает по длительности, и только потом удаляет WAV. Если что-то не так — WAV остаётся. «Прослушать», отрывки, повтор расшифровки и продолжение записи работают с любым форматом.",
                               "Meetings are recorded as WAV. Once the transcript is ready, the audio is re-encoded: the new file is written alongside, Mostik checks it decodes and matches in length, and only then removes the WAV. If anything is off, the WAV stays. Play, clips, re-transcription and continuing a recording work with any format.")) {
                Segmented(options: [(MeetingAudioFormat.flac, L("Без потерь", "Lossless")),
                                    (.compact, L("Компактно", "Compact")),
                                    (.wav, "WAV")],
                          selection: Binding(get: { format }, set: { set($0) }))
            }
            if format != .wav { backlogRow }
        }
        .onAppear { storage.onRefresh() }
    }

    private var hint: String {
        switch format {
        case .flac: L("FLAC: звук бит в бит, примерно вдвое меньше WAV.", "FLAC: bit-exact audio, about half the size of WAV.")
        case .compact: L("Opus 24 кбит/с: речь разборчива, примерно в 10 раз меньше WAV.", "Opus 24 kbit/s: clear speech, about 10× smaller than WAV.")
        case .wav: L("Как записано, без сжатия: около 115 МБ за час на дорожку.", "As recorded, uncompressed: about 115 MB per hour per track.")
        }
    }

    @ViewBuilder private var backlogRow: some View {
        if let progress = storage.progress {
            FormDivider()
            FormRow(title: L("Сжимаю старые записи", "Compressing older recordings"),
                    hint: L("\(progress.done) из \(progress.total). Можно продолжать работать.",
                            "\(progress.done) of \(progress.total). You can keep working.")) {
                Button(L("Остановить", "Stop")) { storage.onStop() }
                    .buttonStyle(.mostik(.quiet, compact: true))
            }
        } else {
            // Итог прогона — над строкой «Сжать»: после сбоев или «Остановить» встречи в WAV остаются,
            // и строка снова появляется, а итог со сбоями должен остаться виден.
            if let result = storage.result {
                FormDivider()
                Text(result)
                    .font(TType.callout).foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, DS.Space.s)
            }
            if let backlog = storage.backlog, backlog.meetings > 0 {
                FormDivider()
                FormRow(title: L("Сжать старые записи", "Compress older recordings"),
                        hint: MeetingAudioStorage.estimateText(meetings: backlog.meetings, wavBytes: backlog.wavBytes, format: format),
                        details: L("Один раз для встреч, записанных до этой настройки: их звук ещё в WAV. Новые встречи сжимаются сами после расшифровки. Встречи без готовой расшифровки, в очереди расшифровки и идущая запись не трогаются.",
                                   "One-off for meetings recorded before this setting: their audio is still WAV. New meetings are compressed automatically after transcription. Meetings without a finished transcript, queued for transcription, and the current recording are left alone.")) {
                    Button(L("Сжать", "Compress")) { storage.onCompressOld() }
                        .buttonStyle(.mostik(.secondary, compact: true))
                }
            }
        }
    }

    private func set(_ value: MeetingAudioFormat) {
        var s = model.settings
        s.meetingAudioStorage = value.rawValue
        model.onUpdateSettings(s)
        storage.result = nil
        storage.onRefresh()
    }
}
