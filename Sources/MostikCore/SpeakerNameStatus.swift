import Foundation

/// Откуда сейчас берутся имена говорящих и что сделать человеку (VKS-5). Пользователь не знал, что
/// для имён нужно включить субтитры в Teams, Slack и Meet, открыть список участников в Телемосте
/// и выдать «Запись экрана»: без неё не читаются плашки Телемоста и рамка говорящего в Zoom.
/// Одна строка — в плашке записи; то же правило про «Запись экрана» — в «Проверке».
public enum SpeakerNameStatus {
    /// Источник имён по приложению звонка (то, что читает наблюдатель говорящих).
    public enum Source: Equatable, Sendable {
        case zoom
        case telemostDesktop
        case telemostWeb
        case meet
        case teams
        case slack
        /// Звонок есть, но окно его клиента Mostik не читает: имена — только из календаря.
        case unsupported(app: String?)
    }

    public struct Facts: Equatable, Sendable {
        /// nil — звонка нет (встреча в комнате, звонок закончился): строки нет.
        public var source: Source?
        public var accessibility: Bool
        /// Разрешение «Запись экрана» (кадры окна звонка).
        public var screenRecording: Bool
        /// Кадры можно снимать: не режим «только текст».
        public var framesAllowed: Bool
        /// На этой встрече уже прочитаны имена участников (плитки, список, страница).
        public var namesSeen: Bool
        /// На этой встрече уже пришли субтитры с именами.
        public var captionsSeen: Bool

        public init(source: Source?, accessibility: Bool = true, screenRecording: Bool = false,
                    framesAllowed: Bool = true, namesSeen: Bool = false, captionsSeen: Bool = false) {
            self.source = source; self.accessibility = accessibility; self.screenRecording = screenRecording
            self.framesAllowed = framesAllowed; self.namesSeen = namesSeen; self.captionsSeen = captionsSeen
        }
    }

    public struct Line: Equatable, Sendable {
        /// true — человеку есть что сделать (строка заметнее), false — всё работает или сделать нечего.
        public var action: Bool
        public var text: String
        /// Кнопка «Системные настройки…» к «Записи экрана».
        public var opensScreenSettings: Bool
        public init(action: Bool, text: String, opensScreenSettings: Bool = false) {
            self.action = action; self.text = text; self.opensScreenSettings = opensScreenSettings
        }
    }

    public static func line(_ f: Facts) -> Line? {
        guard let source = f.source else { return nil }
        func t(_ ru: String, _ en: String) -> String { UIText.pick(ru, en) }
        // Без Универсального доступа наблюдатель не видит ни одного окна — и «клиент не читается» было бы неправдой.
        guard f.accessibility else {
            return Line(action: true, text: t("Имена собеседников: нужен Универсальный доступ — без него окно звонка не видно.",
                                              "Speaker names need Accessibility — without it Mostik can’t see the call window."))
        }
        if case .unsupported(let app) = source {
            let name = app ?? t("клиента", "this client")
            return Line(action: false, text: t("Имена — только из календаря: окно \(name) Mostik не читает.",
                                               "Names come from the calendar only: Mostik can’t read the \(name) window."))
        }
        let frames = f.screenRecording && f.framesAllowed
        switch source {
        case .zoom:
            if frames { return Line(action: false, text: t("Имена: окно Zoom и рамка говорящего.", "Names: the Zoom window and the speaker frame.")) }
            if !f.framesAllowed {
                return Line(action: false, text: t("Имена: подписи плиток Zoom. В режиме «Только текст» рамка говорящего не читается.",
                                                   "Names: Zoom tile labels. In Text only mode the speaker frame isn’t read."))
            }
            return Line(action: true, text: t("Zoom: кто говорит в группе, видно по рамке — для неё нужна «Запись экрана».",
                                              "Zoom: who’s speaking in a group shows in the speaker frame — it needs Screen Recording."),
                        opensScreenSettings: true)
        case .telemostWeb:
            // Веб-Телемост отдаёт имена деревом страницы — без кадров и без «Записи экрана».
            if f.namesSeen { return Line(action: false, text: t("Имена: страница Телемоста.", "Names: the Telemost page.")) }
            return Line(action: true, text: t("Телемост: откройте список участников, чтобы Mostik видел имена.",
                                              "Telemost: open the participant list so Mostik can see names."))
        case .telemostDesktop:
            // Список участников читается через Универсальный доступ; «Запись экрана» добавляет имена с плиток.
            if f.namesSeen {
                return Line(action: false, text: frames ? t("Имена: список участников и плитки Телемоста.", "Names: the Telemost participant list and tiles.")
                                                         : t("Имена: список участников Телемоста.", "Names: the Telemost participant list."))
            }
            if !f.framesAllowed {
                return Line(action: true, text: t("Телемост: откройте список участников — в режиме «Только текст» плитки не читаются.",
                                                  "Telemost: open the participant list — in Text only mode tiles aren’t read."))
            }
            if !f.screenRecording {
                return Line(action: true, text: t("Телемост: откройте список участников; «Запись экрана» добавит имена с плиток.",
                                                  "Telemost: open the participant list; Screen Recording adds names from tiles."),
                            opensScreenSettings: true)
            }
            return Line(action: true, text: t("Телемост: откройте список участников, чтобы Mostik видел имена.",
                                              "Telemost: open the participant list so Mostik can see names."))
        case .meet:
            if f.captionsSeen { return Line(action: false, text: t("Имена: субтитры Meet.", "Names: Meet captions.")) }
            if f.namesSeen { return Line(action: false, text: t("Имена: страница Meet.", "Names: the Meet page.")) }
            return Line(action: true, text: t("Meet: включите субтитры (CC) — по ним Mostik узнаёт, кто говорит.",
                                              "Meet: turn on captions (CC) — that’s how Mostik knows who’s speaking."))
        case .teams, .slack:
            let app = source == .teams ? "Teams" : "Slack"
            if f.captionsSeen { return Line(action: false, text: t("Имена: субтитры \(app).", "Names: \(app) captions.")) }
            if f.namesSeen { return Line(action: false, text: t("Имена: окно \(app).", "Names: the \(app) window.")) }
            return Line(action: true, text: t("\(app): включите субтитры — без них имён говорящих не будет.",
                                              "\(app): turn on captions — without them there are no speaker names."))
        case .unsupported:
            return nil
        }
    }

