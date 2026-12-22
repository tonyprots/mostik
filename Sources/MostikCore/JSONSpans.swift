import Foundation

/// Разбор JSON с границами каждого значения в байтах — чтобы вырезать одну запись из чужого
/// конфига (`~/.claude/settings.json`) и не переписать остальное: порядок ключей, отступы,
/// экранирование и числа соседних записей остаются байт в байт.
/// Только для вырезания; смысл результата проверяется `JSONSerialization` (см. `removeOwnHooks`).
struct JSONSpan {
    indirect enum Node {
        case object([(key: String, value: JSONSpan)])
        case array([JSONSpan])
        case scalar
    }

    /// Байты значения: от первого символа до последнего включительно.
    var range: Range<Int>
    var node: Node

    var members: [(key: String, value: JSONSpan)] {
        if case .object(let items) = node { return items }
        return []
    }

    var elements: [JSONSpan]? {
        if case .array(let items) = node { return items }
        return nil
    }

    func member(_ key: String) -> JSONSpan? { members.last { $0.key == key }?.value }

    /// Разобрать весь документ; `nil` — не JSON (или лишнее после значения).
    static func parse(_ bytes: [UInt8]) -> JSONSpan? {
        var parser = Parser(bytes: bytes)
        guard let value = parser.value() else { return nil }
        parser.skipSpace()
        return parser.index == bytes.count ? value : nil
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0
        var depth = 0

        mutating func skipSpace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        }

        mutating func value() -> JSONSpan? {
            skipSpace()
            guard index < bytes.count, depth < 512 else { return nil }
            let start = index
            switch bytes[index] {
            case UInt8(ascii: "{"):
                depth += 1; defer { depth -= 1 }
                index += 1
                var items: [(key: String, value: JSONSpan)] = []
                skipSpace()
                if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
                    index += 1
                    return JSONSpan(range: start..<index, node: .object(items))
                }
                while true {
                    skipSpace()
                    guard let key = string() else { return nil }
                    skipSpace()
                    guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { return nil }
                    index += 1
                    guard let item = value() else { return nil }
                    items.append((key, item))
                    skipSpace()
                    guard index < bytes.count else { return nil }
                    if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                    if bytes[index] == UInt8(ascii: "}") { index += 1; break }
                    return nil
                }
                return JSONSpan(range: start..<index, node: .object(items))
            case UInt8(ascii: "["):
                depth += 1; defer { depth -= 1 }
                index += 1
                var items: [JSONSpan] = []
                skipSpace()
                if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
                    index += 1
                    return JSONSpan(range: start..<index, node: .array(items))
                }
                while true {
                    guard let item = value() else { return nil }
                    items.append(item)
                    skipSpace()
                    guard index < bytes.count else { return nil }
                    if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                    if bytes[index] == UInt8(ascii: "]") { index += 1; break }
                    return nil
                }
                return JSONSpan(range: start..<index, node: .array(items))
            case UInt8(ascii: "\""):
                guard string() != nil else { return nil }
                return JSONSpan(range: start..<index, node: .scalar)
            default:
                // Число, true, false, null: до разделителя; правильность проверит JSONSerialization.
                while index < bytes.count, !",]} \t\n\r".utf8.contains(bytes[index]) { index += 1 }
                return index > start ? JSONSpan(range: start..<index, node: .scalar) : nil
            }
        }

        /// Строка в кавычках; ключ раскодируется через `JSONSerialization` (экранирование, \u).
        mutating func string() -> String? {
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { return nil }
            let start = index
            index += 1
            while index < bytes.count {
                switch bytes[index] {
                case UInt8(ascii: "\\"): index += 2
                case UInt8(ascii: "\""):
                    index += 1
                    let raw = Data(bytes[start..<index])
                    return (try? JSONSerialization.jsonObject(with: raw, options: .fragmentsAllowed)) as? String
                default: index += 1
                }
            }
            return nil
        }
    }

    /// Байтовые диапазоны, которые надо вырезать, чтобы убрать из массива элементы `removed`
    /// вместе с их запятыми. Все удалены — пустеет содержимое между скобками.
    static func deletions(in array: JSONSpan, removing removed: Set<Int>) -> [Range<Int>] {
        guard let items = array.elements, !removed.isEmpty else { return [] }
        if removed.count == items.count {
            return [(array.range.lowerBound + 1)..<(array.range.upperBound - 1)]
        }
        var out: [Range<Int>] = []
        var index = 0
        while index < items.count {
            guard removed.contains(index) else { index += 1; continue }
            var last = index
            while last + 1 < items.count, removed.contains(last + 1) { last += 1 }
            if index > 0 {
                // «, удалённые» после сохранённого соседа слева.
                out.append(items[index - 1].range.upperBound..<items[last].range.upperBound)
            } else {
                // Первые элементы: до начала следующего сохранённого.
                out.append(items[index].range.lowerBound..<items[last + 1].range.lowerBound)
            }
            index = last + 1
        }
        return out
    }
}
