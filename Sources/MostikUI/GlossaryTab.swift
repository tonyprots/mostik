import SwiftUI
import MostikCore

// Вкладка «Словарь» (S5): слева «Мои слова», «Все слова» и места, где искать ещё, справа — выбранное.
// Открывается на своих словах: их добавляют и правят, а найденное в папках и календаре обновляется само.

extension AppModel.TermItem {
    /// Откуда термин: "calendar", "personal" или "file".
    static func originKind(_ origin: String) -> String {
        let o = origin.lowercased()
        if o.hasPrefix("календарь") || o.hasPrefix("calendar") { return "calendar" }
        if o == "личный словарь" || o == "personal glossary" || o == "personal" { return "personal" }
        return "file"
    }

    public var fromFiles: Bool { origins.contains { Self.originKind($0) == "file" } }
    public var fromCalendar: Bool { origins.contains { Self.originKind($0) == "calendar" } }
}

extension AppModel {
    /// Самое свежее сканирование среди источников.
    public var lastScan: Date? { sources.compactMap(\.scannedAt).max() }

    /// Термины без скрытых пользователем: именно они идут в подсказку распознаванию.
    public var visibleTerms: [TermItem] {
        let hidden = Set(settings.hiddenTerms)
        return hidden.isEmpty ? terms : terms.filter { !hidden.contains($0.term) }
    }

    func hideTerm(_ term: String, _ hidden: Bool) {
        var s = settings
        s.hiddenTerms.removeAll { $0 == term }
        if hidden { s.hiddenTerms.append(term) }
        onUpdateSettings(s)
    }

    /// F4: «Удалить» у любого термина. Слово личного словаря стирается из него; слово из проекта,
    /// папок или календаря попадает в список удалённых и не возвращается при пересканировании.
    func deleteTerm(_ term: TermItem) {
        if let item = glossary.first(where: { $0.canonical == term.term }) { onForget(item) }
        if term.fromFiles || term.fromCalendar { hideTerm(term.term, true) }
    }

    /// Термины словаря сессии по видам: по списку уникальных терминов, чтобы термин из кода
    /// и из заметок не считался дважды; сумма по источникам — только пока списка нет.
    public var termCountsByKind: [String: Int] {
        var counts: [String: Int] = [:]
        if !terms.isEmpty {
            for term in visibleTerms { counts[term.kind, default: 0] += 1 }
            return counts
        }
        for source in sources { for (k, v) in source.counts { counts[k, default: 0] += v } }
        return counts
    }
}

struct GlossaryTab: View {
    @ObservedObject var model: AppModel
    @State private var selection: String

    /// "personal", "all" или `SourceItem.id`.
    init(model: AppModel, initial: String? = nil) {
        self.model = model
        _selection = State(initialValue: initial ?? "personal")
    }

    /// Где ещё искать слова, в постоянном порядке; календарь есть всегда, даже пока движок
    /// о нём не рассказал: его можно включить. Свои слова — отдельной строкой сверху.
    private var shown: [AppModel.SourceItem] {
        let order = ["repo": 0, "docs": 1, "calendar": 2]
        var list = model.sources.filter { $0.kind != "personal" }
        if !list.contains(where: { $0.kind == "calendar" }) {
            list.append(.init(kind: "calendar", label: L("Календарь", "Calendar")))
        }
        return list.enumerated().sorted {
            (order[$0.element.kind] ?? 9, $0.offset) < (order[$1.element.kind] ?? 9, $1.offset)
        }.map(\.element)
    }

