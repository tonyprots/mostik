import SwiftUI
import MostikCore

/// Шаг онбординга «Модель» (решение автора): одна модель на диктовку и встречи,
/// а по «Настроить отдельно» — своя для каждого. Gemma при установке не ставится, поэтому
/// здесь её можно скачать: загрузка идёт, пока человек пробует диктовку на следующем шаге.
/// Согласия ставятся только тем выбором, под которым прямо сказано, куда уходит текст.
struct OnboardingModelStep: View {
    @ObservedObject var model: AppModel
    @ObservedObject var models: ModelsModel
    @State private var split: Bool

    init(model: AppModel) {
        self.model = model
        models = model.models
        _split = State(initialValue: OnboardingModelChoice(model.settings) == .custom)
    }

    private var choice: OnboardingModelChoice { OnboardingModelChoice(model.settings) }
    private var llm: ModelRow? { models.rows.first { $0.purpose == "llm" } }

    var body: some View {
        VStack(spacing: DS.Space.m) {
            VStack(spacing: DS.Space.xs) {
                Text(L("Сводки и чистый текст", "Summaries and clean text"))
                    .font(.system(size: 28, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(L("Языковая модель пишет сводку и название встречи, а из диктовки убирает оговорки и слова-паразиты. Выберите, где ей работать.",
                       "A language model writes meeting summaries and titles and cleans slips and filler words out of dictation. Choose where it runs."))
                    .font(TType.body)
                    .foregroundStyle(Palette.inkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if split { separate } else { choices }
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Button {
                    withAnimation(Motion.quick) { split.toggle() }
                } label: {
                    Label(split ? L("Одна модель для диктовки и встреч", "One model for dictation and meetings")
                                : L("Настроить отдельно для диктовки и встреч", "Set dictation and meetings separately"),
                          systemImage: split ? "chevron.left" : "chevron.right")
                        .font(TType.callout)
                        .foregroundStyle(Palette.accent)
                }
                .buttonStyle(.plain)
                Label(L("Встречи с пометкой «Только на\u{00A0}этом Mac» обрабатывает только локальная модель.",
                        "“This Mac only” meetings are processed only by the on-device model."),
                      systemImage: "lock")
                    .font(TType.caption)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Варианты

    private var choices: some View {
        card {
            option(.local, title: localTitle, hint: localHint)
            Hairline()
            option(.claude, title: L("Claude/Codex по подписке", "Claude/Codex on your subscription"), hint: cloudHint)
            Hairline()
            option(.none, title: L("Пока без модели", "No model for now"),
                   hint: L("Текст вставляется как сказано. Модель можно выбрать позже в Настройках.",
                           "Text goes in as spoken. You can pick a model later in Settings."))
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .padding(.horizontal, DS.Space.m)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(Palette.edge))
    }

    private var localTitle: String {
        L("На этом Mac", "On this Mac") + (llm.map { " · " + ModelCatalog.size($0.size, russian: L10n.isRussian) } ?? "")
    }
    private var localHint: String {
        L("Ничего не уходит в сеть. Модель скачается, пока вы пробуете диктовку.",
          "Nothing leaves this Mac. The model downloads while you try a dictation.")
            + (MemoryProfile.lowGigabytes().map { gb in
                L(" Но на Mac с \(gb) ГБ ей тесно рядом с распознаванием: диктовка будет тормозить.",
                  " But with \(gb) GB of memory it crowds speech recognition and dictation slows down.") } ?? "")
    }
    private var cloudHint: String {
        L("Нужен Claude Code или Codex на\u{00A0}этом Mac. Тексты диктовок и расшифровки встреч уходят в Anthropic или OpenAI, звук — никогда.",
          "Needs Claude Code or Codex on this Mac. Dictated text and meeting transcripts go to Anthropic or OpenAI, never audio.")
            + (model.polishAvailable["claude"] == false
               ? L(" Сейчас ни того, ни другого нет: установите один, войдите и перезапустите Mostik.",
                   " Neither is installed now: install one, sign in and relaunch Mostik.") : "")
    }

    private func option(_ value: OnboardingModelChoice, title: String, hint: String) -> some View {
        let selected = choice == value
        return Button { choose(value) } label: {
            HStack(alignment: .center, spacing: DS.Space.s) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(selected ? Palette.accent : Palette.inkTertiary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(TType.bodyStrong).foregroundStyle(Palette.ink)
                    Text(hint).font(TType.callout).foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: DS.Space.s)
                if value == .local { localStatus }
            }
            .padding(.vertical, DS.Space.s)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Справа у «На этом Mac»: скачана, доля загрузки или ошибка.
    @ViewBuilder private var localStatus: some View {
        if let llm {
            if llm.installed {
                Text(L("Скачана", "Downloaded")).font(TType.callout).foregroundStyle(Palette.accent)
            } else if let p = models.progress[llm.key], p.total > 0 {
                Text(MeetingProgressText.percent(Double(p.done) / Double(p.total)))
                    .font(TType.figure(13, .medium)).foregroundStyle(Palette.inkSecondary)
            } else if models.queued(llm.key) {
                // Модели распознавания идут первыми, Gemma ждёт в очереди.
                Text(L("В очереди", "Queued")).font(TType.callout).foregroundStyle(Palette.inkSecondary)
            } else if models.downloading {
                Text(L("Скачивается", "Downloading")).font(TType.callout).foregroundStyle(Palette.inkSecondary)
            } else if models.error != nil, split || choice == .local {
                Text(L("Не скачалась", "Download failed")).font(TType.callout).foregroundStyle(Palette.doubt)
            }
        }
    }

    // MARK: Раздельно

    /// Вместо общего выбора, а не под ним: вместе они не помещались в окно. Куда уходит текст, сказано
    /// под переключателями — согласие на облако здесь даёт сам выбор «Claude/Codex».
    private var separate: some View {
        card {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                row(L("Диктовка", "Dictation")) {
                    Segmented(options: [(PolishBackend.off, L("Выкл", "Off")), (.mlx, L("На этом Mac", "On this Mac")), (.claude, "Claude/Codex")],
                              selection: Binding(get: { model.settings.polish.effectiveBackend }, set: { setDictation($0) }))
                }
                row(L("Встречи", "Meetings")) {
                    Segmented(options: [(PolishBackend.off, L("Выкл", "Off")), (.mlx, L("На этом Mac", "On this Mac")), (.claude, "Claude/Codex")],
                              selection: Binding(get: { model.settings.meetingEffectiveBackend }, set: { setMeetings($0) }))
                }
            }
            .padding(.vertical, DS.Space.s)
            Hairline()
            explanation(localTitle, localHint) { localStatus }
            Hairline()
            explanation("Claude/Codex", cloudHint) { EmptyView() }
        }
    }

    private func explanation<Status: View>(_ title: String, _ text: String, @ViewBuilder status: () -> Status) -> some View {
        HStack(alignment: .center, spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(TType.calloutStrong).foregroundStyle(Palette.ink)
                Text(text).font(TType.callout).foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.Space.s)
            status()
        }
        .padding(.vertical, DS.Space.s)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: DS.Space.s) {
            Text(title).font(TType.callout).foregroundStyle(Palette.ink).frame(width: 72, alignment: .leading)
            content()
        }
    }

    // MARK: Запись выбора

    private func choose(_ value: OnboardingModelChoice) {
        var s = model.settings
        s.meetingBackend = nil
        switch value {
        case .local:
            s.polish.backend = .mlx
            s.grantMeetingAI()  // сказано прямо: ничего не уходит с этого Mac
        case .claude:
            s.polish.backend = .claude
            s.polish.cloudConsent = true
            s.grantMeetingAI()  // под выбором сказано: текст и расшифровки уходят в Anthropic или OpenAI
        case .none, .custom:
            s.polish.backend = .off
        }
        model.onUpdateSettings(s)
        if value == .local { downloadIfNeeded() }
    }

    private func setDictation(_ backend: PolishBackend) {
        var s = model.settings
        let meetings = s.meetingEffectiveBackend
        s.polish.backend = backend
        if backend == .claude { s.polish.cloudConsent = true }
        s.meetingBackend = meetings == s.polish.effectiveBackend ? nil : meetings
        model.onUpdateSettings(s)
        if backend == .mlx { downloadIfNeeded() }
    }

    private func setMeetings(_ backend: PolishBackend) {
        var s = model.settings
        s.meetingBackend = backend == s.polish.effectiveBackend ? nil : backend
        if backend != .off { s.grantMeetingAI() }
        model.onUpdateSettings(s)
        if backend == .mlx { downloadIfNeeded() }
    }

    private func downloadIfNeeded() {
        guard let llm, !llm.installed, !models.scheduled(llm.key), models.progress[llm.key] == nil else { return }
        models.start([llm.key])  // очередь ставит её после моделей распознавания
    }
}

/// Что выбрано на шаге «Модель»; `custom` — диктовка и встречи на разных моделях.
enum OnboardingModelChoice: Equatable {
    case local, claude, none, custom

    init(_ s: MostikSettings) {
        guard s.meetingBackend == nil else { self = .custom; return }
        switch s.polish.effectiveBackend {
        case .mlx: self = .local
        case .claude: self = .claude
        case .off: self = .none
        }
    }
}
