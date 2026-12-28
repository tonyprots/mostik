import Foundation

// GAP-4 ревью 2026-12-21: у записи встречи не было верхней границы и проверки места на диске.
// «Не останавливать» отключает автостоп до конца записи, и забытая запись шла часами. Здесь только
// решения: напоминания, порог места, предел очереди записи. Таймеры, диск и карточки — у приложения.

/// Напоминания о долгой записи (GAP-4): запись идёт два часа и дальше каждые два часа; обе дорожки
/// молчат 15 минут подряд. Ничего не останавливают — только карточка «Понятно».
///
/// Два часа: встречи длиннее редки, а забытая после звонка запись к этому времени уже видна. Повтор
/// через два часа, а не каждый час: человек, который сознательно пишет длинную сессию, не должен
/// закрывать карточку каждый час. 15 минут тишины: живой разговор столько не молчит даже на перерыве
/// «пять минут, кофе»; это скорее закончившаяся встреча.
public struct RecordingReminders: Equatable, Sendable {
    public static let longAfter: Double = 2 * 3600
    public static let longRepeat: Double = 2 * 3600
    public static let silenceAfter: Double = 15 * 60

    public enum Event: Equatable, Sendable {
        /// Запись идёт уже `hours` часов.
        case longRecording(hours: Int)
        /// Ни одна дорожка ничего не слышит `minutes` минут подряд.
        case longSilence(minutes: Int)
    }

    private var nextLong = Self.longAfter
    private var silenceWarned = false

    public init() {}

    /// Раз в тик. `elapsed` — секунды записи без пауз, `quietFor` — сколько секунд подряд молчат все
    /// дорожки записи (меньшее из «тишины подряд» по дорожкам). Тишина прервалась — следующая
    /// 15-минутная снова напомнит.
    public mutating func update(elapsed: Double, quietFor: Double) -> [Event] {
        var events: [Event] = []
        if elapsed >= nextLong {
            events.append(.longRecording(hours: Int((elapsed / 3600).rounded(.down))))
            while nextLong <= elapsed { nextLong += Self.longRepeat }
        }
        if quietFor >= Self.silenceAfter {
            if !silenceWarned {
                silenceWarned = true
                events.append(.longSilence(minutes: Int((quietFor / 60).rounded(.down))))
            }
        } else {
            silenceWarned = false
        }
        return events
    }
}

/// Свободное место на томе папки встреч (GAP-4): проверка раз в минуту, предупреждение и остановка.
///
/// Дорожка — WAV 16 кГц, моно, 16 бит: 32 000 байт в секунду, 1,92 МБ в минуту, 115 МБ в час; две
/// дорожки звонка — 3,84 МБ в минуту, 230 МБ в час. Пороги:
/// - `hardFloor` 500 МБ — запись останавливается штатно (заголовки дописаны, встреча уходит в
///   расшифровку). Не ноль: после встречи расшифровке нужно место того же порядка, что сам звук
///   (склейка сегментов `*.joined.wav`, копия у распознавания), а macOS у самого края перестаёт
///   писать свои файлы. 500 МБ хватает на склейку двух дорожек двухчасовой встречи.
/// - предупреждение — когда до `hardFloor` осталось меньше часа записи при нынешнем числе дорожек,
///   но не ниже 2 ГБ: 2 ГБ — это меньше часа запаса на любом Маке с другими программами, и про такой
///   диск человеку стоит знать заранее. Для двух дорожек граница 2 ГБ, на час звука её не превзойти.
/// Предупреждение одно; вернулось место с запасом (`rearmMargin`) — следующее снова скажет.
public struct DiskSpacePolicy: Equatable, Sendable {
    public static let checkEvery: Double = 60
    public static let bytesPerTrackSecond: Int64 = 16_000 * 2
    public static let hardFloor: Int64 = 500 * 1_000_000
    public static let warnAtLeast: Int64 = 2 * 1_000_000_000
    public static let warnHeadroom: Double = 3600
    public static let rearmMargin: Int64 = 500 * 1_000_000

    public enum Action: Equatable, Sendable {
        case none
        /// Места мало: до остановки примерно `minutesLeft` минут записи.
        case warn(minutesLeft: Int)
        /// Места почти нет — остановить запись.
        case stop
    }

    private var warned = false

    public init() {}

    public static func bytesPerSecond(tracks: Int) -> Int64 { bytesPerTrackSecond * Int64(max(1, tracks)) }

