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

    var p = W.Progress(at: 100)
    equal(p.tick(at: 100.2), nil)
    equal(p.tick(at: 100.8), .starting)
    equal(p.tick(at: 101), nil, "одну ступень не повторяем")
    equal(p.tick(at: 104.1), .restarting)
    equal(p.tick(at: 109.1), .lost)

    var busy = W.Progress(at: 0)
    equal(busy.tick(at: 12), .restarting, "опрос проспал срок — перезапуск всё равно был")
    equal(busy.tick(at: 13), nil, "новому рекордеру — полный срок")
    equal(busy.tick(at: 17.1), .lost)

    var paused = W.Progress(at: 0)
    equal(paused.tick(at: 0.4), nil)
    equal(paused.tick(at: 20, paused: true), nil, "на паузе молчим")
    equal(paused.tick(at: 20.1), nil, "и паузу не засчитываем")
    equal(paused.tick(at: 20.4), .starting)
}