    var body: some View {
        HStack(spacing: 0) {
            SourcesColumn(model: model, sources: shown, selection: $selection)
                .frame(width: 380)
            Rectangle().fill(Palette.edge).frame(width: 1)
            Group {
                if selection == "all" {
                    TermsDetail(model: model, source: nil)
                } else if let source = shown.first(where: { $0.id == selection }) {
                    TermsDetail(model: model, source: source).id(source.id)
                } else {
                    // Свои слова — и когда выбранную папку убрали.
                    PersonalGlossaryDetail(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Palette.surface)
        }
    }
}

// MARK: - Колонка источников

private struct SourcesColumn: View {
    @ObservedObject var model: AppModel
    let sources: [AppModel.SourceItem]
    @Binding var selection: String

    var body: some View {
        VStack(spacing: 0) {
            CompositionCard(model: model)
                .padding(.horizontal, DS.Space.m)
                .padding(.top, DS.Space.m)
                .padding(.bottom, DS.Space.xs)
            MostikScroll {
                VStack(alignment: .leading, spacing: 2) {
                    SourceRow(symbol: "character.book.closed", title: L("Мои слова", "My words"),
                              subtitle: Text(L("добавленные и выученные из правок", "added by you and learned from edits")),
                              trailing: "\(model.glossary.count)", selected: ownSelected) { selection = "personal" }
                    SourceRow(symbol: "square.stack.3d.up", title: L("Все слова", "All words"),
                              subtitle: Text(L("вместе с найденными", "including the ones found for you")),
                              trailing: model.terms.isEmpty ? nil : "\(model.visibleTerms.count)",
                              selected: selection == "all") { selection = "all" }
                    GroupLabel(text: L("Где ещё искать слова", "Where else to look for words"))
                        .padding(.horizontal, DS.Space.s)
                        .padding(.top, DS.Space.m)
                        .padding(.bottom, DS.Space.xxs)
                    ForEach(sources) { source in
                        row(source)
                    }
                    if model.settings.codeTerms, !sources.contains(where: { $0.kind == "repo" }) {
                        noProjectHint
                    }
                    Button { model.onAddSource(nil) } label: {
                        Label(L("Добавить папку", "Add folder"), systemImage: "plus")
                    }
                    .buttonStyle(.mostik(.quiet, compact: true))
                    .padding(.leading, DS.Space.xxs)
                    .padding(.top, DS.Space.xs)
                }
                .padding(.horizontal, DS.Space.xs)
                .padding(.top, DS.Space.s)
                .padding(.bottom, DS.Space.m)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    /// Справа свои слова: выбраны сами или выбранной папки больше нет.
    private var ownSelected: Bool {
        selection != "all" && !sources.contains { $0.id == selection }
    }

    @ViewBuilder private func row(_ source: AppModel.SourceItem) -> some View {
        let selected = selection == source.id
        switch source.kind {
        case "repo":
            SourceRow(symbol: "chevron.left.forwardslash.chevron.right", title: source.label,
                      subtitle: source.auto
                        ? Text(L("проект, найден сам", "project, detected automatically"))
                        : Text(L("проект, указан вручную", "project, set manually")),
                      trailing: "\(source.total)", selected: selected) { selection = source.id }
        case "docs":
            SourceRow(symbol: "folder", title: source.label,
                      subtitle: Text(shortPath(source.path) ?? ""), subtitleHelp: tilde(source.path),
                      trailing: "\(source.total)", selected: selected,
                      remove: { model.onRemoveSource(source) }) { selection = source.id }
        default:
            SourceRow(symbol: "calendar", title: L("Календарь", "Calendar"),
                      subtitle: Text(model.settings.calendarEnabled
                                     ? L("имена и названия встреч", "names and meeting titles")
                                     : L("выключен", "off")),
                      trailing: nil, selected: selected,
                      toggle: Binding(get: { model.settings.calendarEnabled },
                                      set: { model.onSetCalendarEnabled($0) })) { selection = source.id }
        }
    }

    private var noProjectHint: some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            Text(L("Проект определится сам, когда вы надиктуете в терминале, Cursor или VS Code с агентом.",
                   "The project is detected when you dictate into a terminal, Cursor or VS Code running an agent."))
                .font(TType.callout)
                .foregroundStyle(Palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(L("Указать вручную…", "Set manually…")) { model.onChooseProject(nil) }
                .buttonStyle(.mostik(.quiet, compact: true))
                .padding(.leading, -10)
        }
        .padding(.horizontal, DS.Space.s)
        .padding(.top, DS.Space.xs)
    }
}

/// Символ вида термина (13 pt у строки, в легенде — тоном вида): форма, а не только цвет.
func kindSymbol(_ kind: String) -> String {
    switch kind {
    case "person": "person"
    case "project": "shippingbox"
    case "tech": "wrench.and.screwdriver"
    case "acronym": "character.textbox"
    // F4: тот же знак, что у источника-проекта: слово пришло из кода.
    default: "chevron.left.forwardslash.chevron.right"
    }
}

/// Цвет вида: один и тот же в полосе, в легенде и у значка слова.
func kindTone(_ kind: String) -> Color {
    switch kind {
    case "person": Palette.speakers[3]
    case "project": Palette.speakers[1]
    case "tech": Palette.accent
    case "acronym": Palette.speakers[2]
    default: Palette.inkTertiary
    }
}

/// Похоже на идентификатор из кода: `warm_mic`, `HistoryStore`, `src/engine`, `app.mostik`.
/// Только такие слова пишем моноширинным; имена людей и названия — обычным шрифтом.
func looksLikeIdentifier(_ word: String) -> Bool {
    if word.contains(" ") { return false }
    if word.contains(where: { "_./:#".contains($0) }) { return true }
    // camelCase: строчная, за ней заглавная, за ней снова строчная («DictationMachine», не «GigaAM»).
    let chars = Array(word)
    guard chars.count >= 3 else { return false }
    for i in 1..<(chars.count - 1) where chars[i].isUppercase && chars[i - 1].isLowercase && chars[i + 1].isLowercase {
        return true
    }
    return false
}

func tilde(_ path: String?) -> String? {
    guard let path, !path.isEmpty else { return nil }
    return NSString(string: path).abbreviatingWithTildeInPath
}

/// Путь коротко: две последние папки («Notes/Mostik»); полный — в подсказке рядом.
func shortPath(_ path: String?) -> String? {
    guard let path, !path.isEmpty else { return nil }
    let parts = URL(fileURLWithPath: path).pathComponents.filter { $0 != "/" }
    return parts.suffix(2).joined(separator: "/")
}

/// Откуда термин, коротко: файл без папок и строки («HistoryStore.swift»), остальное как есть.
func shortOrigin(_ origin: String) -> String {
    switch AppModel.TermItem.originKind(origin) {
    case "calendar":
        // «календарь: Планёрка» → «Календарь · Планёрка»
        let title = origin.split(separator: ":", maxSplits: 1).dropFirst().first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return title.isEmpty ? L("Календарь", "Calendar") : L("Календарь · ", "Calendar · ") + title
    case "personal": return L("Мои слова", "My words")
    default: break
    }
    let file = origin.split(separator: "/").last.map(String.init) ?? origin
    if let colon = file.lastIndex(of: ":"), Int(file[file.index(after: colon)...]) != nil {
        return String(file[..<colon])
    }
    return file
}

/// Строка источника. Не кнопка целиком: внутри бывает переключатель
/// и кнопка удаления, а вложенные кнопки в SwiftUI ломают нажатия.
private struct SourceRow: View {
    let symbol: String
    let title: String
    let subtitle: Text
    var subtitleHelp: String? = nil
    let trailing: String?
    let selected: Bool
    var remove: (() -> Void)? = nil
    var toggle: Binding<Bool>? = nil
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(selected ? Palette.accent : Palette.inkSecondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(TType.bodyStrong)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                subtitle
                    .font(TType.caption)
                    .foregroundColor(Palette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(subtitleHelp ?? "")
            }
            Spacer(minLength: DS.Space.xs)
            // Удаление появляется на месте счётчика при наведении:
            // колонка чисел остаётся ровной у всех строк.
            ZStack(alignment: .trailing) {
                if let trailing {
                    Text(trailing)
                        .font(TType.figure(12, .regular))
                        .foregroundStyle(Palette.inkSecondary)
                        .opacity(remove != nil && hovering ? 0 : 1)
                }
                if let remove, hovering {
                    Button(action: remove) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.inkSecondary)
                            .frame(width: DS.hit, height: DS.hit)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle(radius: DS.Radius.control))
                    .padding(.trailing, -8)
                    .iconHelp(L("Убрать источник", "Remove source"))
                }
            }
            if let toggle {
                Toggle("", isOn: toggle)
                    .toggleStyle(MostikToggleStyle())
                    .labelsHidden()
                    .fixedSize()
                    .help(L("Брать имена и названия встреч из Календаря", "Use meeting titles and names from Calendar"))
            }
        }
        .padding(.leading, DS.Space.s)
        .padding(.trailing, DS.Space.s)
        .frame(minHeight: 52)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous)
                .fill(selected ? Palette.selection : (hovering ? Palette.hover : .clear))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hovering = $0 }
    }
}

