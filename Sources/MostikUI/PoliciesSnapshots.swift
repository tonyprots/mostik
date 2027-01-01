import SwiftUI
import MostikCore

/// Снимки волны 5, политики: пауза живой расшифровки и черновик (GAP-5), хранение звука (REC-8).
/// Данные вымышленные.
extension Snapshots {
    @MainActor
    static func renderPolicies(to dir: URL) {
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            // Меню записи: расшифровка по ходу на паузе — Mac перегрелся.
            let hot = liveMeetingModel()
            hot.settings.meetingLive.liveTranscript = true
            hot.meetingLive.livePause = .thermal
            write(policyMenuStage(MenuBarContentView(model: hot)), "menubar-meeting-live-paused" + suffix, dir,
                  width: 336, dark: dark)

            // Главное окно: панель черновика на паузе (батарея ниже 20 %).
            let battery = liveMeetingModel()
            var transcript = LiveTranscript(session: UUID())
            transcript.add(track: "mic", start: 12, text: L("Давайте начнём с бюджета на мониторы.", "Let’s start with the monitor budget."))
            transcript.add(track: "system", start: 27, text: L("Да, у нас до пятницы.", "Yes, we have until Friday."))
            battery.meetingLive.transcript = transcript
            battery.meetingLive.livePause = .lowBattery
            write(LiveTranscriptPanel(live: battery.meetingLive).padding(DS.Space.l).background(Palette.canvas),
                  "meeting-live-paused" + suffix, dir, width: 640, dark: dark)

            // Встреча без полной расшифровки, черновик остался.
            let failed = demoModel()
            write(LiveDraftFallbackRow(live: failed.meetingLive, meeting: "m1").padding(DS.Space.l).background(Palette.canvas),
                  "meeting-live-draft" + suffix, dir, width: 640, dark: dark)

            // Настройки: «Формат звука встреч» и «Сжать старые записи».
            let storage = demoModel()
            storage.audioStorage.backlog = .init(meetings: 12, wavBytes: 8_400_000_000)
            write(MeetingAudioStorageRow(model: storage).padding(DS.Space.l).frame(maxWidth: .infinity, alignment: .topLeading)
                    .background(Palette.canvas),
                  "settings-audio-storage" + suffix, dir, width: 688, dark: dark)

            // Настройки встреч: переключатель расшифровки по ходу встречи.
            let more = demoModel()
            write(VStack(spacing: 0) { MeetingLiveSettingsSection(model: more, part: .live); MeetingLiveSettingsSection(model: more, part: .more) }.padding(DS.Space.l).frame(maxWidth: .infinity, alignment: .topLeading)
                    .background(Palette.canvas),
                  "settings-meeting-live" + suffix, dir, width: 688, dark: dark)
        }
    }

    /// Окно меню-бара на подложке — как `menuStage` в Snapshots.swift.
    @MainActor
    private static func policyMenuStage<V: View>(_ view: V) -> some View {
        view
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.edgeStrong))
            .padding(8)
            .background(Color.dynamic(0xDDE3DF, 0x3A403D))
    }
}