    /// Что наблюдатель говорящих сообщал об источнике имён за этот звонок (VKS-5). Цель наблюдателя
    /// пропадает и возвращается на ходу: вкладку звонка увели на документ, окно ещё не найдено в первые
    /// секунды записи. Без памяти плашка в эти моменты говорила «окно не читается», а прочитанные
    /// имена и субтитры забывались, и человека снова просили включить субтитры.
    public struct Memory: Equatable, Sendable {
        /// Сколько секунд от начала записи источник может не находиться, прежде чем звать клиент
        /// «нечитаемым»: первая попытка найти окно идёт асинхронно.
        public static let grace: Double = 10

        public private(set) var source: Source?
        public private(set) var namesSeen = false
        public private(set) var captionsSeen = false
        private var app: String?

        public init() {}

        /// Отчёт наблюдателя. nil — цель сейчас не найдена: прежний источник остаётся.
        public mutating func report(source next: Source?, namesSeen names: Bool, captionsSeen captions: Bool) {
            guard let next else { return }
            if next != source { source = next; namesSeen = false; captionsSeen = false }
            namesSeen = namesSeen || names
            captionsSeen = captionsSeen || captions
        }

        /// Приложение звонка по детектору. Сменилось с известного — это другой звонок (или звонок кончился),
        /// прежние сведения к нему не относятся. С неизвестного на известное — не сброс: наблюдатель мог
        /// отчитаться раньше, чем детектор назвал приложение.
        public mutating func callApp(_ next: String?) {
            guard next != app else { return }
            if app != nil { source = nil; namesSeen = false; captionsSeen = false }
            app = next
        }

        /// Сведения для строки. `elapsed` — секунды с начала записи; nil — строки нет.
        public func facts(elapsed: Double, accessibility: Bool, screenRecording: Bool, framesAllowed: Bool) -> Facts? {
            let resolved = source ?? (app != nil && elapsed >= Self.grace ? .unsupported(app: app) : nil)
            guard let resolved else { return nil }
            return Facts(source: resolved, accessibility: accessibility, screenRecording: screenRecording,
                         framesAllowed: framesAllowed, namesSeen: namesSeen, captionsSeen: captionsSeen)
        }
    }

    /// Строка «Проверки» про «Запись экрана» (то же правило, что в плашке): что без неё не работает.
    public static func checkupDetail(screenRecording: Bool, russian: Bool) -> String {
        if screenRecording {
            return russian ? "Разрешено: имена с плиток Телемоста и рамка говорящего в Zoom читаются."
                : "Allowed: names on call tiles and the Zoom speaker frame are read."
        }
        return russian
            ? "Нужно для имён на встречах: без неё не читаются плитки Телемоста и рамка говорящего в Zoom, и не сохраняются слайды. В Teams, Slack и Meet имена берутся из субтитров — включите их в звонке."
            : "Needed for names in meetings: without it call tiles and the Zoom speaker frame aren’t read, and slides aren’t saved. In Teams, Slack and Meet names come from captions — turn them on in the call."
    }
}