/// Состав словаря одной полосой: сколько слов Mostik узнаёт, доля каждого вида и когда искали в последний раз.
private struct CompositionCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let counts = model.termCountsByKind
        let total = counts.values.reduce(0, +)
        VStack(alignment: .leading, spacing: DS.Space.s) {
            usedCaption(total: total)
                .font(TType.body)
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            .help(L("Mostik узнаёт эти слова в речи и пишет их правильно. Слово из нескольких источников считается один раз; удалённые не считаются.",
                    "Mostik listens for these words and spells them right. A word found in several sources counts once; deleted words don’t count."))
            bar(counts, total: total)
            if total > 0 { KindLegend(counts: counts) }
            Hairline().padding(.top, 2)
            SourcesFreshness(model: model)
        }
        .padding(DS.Space.s)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(Palette.edge))
    }

    /// F6: «Mostik узнаёт 2221 слово» — одно число, полужирным. Сумма по источникам с повторами
    /// («из 2249 найденных») убрана: она читалась как отбор «самых частых», которого нет.
    private func usedCaption(total: Int) -> Text {
        let n = Text("\(total)").font(TType.figure(13, .semibold))
        let words = total % 10 == 1 && total % 100 != 11 ? "слово"
            : ((2...4).contains(total % 10) && !(12...14).contains(total % 100) ? "слова" : "слов")
        return Text(L("Mostik узнаёт в речи ", "Mostik listens for ")) + n
            + Text(L(" \(words)", total == 1 ? " word" : " words"))
    }

    /// Доли видов встык с зазором 2 pt; пока данных нет — пустая дорожка.
    private func bar(_ counts: [String: Int], total: Int) -> some View {
        GeometryReader { geo in
            let kinds = Fmt.kinds.filter { (counts[$0] ?? 0) > 0 }
            let gaps = CGFloat(max(kinds.count - 1, 0)) * 2
            HStack(spacing: 2) {
                if total == 0 {
                    Capsule().fill(Palette.sunken)
                } else {
                    ForEach(kinds, id: \.self) { kind in
                        Capsule()
                            .fill(kindTone(kind))
                            .frame(width: max(4, (geo.size.width - gaps) * CGFloat(counts[kind] ?? 0) / CGFloat(total)))
                    }
                }
            }
        }
        .frame(height: 6)
    }
}

