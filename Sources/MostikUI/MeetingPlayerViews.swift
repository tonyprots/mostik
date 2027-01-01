import MostikCore
import SwiftUI

// Проигрыватель встречи под расшифровкой: звук целиком, связанный с текстом.
// Таймкод реплики играет с её начала, звучащая реплика подсвечена, расшифровка
// идёт за звуком, пока включено «Следить за текстом». Звук — `MeetingPlayer` (MostikKit),
// арифметика — `MeetingPlayback` (MostikCore).

/// Полоса внизу готовой встречи: проигрыватель и «Заметка».
/// Звука нет (удалён, «только текст») — остаётся одна «Заметка», без неё полосы нет.
struct MeetingPlayerBar: View {
    @ObservedObject var live: MeetingLiveModel
    let meeting: String
    var note: MeetingNoteButton? = nil

    var body: some View {
        if let duration = live.playerAudio[meeting], duration > 0 {
            let state = live.player?.meeting == meeting ? live.player : nil
            VStack(spacing: 0) {
                Hairline()
                HStack(spacing: DS.Space.xs) {
                    Button {
                        state?.playing == true ? live.onPlayerPause() : live.onPlayerPlay(meeting, nil)
                    } label: {
                        Image(systemName: state?.playing == true ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: DS.hit, height: DS.hit)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.ink)
                    .help(state?.playing == true ? L("Пауза", "Pause") : L("Слушать встречу", "Play the meeting"))
                    .accessibilityLabel(state?.playing == true ? L("Пауза", "Pause") : L("Слушать", "Play"))

                    skip(-MeetingPlayback.step, icon: "gobackward.15", help: L("Назад на 15 секунд", "Back 15 seconds"))
                    skip(MeetingPlayback.step, icon: "goforward.15", help: L("Вперёд на 15 секунд", "Forward 15 seconds"))

                    MeetingPlayerScrubber(live: live, clock: live.playerClock, meeting: meeting, duration: duration)

                    rateMenu(state?.rate ?? 1)

                    Toggle(isOn: $live.playerFollows) {
                        Image(systemName: "text.line.first.and.arrowtriangle.forward")
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.mostik(.quiet, compact: true))
                    .help(L("Следить за текстом: расшифровка прокручивается за звуком",
                            "Follow along: the transcript scrolls with the audio"))
                    .accessibilityLabel(L("Следить за текстом", "Follow along"))

                    if let note { note }
                }
                .padding(.horizontal, DS.Space.xl - DS.Space.xs)
                .padding(.vertical, DS.Space.xs)
            }
            .background(Palette.surface)
        } else if let note {
            VStack(spacing: 0) {
                Hairline()
                HStack {
                    Spacer()
                    note
                }
                .padding(.horizontal, DS.Space.xl - DS.Space.xs)
                .padding(.vertical, DS.Space.xs)
            }
            .background(Palette.surface)
        }
    }

