import AppKit
import SwiftUI

extension View {
    /// Окошко, открытое мышью, показывается без обведённой строки. Когда в macOS включено управление
    /// с клавиатуры, система сама ставит фокус на первую кнопку и рисует вокруг неё рамку.
    /// Сам фокус не трогаем: снятый, он по Tab уходил в главное окно. Прячем только рамку — до первой
    /// клавиши; открыли с клавиатуры — рамка видна сразу.
    func quietFocusWhenOpenedByMouse() -> some View { modifier(QuietFocus()) }
}

private struct QuietFocus: ViewModifier {
    @State private var quiet: Bool

    init() { _quiet = State(initialValue: !KeyWatch.openedByKeyboard) }

    func body(content: Content) -> some View {
        content
            .focusEffectDisabled(quiet)
            .background(KeyWatch(quiet: $quiet))
    }
}

/// Пока рамка спрятана, первая клавиша навигации только показывает её: иначе пробел нажал бы пункт,
/// про который не видно, что он выбран.
private struct KeyWatch: NSViewRepresentable {
    @Binding var quiet: Bool

    static var openedByKeyboard: Bool {
        switch NSApp?.currentEvent?.type {
        case .keyDown, .keyUp: true
        default: false
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.setQuiet = { quiet = $0 }
        if !quiet { view.reveal() }
    }

    final class Probe: NSView {
        var setQuiet: ((Bool) -> Void)?
        private var monitor: Any?
        private var revealing = false
        /// Tab, Return, Enter, пробел и стрелки.
        private static let navigation: Set<UInt16> = [48, 36, 76, 49, 123, 124, 125, 126]

        // Окошко может открываться с тем же содержимым: решаем заново при каждом показе.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            let quiet = !KeyWatch.openedByKeyboard
            DispatchQueue.main.async { [weak self] in self?.setQuiet?(quiet) }
            guard quiet else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window else { return event }
                // Закрытое окошко своё содержимое не отпускает — наблюдателя снимаем сами.
                guard window.isVisible else { self.stop(); return event }
                // На macOS 27 клавиши окошка приходят от главного окна, на 26 — от него самого.
                guard window.isKeyWindow, event.window === window || event.window === window.parent,
                      Self.navigation.contains(event.keyCode) else { return event }
                self.stop()
                self.revealing = true
                self.setQuiet?(false)
                return nil
            }
        }

        /// Рамка рисуется, когда фокус приходит: после разрешения рамок возвращаем его на ту же строку.
        func reveal() {
            guard revealing else { return }
            revealing = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                guard let window = self?.window, window.isVisible, let row = window.firstResponder, row !== window else { return }
                window.makeFirstResponder(nil)
                window.makeFirstResponder(row)
            }
        }

        private func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
