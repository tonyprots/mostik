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
                AssistantSettingsSection(model: settings, part: .meetings)
            }
            AssistantSettingsSection(model: settings, part: .agents)
        }
        .padding(DS.Space.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Palette.canvas), "settings-agent-ux", dir, width: 688)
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
