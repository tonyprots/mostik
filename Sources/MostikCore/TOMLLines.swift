import Foundation

/// Построчный разбор `config.toml` Codex — ровно столько, сколько нужно Mostik: найти заголовки таблиц,
/// прочитать в них строку или булево значение и вырезать свой раздел, не переписывая остальной текст.
///
/// Полного TOML здесь нет и не нужно: файл никогда не пересобирается целиком. Учтено то, что ломает
/// наивный поиск по строкам: многострочные массивы (строка `[...]` внутри массива — не заголовок),
/// многострочные строки `"""`/`'''`, комментарии, кавычки в ключах заголовка и CRLF.
public enum TOMLLines {
    public enum Kind: Equatable, Sendable {
        /// Заголовок `[a.b]` или `[[a.b]]`; `path` — ключи без кавычек.
        case header(path: [String], array: Bool)
        /// `ключ = значение` (первая строка; продолжение многострочного значения — `.continuation`).
        case keyValue(key: [String])
        case continuation
        case comment
        case blank
    }

    public struct Line: Equatable, Sendable {
        /// Строка без перевода строки (и без `\r` у CRLF).
        public var text: String
        /// Как строка кончалась в файле: `\n`, `\r\n` или пусто (последняя строка без перевода).
        public var ending: String
        public var kind: Kind
    }

    /// Строки файла с видом каждой. Склейка `text + ending` по всем строкам даёт исходный текст байт в байт.
    public static func lines(_ toml: String) -> [Line] {
        var out: [Line] = []
        var depth = 0                // открытые `[` / `{` значения, переходящего на следующие строки
        var multiline: String?       // открытая многострочная строка: `"""` или `'''`
        let raw = toml.components(separatedBy: "\n")
        for (index, piece) in raw.enumerated() {
            let last = index == raw.count - 1
            if last && piece.isEmpty { break }
            var text = piece
            var ending = last ? "" : "\n"
            if text.hasSuffix("\r") { text.removeLast(); ending = "\r" + ending }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            let kind: Kind
            if multiline != nil || depth > 0 {
                kind = .continuation
                scan(text[...], depth: &depth, multiline: &multiline)
            } else if trimmed.isEmpty {
                kind = .blank
            } else if trimmed.hasPrefix("#") {
                kind = .comment
            } else if trimmed.hasPrefix("[") {
                let array = trimmed.hasPrefix("[[")
                kind = .header(path: headerPath(trimmed, array: array) ?? [], array: array)
            } else if let eq = keyEnd(trimmed) {
                kind = .keyValue(key: keyPath(String(trimmed[..<eq])) ?? [])
                scan(trimmed[trimmed.index(after: eq)...], depth: &depth, multiline: &multiline)
            } else {
                kind = .continuation
            }
            out.append(Line(text: text, ending: ending, kind: kind))
        }
        return out
    }

    /// Строковое или булево значение ключа `key` в таблице `table` (только однострочные значения).
    /// Строка — `"…"` с экранированием или `'…'`; булево — `true`/`false`. Нет ключа — `nil`.
    public static func value(_ toml: String, table: [String], key: String) -> Any? {
        var inTable = false
        for line in lines(toml) {
            switch line.kind {
            case .header(let path, let array):
                inTable = !array && path == table
            case .keyValue(let k) where inTable && k == [key]:
                guard let eq = keyEnd(line.text.trimmingCharacters(in: .whitespaces)) else { return nil }
                let rest = line.text.trimmingCharacters(in: .whitespaces)
                return scalar(String(rest[rest.index(after: eq)...]))
            default:
                continue
            }
        }
        return nil
    }

    /// Есть ли таблица `[table]` (заголовком).
    public static func hasTable(_ toml: String, _ table: [String]) -> Bool {
        lines(toml).contains { if case .header(let path, false) = $0.kind { return path == table } else { return false } }
    }

    /// Разобрать значение-скаляр: строка или булево; хвостовой комментарий отбрасывается.
    static func scalar(_ text: String) -> Any? {
        let value = text.trimmingCharacters(in: .whitespaces)
        if let (string, _) = string(value[...]) { return string }
        let word = value.prefix { !$0.isWhitespace && $0 != "#" }
        if word == "true" { return true }
        if word == "false" { return false }
        return nil
    }