/// Когда слова из папок, проекта и календаря обновлялись и кнопка «Обновить».
private struct SourcesFreshness: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if model.sourcesScanning {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Ищу слова…", "Looking for words…"))
                    .font(TType.callout)
                    .foregroundStyle(Palette.accent)
                IndeterminateBar()
            }
            .frame(minHeight: DS.hit)
        } else {
            HStack(spacing: 6) {
                Text(model.lastScan.map { L("Обновлено ", "Updated ") + Fmt.ago($0) }
                     ?? L("Ещё не обновлялось", "Not updated yet"))
                    .font(TType.callout)
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
                Text("·").font(TType.callout).foregroundStyle(Palette.inkTertiary)
                Button(L("Обновить", "Update")) { model.onRescanSources() }
                    .buttonStyle(.mostik(.quiet, compact: true))
                    .padding(.leading, -10)
                    .help(L("Заново найти слова в проекте, папках и календаре", "Look for words in the project, folders and calendar again"))
                Spacer(minLength: 0)
            }
        }
    }
}

/// Счётчики по видам: точка тона вида, название, число.
private struct KindLegend: View {
    let counts: [String: Int]

    var body: some View {
        FlowLayout(spacing: DS.Space.s, lineSpacing: 4) {
            ForEach(Fmt.kinds.filter { (counts[$0] ?? 0) > 0 }, id: \.self) { kind in
                HStack(spacing: 5) {
                    Image(systemName: kindSymbol(kind))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(kindTone(kind))
                        .accessibilityHidden(true)
                    Text(Fmt.kindTitle(kind)).foregroundStyle(Palette.inkSecondary)
                    Text("\(counts[kind] ?? 0)").font(TType.figure(11, .medium)).foregroundStyle(Palette.ink)
                }
                .font(TType.caption)
                .help(Fmt.kindHelp(kind))
            }
        }
    }
}

// MARK: - Термины

private struct TermsDetail: View {
    @ObservedObject var model: AppModel
    /// nil — все термины.
    let source: AppModel.SourceItem?
    @State private var query = ""
    @State private var kind = "all"
    @State private var pickingKind = false
    @State private var added: String?
    @Environment(\.mostikSnapshot) private var snapshot

    private var scoped: [AppModel.TermItem] {
        switch source?.kind {
        case nil: model.visibleTerms
        case "calendar": model.visibleTerms.filter(\.fromCalendar)
        default: model.visibleTerms.filter(\.fromFiles)
        }
    }

    /// Скрытые термины этого источника — для строки «Вернуть».
    private var hiddenHere: [String] {
        let hidden = Set(model.settings.hiddenTerms)
        return model.terms.filter { hidden.contains($0.term) && (source == nil
            || (source?.kind == "calendar" ? $0.fromCalendar : $0.fromFiles)) }.map(\.term)
    }

    private var filtered: [AppModel.TermItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return scoped.filter { term in
            (kind == "all" || term.kind == kind)
                && (q.isEmpty || term.term.lowercased().contains(q) || term.origins.contains { $0.lowercased().contains(q) })
        }
    }