    private func skip(_ seconds: Double, icon: String, help: String) -> some View {
        Button {
            // Полоса ещё не открывала звук — первая перемотка его открывает.
            if live.player?.meeting != meeting { live.onPlayerPrepare(meeting) }
            live.onPlayerSkip(seconds)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .regular))
                .frame(width: DS.hit, height: DS.hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.inkSecondary)
        .help(help)
        .accessibilityLabel(help)
    }

    private func rateMenu(_ rate: Float) -> some View {
        ActionList(help: L("Скорость: голос не меняет высоту", "Speed: voices keep their pitch")) {
            ForEach(MeetingPlayback.rates, id: \.self) { value in
                MoreItem(MeetingPlayback.rateLabel(value, russian: L10n.isRussian), nil, checked: value == rate) {
                    if live.player?.meeting != meeting { live.onPlayerPrepare(meeting) }
                    live.onPlayerRate(value)
                }
            }
        } label: { _ in
            Text(MeetingPlayback.rateLabel(rate, russian: L10n.isRussian))
                .font(TType.figure(12, .medium))
                .foregroundStyle(Palette.ink)
                .frame(minWidth: 40, minHeight: DS.hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// Позиция, ползунок и длительность. Смотрит на `PlayerClock` — десять обновлений в секунду
/// перерисовывают только её, не расшифровку.
private struct MeetingPlayerScrubber: View {
    @ObservedObject var live: MeetingLiveModel
    @ObservedObject var clock: PlayerClock
    let meeting: String
    let duration: Double
    /// Пока ползунок тянут, позиция — его, а не звука.
    @State private var dragging: Double?

    var body: some View {
        let mine = live.player?.meeting == meeting
        let position = dragging ?? (mine ? clock.position : 0)
        HStack(spacing: DS.Space.xs) {
            Text(Fmt.clock(position))
                .font(TType.figure(12, .regular))
                .foregroundStyle(Palette.inkSecondary)
                .frame(minWidth: 40, alignment: .trailing)
            Slider(value: Binding(get: { position }, set: { dragging = $0 }), in: 0...max(duration, 1)) { editing in
                guard !editing, let target = dragging else { return }
                if live.player?.meeting != meeting { live.onPlayerPrepare(meeting) }
                live.onPlayerSeek(target)
                dragging = nil
            }
            .controlSize(.small)
            .tint(Palette.accent)
            .accessibilityLabel(L("Позиция", "Position"))
            .accessibilityValue(Fmt.clock(position))
            Text(Fmt.clock(duration))
                .font(TType.figure(12, .regular))
                .foregroundStyle(Palette.inkSecondary)
                .frame(minWidth: 40, alignment: .leading)
        }
    }
}

/// Таймкод реплики: у готовой встречи со звуком — кнопка «Слушать с …».
struct MeetingTimecode: View {
    @ObservedObject var live: MeetingLiveModel
    let meeting: String
    let start: Double
    let interactive: Bool

    var body: some View {
        let label = Text(Fmt.clock(start))
            .font(TType.figure(12, .regular))
            .frame(width: 40, alignment: .trailing)
        if interactive, (live.playerAudio[meeting] ?? 0) > 0 {
            Button { live.onPlayerPlay(meeting, start) } label: { label.contentShape(Rectangle()) }
                .buttonStyle(MeetingTimecodeStyle())
                .help(L("Слушать с ", "Play from ") + Fmt.clock(start))
                .accessibilityLabel(L("Слушать с ", "Play from ") + Fmt.clock(start))
        } else {
            label.foregroundStyle(Palette.inkSecondary)
        }
    }
}

/// Таймкод-кнопка выглядит как таймкод; при наведении — акцентом, чтобы было видно, что он нажимается.
private struct MeetingTimecodeStyle: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovering || configuration.isPressed ? Palette.accent : Palette.inkSecondary)
            .onHover { hovering = $0 }
    }
}

/// Подсветка реплики, которая сейчас звучит в проигрывателе.
struct MeetingPlayingLine: ViewModifier {
    @ObservedObject var live: MeetingLiveModel
    let meeting: String
    let line: Int

    func body(content: Content) -> some View {
        let on = live.player?.meeting == meeting && live.playerLine == line
        // Подложка выходит за края строки и не сдвигает раскладку.
        content.background(
            RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous)
                .fill(on ? Palette.selection : .clear)
                .padding(-DS.Space.xxs)
        )
    }
}

extension View {
    func meetingPlayingLine(_ live: MeetingLiveModel, meeting: String, line: Int) -> some View {
        modifier(MeetingPlayingLine(live: live, meeting: meeting, line: line))
    }
}

/// Расшифровка идёт за звуком: новая звучащая реплика — прокрутка к ней, пока играет и включено слежение.
struct MeetingPlayerScrollDriver: View {
    @ObservedObject var live: MeetingLiveModel
    let meeting: String
    let proxy: ScrollViewProxy

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: live.playerLine) { _, line in
                guard let line, live.playerFollows, live.isPlaying(meeting) else { return }
                withAnimation(Motion.scroll) { proxy.scrollTo(line, anchor: .center) }
            }
    }
}
