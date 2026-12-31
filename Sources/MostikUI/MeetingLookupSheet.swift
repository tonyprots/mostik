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

/// Окно вопроса поверх главного: затемнение и карточка у верхнего края, как строка поиска macOS.
/// Не `.sheet`: системный лист не закрывается щелчком мимо и рисует свои кнопки и отступы.
/// Закрывают щелчок мимо, Esc, крестик и повторное ⌘K.
struct MeetingLookupOverlay: View {
    @ObservedObject var model: AppModel
    let scope: MeetingLookupScope
    // Готовое состояние — только для снимков.
    var demo: (query: String, asking: Bool, reply: MeetingLookupReply?)?

    var body: some View {
        ZStack(alignment: .top) {
            Palette.scrim
                .contentShape(Rectangle())
                .onTapGesture { model.lookupScope = nil }
                .accessibilityHidden(true)
            MeetingLookupSheet(model: model, scope: scope, demo: demo)
                .id(scope.id)
                .padding(.top, 64)
                .padding(.bottom, DS.Space.xl)
                .padding(.horizontal, DS.Space.l)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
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
    /// По архиву: `true` — вопрос с ответом модели, `false` — поиск точной фразы на этом Mac.
    /// У встречи всегда вопрос.
    @State private var asking: Bool
    @FocusState private var focused: Bool
    @Environment(\.mostikSnapshot) private var snapshot

    private var archive: Bool { scope == .archive }

    init(model: AppModel, scope: MeetingLookupScope,
         demo: (query: String, asking: Bool, reply: MeetingLookupReply?)? = nil) {
        self.model = model
        self.scope = scope
        // Открывается вопросом: так подписаны и значок, и поле «Спросить». До Return ничего не уходит.
        _asking = State(initialValue: demo?.asking ?? true)
        if let demo {
            _query = State(initialValue: demo.query)
            _submitted = State(initialValue: demo.query.isEmpty ? nil : demo.query)
            _reply = State(initialValue: demo.reply)
            return
        }
        // Вопрос из поля «Спросить» — сразу в работу: `.task(id:)` стартует с первым показом.
        if let draft = model.lookupDraft?.trimmingCharacters(in: .whitespacesAndNewlines),
           !draft.isEmpty, draft.count <= 2000 {
            _query = State(initialValue: draft)
            _submitted = State(initialValue: draft)
            _requestID = State(initialValue: 1)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            queryRow
            Hairline()
            contextRow
            if submitted != nil {
                Hairline()
                results
            }
        }
        .frame(maxWidth: 640)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.card + 4, style: .continuous)
                .fill(Palette.surface)
                .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
        )
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.card + 4, style: .continuous).strokeBorder(Palette.edgeStrong))
        .onExitCommand { model.lookupScope = nil }
        .onAppear {
            model.lookupDraft = nil
            // Следующим тактом: в момент появления поле ещё не в окне и фокус не принимает.
            Task { @MainActor in focused = true }
        }
        .onChange(of: query) { _, _ in submitted = nil; reply = nil; requestID += 1 }
        .task(id: requestID) {
            guard let submitted, reply == nil, !snapshot else { return }
            let result: MeetingLookupReply
            do { result = try await model.onLookup(submitted, scope, asking) }
            catch { result = MeetingLookupReply(status: "failed") }
            if !Task.isCancelled { reply = result }
        }
    }

    // MARK: Строка вопроса

    private var placeholder: String {
        if !archive { return L("Спросите об этой встрече", "Ask about this meeting") }
        return asking ? L("Спросите о своих встречах", "Ask about your meetings")
                      : L("Фраза из разговора", "Phrase from a conversation")
    }

    private var queryRow: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: asking ? "text.bubble" : "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Palette.inkTertiary)
                .frame(width: 20)
                .accessibilityHidden(true)
            Group {
                if snapshot {
                    Text(query.isEmpty ? placeholder : query)
                        .foregroundStyle(query.isEmpty ? Palette.inkTertiary : Palette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField(placeholder, text: $query)
                        .textFieldStyle(.plain)
                        .foregroundStyle(Palette.ink)
                        .focused($focused)
                        .onSubmit(submit)
                        .accessibilityLabel(placeholder)
                }
            }
            .font(.system(size: 17))
            .lineLimit(1)
            if !trimmed.isEmpty {
                Button(action: submit) {
                    Text(asking ? L("Спросить", "Ask") : L("Найти", "Find"))
                }
                .buttonStyle(.mostik(.primary, compact: true))
                .disabled(!canSubmit)
            }
            Button { model.lookupScope = nil } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(width: DS.hit, height: DS.hit)
            }
            .buttonStyle(RowButtonStyle(radius: DS.Radius.control))
            .keyboardShortcut(.cancelAction)
            .iconHelp(L("Закрыть (Esc)", "Close (Esc)"))
        }
        .padding(.leading, DS.Space.m)
        .padding(.trailing, DS.Space.s)
        .frame(height: 56)
    }

    // MARK: Где ищем и кто отвечает

    private var contextRow: some View {
        HStack(spacing: DS.Space.s) {
            if archive {
                Segmented(options: [(true, L("Спросить", "Ask")), (false, L("Найти фразу", "Find phrase"))],
                          selection: Binding(get: { asking }, set: { switchMode($0) }))
            }
            VStack(alignment: .leading, spacing: 2) {
                if case .meeting(let id) = scope, let meeting = model.meetings.first(where: { $0.id == id }) {
                    Text(meeting.title).font(TType.bodyStrong).foregroundStyle(Palette.ink).lineLimit(1)
                }
                Text(caption)
                    .font(TType.caption)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, 10)
    }

    private var route: AskRoute {
        if case .meeting(let id) = scope {
            return AskPolicy.route(model.settings, localModel: model.localLLMInstalled,
                                   sensitive: model.meetingExtras.sensitive.contains(id))
        }
        return AskPolicy.route(model.settings, localModel: model.localLLMInstalled)
    }

    private var caption: String {
        asking ? AskPolicy.caption(route)
               : L("Точное совпадение во всех встречах, до 25 реплик. Ищет на этом Mac.",
                   "Exact match across all meetings, up to 25 passages. Searches on this Mac.")
    }

    // MARK: Ответ и реплики

    @ViewBuilder private var results: some View {
        if let reply {
            if snapshot {
                resultsContent(reply)
            } else {
                // Короткий ответ — карточка по содержимому, длинный — прокрутка до низа окна.
                ViewThatFits(in: .vertical) {
                    resultsContent(reply)
                    ScrollView { resultsContent(reply) }
                }
            }
        } else {
            HStack(spacing: DS.Space.xs) {
                ProgressView().controlSize(.small)
                Text(asking ? L("Ищу ответ во встречах…", "Looking through your meetings…") : L("Ищу фразу…", "Searching…"))
                    .font(TType.body)
                    .foregroundStyle(Palette.inkSecondary)
            }
            .padding(DS.Space.m)
        }
    }

    private func resultsContent(_ reply: MeetingLookupReply) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            if reply.answer != nil || statusText(reply.status) != nil { answerBlock(reply) }
            if !reply.hits.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    GroupLabel(text: reply.answer != nil ? L("Источники", "Sources") : L("Реплики", "Passages"),
                               trailing: "\(reply.hits.count)")
                        .padding(.horizontal, DS.Space.xs)
                    ForEach(reply.hits) { hit in
                        hitRow(hit, first: hit.number == reply.hits.first?.number)
                    }
                }
                .padding(.horizontal, DS.Space.xs)
            }
        }
        .padding(.vertical, DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func answerBlock(_ reply: MeetingLookupReply) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if let answer = reply.answer {
                Text(answer)
                    .font(TType.reading)
                    .lineSpacing(3)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .selectableText(!snapshot)
            }
            if case .meeting(let id) = scope, let note = reply.note,
               !model.meetingExtras.sensitive.contains(id) {
                HStack(spacing: DS.Space.s) {
                    Button(saved == reply.operation ? L("Сохранено в заметках", "Saved to notes")
                                                    : L("В заметки", "Add to notes")) {
                        save(note, meeting: id, operation: reply.operation)
                    }
                    .buttonStyle(.mostik(.secondary, compact: true))
                    .disabled(saving != nil || saved == reply.operation)
                    if saveFailed == reply.operation {
                        Text(L("Не удалось сохранить заметку.", "Couldn't save the note."))
                            .font(TType.callout)
                            .foregroundStyle(Palette.record)
                    }
                }
            }
            if let message = statusText(reply.status) {
                Text(message)
                    .font(TType.body)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, DS.Space.m)
    }

    private func hitRow(_ hit: MeetingLookupHit, first: Bool) -> some View {
        Button { open(hit) } label: {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                Text("\(hit.number)")
                    .font(TType.figure(11))
                    .foregroundStyle(Palette.accent)
                    .frame(minWidth: 20, minHeight: 18)
                    .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(hit.title).font(TType.bodyStrong).foregroundStyle(Palette.ink).lineLimit(1)
                        Text(Fmt.clock(hit.at)).font(TType.figure(11, .regular)).foregroundStyle(Palette.inkSecondary)
                        Spacer(minLength: 0)
                        if first { Text("⌘↩").font(TType.caption).foregroundStyle(Palette.inkTertiary) }
                    }
                    Text(hit.text)
                        .font(TType.callout)
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(DS.Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(RowButtonStyle())
        .help(L("Перейти к реплике и прослушать", "Open and play this passage"))
        .keyboardShortcut(first ? KeyboardShortcut(.return, modifiers: .command) : nil)
    }

    // MARK: Действия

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

    private func submit() {
        guard canSubmit else { return }
        reply = nil
        submitted = trimmed
        requestID += 1
    }

    /// Смена режима повторяет уже заданный вопрос. Исключение — ответ облака: сначала человек видит
    /// под полем, что уйдёт, и сам нажимает Return.
    private func switchMode(_ ask: Bool) {
        guard ask != asking else { return }
        asking = ask
        focused = true
        guard submitted != nil else { return }
        reply = nil
        if ask, case .cloud = route { submitted = nil }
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
