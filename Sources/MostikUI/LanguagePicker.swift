import SwiftUI
import MostikCore

/// Какие языки у человека: от этого зависит, какие пункты ему показывать. Русские (Яндекс Календарь,
/// русский голос) — тому, кто диктует по-русски или у кого macOS на русском.
extension AppModel {
    var usedLanguages: [String] { LanguageChoice.used(settings) }
    var usesRussian: Bool { L10n.isRussian || usedLanguages.contains("ru") }
    /// Правила речи, действия голосом и перепроверка терминов привязаны к словам языка.
    var hasSpeechRules: Bool { usedLanguages.contains(where: DictationLanguages.hasSpeechRules) }
    /// Почему такой пункт сейчас закрыт.
    var noSpeechRulesReason: String {
        let name = DictationLanguages.name(settings.language)
        return L("Для этого языка пока не работает: \(name).", "Not available for this language yet: \(name).")
    }

    func changeSettings(_ change: (inout MostikSettings) -> Void) {
        var s = settings
        change(&s)
        onUpdateSettings(s)
    }
}

/// Выбор языка: кнопка с текущим языком открывает свой список с поиском. Не системное меню: в нём
/// полсотни языков прятались за краем экрана и искать было нечем. Сверху — выбранный язык и языки Mac.
struct LanguagePicker: View {
    let label: String
    /// Подпись варианта «без языка» (nil); без неё язык обязателен.
    var none: String? = nil
    /// Языки, которых в этом списке быть не должно.
    var hidden: [String] = []
    var preferred: [String] = Locale.preferredLanguages
    @Binding var selection: String?
    @State private var shown = false
    @Environment(\.mostikSnapshot) private var snapshot

    var body: some View {
        Button { shown.toggle() } label: {
            HStack(spacing: 6) {
                Text(current).font(TType.body).foregroundStyle(Palette.ink).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Palette.inkSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).strokeBorder(Palette.edgeStrong))
            .frame(minHeight: DS.hit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(label)
        .accessibilityValue(current)
        .popover(isPresented: Binding(get: { shown && !snapshot }, set: { shown = $0 }), arrowEdge: .bottom) {
            LanguageList(none: none, hidden: hidden, preferred: preferred, selection: selection) { code in
                shown = false
                if code != selection { selection = code }
            }
        }
    }

    private var current: String {
        guard let selection else { return none ?? "—" }
        return DictationLanguages.name(selection)
    }
}

/// Содержимое списка языков: поиск, свои языки, остальные.
struct LanguageList: View {
    let none: String?
    let hidden: [String]
    let preferred: [String]
    let selection: String?
    let pick: (String?) -> Void
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MostikTextField(placeholder: L("Найти язык", "Find a language"), text: $query, leadingSymbol: "magnifyingglass")
                .focused($searching)
                .accessibilityLabel(L("Найти язык", "Find a language"))
                .onSubmit { if let code = (first + rest).first, !typed.isEmpty { pick(code) } }
                .padding(DS.Space.s)
            Rectangle().fill(Palette.edge).frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let none, typed.isEmpty { row(nil, none, "") }
                    if !first.isEmpty { heading(L("Ваши языки", "Your languages")) }
                    ForEach(first, id: \.self) { row($0, DictationLanguages.name($0), translated($0)) }
                    if !rest.isEmpty { heading(L("Все языки", "All languages")) }
                    ForEach(rest, id: \.self) { row($0, DictationLanguages.name($0), translated($0)) }
                    if first.isEmpty, rest.isEmpty {
                        Text(L("Такого языка в Mostik нет.", "Mostik doesn’t have this language."))
                            .font(TType.callout).foregroundStyle(Palette.inkSecondary)
                            .padding(DS.Space.s)
                    }
                }
                .padding(6)
            }
        }
        .frame(width: 300, height: 380)
        // Окно списка само клавиатуру не берёт: без этого набранное уходило в поиск настроек слева.
        .background(KeyWindowOnAppear { searching = true })
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(TType.captionStrong).foregroundStyle(Palette.inkSecondary)
            .padding(.horizontal, DS.Space.s)
            .padding(.top, DS.Space.xs)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ code: String?, _ name: String, _ note: String) -> some View {
        LanguageRow(name: name, note: note.lowercased() == name.lowercased() ? "" : note, chosen: code == selection) { pick(code) }
    }

    private func translated(_ code: String) -> String { DictationLanguages.translated(code, russian: L10n.isRussian) }

    private var typed: String { query.trimmingCharacters(in: .whitespaces) }

    private var suggested: [String] {
        DictationLanguages.suggested(chosen: [selection].compactMap { $0 }, preferred: preferred)
    }

    private var first: [String] { DictationLanguages.matching(query, in: suggested.filter { !hidden.contains($0) }) }
    private var rest: [String] { DictationLanguages.matching(query, in: DictationLanguages.others(except: suggested + hidden)) }
}

/// Делает окно, в котором показан, ключевым и после этого зовёт `then`.
private struct KeyWindowOnAppear: NSViewRepresentable {
    let then: () -> Void

