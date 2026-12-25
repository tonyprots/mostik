import Foundation
import MostikCore

/// Время нажатия и двойное нажатие, когда главный поток отвечает с задержкой.
func runPressTimeTests() {
    equal(PressTime.resolve(event: 10, now: 10.3), 10, "время — самого нажатия, а не обработки")
    equal(PressTime.resolve(event: 0, now: 5), 5, "без метки — сейчас")
    equal(PressTime.resolve(event: 6, now: 5), 5, "метка из будущего не годится")

    final class Counter: @unchecked Sendable { var n = 0 }
    let counter = Counter()
    var m = DictationMachine(makeSessionID: { counter.n += 1; return "p\(counter.n)" })
    // Нажатия в 0; 0,08; 0,2; 0,28, но поток был занят: обработка в 0; 0,333; 0,343; 0,344.
    let taps: [(pressed: Double, handled: Double)] = [(100, 100), (100.08, 100.333), (100.2, 100.343), (100.28, 100.344)]
    let at = taps.map { PressTime.resolve(event: $0.pressed, now: $0.handled) }
    equal(m.handle(.holdBegan(at: at[0])), [.startRecording(session: "p1")])
    equal(m.handle(.holdEnded(at: at[1])), [.discardRecording(session: "p1")], "первый тап короткий, хотя обработан поздно")
    equal(m.handle(.holdBegan(at: at[2])), [.startRecording(session: "p2")], "второй тап не пропадает")
    equal(m.handle(.holdEnded(at: at[3])), [])
    check(m.isHandsFree, "двойное нажатие включило запись без рук")
    equal(m.droppedPresses, 0, "пропавших нажатий нет")
}