    /// Свободное место тома папки `path` (`volumeAvailableCapacityForImportantUsage`); nil — не узнали.
    /// URL каждый раз новый и без кэша: NSURL держит значения ресурсов до прохода run loop, а проверка
    /// идёт на фоновом потоке без run loop — с тем же URL она видела бы первое значение всю запись.
    public static func freeSpace(atPath path: String) -> Int64? {
        var url = URL(fileURLWithPath: path)
        url.removeAllCachedResourceValues()
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                       .volumeAvailableCapacityKey])
        return freeSpace(important: values?.volumeAvailableCapacityForImportantUsage,
                         plain: values?.volumeAvailableCapacity.map { Int64($0) })
    }

    /// Место «для важного» учитывает то, что macOS готова освободить, но иногда не приходит (ноль или nil) при
    /// свободном диске (видели на машине сборки 2026-12-28). Ноль остановил бы запись встречи как
    /// «диск полон», поэтому вместо нуля и nil берётся обычное свободное место.
    public static func freeSpace(important: Int64?, plain: Int64?) -> Int64? {
        if let important, important > 0 { return important }
        return plain ?? important
    }

    /// Граница предупреждения для этого числа дорожек.
    public static func warnBelow(tracks: Int) -> Int64 {
        max(warnAtLeast, hardFloor + Int64(warnHeadroom) * bytesPerSecond(tracks: tracks))
    }

    /// Минуты записи до `hardFloor` при этом свободном месте.
    public static func minutesLeft(free: Int64, tracks: Int) -> Int {
        Int(max(0, free - hardFloor) / bytesPerSecond(tracks: tracks) / 60)
    }

    /// `free` — `volumeAvailableCapacityForImportantUsage` тома папки встреч; nil — не узнали
    /// (том отключён, ошибка): ничего не делаем, сбой записи поймает `onWriteFailure`.
    public mutating func check(free: Int64?, tracks: Int) -> Action {
        guard let free else { return .none }
        if free < Self.hardFloor { return .stop }
        let threshold = Self.warnBelow(tracks: tracks)
        if free < threshold {
            guard !warned else { return .none }
            warned = true
            return .warn(minutesLeft: Self.minutesLeft(free: free, tracks: tracks))
        }
        if free >= threshold + Self.rearmMargin { warned = false }
        return .none
    }
}

/// Предел очереди записи дорожки на диск (GAP-4). `MeetingWAVStream` пишет на своей очереди, а колбэк
/// звука только ставит туда буферы; если диск встал (сетевой том, засыпающий USB-диск, своп), очередь
/// без предела росла в памяти без конца. Колбэк звука ждать не может, поэтому политика — отбросить
/// новый буфер, посчитать и сказать в журнал и манифест.
///
/// Отброшенное не выпадает из шкалы дорожки: его длина — «долг тишиной» (`owedBytes`), и следующий
/// принятый буфер ставится в очередь после стольких же нулей (`admitPadded`), а при закрытии файла
/// остаток долга дописывается нулями. Иначе всё после отброса съезжало бы раньше на его длину,
/// дорожки расходились бы на разную величину, и ни поиск эха, ни линейное выравнивание по
/// `sync.jsonl` (REC-2) такую ступеньку не исправят.
///
/// Предел — 60 с звука дорожки (1,92 МБ): дольше диск не стоит даже при пробуждении внешнего тома,
/// а памяти это почти не стоит. Пустая очередь принимает буфер любого размера: заливка тишиной
/// длинного разрыва (`TrackGap`) бывает больше предела, и её потеря сдвинула бы дорожку.
public struct WriteQueueBudget: Equatable, Sendable {
    public static let seconds: Double = 60

    public let limit: Int
    public private(set) var pending = 0
    public private(set) var droppedChunks = 0
    public private(set) var droppedBytes = 0
    /// Сколько буферов отброшено подряд, с последней успешной постановки.
    public private(set) var dropRun = 0
    /// Отброшенные байты, ещё не возмещённые нулями в очереди.
    public private(set) var owedBytes = 0
    /// Положение конца дорожки в байтах данных: принятое плюс отброшенное (оно станет тишиной).
    /// По нему считаются метки `sync.jsonl` — сэмпл, на который ляжет следующий буфер.
    public private(set) var timelineBytes = 0

