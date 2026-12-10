/// Диктовка и правка делят одно окно. Владелец отвечает за его итог,
/// ревизия привязывает отложенное скрытие к одному конкретному показу.
public struct HUDSession: Sendable {
    public private(set) var owner: String?
    public private(set) var revision: UInt = 0

    public init() {}

    public mutating func begin(_ id: String) {
        owner = id
        changed()
    }

    public mutating func changed() { revision &+= 1 }

    public mutating func acceptDelivery(from session: String?, busy: Bool) -> Bool {
        if let session { return owner == session }
        guard !busy else { return false }
        owner = nil
        return true
    }
}
