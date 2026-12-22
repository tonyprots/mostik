import Foundation

// GAP-5: живая расшифровка во время звонка (W10) — когда её ставить на паузу, когда она включена
// по умолчанию, и что остаётся от неё после встречи. Платформа (PowerMonitor) — в MostikKit.

/// Почему живая расшифровка стоит на паузе. Порядок — по важности: нагрев перекрывает остальное.
public enum LivePause: String, Equatable, Sendable {
    /// Нагрев `serious` или `critical`.
    case thermal
    /// Включён режим энергосбережения.
    case lowPower = "low_power"
    /// Питание от батареи, заряд ниже 20 %.
    case lowBattery = "low_battery"

    /// Порог заряда — как у тёплого микрофона и проверяющей движка (`power.py`).
    public static let batteryPercent = 20

    /// Причина паузы по состоянию питания; nil — расшифровка идёт.
    public static func reason(thermal: String, lowPower: Bool, onBattery: Bool, batteryPercent: Int?) -> LivePause? {
        if thermal == "serious" || thermal == "critical" { return .thermal }
        if lowPower { return .lowPower }
        if onBattery, let percent = batteryPercent, percent < Self.batteryPercent { return .lowBattery }
        return nil
    }

    /// Строка в плашке записи: что случилось и что будет.
    public var text: String {
        switch self {
        case .thermal:
            UIText.pick("Расшифровка по ходу на паузе: Mac перегрелся. Запись идёт, полная расшифровка — после встречи.",
                        "Live draft paused: the Mac is hot. Recording continues; the full transcript comes after the meeting.")
        case .lowPower:
            UIText.pick("Расшифровка по ходу на паузе: включено энергосбережение. Запись идёт, полная расшифровка — после встречи.",
                        "Live draft paused: Low Power Mode is on. Recording continues; the full transcript comes after the meeting.")
        case .lowBattery:
            UIText.pick("Расшифровка по ходу на паузе: заряд ниже 20 %. Запись идёт, полная расшифровка — после встречи.",
                        "Live draft paused: battery below 20%. Recording continues; the full transcript comes after the meeting.")
        }
    }

    /// Короткая строка для меню строки меню.
    public var short: String {
        switch self {
        case .thermal: UIText.pick("Расшифровка по ходу на паузе — Mac перегрелся", "Live draft paused — Mac is hot")
        case .lowPower: UIText.pick("Расшифровка по ходу на паузе — энергосбережение", "Live draft paused — Low Power Mode")
        case .lowBattery: UIText.pick("Расшифровка по ходу на паузе — заряд ниже 20 %", "Live draft paused — battery below 20%")
        }
    }
}

/// Включена ли живая расшифровка, если человек её не выбирал: на Mac с 8 ГБ и меньше — нет.
/// Там основная модель, Whisper и запись встречи вместе уводят систему в своп (`MemoryProfile`).
public enum LiveTranscriptDefault {
    public static func isOn(memoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        !MemoryProfile.isLow(memoryBytes)
    }
}

/// Черновик по ходу встречи в папке встречи (GAP-5): строки живой расшифровки, пока не готова полная.
/// Нужен, когда полная расшифровка не удалась или её отменили, — тогда это единственный текст встречи.
/// Помечен как предварительный в самом файле и в манифесте (`live_draft.provisional`).
/// Полная расшифровка готова — черновик убирается: в нём нет ничего, чего не было бы в ней.
public enum LiveDraft {
    public static let fileName = "live-draft.md"

    /// Markdown черновика: заголовок-предупреждение и строки `[мм:сс] Имя: текст`.
    /// `previous` — текст прежних частей встречи (W16): продолжение не стирает их черновик.
    public static func markdown(_ transcript: LiveTranscript, previous: String?, russian: Bool) -> String {
        var parts: [String] = []
        let lines = transcript.plainText(russian: russian)
        if let previous, !previous.isEmpty {
            parts.append(previous.trimmingCharacters(in: .whitespacesAndNewlines))
            if !lines.isEmpty { parts.append(russian ? "— продолжение записи —" : "— recording continued —") }
        } else {
            parts.append(header(russian: russian))
        }
        if !lines.isEmpty { parts.append(lines) }
        return parts.joined(separator: "\n\n") + "\n"
    }

    public static func header(russian: Bool) -> String {
        russian
            ? "# Черновик по ходу встречи\n\n> Предварительный текст, не расшифровка. Записан кусками во время звонка: без разделения собеседников по голосам, без проверки, с пропусками. Полная расшифровка — `transcript.md`; когда она готова, этот файл удаляется."
            : "# Live draft\n\n> Provisional text, not the transcript. Captured in pieces during the call: no voice separation, no verification, with gaps. The full transcript is `transcript.md`; once it’s ready this file is removed."
    }

    /// Поле манифеста `live_draft`.
    public static func manifestValue(lines: Int, date: Date) -> [String: Any] {
        ["file": fileName, "provisional": true, "lines": lines, "updated_at": MeetingFolder.iso(date)]
    }

    /// Показывать ли черновик вместо расшифровки: полной нет (не удалась, отменена, не начиналась), черновик есть.
    public static func isFallback(manifest: [String: Any]?, draftExists: Bool) -> Bool {
        guard draftExists else { return false }
        let status = (manifest?["transcript"] as? [String: Any])?["status"] as? String
        return status != "done" && status != "processing"
    }
}
