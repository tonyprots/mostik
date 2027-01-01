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
                        Image(systemName: item.symbol)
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
    }
}
