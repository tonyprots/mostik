import Foundation
import MostikCore

/// Первый запуск: с какого шага открыть окно и на каком языке macOS объясняет запросы доступа.
func runOnboardingStartTests() {
    func start(_ mic: Bool, _ ax: Bool, _ paste: Bool, _ relaunched: Bool) -> OnboardingStart {
        OnboardingStart(microphone: mic, accessibility: ax, postEvents: paste, relaunchedForAccess: relaunched)
    }
    equal(start(false, false, false, false).step, 0, "без микрофона — первый шаг")
    equal(start(true, false, false, false).step, 1, "без доступа — второй")
    equal(start(true, true, false, false).step, 1, "вставки ещё нет — второй")
    equal(start(true, true, true, false).step, 2, "всё выдано раньше — сразу встречи")
    let returned = start(true, true, true, true)
    check(returned.step == 1 && returned.accessJustGranted, "после перезапуска — тот же шаг, «Доступ получен»")
    check(!start(true, true, false, true).accessJustGranted, "вставка не включилась — не обещаем")
    let noMic = start(false, true, true, true)
    check(noMic.step == 0 && !noMic.accessJustGranted, "микрофон важнее: сначала он")

    let resources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources")
    func strings(_ path: String) -> [String: String] {
        guard let data = try? Data(contentsOf: resources.appendingPathComponent(path)),
              let all = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [:] }
        return all.compactMapValues { $0 as? String }
    }
    let plist = strings("Info.plist")
    let base = plist.filter { $0.key.hasSuffix("UsageDescription") }
    let en = strings("en.lproj/InfoPlist.strings")
    check(!base.isEmpty, "в Info.plist есть пояснения к запросам")
    equal(strings("ru.lproj/InfoPlist.strings"), base, "русские пояснения те же, что в Info.plist")
    equal(Set(en.keys), Set(base.keys), "у каждого пояснения есть английское")
    check(en.values.allSatisfy { $0.range(of: "[А-Яа-яЁё]", options: .regularExpression) == nil }, "английские — без русского")
    equal(plist["CFBundleDevelopmentRegion"], "en", "другой язык системы — английские пояснения, как и интерфейс")
}
