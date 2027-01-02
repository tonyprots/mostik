import SwiftUI

/// Одна строка списка действий.
struct PopoverAction: Identifiable {
    let id: String
    let title: String
    var hint: String? = nil
    let symbol: String
    let run: () -> Void
}

/// Список действий в окошке вместо системного меню: системное у части пользователей macOS 27 не открывается,
/// а ещё в нём нет места для пояснения под названием.
struct PopoverActionList: View {
    let items: [PopoverAction]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(items) { item in
                Button(action: item.run) {
                    HStack(spacing: DS.Space.s) {
                        Image(systemName: item.symbol.isEmpty ? "circle" : item.symbol)
                            .opacity(item.symbol.isEmpty ? 0 : 1)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.inkSecondary)
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title).font(TType.body).foregroundStyle(Palette.ink)
                            if let hint = item.hint {
                                Text(hint).font(TType.caption).foregroundStyle(Palette.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                }
                .buttonStyle(RowButtonStyle())
            }
        }
        .padding(6)
        .quietFocusWhenOpenedByMouse()
    }
}

/// Кнопка со списком в окошке: замена системному `Menu` и `Picker(.menu)`. Длинный список прокручивается.
struct PopoverMenu<Label: View>: View {
    let items: [PopoverAction]
    var width: CGFloat = 240
    @ViewBuilder var label: Label
    @State private var open = false

    private static var visibleRows: Int { 9 }

    var body: some View {
        Button { open = true } label: { label.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .fixedSize()
            .popover(isPresented: $open, arrowEdge: .bottom) {
                Group {
                    if items.count > Self.visibleRows {
                        ScrollView { list }.frame(height: CGFloat(Self.visibleRows) * 34 + 16)
                    } else {
                        list
                    }
                }
                .frame(width: width)
            }
    }

    private var list: some View {
        PopoverActionList(items: items.map { item in
            PopoverAction(id: item.id, title: item.title, hint: item.hint, symbol: item.symbol) {
                open = false
                DispatchQueue.main.async(execute: item.run)  // сначала закрыть окошко, потом менять настройку
            }
        })
    }
}
