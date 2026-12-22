import Foundation

/// Метки синхронизации дорожек (REC-2): `sync.jsonl` в папке встречи.
///
/// Дорожки совпадали только по счёту сэмплов, а часы микрофона и устройства вывода расходятся на
/// 0,07–0,36 с в час. Раз в `interval` секунд на каждую дорожку пишется строка: какой сэмпл дорожки
/// (на её общей шкале — смещение сегмента плюс сэмплы внутри него, как их склеит движок) пришёлся на
/// какой момент монотонных часов Мака (`hostTime` буфера от Core Audio, в секундах). Движок по этим
/// парам находит сдвиг и уход одной дорожки относительно другой линейной регрессией и выравнивает
/// реплики до слияния (`engine/mostik_engine/track_sync.py`).
///
/// Строка: `{"track":"mic","sample":160000,"host_time":12345.678901,"rate":16000,"session":"…","file":"mic.wav"}`.
/// `session` — одна запись (старт или продолжение): после перезагрузки часы Мака начинаются заново,
/// и пары из разных записей движок не сравнивает.
public struct TrackSyncLog: Equatable, Sendable {
    public static let fileName = "sync.jsonl"
    public static let interval: Double = 10

    public let session: String
    private var last: [MeetingWatchdog.Track: Double] = [:]

    public init(session: String) { self.session = session }

    /// Пора ли записать метку этой дорожки для буфера с этим `hostTime`. Первый буфер дорожки — сразу.
    public mutating func due(_ track: MeetingWatchdog.Track, hostTime: Double) -> Bool {
        guard hostTime > 0 else { return false }
        if let previous = last[track], hostTime - previous < Self.interval, hostTime >= previous { return false }
        last[track] = hostTime
        return true
    }

    /// Новый сегмент дорожки (перезапуск сторожем, переход на глобальный tap): первая метка — сразу.
    public mutating func reset(_ track: MeetingWatchdog.Track) { last[track] = nil }

    /// Строка `sync.jsonl` (с переводом строки).
    public func line(track: MeetingWatchdog.Track, sample: Int64, hostTime: Double, rate: Int, file: String) -> String {
        let object: [String: Any] = ["track": track.rawValue, "sample": sample,
                                     "host_time": (hostTime * 1_000_000).rounded() / 1_000_000,
                                     "rate": rate, "session": session, "file": file]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text + "\n"
    }

    /// Сэмпл на общей шкале дорожки: начало сегмента (секунды записи) плюс сэмплы внутри сегмента.
    public static func sample(segmentOffset: Double, samplesInSegment: Int64, rate: Int) -> Int64 {
        Int64((segmentOffset * Double(rate)).rounded()) + samplesInSegment
    }
}

/// Обратный перенос времени реплики «Я» на шкалу `mic.wav` (REC-2).
///
/// Движок ставит реплики микрофона на шкалу системной дорожки (`transcript.json`, `track_sync`), а звук
/// «Прослушать» и фрагмента для пересылки берётся из `mic.wav` по её собственной шкале. Без обратного
/// переноса к концу долгой встречи звук начинался бы на полсекунды–секунду не там: с середины слова
/// или с предыдущей фразы. Прямая своя у каждой записи (`sessions`, начало — `mic_from` на шкале
/// микрофона); запись без прямой — без сдвига.
public struct TrackSyncMap: Equatable, Sendable {
    public struct Piece: Equatable, Sendable {
        public var micFrom: Double
        public var slope: Double
        public var offset: Double

        public init(micFrom: Double, slope: Double = 1, offset: Double = 0) {
            self.micFrom = micFrom; self.slope = slope; self.offset = offset
        }

        /// Начало записи на шкале системной дорожки.
        var systemFrom: Double { slope * micFrom + offset }
    }

    public let pieces: [Piece]

    public init(pieces: [Piece]) { self.pieces = pieces.sorted { $0.micFrom < $1.micFrom } }

    /// По корню `transcript.json`; nil — дорожки не выравнивались (`track_sync.applied` не true).
    /// Старый формат без `sessions` — одна прямая на всю встречу.
    public init?(transcript: [String: Any]) {
        guard let sync = transcript["track_sync"] as? [String: Any], sync["applied"] as? Bool == true else { return nil }
        func piece(_ item: [String: Any], micFrom: Double) -> Piece? {
            if item["applied"] as? Bool == false { return Piece(micFrom: micFrom) }
            guard let ppm = (item["drift_ppm"] as? NSNumber)?.doubleValue,
                  let offset = (item["offset_seconds"] as? NSNumber)?.doubleValue else { return nil }
            return Piece(micFrom: micFrom, slope: 1 + ppm / 1_000_000, offset: offset)
        }
        let found: [Piece]
        if let sessions = sync["sessions"] as? [[String: Any]] {
            found = sessions.compactMap { item in
                (item["mic_from"] as? NSNumber).flatMap { piece(item, micFrom: $0.doubleValue) }
            }
        } else {
            found = piece(sync, micFrom: 0).map { [$0] } ?? []
        }
        guard !found.isEmpty else { return nil }
        self.init(pieces: found)
    }

    /// `transcript.json` папки встречи; nil — файла нет, не разбирается или дорожки не выравнивались.
    public static func load(folder: URL) -> TrackSyncMap? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("transcript.json")),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return TrackSyncMap(transcript: root)
    }

    /// Секунда шкалы системной дорожки (время реплики в расшифровке) → секунда `mic.wav`.
    public func micTime(_ system: Double) -> Double {
        guard var chosen = pieces.first else { return system }
        for piece in pieces where piece.systemFrom <= system { chosen = piece }
        guard chosen.slope > 0 else { return system }
        return max(0, (system - chosen.offset) / chosen.slope)
    }
}