    var body: some View {
        MostikScroll {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                header
                if source?.kind == "calendar" && !model.settings.calendarEnabled {
                    calendarOff
                } else {
                    findOrAdd
                    if scoped.isEmpty { emptyState } else { list }
                }
                if !hiddenHere.isEmpty { hiddenLine }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, DS.Space.xl)
            .padding(.vertical, DS.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Шапка

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(meta)
                    .font(TType.figure(12, .regular))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(tilde(source?.path) ?? "")
                Text(title).font(TType.title)
            }
            if let source, !source.counts.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    Text(Fmt.terms(source.total))
                        .font(TType.figure(12, .medium))
                        .foregroundStyle(Palette.ink)
                        .fixedSize()
                    KindLegend(counts: source.counts)
                }
            }
            actions
                .padding(.top, DS.Space.xxs)
        }
    }

    private var title: String {
        switch source?.kind {
        case nil: L("Все слова", "All words")
        case "calendar": L("Календарь", "Calendar")
        default: source?.label ?? ""
        }
    }

    private var meta: String {
        if let path = shortPath(source?.path) { return L("Папка ", "Folder ") + path }
        if source?.kind == "calendar" {
            return L("Встречи с двумя и более участниками · данные не покидают Mac",
                     "Meetings with two or more people · nothing leaves this Mac")
        }
        return L("Ваши слова и найденные в проекте, папках и календаре", "Your words and the ones found in the project, folders and calendar")
    }

    @ViewBuilder private var actions: some View {
        switch source?.kind {
        case "repo":
            HStack(spacing: DS.Space.xs) {
                if source?.auto == true {
                    Label(L("Определён по активному окну", "Detected from the active window"), systemImage: "scope")
                        .font(TType.callout)
                        .foregroundStyle(Palette.accent)
                        .padding(.trailing, DS.Space.xs)
                }
                Button(L("Заменить папку…", "Replace folder…")) { model.onChooseProject(nil) }
                    .buttonStyle(.mostik(.secondary, compact: true))
                if let path = source?.path {
                    Button(L("Показать в Finder", "Show in Finder")) { model.onRevealInFinder(URL(fileURLWithPath: path)) }
                        .buttonStyle(.mostik(.secondary, compact: true))
                }
            }
        case "docs":
            HStack(spacing: DS.Space.xs) {
                if let path = source?.path {
                    Button(L("Показать в Finder", "Show in Finder")) { model.onRevealInFinder(URL(fileURLWithPath: path)) }
                        .buttonStyle(.mostik(.secondary, compact: true))
                }
                if let source {
                    Button(L("Убрать источник", "Remove source")) { model.onRemoveSource(source) }
                        .buttonStyle(.mostik(.destructive, compact: true))
                }
            }
        case "calendar":
            Toggle(isOn: Binding(get: { model.settings.calendarEnabled }, set: { model.onSetCalendarEnabled($0) })) {
                Text(L("Брать названия встреч и имена участников", "Use meeting titles and attendee names"))
                    .font(TType.body)
                    .foregroundStyle(Palette.ink)
            }
            .toggleStyle(MostikToggleStyle())
            .frame(maxWidth: 420)
        default:
            EmptyView()
        }
    }

    private var calendarOff: some View {
        Text(L("Включите календарь, и Mostik будет узнавать в речи названия встреч и имена коллег, а в расшифровке встречи подпишет собеседника по приглашению. События читаются через системный Календарь, в том числе Google и Яндекс, если они там подключены.",
               "Turn the calendar on and Mostik will recognise meeting titles and colleagues’ names, and label the other speaker from the invite. Events are read through macOS Calendar, including Google and Exchange accounts added there."))
            .font(TType.body)
            .foregroundStyle(Palette.inkSecondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 520, alignment: .leading)
    }

    // MARK: Найти или добавить

    /// Одно поле: печатаете — список сужается; такого термина нет — «Добавить» в той же строке
    /// (или ⏎), и слово уходит в личный словарь подсказкой распознаванию. Справа — вид термина.
    private var findOrAdd: some View {
        HStack(spacing: DS.Space.xs) {
            MostikTextField(placeholder: L("Найти или добавить слово", "Find or add a word"), text: $query,
                            leadingSymbol: "magnifyingglass")
                .frame(maxWidth: 320)
                .onSubmit { if canAdd { add() } }
            if canAdd {
                Button(action: add) {
                    Label(L("Добавить «\(trimmedQuery)»", "Add “\(trimmedQuery)”"), systemImage: "plus")
                }
                .buttonStyle(.mostik(.secondary, compact: true))
                .help(L("В «Мои слова»: Mostik будет узнавать это слово в речи", "To My words: Mostik will listen for this word"))
            } else if let added {
                Label(L("«\(added)» теперь в «Моих словах»", "“\(added)” added to My words"), systemImage: "checkmark")
                    .font(TType.callout)
                    .foregroundStyle(Palette.accent)
                    .lineLimit(1)
            }
            Spacer(minLength: DS.Space.xs)
            if !scoped.isEmpty { kindFilter }
        }
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    /// Добавлять есть что: слово введено и такого термина ещё нет ни в словаре сессии, ни в личном.
    private var canAdd: Bool {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return false }
        return !model.terms.contains { $0.term.lowercased() == q }
            && !model.glossary.contains { $0.canonical.lowercased() == q }
    }

    private func add() {
        let term = trimmedQuery
        guard !term.isEmpty else { return }
        model.onRemember(term, term)
        withAnimation(Motion.quick) { added = term; query = "" }
    }

    private var hiddenLine: some View {
        HStack(spacing: 6) {
            Text(L10n.plural(hiddenHere.count, ru: "слово удалено", "слова удалены", "слов удалено",
                             en: "word deleted", "words deleted"))
                .font(TType.callout)
                .foregroundStyle(Palette.inkSecondary)
                .help(hiddenHere.joined(separator: ", "))
            Button(L("Вернуть", "Restore")) { for term in hiddenHere { model.hideTerm(term, false) } }
                .buttonStyle(.mostik(.quiet, compact: true))
            Spacer(minLength: 0)
        }
    }

    // MARK: Фильтр по видам

    /// Вид слова — своим списком в окошке: системное меню открывается не у всех на macOS 27.
    private var kindFilter: some View {
        let counts = Dictionary(grouping: scoped, by: \.kind).mapValues(\.count)
        let options: [(id: String, title: String, symbol: String)] = [(id: "all", title: L("Все виды", "All kinds"), symbol: "square.stack.3d.up")]
            + Fmt.kinds.filter { (counts[$0] ?? 0) > 0 }.map { (id: $0, title: Fmt.kindTitle($0), symbol: kindSymbol($0)) }
        return Button { pickingKind = true } label: {
            HStack(spacing: 6) {
                Text(options.first { $0.id == kind }?.title ?? options[0].title)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Palette.inkSecondary)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.mostikSecondary)
        .fixedSize()
        .help(L("Какие слова показать", "Which words to show"))
        .popover(isPresented: $pickingKind, arrowEdge: .bottom) {
            PopoverActionList(items: options.map { option in
                PopoverAction(id: option.id, title: option.title, symbol: option.id == kind ? "checkmark" : option.symbol) {
                    pickingKind = false
                    kind = option.id
                }
            })
            .frame(width: 200)
        }
    }

    // MARK: Список

    @ViewBuilder private var list: some View {
        if filtered.isEmpty {
            Text(query.isEmpty ? L("Слов этого вида нет.", "No words of this kind.")
                 : (canAdd ? L("Такого слова нет. «Добавить» — и Mostik будет его узнавать.",
                               "No such word yet. Add it and Mostik will listen for it.")
                           : L("Ничего не нашлось по «\(query)».", "Nothing matches “\(query)”.")))
                .font(TType.callout)
                .foregroundStyle(Palette.inkSecondary)
        } else {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                GroupLabel(text: kind == "all" ? L("Слова", "Words") : Fmt.kindTitle(kind),
                           trailing: Fmt.terms(filtered.count))
                LazyVStack(spacing: 0) {
                    ForEach(Array(filtered.prefix(snapshot ? 40 : 2000).enumerated()), id: \.element.id) { i, term in
                        if i > 0 { Hairline(inset: DS.Space.s) }
                        TermRow(term: term) { model.deleteTerm(term) }
                    }
                }
                .padding(DS.Space.xxs)
                .background(Palette.canvas, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(Palette.edge))
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if model.sourcesScanning {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text(L("Читаю источники", "Reading sources")).font(TType.bodyStrong)
                IndeterminateBar().frame(maxWidth: 320)
                Text(L("Первое сканирование проекта занимает до минуты. Диктовать можно уже сейчас.",
                       "The first scan takes up to a minute. You can dictate meanwhile."))
                    .font(TType.callout)
                    .foregroundStyle(Palette.inkSecondary)
            }
            .padding(.vertical, DS.Space.xs)
        } else {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text(L("Слов пока нет", "No words yet")).font(TType.bodyStrong)
                Text(source == nil
                     ? L("Начните диктовку в терминале или редакторе с агентом: Mostik найдёт проект и прочитает имена из кода. Ещё можно добавить папку с документами или заметками.",
                         "Dictate into a terminal or an editor with an agent: Mostik finds the project and reads names from the code. You can also add a folder of docs or notes.")
                     : L("Здесь не нашлось имён и терминов. Если файлы изменились, нажмите «Обновить».",
                         "No names or terms found here. Press Update if the files changed."))
                    .font(TType.callout)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 480, alignment: .leading)
                HStack(spacing: DS.Space.xs) {
                    Button { model.onAddSource(nil) } label: { Label(L("Добавить папку", "Add folder"), systemImage: "plus") }
                        .buttonStyle(.mostikSecondary)
                    Button(L("Обновить", "Update")) { model.onRescanSources() }
                        .buttonStyle(.mostik(.quiet))
                }
                .padding(.top, DS.Space.xxs)
            }
            .padding(.vertical, DS.Space.xs)
        }
    }
}

