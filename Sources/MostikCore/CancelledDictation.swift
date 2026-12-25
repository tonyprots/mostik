import Foundation

/// Диктовка кончилась, а слов в ней не нашлось.
public enum EmptyDictation {
    /// От этой длины тишина подозрительна: вероятнее, речь не распознали. Звук остаётся в истории
    /// и без «Хранить звук» — как у любого сбоя (R5), его уберёт обычный срок хранения.
    public static let keepSeconds: TimeInterval = 5

    /// `silentInput` — вход не дал звука: распознавать там нечего.
    public static func keepsAudio(seconds: TimeInterval, silentInput: Bool) -> Bool {
        !silentInput && seconds >= keepSeconds
    }
}

/// Отмена идущей записи: что из неё остаётся в истории. Потоковый черновик появляется только после паузы
/// в речи, поэтому у короткой диктовки к моменту Esc его обычно нет — текст распознаём по файлу уже после отмены.
public enum CancelledDictation {
    /// Короче этого и без черновика отмена считается случайной (⌥+буква): записи в истории не будет.
    public static let minimumSeconds: TimeInterval = 1

    public static func keeps(draft: String, seconds: TimeInterval) -> Bool {
        !isBlank(draft) || seconds >= minimumSeconds
    }

    public enum Outcome: Equatable, Sendable {
        /// Записать распознанный текст.
        case update
        /// По файлу ничего не вышло, но текст в записи уже есть — оставить его.
        case keepText
        /// Речи в записи нет — убрать её из истории вместе со звуком.
        case drop
    }

    /// `current` — текст записи к концу распознавания: черновик или то, что уже успел получить «Распознать снова».
    public static func outcome(recognized: String, current: String) -> Outcome {
        if !isBlank(recognized) { return .update }
        return isBlank(current) ? .drop : .keepText
    }

    public enum CopyStep: Equatable, Sendable {
        case now
        /// Полный текст ещё распознаётся (в записи пусто или только черновик) — скопировать, когда будет готов.
        case whenReady
        case nothing
    }

    /// «Скопировать» на плашке отмены. `text` — текст записи, nil — запись ещё не попала в историю:
    /// закрывается файл, распознавание впереди.
    public static func copyStep(text: String?, recognizing: Bool) -> CopyStep {
        guard let text, !recognizing else { return .whenReady }
        return isBlank(text) ? .nothing : .now
    }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
