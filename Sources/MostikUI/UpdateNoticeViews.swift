import MostikCore
import SwiftUI

/// Слова о новой версии: одни и те же в меню, в главном окне и в подвале Настроек.
enum UpdateCopy {
    static func title(_ notice: UpdateNotice) -> String {
        switch notice {
        case .none: ""
        case let .downloading(v): L("Скачивается Mostik \(v)…", "Downloading Mostik \(v)…")
        case let .ready(v), let .available(v), let .manual(v): L("Вышла новая версия Mostik \(v)", "Mostik \(v) is available")
        case let .afterWork(v): L("Mostik обновится до \(v), когда закончит работу", "Mostik will update to \(v) when it’s done")
        case .installing: L("Mostik обновляется…", "Updating Mostik…")
        }
    }

    static func detail(_ notice: UpdateNotice) -> String? {
        switch notice {
        case .ready:
            L("Новые функции и исправления. Перезапуск займёт несколько секунд.",
              "New features and fixes. Restarting takes a few seconds.")
        case .available:
            L("Новые функции и исправления.", "New features and fixes.")
        case .afterWork:
            L("Запись и расшифровка не прервутся.", "Recording and transcription won’t be interrupted.")
        case .manual:
            L("Эту версию нужно поставить вручную.", "This version has to be installed by hand.")
        case .none, .downloading, .installing:
            nil
        }
    }

    /// Меню узкое: рядом с кнопкой помещаются две короткие строки.
    static func menuTitle(_ notice: UpdateNotice) -> String {
        switch notice {
        case let .ready(v), let .available(v), let .manual(v): L("Новая версия \(v)", "New version \(v)")
        case .none, .downloading, .afterWork, .installing: title(notice)
        }
    }

    static func menuDetail(_ notice: UpdateNotice) -> String? {
        switch notice {
        case .ready, .available: L("Новые функции и исправления", "New features and fixes")
        case .manual: L("Ставится вручную", "Installs by hand")
        case .none, .downloading, .afterWork, .installing: nil
        }
    }

    /// nil — нажимать нечего.
    static func button(_ notice: UpdateNotice) -> String? {
        switch notice {
        case .ready: L("Обновить", "Update")
        case .available: L("Обновить…", "Update…")
        case .manual: L("Как установить…", "How to install…")
        case .none, .downloading, .afterWork, .installing: nil
        }
    }
}

/// Строка меню на месте «Проверить обновления…», когда о новой версии уже известно.
struct UpdateMenuRow: View {
    let notice: UpdateNotice
    let action: () -> Void

    var body: some View {
        if let button = UpdateCopy.button(notice) {
            Button(action: action) {
                HStack(spacing: DS.Space.xs) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(UpdateCopy.menuTitle(notice)).font(TType.body).foregroundStyle(Palette.ink)
                        if let detail = UpdateCopy.menuDetail(notice) {
                            Text(detail).font(TType.caption).foregroundStyle(Palette.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: DS.Space.xs)
                    Text(button).font(TType.bodyStrong).foregroundStyle(Palette.accent).fixedSize()
                }
                .multilineTextAlignment(.leading)
                .padding(.horizontal, DS.Space.xs)
                .padding(.vertical, 6)
            }
            .buttonStyle(RowButtonStyle(radius: DS.Radius.control))
        } else {
            Text(UpdateCopy.title(notice))
                .font(TType.body).foregroundStyle(Palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: DS.hit, alignment: .leading)
                .padding(.horizontal, DS.Space.xs)
        }
    }
}

/// Плашка под вкладками главного окна. Пока версия скачивается, окно о ней молчит.
struct UpdateBanner: View {
    let notice: UpdateNotice
    let action: () -> Void

    var body: some View {
        if visible {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "arrow.down.circle")
                    .foregroundStyle(Palette.accent)
                    .accessibilityHidden(true)
                Text(UpdateCopy.title(notice)).font(TType.bodyStrong).foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let detail = UpdateCopy.detail(notice) {
                    Text(detail).font(TType.callout).foregroundStyle(Palette.inkSecondary).lineLimit(1)
                }
                Spacer(minLength: DS.Space.xs)
                if let button = UpdateCopy.button(notice) {
                    Button(button, action: action).buttonStyle(.mostik(.primary, compact: true)).fixedSize()
                }
            }
            .padding(.horizontal, DS.Space.m)
            .padding(.vertical, DS.Space.xs)
            .background(Palette.accentSoft)
            Hairline()
        }
    }

    private var visible: Bool {
        switch notice {
        case .ready, .available, .manual, .afterWork, .installing: true
        case .none, .downloading: false
        }
    }
}
