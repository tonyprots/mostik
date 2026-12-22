import SwiftUI
import MostikCore

public enum MeetingLookupScope: Identifiable, Equatable, Sendable {
    case archive, meeting(String)
    public var id: String {
        switch self {
        case .archive: return "archive"
        case .meeting(let id): return "meeting-" + id
        }
    }
}

public struct MeetingLookupHit: Identifiable, Sendable {
    public let number: Int
    public let meeting: String
    public let at: Double
    public let turn: Int
    public let title: String
    public let text: String
    public var id: Int { number }
}

public struct MeetingLookupReply: Sendable {
    public let status: String
    let answer: String?
    let note: String?
    let operation = UUID()
    let hits: [MeetingLookupHit]

    public init(status: String) {
        self.status = status
        answer = nil
        note = nil
        hits = []
    }

    public init(payload: [String: JSONValue]) {
        let state = payload["status"]?.stringValue ?? "failed"
        status = state
        answer = state == "done" ? payload["answer"]?.stringValue : nil
        note = state == "done" ? payload["note"]?.stringValue : nil
        let used: Set<Int>
        if case .array(let numbers)? = payload["used"] { used = Set(numbers.compactMap(\.intValue)) }
        else { used = [] }
        guard case .array(let citations)? = payload["citations"] else { hits = []; return }
        hits = citations.compactMap { item in
            guard case .object(let row) = item, let n = row["n"]?.intValue,
                  let meeting = row["meeting"]?.stringValue, let at = row["at"]?.doubleValue,
                  let turn = row["turn"]?.intValue, let title = row["title"]?.stringValue,
                  let text = row["snippet"]?.stringValue, state != "done" || used.contains(n) else { return nil }
            return MeetingLookupHit(number: n, meeting: meeting, at: at, turn: turn, title: title, text: text)
        }
    }
}

struct MeetingLookupSheet: View {
    @ObservedObject var model: AppModel
    let scope: MeetingLookupScope
    @State private var query = ""
    @State private var submitted: String?
    @State private var requestID = 0
    @State private var reply: MeetingLookupReply?
    @State private var saving: UUID?
    @State private var saved: UUID?
    @State private var saveFailed: UUID?
    /// По архиву: `true` — вопрос с ответом модели («Спросить»), `false` — поиск фразы (⌘K, «Найти»).
    /// У встречи всегда вопрос.
    @State private var asking: Bool
    @FocusState private var focused: Bool

    private var archive: Bool { scope == .archive }

