import Darwin
import Foundation
import MostikCore

/// Дописывает `sync.jsonl` встречи (REC-2): строки готовит `TrackSyncLog`, здесь только файл.
/// Пишет на своей очереди — колбэки звука не ждут диска; очередь ограничена, лишние строки
/// отбрасываются (метка раз в 10 с на дорожку, так что предел не достигается, пока диск жив).
final class MeetingSyncWriter: @unchecked Sendable {
    static let maxPending = 64

    private let queue = DispatchQueue(label: "mostik.meeting.sync", qos: .utility)
    private let handle: FileHandle?
    private let lock = NSLock()
    private var pending = 0

    init(folder: URL) {
        let url = folder.appendingPathComponent(TrackSyncLog.fileName)
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        handle = fd >= 0 ? FileHandle(fileDescriptor: fd, closeOnDealloc: true) : nil
        if fd < 0 { NSLog("Mostik: sync.jsonl not opened (errno \(errno))") }
    }

    func append(_ line: String) {
        guard let handle, !line.isEmpty else { return }
        let admitted: Bool = lock.withLock {
            guard pending < Self.maxPending else { return false }
            pending += 1
            return true
        }
        guard admitted else { return }
        queue.async { [self] in
            defer { lock.withLock { pending -= 1 } }
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }

    func close() {
        queue.sync { try? handle?.close() }
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// Метка времени Core Audio (тики `mach_absolute_time`) → секунды монотонных часов; 0 — метки нет.
    static func seconds(hostTicks: UInt64) -> Double {
        guard hostTicks > 0, timebase.denom > 0 else { return 0 }
        return Double(hostTicks) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }
}
