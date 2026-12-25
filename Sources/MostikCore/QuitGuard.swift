import Foundation

/// Выход из Mostik, пока идёт работа со встречей. Запись без остановки оставила бы дорожки без
/// финального заголовка и встречу со статусом `recording`; расшифровка и импорт при выходе
/// прерываются и тратят попытку дорасшифровки (их две, `MeetingRecovery.maxAttempts`).
public enum QuitGuard {
    public enum Decision: Equatable, Sendable {
        /// Выйти сразу: ничего не идёт.
        case quit
        /// Выключение Mac или выход из учётной записи: не спрашиваем, а сохраняем запись и выходим.
        case stopAndQuit
        /// Спросить человека.
        case ask(Question)
    }

    public enum Question: Equatable, Sendable {
        /// Идёт запись встречи.
        case recording
        /// Записи нет, но расшифровываются или импортируются встречи.
        case busy(transcribing: Int, importing: Int)
    }

    /// - Parameters:
    ///   - systemQuit: выход по выключению, перезагрузке или выходу из учётной записи (`kAEQuitReason`).
    public static func decide(recording: Bool, transcribing: Int, importing: Int, systemQuit: Bool) -> Decision {
        if systemQuit { return recording ? .stopAndQuit : .quit }
        if recording { return .ask(.recording) }
        if transcribing > 0 || importing > 0 { return .ask(.busy(transcribing: transcribing, importing: importing)) }
        return .quit
    }

    /// Текст окна: заголовок, пояснение, кнопка выхода (первая, по Return) и кнопка «остаться».
    public struct Copy: Equatable, Sendable {
        public var title: String
        public var message: String
        public var quit: String
        public var stay: String
    }

    public static func copy(_ question: Question) -> Copy {
        let stay = UIText.pick("Не выходить", "Don’t Quit")
        switch question {
        case .recording:
            return Copy(title: UIText.pick("Идёт запись встречи", "A meeting is being recorded"),
                        message: UIText.pick("Mostik остановит запись и сохранит звук. Расшифровка начнётся при следующем запуске.",
                                             "Mostik will stop recording and save the audio. The transcript starts next time you open Mostik."),
                        quit: UIText.pick("Остановить и выйти", "Stop and Quit"), stay: stay)
        case let .busy(transcribing, importing):
            var parts: [String] = []
            if transcribing > 0 {
                parts.append(UIText.pick("расшифровка (\(transcribing))", "transcribing (\(transcribing))"))
            }
            if importing > 0 {
                parts.append(UIText.pick("импорт файлов (\(importing))", "importing files (\(importing))"))
            }
            let what = parts.joined(separator: UIText.pick(" и ", " and "))
            let tail = importing > 0
                ? UIText.pick((transcribing > 0 ? " " : "") + "Файлы, которые ещё не подготовлены, придётся открыть заново.",
                              (transcribing > 0 ? " " : "") + "Files that aren’t ready yet will need to be opened again.")
                : ""
            return Copy(title: UIText.pick("Mostik ещё работает: ", "Mostik is still working: ") + what,
                        message: (transcribing > 0
                                  ? UIText.pick("Начатая расшифровка продолжится при следующем запуске.",
                                                "Unfinished transcripts resume next time you open Mostik.")
                                  : "") + tail,
                        quit: UIText.pick("Выйти", "Quit"), stay: stay)
        }
    }
}