    public init(limit: Int) { self.limit = max(1, limit) }

    public static func forTrack(sampleRate: Int) -> WriteQueueBudget {
        WriteQueueBudget(limit: Int(Double(sampleRate * 2) * seconds))
    }

    /// Поставить в очередь `bytes`? false — отброшено и посчитано.
    @discardableResult
    public mutating func admit(_ bytes: Int) -> Bool { admitPadded(bytes) != nil }

    /// Поставить в очередь `bytes` вместе с долгом тишиной. Возвращает, сколько нулевых байтов записать
    /// перед буфером (весь долг, он гасится), или nil — буфер отброшен и добавлен к долгу.
    /// Буфер без долга не принимается: тогда он лёг бы раньше своего места на шкале.
    public mutating func admitPadded(_ bytes: Int) -> Int? {
        guard bytes > 0 else { return 0 }
        timelineBytes += bytes
        let total = bytes + owedBytes
        if pending == 0 || pending + total <= limit {
            pending += total
            dropRun = 0
            let padding = owedBytes
            owedBytes = 0
            return padding
        }
        droppedChunks += 1
        droppedBytes += bytes
        dropRun += 1
        owedBytes += bytes
        return nil
    }

    /// Закрытие файла: остаток долга тишиной, который надо дописать нулями; долг гасится.
    public mutating func settleOwed() -> Int {
        let owed = owedBytes
        owedBytes = 0
        return owed
    }

    /// Очередь дописала (или не смогла дописать) `bytes`.
    public mutating func finished(_ bytes: Int) {
        pending = max(0, pending - bytes)
    }

    /// Секунды отброшенного звука при частоте `sampleRate`.
    public func droppedSeconds(sampleRate: Int) -> Double {
        Double(droppedBytes) / Double(max(1, sampleRate * 2))
    }

    /// Значение для `recording.write_drops.<файл>`; nil — ничего не отброшено.
    public func manifestValue(sampleRate: Int) -> [String: Any]? {
        guard droppedChunks > 0 else { return nil }
        return ["chunks": droppedChunks, "seconds": (droppedSeconds(sampleRate: sampleRate) * 100).rounded() / 100]
    }
}

/// Тексты напоминаний GAP-4 — для карточки-предупреждения.
public enum RecordingLimitText {
    public static func title(_ event: RecordingReminders.Event) -> String {
        switch event {
        case let .longRecording(hours):
            return UIText.pick("Запись идёт уже \(hours) ч", "Recording for \(hours) h now")
        case let .longSilence(minutes):
            return UIText.pick("Тишина \(minutes) минут", "\(minutes) minutes of silence")
        }
    }

    public static func detail(_ event: RecordingReminders.Event) -> String {
        switch event {
        case .longRecording:
            return UIText.pick("Если встреча закончилась, остановите запись. Если нет — ничего делать не нужно, запись продолжится.",
                               "If the meeting is over, stop the recording. Otherwise there’s nothing to do — recording continues.")
        case .longSilence:
            return UIText.pick("Ни микрофон, ни звук звонка ничего не слышат. Если встреча закончилась, остановите запись.",
                               "Neither the microphone nor the call audio hears anything. If the meeting is over, stop the recording.")
        }
    }

    public static func diskLowTitle() -> String {
        UIText.pick("На диске мало места", "Low disk space")
    }

    public static func diskLowDetail(minutesLeft: Int) -> String {
        UIText.pick("Места хватит примерно на \(minutesLeft) мин записи. Потом Mostik сам остановит запись и сохранит встречу. Освободите место, чтобы писать дальше.",
                    "There’s room for about \(minutesLeft) min more. Then Mostik stops the recording and keeps the meeting. Free up space to keep going.")
    }

    public static func diskStopped() -> String {
        UIText.pick("Место на диске кончилось — запись остановлена, встреча сохранена",
                    "Out of disk space — recording stopped, the meeting is saved")
    }
}

/// Приглушение вывода на время диктовки (H6, REC-9). Посреди записи встречи вывод не трогаем:
/// иначе человек, продиктовавший что-то во время звонка, перестаёт слышать собеседников, а системная
/// дорожка встречи пишет то же, что и раньше, — приглушение ей ничем не помогает.
public enum DictationDucking {
    public static func shouldMute(setting: Bool, meetingRecording: Bool) -> Bool {
        setting && !meetingRecording
    }
}
