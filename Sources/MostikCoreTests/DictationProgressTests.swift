import Foundation
import MostikCore

/// Полоса после отпускания клавиши едет сама по прогнозу и добегает до 100 % по готовности — DictationProgress.
func runDictationProgressTests() {
    typealias P = DictationProgress
    let t0 = Date(timeIntervalSinceReferenceDate: 0)
    func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
    func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    let run = P(at: t0, remaining: 10)
    equal(run.shown(at: t0), 0, "в начале пусто")
    equal(run.shown(at: at(-5)), 0, "часы назад — не отрицательная доля")
    check(near(run.shown(at: at(5)), P.onTime / 2), "до срока — равномерно")
    check(near(run.shown(at: at(10)), P.onTime), "к сроку — почти вся")

    // Каждые 0,1 с — заметно вперёд, без скачков; и после срока не встаёт и не доходит до конца.
    var previous = 0.0
    var smooth = true
    for tick in 1...600 {
        let now = run.shown(at: at(Double(tick) / 10))
        if now <= previous || now - previous > 0.01 || now >= 1 { smooth = false }
        previous = now
    }
    check(smooth, "движется всё время, без скачков, до 100 % сама не доходит")

    let slower = run.expecting(20, at: at(5))
    check(near(slower.shown(at: at(5)), run.shown(at: at(5))), "новый прогноз не двигает полосу")
    check(slower.shown(at: at(6)) > slower.shown(at: at(5)), "и назад она не идёт")
    check(slower.shown(at: at(6)) < run.shown(at: at(6)), "только медленнее")
    equal(run.expecting(nil, at: at(5)), run, "событие без прогноза скорость не меняет")

    let done = run.finished(at: at(3))
    check(near(done.shown(at: at(3)), run.shown(at: at(3))), "готово — добегает с того же места")
    equal(done.shown(at: at(3 + P.finishRun)), 1, "до полной полосы")
    check(P.finishRun < P.finishHold, "полную полосу успевают увидеть")
    equal(done.expecting(5, at: at(4)), done, "после готовности прогнозы не в счёт")

    check(P(at: t0, remaining: 0).shown(at: at(0.1)) < 0.5, "нулевой прогноз — проезд, а не прыжок")
    check(P(at: t0).shown(at: at(1)) > 0.1, "без прогноза тоже движется")
    equal(P(from: 7, at: t0).from, 1, "мусор на входе не ломает")

    equal(EngineCodec.decode(line: #"{"event":"progress","task":"dictation","session":"s","stage":"asr","done":0,"total":60,"eta_ms":1500}"#),
          .progress(task: "dictation", stage: "asr", done: 0, total: 60, session: "s", eta: 1.5), "прогноз из события движка")
}