    init(model: AppModel, scope: MeetingLookupScope) {
        self.model = model
        self.scope = scope
        // Вопрос из поля «Спросить» — сразу в работу: `.task(id:)` стартует с первым показом.
        let draft = model.lookupDraft?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fromAskField = draft.map { !$0.isEmpty && $0.count <= 2000 } ?? false
        _asking = State(initialValue: scope != .archive || fromAskField)
        if let draft, fromAskField {
            _query = State(initialValue: draft)
            _submitted = State(initialValue: draft)
            _requestID = State(initialValue: 1)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack {
                Text(!archive ? L("Вопрос об этой встрече", "Ask about this meeting")
                     : asking ? L("Вопрос по всем встречам", "Ask about all meetings")
                              : L("Найти реплику", "Find a transcript passage")).font(.headline)
                Spacer()
                Button(L("Закрыть", "Close")) { model.lookupScope = nil }.keyboardShortcut(.cancelAction)
            }
            if case .meeting(let id) = scope, let meeting = model.meetings.first(where: { $0.id == id }) {
                Text(meeting.title).foregroundStyle(.secondary)
                Text(AskPolicy.caption(AskPolicy.route(model.settings, localModel: model.localLLMInstalled,
                                                       sensitive: model.meetingExtras.sensitive.contains(id))))
                    .font(.caption).foregroundStyle(.secondary)
            } else if archive {
                Text(asking ? AskPolicy.caption(AskPolicy.route(model.settings, localModel: model.localLLMInstalled))
                            : L("Точная фраза по всем встречам, до 25 совпадений. Ищет на этом Mac.",
                                "The exact phrase across all meetings, up to 25 matches. Searches on this Mac."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                TextField(!archive ? L("Что решили о сроке?", "What did we decide about the deadline?")
                          : asking ? L("Что решили о сроке релиза?", "What did we decide about the release date?")
                                   : L("Фраза из разговора", "Phrase from a conversation"), text: $query)
                    .focused($focused)
                    .onSubmit { submit(asking: asking) }
                if archive {
                    Button(L("Найти", "Find")) { submit(asking: false) }
                        .disabled(!canSubmit)
                }
                Button(L("Спросить", "Ask")) { submit(asking: true) }
                    .disabled(!canSubmit)
            }
            if let reply {
                if let answer = reply.answer { Text(answer).textSelection(.enabled) }
                if case .meeting(let id) = scope, let note = reply.note,
                   !model.meetingExtras.sensitive.contains(id) {
                    HStack {
                        Button(saved == reply.operation ? L("Сохранено в заметках", "Saved to notes")
                                                        : L("В заметки", "Add to notes")) {
                            save(note, meeting: id, operation: reply.operation)
                        }
                        .disabled(saving != nil || saved == reply.operation)
                        if saveFailed == reply.operation {
                            Text(L("Не удалось сохранить заметку.", "Couldn't save the note."))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if let message = statusText(reply.status) {
                    Text(message).foregroundStyle(.secondary)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DS.Space.s) {
                        ForEach(reply.hits) { hit in
                            Button { open(hit) } label: {
                                VStack(alignment: .leading, spacing: DS.Space.xs) {
                                    Text("[\(hit.number)]  \(Fmt.clock(hit.at))  ·  \(hit.title)").font(.headline)
                                    Text(hit.text).lineLimit(4)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(L("Перейти к реплике и прослушать", "Open and play this passage"))
                            .keyboardShortcut(hit.number == reply.hits.first?.number ? KeyboardShortcut(.return, modifiers: .command) : nil)
                        }
                    }
                }
            } else if submitted != nil {
                ProgressView().controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(DS.Space.l)
        .frame(width: 580, height: 410)
        .onAppear { focused = true; model.lookupDraft = nil }
        .onChange(of: query) { _, _ in submitted = nil; reply = nil; requestID += 1 }
        .task(id: requestID) {
            guard let submitted else { return }
            let result: MeetingLookupReply
            do { result = try await model.onLookup(submitted, scope, asking) }
            catch { result = MeetingLookupReply(status: "failed") }
            if !Task.isCancelled { reply = result }
        }
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save(_ note: String, meeting: String, operation: UUID) {
        guard saving == nil, saved != operation else { return }
        saving = operation
        saveFailed = nil
        Task {
            defer { saving = nil }
            do {
                try await model.onSaveMeetingAnswer(meeting, note, operation)
                saved = operation
            } catch {
                saveFailed = operation
            }
        }
    }

    private var canSubmit: Bool { !trimmed.isEmpty && trimmed.count <= 2000 && (submitted == nil || reply != nil) }

    private func submit(asking ask: Bool) {
        guard canSubmit else { return }
        asking = ask || !archive
        reply = nil
        submitted = trimmed
        requestID += 1
    }

    private func statusText(_ status: String) -> String? {
        switch status {
        case "done", "found": return nil
        case "not_found":
            return archive ? L("Совпадений нет.", "No matches.")
                           : L("В этой встрече подтверждения нет.", "No supporting passage in this meeting.")
        case "no_consent", "off":
            return archive ? L("Модели нет — вот найденные реплики, ответ проверьте по ним.",
                               "No model, so here are the matching passages to check.")
                           : L("Ответ модели выключен. Найденные реплики можно проверить в расшифровке.",
                               "AI answers are off. Review the matching passages in the transcript.")
        default: return L("Не удалось получить ответ.", "Couldn't get a result.")
        }
    }

    private func open(_ hit: MeetingLookupHit) {
        guard model.meetings.contains(where: { $0.id == hit.meeting && $0.state == .done }) else {
            reply = MeetingLookupReply(status: "unavailable")
            return
        }
        model.lookupScope = nil
        model.meetingAI.section[hit.meeting] = .transcript
        model.meetingLive.speakerFilter[hit.meeting] = nil
        model.meetingFocus = MeetingFocus(meeting: hit.meeting, at: hit.at, turn: hit.turn)
        model.selectedTab = .meetings
        model.meetingLive.onPlay(hit.meeting, hit.at, hit.at + 15, nil)
    }
}
