import SwiftUI

/// Список действий, который открывает любая кнопка. Не системное меню: на macOS 27.3 системные меню в окне
/// Mostik не открывались (сначала языки, потом «…»).
/// Внутри — `MoreItem`, `MoreSection`, `MoreFact` и `Divider()`; вид кнопки — `label` и `.buttonStyle` снаружи.
struct ActionList<Content: View, Face: View>: View {
    /// Подсказка и имя для VoiceOver.
    let help: String
    @ViewBuilder var content: Content
    @ViewBuilder var label: (_ open: Bool) -> Face
    @State private var shown = false
    @Environment(\.mostikSnapshot) private var snapshot

    var body: some View {
        Button { shown.toggle() } label: { label(shown) }
            .help(help)
            .accessibilityLabel(help)
            .popover(isPresented: Binding(get: { shown && !snapshot }, set: { shown = $0 }), arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) { content }
                    .padding(6)
                    .frame(minWidth: 220, alignment: .leading)
                    .fixedSize()
                    .quietFocusWhenOpenedByMouse()
                    .environment(\.pickMoreItem) { action in
                        shown = false
                        // Сначала закрыть список: вопрос «Удалить?» и другие окна поверх него не открываются.
                        // `onDisappear` у содержимого поповера не приходит, поэтому следующим шагом цикла.
                        DispatchQueue.main.async { action() }
                    }
            }
    }
}

/// «…»: зона нажатия 28×28 (у `Menu` со значком щелчок ловили только 24×15).
struct MoreMenu<Content: View>: View {
    let help: String
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        ActionList(help: help) { content } label: { open in
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(hovering || open ? Palette.ink : Palette.inkSecondary)
                .frame(width: DS.hit, height: DS.hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct PickMoreItemKey: EnvironmentKey {
    static let defaultValue: (@escaping () -> Void) -> Void = { $0() }
}

private extension EnvironmentValues {
    /// Закрыть список «…» и выполнить выбранное.
    var pickMoreItem: (@escaping () -> Void) -> Void {
        get { self[PickMoreItemKey.self] }
        set { self[PickMoreItemKey.self] = newValue }
    }
}

/// Действие в списке: значок и подпись на всю ширину строки. `checked` — для выбора: галочка справа.
struct MoreItem: View {
    let title: String
    let symbol: String?
    var checked = false
    var destructive = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.pickMoreItem) private var pick
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, _ symbol: String? = nil, checked: Bool = false, destructive: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.checked = checked
        self.destructive = destructive
        self.action = action
    }

    var body: some View {
        Button { pick(action) } label: {
            HStack(spacing: DS.Space.xs) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 18)
                        .accessibilityHidden(true)
                }
                Text(title).font(TType.body).lineLimit(1)
                Spacer(minLength: 0)
                if checked {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(destructive ? Palette.record : Palette.ink)
            .padding(.horizontal, DS.Space.xs)
            .frame(maxWidth: .infinity, minHeight: DS.hit, alignment: .leading)
            .background(hovering && enabled ? Palette.edge : .clear,
                        in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

/// Подзаголовок внутри списка «…».
struct MoreSection: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(TType.captionStrong).foregroundStyle(Palette.inkSecondary)
            .padding(.horizontal, DS.Space.xs)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Строка сведений в списке «…»: не нажимается.
struct MoreFact: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(TType.callout).foregroundStyle(Palette.inkSecondary)
            .padding(.horizontal, DS.Space.xs)
            .padding(.vertical, 1)
    }
}
