import Foundation

/// Кто говорит в новом Teams (`com.microsoft.teams2`, WebView2) — по плиткам окна звонка в дереве
/// Accessibility. Устройство дерева — по двум независимым разборам с живых звонков (pennel, issue 182,
/// и hex, issue 3346; сентябрь–декабрь 2026), на своём звонке не проверялось:
/// - плитка — `AXMenuItem` (крупная — `AXImage`), внутри есть DOM-класс `vdi-…occlusion`;
/// - имя — текст внутри `lpc-hover-target-container`; подпись плитки не читаем: она на языке
///   интерфейса, и в самом имени бывает запятая;
/// - говорит — у части плитки появляется класс `vdi-frame-occlusion` (ровно он: `vdi-occlusion` есть у всех);
/// - своя плитка — класс `vdi-dynamic-occlusion`.
/// Пометка отстаёт от речи на 1–3 с и до 40 % времени стоит у двоих сразу: двоих движок не называет,
/// запаздывание учитывает `speaker_timeline.py`.
public enum TeamsSpeakers {
    static let tileClasses = CallSelectors.current.values(CallSelectors.teamsTile)
    static let nameSlots = CallSelectors.current.values(CallSelectors.teamsNameSlot)
    static let speakingClasses = CallSelectors.current.values(CallSelectors.teamsSpeaking)
    static let selfClasses = CallSelectors.current.values(CallSelectors.teamsSelf)
    static let guestMarkers = CallSelectors.current.values(CallSelectors.teamsGuest)

    public static func snapshot(_ root: WebCallSpeakers.Node) -> ZoomSpeakers.Snapshot {
        typealias Node = WebCallSpeakers.Node
        let isTile: (Node) -> Bool = { node in
            ["AXMenuItem", "AXImage"].contains(node.role)
                && node.all.contains { part in tileClasses.contains(where: part.has) }
        }
        var tiles: [ZoomSpeakers.Tile] = []
        var unnamedSpeaking = false
        func walk(_ node: Node) {
            guard isTile(node) else { node.children.forEach(walk); return }
            let parts = node.all
            // Плитка в плитке — это контейнер, не участник. Картинка (аватар) внутри плитки — её часть.
            if parts.dropFirst().contains(where: { $0.role == "AXMenuItem" && isTile($0) }) {
                node.children.forEach(walk)
                return
            }
            let speaking = parts.contains { part in speakingClasses.contains(where: part.has) }
            guard let name = name(parts) else {
                if speaking { unnamedSpeaking = true }
                return
            }
            let mine = parts.contains { part in selfClasses.contains(where: part.has) }
            // Окон звонка бывает два (основное и компактное): один человек — одна плитка.
            if let index = tiles.firstIndex(where: { $0.name == name }) {
                tiles[index].active = tiles[index].active || speaking
                tiles[index].isSelf = tiles[index].isSelf || mine
            } else {
                tiles.append(.init(name: name, active: speaking, isSelf: mine))
            }
        }
        walk(root)
        // Говорит тот, чьё имя не прочиталось, — не называем никого.
        if unnamedSpeaking { for index in tiles.indices { tiles[index].active = false } }
        // «Своих» плиток две — признак сломался, своей не знаем.
        if tiles.filter(\.isSelf).count > 1 { for index in tiles.indices { tiles[index].isSelf = false } }
        return ZoomSpeakers.Snapshot(tiles: tiles)
    }

    /// Имя плитки: единственный текст внутри подписи с именем. Подписи нет — имени нет: остальные тексты
    /// плитки — инициалы на аватаре и значки.
    private static func name(_ parts: [WebCallSpeakers.Node]) -> String? {
        let slots = parts.filter { part in nameSlots.contains(where: part.has) }
        let texts = Set(slots.flatMap(\.texts))
        guard texts.count == 1, var name = texts.first else { return nil }
        for marker in guestMarkers {
            if let range = name.range(of: marker, options: [.caseInsensitive, .backwards, .anchored]) { name.removeSubrange(range) }
        }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.contains(where: \.isLetter) ? name : nil
    }
}