    final class Probe: NSView {
        var then: (() -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                self?.window?.makeKey()
                self?.then?()
                self?.then = nil
            }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.then = then
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {}
}

private struct LanguageRow: View {
    let name: String
    let note: String
    let chosen: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.xs) {
                Text(name).font(TType.body).foregroundStyle(Palette.ink)
                Text(note).font(TType.callout).foregroundStyle(Palette.inkSecondary)
                Spacer(minLength: 0)
                if chosen {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                        .accessibilityHidden(true)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, DS.Space.s)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background(hovering ? Palette.edge : .clear, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// Основной язык диктовки — одним списком: в Настройках и на первом запуске.
struct MainLanguagePicker: View {
    @ObservedObject var model: AppModel
    var preferred: [String] = Locale.preferredLanguages

    var body: some View {
        LanguagePicker(label: L("Основной язык диктовки", "Main dictation language"), preferred: preferred, selection: Binding(
            get: { model.settings.language },
            set: { code in
                guard let code else { return }
                model.changeSettings { LanguageChoice.setMain(code, in: &$0, preferred: preferred) }
            }))
    }
}

/// Группа «Язык» в Настройках: основной язык, второй и модель, если для них её ещё нет.
struct LanguageRows: View {
    @ObservedObject var model: AppModel
    @ObservedObject var models: ModelsModel
    var preferred: [String]

    init(model: AppModel, preferred: [String] = Locale.preferredLanguages) {
        self.model = model
        self.models = model.models
        self.preferred = preferred
    }

    private var second: String? { LanguageChoice.second(model.settings, preferred: preferred) }

    var body: some View {
        FormRow(title: L("Основной язык диктовки", "Main dictation language"),
                hint: second == nil ? L("Язык, на котором вы говорите.", "The language you speak.")
                                    : L("Mostik ждёт этот язык, если не определил другой.",
                                        "Mostik expects this language unless it detects another."),
                details: L("Mostik распознаёт больше 50 языков. Чем реже язык, тем больше ошибок. Встречи расшифровываются на этом же языке.",
                           "Mostik recognizes more than 50 languages. Rarer languages get more mistakes. Meetings are transcribed in the same language.")) {
            MainLanguagePicker(model: model, preferred: preferred)
        }
        FormDivider()
        FormRow(title: L("Второй язык", "Second language"),
                hint: second == nil ? L("Выберите, если диктуете на двух языках.", "Choose one if you dictate in two languages.")
                                    : L("Язык — по первым секундам речи; не ясно — берётся язык выше.",
                                        "Language from the first seconds of speech; if unclear, the one above.")) {
            LanguagePicker(label: L("Второй язык", "Second language"), none: L("Нет", "None"),
                           hidden: [model.settings.language], preferred: preferred, selection: Binding(
                               get: { second },
                               set: { code in model.changeSettings { LanguageChoice.setSecond(code, in: &$0) } }))
        }
        if models.known {
            ForEach(missing) { item in
                FormDivider()
                download(item.row, item.reason)
            }
        }
    }

    private struct Missing: Identifiable {
        var row: ModelRow
        var reason: ModelCatalog.Reason
        var id: String { row.id }
    }

    /// Чего не хватает выбранным языкам и зачем.
    private var missing: [Missing] {
        let languages = LanguageChoice.used(model.settings, preferred: preferred)
        return models.rows.compactMap { row in
            ModelCatalog.reason(row, rows: models.rows, languages: languages).map { Missing(row: row, reason: $0) }
        }
    }

    private func why(_ reason: ModelCatalog.Reason, size: String) -> String {
        switch reason {
        case .required:
            return L("Без неё Mostik не распознает выбранный язык. Скачать нужно один раз: \(size).",
                     "Mostik needs it to recognize the language you chose. One-time download: \(size).")
        case .better:
            return L("Выбранный язык уже работает, с ней ошибок будет меньше. Скачать нужно один раз: \(size).",
                     "Your language already works; this model makes fewer mistakes. One-time download: \(size).")
        case .detection:
            return L("Без неё Mostik не отличит один язык от другого. Скачать нужно один раз: \(size).",
                     "Mostik needs it to tell your two languages apart. One-time download: \(size).")
        }
    }

    private func download(_ row: ModelRow, _ reason: ModelCatalog.Reason) -> some View {
        let size = ModelCatalog.size(row.missingBytes, russian: L10n.isRussian)
        let progress = models.progress[row.key]
        let hint = progress.map { "\(Int(($0.fraction * 100).rounded()))%" }
            ?? why(reason, size: size)
        let title = reason == .better ? L("Модель точнее: \(row.label)", "Better model: \(row.label)")
                                      : L("Нужна модель \(row.label)", "Model needed: \(row.label)")
        return FormRow(title: title, hint: hint) {
            if progress != nil || models.scheduled(row.key) {
                Text(L("Скачивается", "Downloading")).font(TType.callout).foregroundStyle(Palette.inkTertiary)
            } else {
                Button(L("Скачать", "Download")) { models.start([row.key]) }
                    .buttonStyle(.mostik(.secondary, compact: true))
            }
        }
    }
}
