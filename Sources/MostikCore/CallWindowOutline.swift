import Foundation

/// Устройство окна звонка без единого слова из него: роли, имена объектов интерфейса и какие у элемента
/// есть подписи. Нужно, чтобы найти в Телемосте имена и признак «говорит»: дерево его окна меняется
/// с версиями, а полный снимок (`axDump`) включают руками и в нём имена участников.
///
/// Пишется сам, один раз на версию клиента, в `~/Library/Logs/Mostik/call-outline-<клиент>.txt`.
/// Тексты в него не попадают: вместо подписи — её вид («2 слова с заглавной», «число»).
public struct CallWindowOutline: Equatable, Sendable {
    public struct Element: Equatable, Sendable {
        public var depth: Int
        public var role: String
        public var subrole: String?
        public var identifier: String?
        /// Короткое имя атрибута → его текст. В строку идёт только вид текста.
        public var texts: [String: String]
        /// Числовые и логические значения (уровень, выбран ли) — как есть.
        public var numbers: [String: Double]
        /// Имена атрибутов, которых нет у обычных элементов: там может быть признак «говорит».
        public var extra: [String]
        public init(depth: Int, role: String, subrole: String? = nil, identifier: String? = nil,
                    texts: [String: String] = [:], numbers: [String: Double] = [:], extra: [String] = []) {
            self.depth = depth; self.role = role; self.subrole = subrole; self.identifier = identifier
            self.texts = texts; self.numbers = numbers; self.extra = extra
        }
    }

    /// Столько секунд наблюдаем за изменениями и столько строк пишем, не больше.
    public static let watchSeconds = 120.0
    public static let maxLines = 1500

    /// Вид текста без самого текста: «number», «1 word», «2 words Aa» (все слова с заглавной).
    public static func shape(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return "empty" }
        if words.count == 1, words[0].allSatisfy(\.isNumber) { return "number" }
        if words.count > 5 { return "long" }
        let capital = words.allSatisfy { $0.first?.isUppercase == true }
        return "\(words.count) word\(words.count == 1 ? "" : "s")\(capital ? " Aa" : "")"
    }

    /// Имя объекта интерфейса: последние части пути. Части не из латиницы и длинные числа
    /// (номер встречи, участника) скрываются.
    public static func safeIdentifier(_ identifier: String) -> String {
        identifier.split(separator: ".").suffix(4).map { part -> String in
            guard part.count <= 60, part.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || "_:<>-".contains($0) })
            else { return "?" }
            var out = "", digits = ""
            func flush() { out += digits.count > 3 ? "#" : digits; digits = "" }
            for character in part {
                if character.isNumber { digits.append(character) } else { flush(); out.append(character) }
            }
            flush()
            return out
        }.joined(separator: ".")
    }

    public static func line(_ element: Element) -> String {
        var parts = [element.role]
        if let subrole = element.subrole { parts.append("[\(subrole)]") }
        if let identifier = element.identifier { parts.append("id=\(safeIdentifier(identifier))") }
        for key in element.texts.keys.sorted() { parts.append("\(key)=<\(shape(element.texts[key] ?? ""))>") }
        for key in element.numbers.keys.sorted() {
            parts.append("\(key)=\(((element.numbers[key] ?? 0) * 100).rounded() / 100)")
        }
        if !element.extra.isEmpty { parts.append("+" + element.extra.sorted().joined(separator: ",")) }
        return String(repeating: "  ", count: element.depth) + parts.joined(separator: " ")
    }

    /// Элемент списка участников: имена в Телемосте видны, только пока он открыт.
    private let listMarker: String
    private var previous: [String]?
    private var startedAt: Double?
    private var listAt: Double?
    private var written = 0
    /// Первые минуты записаны, ждём, пока откроют список участников.
    public private(set) var waiting = false
    public private(set) var finished = false
    public init(listMarker: String = TelemostDesktop.participantList) { self.listMarker = listMarker }

    /// Снимок окна → строки для файла: первый — целиком, дальше — только то, что появилось (`+`) и
    /// пропало (`-`), со временем и числом людей в зелёной рамке на кадре (`speaking`), если кадры есть:
    /// так видно, меняется ли что-то в дереве вместе с говорящим. Смотрим `watchSeconds` от начала
    /// и столько же после открытия списка участников; без списка запись не закончена.
    public mutating func observe(_ elements: [Element], speaking: Int?, at: Double) -> [String] {
        guard !finished, !elements.isEmpty else { return [] }
        let start = startedAt ?? at
        startedAt = start
        if listAt == nil, elements.contains(where: { $0.identifier?.contains(listMarker) == true }) { listAt = at }
        if let listAt {
            waiting = false
            if at - listAt >= Self.watchSeconds || written >= Self.maxLines {
                finished = true
                return ["# end"]
            }
        } else if at - start >= Self.watchSeconds || written >= Self.maxLines / 2 {
            guard !waiting else { return [] }
            waiting = true
            return ["# waiting for the participant list"]
        }
        let lines = elements.map(Self.line)
        defer { previous = lines }
        var out: [String] = []
        if let previous {
            for change in lines.difference(from: previous) {
                switch change {
                case .insert(_, let line, _): out.append("+ " + line)
                case .remove(_, let line, _): out.append("- " + line)
                }
            }
            if !out.isEmpty {
                out.insert("@ \(((at - start) * 10).rounded() / 10)s speaking=\(speaking.map(String.init) ?? "?")", at: 0)
            }
        } else {
            out = lines
        }
        out = Array(out.prefix(max(0, Self.maxLines - written)))
        written += out.count
        return out
    }
}