    /// Строка TOML в начале `text`: значение и остаток после закрывающей кавычки.
    static func string(_ text: Substring) -> (String, Substring)? {
        guard let quote = text.first, quote == "\"" || quote == "'" else { return nil }
        if text.hasPrefix("\"\"\"") || text.hasPrefix("'''") { return nil }
        var out = ""
        var i = text.index(after: text.startIndex)
        while i < text.endIndex {
            let c = text[i]
            if c == quote { return (out, text[text.index(after: i)...]) }
            if quote == "\"" && c == "\\" {
                let n = text.index(after: i)
                guard n < text.endIndex else { return nil }
                switch text[n] {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "u", "U":
                    let count = text[n] == "u" ? 4 : 8
                    let hexStart = text.index(after: n)
                    guard let hexEnd = text.index(hexStart, offsetBy: count, limitedBy: text.endIndex),
                          let code = UInt32(text[hexStart..<hexEnd], radix: 16), let scalar = Unicode.Scalar(code) else { return nil }
                    out.unicodeScalars.append(scalar)
                    i = hexEnd
                    continue
                default: out.append(text[n])
                }
                i = text.index(after: n)
                continue
            }
            out.append(c)
            i = text.index(after: i)
        }
        return nil
    }

    /// Ключи заголовка: `[ mcp_servers . "mostik" ] # …` → `["mcp_servers", "mostik"]`.
    static func headerPath(_ trimmed: String, array: Bool) -> [String]? {
        let open = array ? 2 : 1
        let body = trimmed.dropFirst(open)
        // Закрывающая скобка — первая `]` вне кавычек.
        var i = body.startIndex
        var quote: Character?
        while i < body.endIndex {
            let c = body[i]
            if let q = quote {
                if c == "\\" && q == "\"" { i = body.index(after: i); if i < body.endIndex { i = body.index(after: i) }; continue }
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "]" {
                break
            }
            i = body.index(after: i)
        }
        guard i < body.endIndex else { return nil }
        return keyPath(String(body[..<i]))
    }

    /// Точечный ключ: `a . "b.c" . 'd'` → `["a", "b.c", "d"]`; голые ключи — буквы, цифры, `_` и `-`.
    static func keyPath(_ text: String) -> [String]? {
        var parts: [String] = []
        var rest = text[...].drop { $0.isWhitespace }
        while true {
            if let (quoted, after) = string(rest) {
                parts.append(quoted)
                rest = after
            } else {
                let bare = rest.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
                guard !bare.isEmpty else { return nil }
                parts.append(String(bare))
                rest = rest.dropFirst(bare.count)
            }
            rest = rest.drop { $0.isWhitespace }
            if rest.isEmpty { return parts }
            guard rest.first == "." else { return nil }
            rest = rest.dropFirst().drop { $0.isWhitespace }
        }
    }

    /// Позиция `=` после ключа (вне кавычек ключа).
    static func keyEnd(_ trimmed: String) -> String.Index? {
        var quote: Character?
        var i = trimmed.startIndex
        while i < trimmed.endIndex {
            let c = trimmed[i]
            if let q = quote {
                if c == "\\" && q == "\"" { i = trimmed.index(after: i); if i < trimmed.endIndex { i = trimmed.index(after: i) }; continue }
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "=" {
                return i
            } else if c == "#" {
                return nil
            }
            i = trimmed.index(after: i)
        }
        return nil
    }

    /// Пройти значение: считает незакрытые `[`/`{` и открытую многострочную строку, пропуская строки и комментарий.
    static func scan(_ text: Substring, depth: inout Int, multiline: inout String?) {
        var i = text.startIndex
        while i < text.endIndex {
            if let delimiter = multiline {
                if text[i...].hasPrefix(delimiter) {
                    multiline = nil
                    i = text.index(i, offsetBy: 3)
                    continue
                }
                if delimiter == "\"\"\"" && text[i] == "\\" {
                    i = text.index(after: i)
                    if i < text.endIndex { i = text.index(after: i) }
                    continue
                }
                i = text.index(after: i)
                continue
            }
            let c = text[i]
            if text[i...].hasPrefix("\"\"\"") || text[i...].hasPrefix("'''") {
                multiline = String(text[i..<text.index(i, offsetBy: 3)])
                i = text.index(i, offsetBy: 3)
                continue
            }
            switch c {
            case "\"", "'":
                // Однострочная строка: до закрывающей кавычки на этой же строке.
                var j = text.index(after: i)
                while j < text.endIndex {
                    if c == "\"" && text[j] == "\\" { j = text.index(after: j); if j < text.endIndex { j = text.index(after: j) }; continue }
                    if text[j] == c { break }
                    j = text.index(after: j)
                }
                i = j < text.endIndex ? text.index(after: j) : j
                continue
            case "#":
                return
            case "[", "{":
                depth += 1
            case "]", "}":
                depth = max(0, depth - 1)
            default:
                break
            }
            i = text.index(after: i)
        }
    }
}