/// Термин: символ вида, само слово, откуда оно (коротко, полный список — в подсказке);
/// по наведению — «Удалить» (F4: у любого слова, не только из личного словаря). То же в контекстном меню и VoiceOver.
private struct TermRow: View {
    let term: AppModel.TermItem
    let delete: () -> Void
    @State private var hovering = false

    /// Слово только из личного словаря стирается; найденное в источниках — уходит в удалённые.
    private var deleteHelp: String {
        term.fromFiles || term.fromCalendar
            ? L("Удалить из словаря: Mostik перестанет узнавать это слово и не вернёт его при обновлении. Вернуть можно внизу списка.",
                "Delete from the glossary: Mostik stops listening for it and won’t bring it back on update. Restore it at the bottom of the list.")
            : L("Удалить из ваших слов", "Delete from your words")
    }

    var body: some View {
        HStack(alignment: .center, spacing: DS.Space.s) {
            Image(systemName: kindSymbol(term.kind))
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(kindTone(term.kind))
                .frame(width: 20)
                .help(Fmt.kindSingular(term.kind))
                .accessibilityLabel(Fmt.kindSingular(term.kind))
            VStack(alignment: .leading, spacing: 3) {
                Text(term.term)
                    // Моноширинный — только у слов, похожих на код (`warm_mic`), а не у всего из кода («archive»).
                    .font(term.kind == "identifier" && looksLikeIdentifier(term.term) ? TType.code.weight(.medium) : TType.bodyStrong)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                if !term.origins.isEmpty { origins }
            }
            Spacer(minLength: DS.Space.s)
            Button(action: delete) {
                Label(L("Удалить", "Delete"), systemImage: "trash")
            }
            .buttonStyle(.mostik(.destructive, compact: true))
            .help(deleteHelp)
            .accessibilityLabel(L("Удалить термин \(term.term)", "Delete term \(term.term)"))
            .opacity(hovering ? 1 : 0)
        }
        .padding(.leading, DS.Space.xs)
        .padding(.trailing, DS.Space.xxs)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous).fill(hovering ? Palette.hover : .clear))
        .onHover { hovering = $0 }
        // Кнопка видна по наведению; правый клик и VoiceOver дают то же действие без мыши над строкой.
        .contextMenu {
            Button(L("Удалить из словаря", "Delete from glossary"), systemImage: "trash", action: delete)
        }
        .accessibilityAction(named: Text(L("Удалить термин", "Delete term")), delete)
    }

    private var origins: some View {
        let first = shortOrigin(term.origins[0])
        let rest = term.origins.count - 1
        let line = rest > 0 ? first + "  +\(rest)" : first
        return Text(line)
            .font(TType.caption)
            .foregroundStyle(Palette.inkSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(term.origins.joined(separator: "\n"))
    }
}

