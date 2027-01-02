import SwiftUI
import MostikCore

/// Группа «Диагностика» в Настройках (R7): что мешает диктовке и как это починить.
/// Строка на проверку: точка статуса, что проверяли, что не так, кнопка «Исправить».
struct DoctorSection: View {
    @ObservedObject var doctor: DoctorModel
    /// Когда всё хорошо, проверки свёрнуты в одну строку; проблемы видны всегда.
    @State private var expanded = false

    /// Ошибки, предупреждения и то, что ещё не ответило. Невыданный доступ по желанию проблемой не считается.
    private var problems: [DoctorCheck] { sorted.filter { $0.status != .ok && !skippedByChoice($0) } }
    private func skippedByChoice(_ check: DoctorCheck) -> Bool {
        check.status == .unknown && [.systemAudio, .screenCapture, .loginItem].contains(check.kind)
    }
    private var allGoodHint: String {
        let skipped = sorted.filter(skippedByChoice).map { DoctorModel.title($0.kind) }
        return L("Микрофон, модели и место на диске в порядке.", "Microphone, models and disk space are fine.")
            + (skipped.isEmpty ? "" : "\n" + L("Не включено, можно и без этого: ", "Off, and optional: ") + skipped.joined(separator: ", ") + ".")
    }
    /// Последняя попытка записи сорвалась: об этом говорим и в свёрнутом виде.
    private var badAttempt: RecordingAttempt? {
        doctor.recordingAttempt.flatMap { $0.refusal != nil || ($0.session != nil && !$0.receivedAudio) ? $0 : nil }
    }

    var body: some View {
        FormGroup(title: L("Диагностика", "Diagnostics"), accessory: AnyView(header)) {
            if doctor.checks.isEmpty {
                FormNote(text: L("Диагностика ещё не запускалась.", "Diagnostics haven’t run yet."))
            } else if expanded {
                FormNote(text: doctor.recordingAttempt.map(recordingStatus)
                         ?? L("С запуска приложения команда записи ещё не поступала.", "No recording command has arrived since launch."))
                FormDivider()
                rows(sorted)
                more(L("Свернуть", "Collapse"))
            } else if problems.isEmpty && badAttempt == nil {
                FormRow(title: L("Всё хорошо", "All good"),
                        hint: allGoodHint,
                        status: Palette.accent) {
                    Button(L("Подробнее", "Details")) { expanded = true }
                        .buttonStyle(.mostik(.quiet, compact: true))
                }
            } else {
                if let badAttempt {
                    FormNote(text: recordingStatus(badAttempt))
                    if !problems.isEmpty { FormDivider() }
                }
                rows(problems)
                more(L("Показать все проверки", "Show all checks"))
            }
        }
        .onAppear { doctor.onRun() }
    }

    private func rows(_ checks: [DoctorCheck]) -> some View {
        ForEach(Array(checks.enumerated()), id: \.element.id) { index, check in
            if index > 0 { FormDivider() }
            row(check)
        }
    }

    @ViewBuilder private func more(_ title: String) -> some View {
        FormDivider()
        Button(title) { expanded.toggle() }
            .buttonStyle(.mostik(.quiet, compact: true))
            .padding(.leading, -10)
            .padding(.vertical, DS.Space.xxs)
    }

    private func recordingStatus(_ attempt: RecordingAttempt) -> String {
        let trigger = switch attempt.trigger {
        case .hold: L("удержание клавиши", "hold key")
        case .toggle: L("переключатель записи", "recording shortcut")
        case .menu: L("команда в меню", "menu command")
        }
        var lines = [L("Последняя попытка записи", "Last recording attempt") + " · " + Fmt.time(attempt.at) + " · " + trigger]
        if let refusal = attempt.refusal { lines.append(refusal) }
        if attempt.session != nil {
            lines.append(attempt.receivedAudio ? L("Звук с микрофона пошёл.", "Microphone audio came through.")
                                                : L("Звука с микрофона не было.", "No microphone audio came through."))
            switch attempt.windowVisible {
            case true: lines.append(L("Окошко диктовки было на экране.", "The dictation window was on screen."))
            case false: lines.append(L("Окошко диктовки не появилось на экране.", "The dictation window did not appear on screen."))
            default: lines.append(L("Появилось ли окошко диктовки, неизвестно.", "It is not known whether the dictation window appeared."))
            }
        }
        return lines.joined(separator: "\n")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
            if let at = doctor.checkedAt {
                Text(L("проверено в ", "checked at ") + Fmt.time(at))
                    .font(TType.caption).foregroundStyle(Palette.inkSecondary)
            }
            if expanded {
                Button(L("Журналы в Finder", "Logs in Finder")) { doctor.onRevealLogs() }
                    .buttonStyle(.mostik(.quiet, compact: true))
            }
            Button(L("Проверить снова", "Check again")) { doctor.onRun() }
                .buttonStyle(.mostik(.secondary, compact: true))
                .disabled(doctor.running)
        }
    }

    /// Проблемы наверх, порядок внутри статуса — как в `Doctor.evaluate`.
    private var sorted: [DoctorCheck] {
        doctor.checks.enumerated()
            .sorted { a, b in
                let (sa, sb) = (rank(a.element.status), rank(b.element.status))
                return sa != sb ? sa < sb : a.offset < b.offset
            }
            .map(\.element)
    }

    private func rank(_ status: DoctorCheck.Status) -> Int {
        switch status {
        case .failed: 0
        case .warning: 1
        case .unknown: 2
        case .ok: 3
        }
    }

    private func row(_ check: DoctorCheck) -> some View {
        HStack(alignment: .center, spacing: DS.Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                StatusDot(color: color(check.status), size: 7, label: statusLabel(check.status))
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 0.5 }
                VStack(alignment: .leading, spacing: 3) {
                    Text(DoctorModel.title(check.kind)).font(TType.body).foregroundStyle(Palette.ink)
                    Text(check.detail).font(TType.callout).foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: DS.Space.m)
            // «Показать в Finder» нужен и когда всё в порядке: журнал смотрят не только при сбое.
            if let fix = check.fix, check.status != .ok || fix == .showLogs {
                Button(DoctorModel.fixTitle(fix)) { doctor.onFix(fix) }
                    .buttonStyle(.mostik(check.status == .failed ? .primary : .secondary, compact: true))
            }
        }
        .padding(.vertical, DS.Space.s)
        .accessibilityElement(children: .combine)
    }

    /// Смысл точки для VoiceOver: цвет сам по себе не читается.
    private func statusLabel(_ status: DoctorCheck.Status) -> String {
        switch status {
        case .ok: L("в порядке", "OK")
        case .warning: L("внимание", "warning")
        case .failed: L("ошибка", "failed")
        case .unknown: L("не проверено", "not checked")
        }
    }

    private func color(_ status: DoctorCheck.Status) -> Color {
        switch status {
        case .ok: Palette.accent
        case .warning: Palette.doubt
        case .failed: Palette.record
        case .unknown: Palette.inkTertiary
        }
    }
}
