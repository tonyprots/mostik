import Foundation
import MostikCore

/// Зависший запуск микрофона: подсказка, перезапуск, честный отказ.
func runMicStartWatchTests() {
    typealias W = MicStartWatch
    equal(W.stage(after: 0.2), .quiet, "обычный запуск — без подсказки")
    equal(W.stage(after: 0.6), .starting)
    equal(W.stage(after: 2), .starting, "Bluetooth до 2 с не перезапускаем")
    equal(W.stage(after: 4), .restarting)
    equal(W.stage(after: 8.9), .restarting)
    equal(W.stage(after: 48), .lost)
    check(W.failsStop(heard: false, after: 32), "звука не было — отказ сразу")
    check(!W.failsStop(heard: true, after: 32), "звук был — распознаём")
    check(!W.failsStop(heard: false, after: 0.4), "короткое удержание идёт обычным путём")
}
