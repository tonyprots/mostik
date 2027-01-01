import SwiftUI
import MostikCore

/// Снимки поля «Спросить», ленты предложений и их настроек (G3+). Данные выдуманные.
extension Snapshots {
    @MainActor
    static func renderAgentUX(to dir: URL) {
        let model = demoModel()
        model.selectedTab = .meetings
        let meeting = model.meetings.first(where: { $0.state == .done })?.id ?? "m2"
        model.proposals.items = demoProposals(meeting: meeting)
        write(MainWindowView(model: model, entry: nil, meeting: meeting), "main-meetings-suggestions", dir,
              width: 1080, height: 700)
        write(ProposalsInboxSheet(model: model).background(Palette.canvas), "proposals-inbox", dir, width: 600, height: 480)
        let settings = demoModel()
        settings.settings.agentContext.proposals = true
        write(VStack(alignment: .leading, spacing: DS.Space.m) {
            FormGroup(title: L("Подготовка и подсказки", "Preparation and hints")) {
                AssistantSettingsSection(model: settings, part: .suggestions)
                FormDivider()
                AssistantSettingsSection(model: settings, part: .askCloud)
            }
            AssistantSettingsSection(model: settings, part: .agents)
        }
        .padding(DS.Space.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Palette.canvas), "settings-agent-ux", dir, width: 688)
    }

    /// Окно вопроса поверх главного: пустое, с ответом, поиск фразы, вопрос по одной встрече.
    @MainActor
    static func renderLookup(to dir: URL) {
        let title = L("Планирование спринта", "Sprint planning")
        func row(_ n: Int, _ at: Double, _ text: String) -> JSONValue {
            .object(["n": .number(Double(n)), "meeting": .string("m3"), "at": .number(at), "turn": .number(Double(n)),
                     "title": .string(title), "snippet": .string(text)])
        }
        let rows: [JSONValue] = [
            row(1, 312, L("Тогда смету переносим на январь, раньше не успеем согласовать.",
                          "Then the estimate moves to January, we can’t get it approved sooner.")),
            row(2, 498, L("Мониторы заказываем до пятницы, это отдельная строка.",
                          "We order the monitors by Friday, that’s a separate line.")),
        ]
        let answer = MeetingLookupReply(payload: [
            "status": .string("done"), "citations": .array(rows), "used": .array([.number(1), .number(2)]),
            "note": .string("demo"),
            "answer": .string(L("Смету перенесли на январь [1]. Мониторы заказываете отдельно, до пятницы [2].",
                                "The estimate moved to January [1]. You order the monitors separately, by Friday [2].")),
        ])
        let found = MeetingLookupReply(payload: ["status": .string("found"), "citations": .array(rows)])
        let question = L("Что решили по смете?", "What did we decide on the estimate?")
        let shots: [(String, AppModel.Tab, MeetingLookupScope, (query: String, asking: Bool, reply: MeetingLookupReply?))] = [
            ("lookup-empty", .settings, .archive, ("", true, nil)),
            ("lookup-answer", .settings, .archive, (question, true, answer)),
            ("lookup-find", .dictation, .archive, (L("смету", "estimate"), false, found)),
            ("lookup-meeting", .meetings, .meeting("m3"), (question, true, answer)),
        ]
        for (name, tab, scope, demo) in shots {
            let model = demoModel()
            model.models.rows = demoModelRows()  // локальная модель есть: подпись «отвечает на этом Mac»
            model.selectedTab = tab
            for dark in [false, true] {
                write(MainWindowView(model: model, entry: "d1").overlay { MeetingLookupOverlay(model: model, scope: scope, demo: demo) },
                      name + (dark ? "-dark" : ""), dir, width: 1000, height: 640, dark: dark)
            }
        }
    }

    @MainActor
    static func demoProposals(meeting: String) -> [AgentProposal] {
        [
            AgentProposal(id: "r", kind: .recording, source: .agent, created: Date(), reason: L("Пользователь попросил записать созвон", "The user asked to record the call"),
                          author: "claude-code", payload: ["action": .string("start")]),
            AgentProposal(id: "b", kind: .brief, source: .mostik, created: Date(), payload: [
                "event": .object(["title": .string(L("Синк по бюджету", "Budget sync"))]),
                "points": .array([.object(["text": .string(L("В прошлый раз (14.12, «Синк по бюджету»): смету переносим на январь.",
                                                             "Last time (14.12, “Budget sync”): the estimate moves to January."))]),
                                  .object(["text": .string(L("Иван обещал смету к пятнице — сделано?", "Ivan promised the estimate by Friday — done?"))])]),
                "related": .array([.string(meeting)])]),
            AgentProposal(id: "t", kind: .glossaryTerm, source: .agent, created: Date().addingTimeInterval(-60),
                          reason: L("Так имя пишется в репозитории", "That’s how the repo spells it"), author: "codex",
                          payload: ["canonical": .string("GigaAM"), "heard": .string(L("гига ам", "giga am"))]),
            AgentProposal(id: "a", kind: .actionFound, source: .mostik, created: Date().addingTimeInterval(-120), meeting: meeting,
                          payload: ["task": .string(L("Подготовить миграцию базы", "Prepare the database migration")),
                                    "assignee": .string(L("Собеседник 1", "Speaker 1")), "due": .string(L("к четвергу", "by Thursday")),
                                    "meeting_title": .string(L("Синк по шлюзу", "Gateway sync"))]),
            AgentProposal(id: "s", kind: .speakerName, source: .mostik, created: Date().addingTimeInterval(-180), meeting: meeting,
                          payload: ["label": .string(L("Собеседник 2", "Speaker 2")), "name": .string(L("Анна Пример", "Anna Example")),
                                    "meeting_title": .string(L("Синк по шлюзу", "Gateway sync"))]),
        ]
    }
}
