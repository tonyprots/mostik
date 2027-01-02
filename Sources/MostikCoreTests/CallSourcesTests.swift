import Foundation
import MostikCore

/// Плитки Teams, устройство окна без текстов и баланс каналов звонка. Деревья синтетические.
func runCallSourcesTests() {
    typealias Node = WebCallSpeakers.Node
    func text(_ value: String) -> Node { Node(role: "AXStaticText", value: value) }
    func tile(_ name: String?, _ classes: [String] = [], role: String = "AXMenuItem") -> Node {
        var children = [Node(role: "AXGroup", classes: ["bkg_x", "vdi-occlusion"])]
        if let name {
            children.append(Node(role: "AXGroup", classes: ["lpc-hover-target-container"], children: [text(name)]))
        }
        children.append(Node(role: "AXGroup", children: [text("MI"), Node(role: "AXImage", classes: ["vdi-occlusion"])]))
        children += classes.map { Node(role: "AXGroup", classes: [$0]) }
        return Node(role: role, children: children)
    }
    func page(_ tiles: [Node]) -> Node {
        Node(role: "AXApplication", children: [Node(role: "AXWindow", children: [Node(role: "AXWebArea", children: tiles)])])
    }

    // MARK: Teams
    do {
        let menu = Node(role: "AXMenuItem", children: [text("Mute")])
        let snap = TeamsSpeakers.snapshot(page([
            menu, tile("Иванов, Пётр", ["vdi-frame-occlusion"]), tile("Мария (Guest)"), tile("Олег", ["vdi-dynamic-occlusion"]),
            tile("Анна", role: "AXImage"),
        ]))
        equal(snap.tiles, [
            .init(name: "Иванов, Пётр", active: true, isSelf: false), .init(name: "Мария", active: false, isSelf: false),
            .init(name: "Олег", active: false, isSelf: true), .init(name: "Анна", active: false, isSelf: false),
        ], "пункт меню — не плитка; vdi-occlusion у всех — не «говорит»")

        let unknown = TeamsSpeakers.snapshot(page([tile("Пётр", ["vdi-frame-occlusion"]), tile(nil, ["vdi-frame-occlusion"])]))
        check(unknown.tiles.filter(\.active).isEmpty, "говорит плитка без имени — никого не называем")
        let twice = TeamsSpeakers.snapshot(page([tile("Пётр"), tile("Пётр", ["vdi-frame-occlusion"])]))
        equal(twice.tiles, [.init(name: "Пётр", active: true, isSelf: false)], "два окна звонка — одна плитка")
        let selves = TeamsSpeakers.snapshot(page([tile("Пётр", ["vdi-dynamic-occlusion"]), tile("Анна", ["vdi-dynamic-occlusion"])]))
        check(selves.tiles.filter(\.isSelf).isEmpty, "две «своих» плитки — своей не знаем")
        let box = Node(role: "AXMenuItem", children: [tile("Пётр"), tile("Анна")])
        equal(TeamsSpeakers.snapshot(page([box])).tiles.map(\.name), ["Пётр", "Анна"], "контейнер плиток — не участник")
        equal(SpeakerNameStatus.line(.init(source: .teams, namesSeen: true))?.action, false, "имена читаются — субтитры не просим")
    }

    // MARK: устройство окна без текстов
    do {
        typealias Outline = CallWindowOutline
        equal(Outline.shape("Пётр Иванов"), "2 words Aa")
        equal(Outline.shape("12"), "number")
        equal(Outline.shape("один два три четыре пять шесть"), "long")
        equal(Outline.safeIdentifier("App.Main.List.Item_123456.Пётр"), "Main.List.Item_#.?")
        let row = Outline.Element(depth: 1, role: "AXRow", identifier: "W.ParticipantListItem", texts: ["title": "Пётр Иванов"],
                                  numbers: ["selected": 1], extra: ["AXLevel"])
        equal(Outline.line(row), "  AXRow id=W.ParticipantListItem title=<2 words Aa> selected=1.0 +AXLevel")

        var outline = Outline()
        let window = Outline.Element(depth: 0, role: "AXWindow", texts: ["title": "Секретный проект"])
        equal(outline.observe([window], speaking: nil, at: 10), ["AXWindow title=<2 words>"], "первый снимок — целиком, без текста")
        equal(outline.observe([window], speaking: 1, at: 11), [], "ничего не изменилось")
        equal(outline.observe([window], speaking: nil, at: 200), ["# waiting for the participant list"])
        check(outline.waiting && !outline.finished && outline.observe([window], speaking: nil, at: 201).isEmpty)
        let opened = outline.observe([window, row], speaking: 1, at: 300)
        equal(opened.first, "@ 290.0s speaking=1", "список открыли — пишем, что появилось")
        check(opened.count == 2 && !opened.joined().contains("Пётр"), "имени в файле нет")
        equal(outline.observe([window, row], speaking: nil, at: 500), ["# end"])
        check(outline.finished && outline.observe([window], speaking: nil, at: 501).isEmpty)
    }

    // MARK: каналы звонка
    do {
        var mono = StereoSpread()
        mono.add(left: 0.01, right: 0.01, side: 0, seconds: 5)
        mono.add(left: 0, right: 0, side: 0, seconds: 50)
        equal(mono.summary, "system stereo: loud 5 s, channels differ 0%, left 0%, right 0%", "тишина не считается")
        var spatial = StereoSpread()
        spatial.add(left: 0.01, right: 0.002, side: 0.004, seconds: 3)
        spatial.add(left: 0.002, right: 0.01, side: 0.004, seconds: 1)
        equal(spatial.summary, "system stereo: loud 4 s, channels differ 100%, left 75%, right 25%")
        equal(StereoSpread().summary, nil)
    }
}