// MARK: - Личный словарь

private struct PersonalGlossaryDetail: View {
    @ObservedObject var model: AppModel
    @State private var canonical = ""
    @State private var aliases = ""
    @State private var importing = false

    /// Печатаете в «Как пишется» — список показывает похожие свои слова; похожих нет — весь список.
    private var words: [AppModel.GlossaryItem] {
        let q = canonical.trimmingCharacters(in: .whitespaces).lowercased()
        let all = Array(model.glossary.reversed())
        guard !q.isEmpty else { return all }
        let found = all.filter { $0.canonical.lowercased().contains(q) || $0.aliases.contains { $0.lowercased().contains(q) } }
        return found.isEmpty ? all : found
    }

    /// Вид своего слова — как у того же слова в общем списке.
    private var kinds: [String: String] {
        Dictionary(model.terms.map { ($0.term.lowercased(), $0.kind) }, uniquingKeysWith: { a, _ in a })
    }

    var body: some View {
        MostikScroll {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                HStack(alignment: .center, spacing: DS.Space.s) {
                    VStack(alignment: .leading, spacing: DS.Space.xxs) {
                        Text(L("Мои слова", "My words")).font(TType.title)
                        Text(L("Mostik узнаёт их в речи и пишет именно так", "Mostik listens for them and spells them exactly this way"))
                            .font(TType.callout)
                            .foregroundStyle(Palette.inkSecondary)
                    }
                    Spacer(minLength: DS.Space.s)
                    importButton
                }
                GlossaryImportResult(learning: model.glossaryLearning)
                addForm
                LearnSuggestionsSection(learning: model.glossaryLearning)
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    GroupLabel(text: L("Слова", "Words"), trailing: "\(model.glossary.count)")
                    if model.glossary.isEmpty {
                        Text(L("Пусто. Добавьте слово выше или нажмите «Запомнить» у слова под вопросом в диктовке.",
                               "Empty. Add a word above or press Remember next to an unsure word in a dictation."))
                            .font(TType.callout)
                            .foregroundStyle(Palette.inkSecondary)
                    } else {
                        VStack(spacing: 0) {
                            GlossaryColumns()
                            Hairline(inset: DS.Space.s)
                            // Движок дописывает слова в конец файла — новые показываем первыми.
                            ForEach(Array(words.enumerated()), id: \.element.id) { i, item in
                                if i > 0 { Hairline(inset: DS.Space.s) }
                                GlossaryRow(item: item, kind: kinds[item.canonical.lowercased()]) { model.onForget(item) }
                            }
                        }
                        .padding(DS.Space.xxs)
                        .background(Palette.canvas, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(Palette.edge))
                    }
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, DS.Space.xl)
            .padding(.vertical, DS.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var addForm: some View {
        HStack(spacing: DS.Space.xs) {
            MostikTextField(placeholder: L("Как пишется", "Spelling"), text: $canonical,
                            monospaced: looksLikeIdentifier(canonical))
                .onSubmit(add)
            MostikTextField(placeholder: L("Как слышится, если иначе", "Heard as, if different"), text: $aliases)
                .onSubmit(add)
                .help(L("Несколько вариантов — через запятую", "Separate several variants with commas"))
            Button(L("Добавить", "Add"), action: add)
                .buttonStyle(.mostikPrimary)
                .disabled(canonical.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func add() {
        let name = canonical.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let heard = aliases.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for alias in heard.isEmpty ? [name] : heard { model.onRemember(alias, name) }
        canonical = ""; aliases = ""
    }

    private var importButton: some View {
        GlossaryImportButton(learning: model.glossaryLearning, open: $importing)
    }
}

/// Заголовки колонок личного словаря (L3).
struct GlossaryColumns: View {
    static let first: CGFloat = 200
    static let icon: CGFloat = 20

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Color.clear.frame(width: Self.icon, height: 1)
            Text(L("Пишется", "Spelled")).frame(width: Self.first, alignment: .leading)
            Text(L("Слышится", "Heard as"))
            Spacer()
        }
        .font(TType.caption)
        .foregroundStyle(Palette.inkSecondary)
        .padding(.leading, DS.Space.s)
        .frame(height: 28)
    }
}

struct GlossaryRow: View {
    let item: AppModel.GlossaryItem
    /// Вид из общего списка; nil — слова там ещё нет.
    var kind: String? = nil
    let forget: () -> Void
    @State private var hovering = false

    /// Варианты, которые заменяются на написание целым словом; сам канон — не замена.
    private var insteadText: String {
        let other = item.aliases.filter { $0 != item.canonical }
        return other.isEmpty ? L("только подсказка распознаванию", "hint for recognition only") : other.joined(separator: ", ")
    }

    var body: some View {
        HStack(alignment: .center, spacing: DS.Space.s) {
            let shownKind = kind ?? (looksLikeIdentifier(item.canonical) ? "identifier" : "acronym")
            Image(systemName: kindSymbol(shownKind))
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(kindTone(shownKind))
                .frame(width: GlossaryColumns.icon)
                .accessibilityHidden(true)
            // L3: две колонки — как пишется и что модель пишет вместо (замена целым словом).
            Text(item.canonical)
                .font(looksLikeIdentifier(item.canonical) ? TType.code.weight(.medium) : TType.bodyStrong)
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .frame(width: GlossaryColumns.first, alignment: .leading)
            Text(insteadText)
                .font(TType.callout)
                .foregroundStyle(item.aliases.isEmpty ? Palette.inkTertiary : Palette.inkSecondary)
                .lineLimit(1)
            Spacer(minLength: DS.Space.s)
            if item.source == "learned" {
                Text(L("из правок", "learned"))
                    .font(TType.caption)
                    .foregroundStyle(Palette.inkSecondary)
                    .help(L("Mostik запомнил это слово из вашей правки", "Mostik learned this word from your edit"))
            }
            // «Удалить» по наведению, как в общем списке; правый клик и VoiceOver дают то же без мыши над строкой.
            Button(L("Удалить", "Delete"), action: forget)
                .buttonStyle(.mostik(.quiet, compact: true))
                .help(L("Удалить из ваших слов", "Delete from your words"))
                .accessibilityLabel(L("Удалить «\(item.canonical)»", "Delete “\(item.canonical)”"))
                .opacity(hovering ? 1 : 0)
        }
        .padding(.leading, DS.Space.s)
        .padding(.trailing, DS.Space.xxs)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous).fill(hovering ? Palette.hover : .clear))
        .onHover { hovering = $0 }
        .contextMenu {
            Button(L("Удалить из ваших слов", "Delete from your words"), systemImage: "trash", action: forget)
        }
        .accessibilityAction(named: Text(L("Удалить слово", "Delete word")), forget)
    }
}
