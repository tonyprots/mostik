import Foundation
import MostikCore

/// Реестр селекторов ВКС (VKS-3), выбор окна для наблюдателя и канарейка в манифесте.
func runCallSelectorsTests() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let resource = root.appendingPathComponent("Resources/call-selectors.json")

    // MARK: файл бандла и встроенная копия
    do {
        guard case .success(let file) = CallSelectors.load(resource, origin: .bundle) else {
            check(false, "Resources/call-selectors.json не прошёл проверку: \(CallSelectors.load(resource))"); return
        }
        let builtIn = CallSelectors.builtIn
        equal(file.version, builtIn.version, "встроенная копия той же версии, что файл")
        equal(file.clients, builtIn.clients, "встроенная копия совпадает с Resources/call-selectors.json — правятся вместе")
        equal(builtIn.origin, .builtIn)
        equal(file.origin, .bundle)
        // В тестах бандла нет — работает встроенная копия, и замечаний к файлу нет.
        equal(CallSelectors.current.origin, .builtIn, "без файла в бандле — встроенная копия")
        equal(CallSelectors.bundleProblems, [])
        // Каждое поле, которое читает код, непустое.
        for key in CallSelectors.keys { check(!builtIn.values(key).isEmpty, "\(key) пуст") }
        equal(builtIn.locales(.zoom), ["en", "ru"])
        equal(builtIn.locales(.meet), ["en", "ru"])
        equal(builtIn.locales(.teams), ["en"], "у Teams из языковых строк — только гость; пустой ru не считается")
        equal(builtIn.locales(.telemostWeb), [])
        // Пустые слоты русского интерфейса оставлены пустыми, а не придуманы.
        equal(builtIn.clients[.zoom]?.locales["ru"]?.fields["captions_container"], [], "русский контейнер субтитров Zoom не снят")
        equal(builtIn.clients[.meet]?.locales["ru"]?.fields["captions_container"], [], "русская группа субтитров Meet не снята")
        equal(builtIn.clients[.teams]?.locales["ru"]?.status, .empty)
        equal(builtIn.clients[.slack]?.locales["ru"]?.status, .empty)
        equal(builtIn.clients[.zoom]?.locales["ru"]?.status, .unverified, "русские маркеры Zoom — догадка")
        // Файл едет в бандле: без него приложение молча жило бы на встроенной копии.
        let bundleScript = (try? String(contentsOf: root.appendingPathComponent("scripts/bundle.sh"), encoding: .utf8)) ?? ""
        check(bundleScript.contains("cp \"$ROOT/Resources/call-selectors.json\" \"$APP/Contents/Resources/call-selectors.json\""),
              "bundle.sh кладёт call-selectors.json в Contents/Resources")
    }

    // MARK: значения перенесены из кода один в один (порядок тоже: от него зависит разбор)
    do {
        let r = CallSelectors.builtIn
        equal(r.values(CallSelectors.zoomCaptionsContainer), ["Closed caption subtitles"])
        equal(r.values(CallSelectors.zoomMuteMe), ["mute my audio", "mute", "выключить звук", "выключить микрофон"])
        equal(r.values(CallSelectors.zoomUnmuteMe), ["unmute my audio", "unmute", "включить звук", "включить микрофон"])
        equal(r.values(CallSelectors.zoomActive), ["active speaker", "активный докладчик", "активный оратор", "говорит"])
        equal(r.values(CallSelectors.zoomAudio), [
            "computer audio", "no audio connected", "phone audio", "device audio", "telephone", "call me",
            "звук компьютера", "звук не подключен", "звук не подключён", "звук телефона", "звук устройства", "телефон",
        ])
        equal(r.values(CallSelectors.zoomMuted), ["muted", "выключен", "выкл"])
        equal(r.values(CallSelectors.zoomUnmuted), ["unmuted", "включен", "включён", "вкл"])
        equal(r.values(CallSelectors.zoomSelf), ["(me)", "(я)"])
        equal(r.values(CallSelectors.zoomRole), ["(host)", "(co-host)", "(guest)", "(организатор)", "(соорганизатор)", "(гость)"])
        equal(r.values(CallSelectors.meetTile), ["oZRSLe"])
        equal(r.values(CallSelectors.meetNameSlot), ["XEazBc", "adnwBd"])
        equal(r.values(CallSelectors.meetSignal), ["DYfzY", "cYKTje"])
        equal(r.values(CallSelectors.meetSpeaking), ["Oaajhc", "HX2H7", "wEsLMd", "OgVli"])
        equal(r.values(CallSelectors.meetSelf), ["(you)", "(вы)"])
        equal(r.values(CallSelectors.meetPeopleList), ["participants", "участники"])
        equal(r.values(CallSelectors.meetCaptionsContainer), ["Captions"])
        equal(r.values(CallSelectors.telemostSpeakingPrefix), ["rootStroke"])
        equal(r.values(CallSelectors.teamsCaptions), ["fui-ChatMessageCompact__body"])
        equal(r.values(CallSelectors.teamsSpeaking), ["vdi-frame-occlusion"])
        equal(r.values(CallSelectors.slackCaptions), ["p-huddle_closed_caption_event__wrapper"])
        // Разбор по-прежнему понимает обе половины.
        equal(ZoomSpeakers.tile(from: "Анна, звук компьютера выключен, активный докладчик"),
              ZoomSpeakers.Tile(name: "Анна", active: true, isSelf: false, unmuted: false))
        equal(ZoomSpeakers.tile(from: "Ann (Me), Computer audio unmuted"),
              ZoomSpeakers.Tile(name: "Ann", active: false, isSelf: true, unmuted: true))
    }

    // MARK: проверка файла
    func registry(_ edit: (inout [String: Any]) -> Void) -> Result<CallSelectors, CallSelectors.Problems> {
        guard let data = try? Data(contentsOf: resource),
              var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(.init(messages: ["no resource"]))
        }
        edit(&json)
        return CallSelectors.decode(try! JSONSerialization.data(withJSONObject: json), origin: .file)
    }
    func problems(_ result: Result<CallSelectors, CallSelectors.Problems>) -> [String] {
        if case .failure(let p) = result { return p.messages }
        return []
    }
    func client(_ json: inout [String: Any], _ name: String, _ edit: (inout [String: Any]) -> Void) {
        var clients = json["clients"] as! [String: Any]
        var entry = clients[name] as! [String: Any]
        edit(&entry)
        clients[name] = entry
        json["clients"] = clients
    }
    func locale(_ json: inout [String: Any], _ name: String, _ language: String, _ edit: (inout [String: Any]) -> Void) {
        client(&json, name) { entry in
            var locales = entry["locales"] as! [String: Any]
            var value = locales[language] as? [String: Any] ?? [:]
            edit(&value)
            locales[language] = value
            entry["locales"] = locales
        }
    }
    do {
        check(problems(registry { _ in }).isEmpty, "файл без правок проходит")
        check(problems(registry { $0["schema_version"] = 2 }).first?.contains("unsupported") == true, "чужая схема")
        check(!problems(registry { $0["schema_version"] = true }).isEmpty, "true — не номер схемы")
        check(!problems(registry { $0.removeValue(forKey: "version") }).isEmpty, "без версии данных")
        check(!problems(registry { $0["clients"] = [] }).isEmpty, "clients — не объект")
        check(problems(registry { json in client(&json, "teams") { $0["selectors"] = ["captions_klass": ["x"]] } })
            .contains { $0.contains("teams.selectors.captions_klass: unknown field") }, "опечатка в поле — ошибка")
        check(problems(registry { json in client(&json, "teams") { $0["selectors"] = [String: Any]() } })
            .contains("teams.captions_class: no values"), "поле без значений — ошибка")
        check(problems(registry { json in locale(&json, "zoom", "en") { $0["fields"] = ["active": ["Active Speaker"]] } })
            .contains { $0.contains("must be lowercase") }, "маркер сравнивается в нижнем регистре")
        check(problems(registry { json in locale(&json, "zoom", "en") { $0["fields"] = ["active": [" active speaker"]] } })
            .contains { $0.contains("padded") }, "пробелы по краям")
        check(problems(registry { json in locale(&json, "zoom", "en") { $0["fields"] = ["active": [1]] } })
            .contains { $0.contains("not a list of strings") }, "не строки")
        check(problems(registry { json in locale(&json, "teams", "ru") { $0["fields"] = ["captions_class": ["x"]] } })
            .contains { $0.contains("status empty, but fields have values") }, "пустой статус с данными")
        check(problems(registry { json in locale(&json, "zoom", "de") { $0["status"] = "verified" } })
            .contains { $0.contains("zoom.locales.de: no values") }, "язык без данных — только status empty")
        check(problems(registry { json in locale(&json, "zoom", "de") { $0["status"] = "maybe" } })
            .contains { $0.contains("zoom.locales.de.status") }, "неизвестный статус")
        check(problems(registry { json in locale(&json, "zoom", "DE") { $0["status"] = "empty" } })
            .contains { $0.contains("bad language code") }, "код языка")
        // Новый клиент, которого код ещё не читает, старой версии не мешает.
        check(problems(registry { json in
            var clients = json["clients"] as! [String: Any]
            clients["ktalk"] = ["selectors": ["tile": ["x"]], "locales": [:]]
            json["clients"] = clients
        }).isEmpty, "неизвестный клиент пропускается")
        check(!problems(CallSelectors.decode(Data("[]".utf8), origin: .file)).isEmpty, "не объект")
        // Набор «все классы сразу» живёт только в selectors: по языкам он дописывался бы и не совпадал.
        check(problems(registry { json in locale(&json, "meet", "en") { entry in
            var fields = entry["fields"] as! [String: Any]
            fields["name_slot_classes"] = ["XEazBc"]
            entry["fields"] = fields
        } }).contains { $0.contains("meet.locales.en.fields.name_slot_classes: all-of field") }, "all-of поле в языке — ошибка")
        check(CallSelectors.meetNameSlot.allOf && !CallSelectors.meetTile.allOf, "семантика полей Meet")
        // Новый язык дополняет значения после английского, порядок языков — en, затем по алфавиту.
        if case .success(let r) = registry({ json in
            locale(&json, "zoom", "de") { $0["status"] = "unverified"; $0["fields"] = ["active": ["aktiver sprecher"]] }
        }) {
            equal(r.values(CallSelectors.zoomActive), ["active speaker", "aktiver sprecher", "активный докладчик", "активный оратор", "говорит"])
            equal(r.locales(.zoom), ["de", "en", "ru"])
        } else {
            check(false, "файл с немецким языком должен проходить")
        }
        // Битый файл в бандле — встроенная копия и замечание.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-selectors-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let broken = dir.appendingPathComponent("call-selectors.json")
        try? Data("{\"schema_version\": 1}".utf8).write(to: broken)
        check(!problems(CallSelectors.load(broken)).isEmpty, "битый файл не принимается")
        if case .failure(let p) = CallSelectors.load(dir.appendingPathComponent("missing.json")) {
            check(p.messages.first?.hasPrefix("unreadable") == true)
        } else {
            check(false, "нет файла — ошибка")
        }
    }

    // bundle.sh проверяет файл скриптом (scripts/call-selectors-sync.py): он должен отвергать то же, что decode.
    do {
        let script = root.appendingPathComponent("scripts/call-selectors-sync.py")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-selectors-py-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func pythonAccepts(_ json: [String: Any]) -> Bool? {
            let file = dir.appendingPathComponent("\(UUID().uuidString).json")
            guard (try? JSONSerialization.data(withJSONObject: json).write(to: file)) != nil else { return nil }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["python3", "-I", script.path, "--validate", file.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            process.waitUntilExit()
            return process.terminationStatus == 0
        }
        let base = (try? JSONSerialization.jsonObject(with: Data(contentsOf: resource))) as? [String: Any] ?? [:]
        let edits: [(String, (inout [String: Any]) -> Void)] = [
            ("без правок", { _ in }),
            ("маркер с заглавными", { json in locale(&json, "zoom", "en") { $0["fields"] = ["active": ["Active Speaker"]] } }),
            ("опечатка в поле", { json in client(&json, "teams") { $0["selectors"] = ["captions_klass": ["x"]] } }),
            ("поле без значений", { json in client(&json, "teams") { $0["selectors"] = [String: Any]() } }),
            ("пробелы по краям", { json in locale(&json, "zoom", "en") { $0["fields"] = ["active": [" active speaker"]] } }),
            ("пустой статус с данными", { json in locale(&json, "teams", "ru") { $0["fields"] = ["captions_class": ["x"]] } }),
            ("язык без данных", { json in locale(&json, "zoom", "de") { $0["status"] = "verified" } }),
            ("код языка", { json in locale(&json, "zoom", "DE") { $0["status"] = "empty" } }),
            ("чужая схема", { $0["schema_version"] = 2 }),
            ("all-of в языке", { json in locale(&json, "meet", "en") { entry in
                var fields = entry["fields"] as! [String: Any]
                fields["name_slot_classes"] = ["XEazBc"]
                entry["fields"] = fields
            } }),
            ("неизвестный клиент", { json in
                var clients = json["clients"] as! [String: Any]
                clients["ktalk"] = ["selectors": ["tile": ["x"]]]
                json["clients"] = clients
            }),
        ]
        for (name, edit) in edits {
            var json = base
            edit(&json)
            let swift = (try? JSONSerialization.data(withJSONObject: json)).map { data -> Bool in
                if case .success = CallSelectors.decode(data, origin: .file) { return true }
                return false
            }
            equal(pythonAccepts(json), swift, "скрипт bundle.sh и decode согласны: \(name)")
        }
    }

    runCallObservationTests()
    runCallCanaryTests()
    runCallReviewFixTests()
}

private func runCallObservationTests() {
    typealias C = CallObservation.Candidate
    let telegram = C(bundleID: "ru.keepcoder.Telegram", family: "ru.keepcoder.Telegram", kind: .known, input: true, output: true)
    let chrome = C(bundleID: "com.google.Chrome.helper", family: "com.google.Chrome", kind: .browser, input: true, output: false)
    let chromeOut = C(bundleID: "com.google.Chrome.helper.renderer", family: "com.google.Chrome", kind: .browser, input: false, output: true)
    let zoomOut = C(bundleID: "us.zoom.xos", family: "us.zoom.", kind: .known, input: false, output: true)
    let zoomMic = C(bundleID: "us.zoom.xos", family: "us.zoom.", kind: .known, input: true, output: true)
    let discordOut = C(bundleID: "com.hnc.Discord", family: "com.hnc.Discord", kind: .known, input: false, output: true)

    // Telegram держит микрофон рядом с Meet: Telegram первый (его выбрал детектор), Meet — следом,
    // и наблюдатель, не умеющий читать Telegram, берёт Meet. Раньше цель была только Telegram.
    do {
        var order = CallObservation.Order()
        equal(order.rank([telegram, chrome], detected: nil, at: 0), ["ru.keepcoder.Telegram", "com.google.Chrome.helper"])
        // Детектор назвал вкладку — она первой, даже если микрофон у обоих.
        equal(order.rank([telegram, chrome], detected: "com.google.Chrome.helper", at: 2),
              ["com.google.Chrome.helper", "ru.keepcoder.Telegram"])
    }
    // Вебинар: Zoom только выводит звук. Не сразу (звук уведомления), а через listenHold.
    do {
        var order = CallObservation.Order()
        equal(order.rank([zoomOut], detected: nil, at: 0), [])
        equal(order.rank([zoomOut], detected: nil, at: 4), [])
        equal(order.rank([zoomOut], detected: nil, at: CallObservation.listenHold), ["us.zoom.xos"])
        // Звук пропал — счёт сначала.
        equal(order.rank([], detected: nil, at: 10), [])
        equal(order.rank([zoomOut], detected: nil, at: 12), [])
    }
    // Простаивающий Zoom со звуком уведомления не перетягивает цель с Meet: звонок — вкладка с микрофоном.
    do {
        var order = CallObservation.Order()
        _ = order.rank([zoomOut, chrome], detected: nil, at: 0)
        equal(order.rank([zoomOut, chrome], detected: nil, at: 20), ["com.google.Chrome.helper", "us.zoom.xos"],
              "вкладка с микрофоном — звонок детектора, Zoom-слушатель после неё")
    }
    // Zoom и Meet с микрофоном — как раньше: известный клиент первым.
    do {
        var order = CallObservation.Order()
        equal(order.rank([chrome, zoomMic], detected: nil, at: 0), ["us.zoom.xos", "com.google.Chrome.helper"])
    }
    // Микрофон — только при равенстве: два известных клиента, детектор указал на третье приложение.
    do {
        var order = CallObservation.Order()
        _ = order.rank([discordOut, zoomMic], detected: "ru.example.talk", at: 0)
        equal(order.rank([discordOut, zoomMic], detected: "ru.example.talk", at: 9), ["us.zoom.xos", "com.hnc.Discord"])
    }
    // Хелперы одного браузера — один кандидат, представитель — процесс с микрофоном.
    do {
        var order = CallObservation.Order()
        equal(order.rank([chromeOut, chrome], detected: nil, at: 0), ["com.google.Chrome.helper"])
        // Вкладка-слушатель (вебинар в Meet без микрофона) — после выдержки.
        var listen = CallObservation.Order()
        equal(listen.rank([chromeOut], detected: nil, at: 0), [])
        equal(listen.rank([chromeOut], detected: nil, at: 9), ["com.google.Chrome.helper.renderer"])
    }
    // Без звука никого нет.
    do {
        var order = CallObservation.Order()
        equal(order.rank([C(bundleID: "us.zoom.xos", family: "us.zoom.", kind: .known, input: false, output: false)],
                         detected: "us.zoom.xos", at: 0), [])
        equal(CallObservation.detected([zoomOut, chrome, telegram]), "ru.keepcoder.Telegram")
        equal(CallObservation.detected([zoomOut, chrome]), "com.google.Chrome.helper")
        equal(CallObservation.detected([zoomOut]), nil)
    }
}

private func runCallCanaryTests() {
    var canary = CallCanary(selectors: .builtIn)
    canary.attach(source: "zoom", bundleID: "us.zoom.xos", version: "6.4.0 (100)")
    for at in [1.0, 1.25, 1.5] { canary.snapshot(source: "zoom", tiles: at == 1.5 ? 0 : 3, active: at == 1.25, captions: false, at: at) }
    canary.captionEvents(source: "zoom", count: 0)
    canary.snapshot(source: "teams", tiles: 0, active: false, captions: true, at: 4)
    canary.captionEvents(source: "teams", count: 2)
    canary.snapshot(source: "telemost-desktop", tiles: 1, active: false, captions: false, at: 5)
    let value = canary.manifestValue
    let selectors = value["selectors"] as? [String: Any]
    equal(selectors?["version"] as? String, CallSelectors.builtIn.version)
    equal(selectors?["origin"] as? String, "built_in")
    equal(selectors?["schema_version"] as? Int, CallSelectors.schemaVersion)
    let clients = value["clients"] as? [String: [String: Any]] ?? [:]
    equal(Set(clients.keys), ["zoom", "teams", "telemost-desktop"])
    let zoom = clients["zoom"] ?? [:]
    equal(zoom["bundle_id"] as? String, "us.zoom.xos")
    equal(zoom["version"] as? String, "6.4.0 (100)")
    equal(zoom["selector_set"] as? String, "zoom")
    equal(zoom["locales"] as? [String], ["en", "ru"])
    equal(zoom["snapshots"] as? Int, 3)
    equal(zoom["tiles_max"] as? Int, 3)
    equal(zoom["snapshots_with_tiles"] as? Int, 2)
    equal(zoom["snapshots_with_active"] as? Int, 1)
    equal(zoom["snapshots_with_captions"] as? Int, 0)
    equal(zoom["caption_events"] as? Int, 0)
    equal(zoom["first_at_seconds"] as? Double, 1)
    equal(zoom["last_at_seconds"] as? Double, 1.5)
    let teams = clients["teams"] ?? [:]
    equal(teams["selector_set"] as? String, "teams", "набор известен и без attach")
    equal(teams["snapshots_with_captions"] as? Int, 1)
    equal(teams["caption_events"] as? Int, 2)
    check(teams["version"] == nil, "версия неизвестна — ключа нет")
    check(clients["telemost-desktop"]?["selector_set"] is NSNull, "десктопный Телемост строк из реестра не берёт")
    equal(CallCanary.selectorSet(source: "telemost"), .telemostWeb)
}

/// Правки по ревью ветки: канарейка без кадра, замена ключа, окно кадров цели, Chrome Beta.
private func runCallReviewFixTests() {
    // Канарейка не видит плиток с кадра: Zoom сменил подписи, AX ничего не нашёл, а NamePlates нашёл
    // плашки на снимке. Плитки реестра — ноль, вклад кадра — отдельно.
    do {
        var canary = CallCanary(selectors: .builtIn)
        for at in [1.0, 1.25, 1.5] {
            canary.snapshot(source: "zoom", tiles: 0, active: false, frameTiles: 4, frameActive: at > 1, captions: false, at: at)
        }
        let zoom = (canary.manifestValue["clients"] as? [String: [String: Any]])?["zoom"] ?? [:]
        equal(zoom["tiles_max"] as? Int, 0, "плитки с кадра не в tiles_max")
        equal(zoom["snapshots_with_tiles"] as? Int, 0, "плитки с кадра не в snapshots_with_tiles")
        equal(zoom["snapshots_with_active"] as? Int, 0, "рамка с кадра не в snapshots_with_active")
        equal(zoom["snapshots_with_frame_tiles"] as? Int, 3)
        equal(zoom["snapshots_with_frame_active"] as? Int, 2)
    }

    // Продолженная встреча: новый наблюдатель пишет канарейку целиком, клиенты первой части не остаются.
    do {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mostik-canary-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("2026-12-21-100000")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var first = CallCanary(selectors: .builtIn)
        first.attach(source: "zoom", bundleID: "us.zoom.xos", version: "6.4.0")
        first.snapshot(source: "zoom", tiles: 3, active: false, captions: false, at: 1)
        first.write(to: folder)
        MeetingFolder.update(folder, ["title": "Синк"])
        var second = CallCanary(selectors: .builtIn)
        second.snapshot(source: "meet", tiles: 2, active: true, captions: false, at: 1)
        second.write(to: folder)
        let manifest = MeetingFolder.readManifest(folder) ?? [:]
        let clients = ((manifest["call_canary"] as? [String: Any])?["clients"] as? [String: Any]) ?? [:]
        equal(Set(clients.keys), ["meet"], "клиенты прежней части не остаются")
        equal(manifest["title"] as? String, "Синк", "остальные ключи манифеста не тронуты")
        // То же для одного источника: bundle_id и version прежней части не просачиваются.
        var third = CallCanary(selectors: .builtIn)
        third.snapshot(source: "meet", tiles: 1, active: false, captions: false, at: 2)
        MeetingFolder.update(folder, ["call_canary": ["clients": ["meet": ["bundle_id": "old"]]]])
        third.write(to: folder)
        let meet = (((MeetingFolder.readManifest(folder)?["call_canary"] as? [String: Any])?["clients"]
                     as? [String: Any])?["meet"] as? [String: Any]) ?? [:]
        check(meet["bundle_id"] == nil, "bundle_id прежней части не остаётся")
        // Обычное слияние для других ключей — как раньше.
        MeetingFolder.update(folder, ["recording": ["status": "recording"]])
        MeetingFolder.update(folder, ["recording": ["restarts": 1]], replacing: ["call_canary"])
        let recording = MeetingFolder.readManifest(folder)?["recording"] as? [String: Any] ?? [:]
        equal(recording["status"] as? String, "recording", "ключ вне replacing сливается")
    }

    // Окно для кадров — окно цели, а не самое большое окно на экране и не окно держателя микрофона.
    do {
        typealias W = CallObservation.FrameWindow.Window
        let telegram = W(pid: 10, title: "Telegram", width: 1800, height: 1100)
        let zoomSmall = W(pid: 20, title: "Zoom", width: 400, height: 300)
        let zoomMeeting = W(pid: 20, title: "Zoom Meeting", width: 1400, height: 900)
        let chromeMail = W(pid: 30, title: "Почта", width: 1900, height: 1200)
        let chromeMeet = W(pid: 30, title: "Meet – abc-defg-hij", width: 1200, height: 800)
        let windows = [telegram, zoomSmall, zoomMeeting, chromeMail, chromeMeet]
        equal(CallObservation.FrameWindow(pid: 20, title: nil).pick(windows), 2, "Zoom-цель: самое большое окно Zoom, не Telegram")
        equal(CallObservation.FrameWindow(pid: 30, title: "Meet – abc-defg-hij").pick(windows), 4, "вкладка — по заголовку")
        equal(CallObservation.FrameWindow(pid: 30, title: "Другая вкладка").pick(windows), nil, "заголовка нет — не самое большое окно")
        equal(CallObservation.FrameWindow(pid: 40, title: nil).pick(windows), nil, "окон цели нет — ничего, не чужое окно")
        // Звонок на другом рабочем столе: раньше его окна не было в списке и имён не было.
        let away = W(pid: 50, title: "Синк по бюджету", width: 1400, height: 900, onScreen: false)
        let service = W(pid: 50, title: nil, width: 2000, height: 1200, onScreen: false)
        let messenger = W(pid: 50, title: "Yandex Telemost", width: 1500, height: 950)
        let target = CallObservation.FrameWindow(pid: 50, title: nil)
        equal(target.pick([service, away]), 1, "окно на другом столе; служебное без заголовка — нет")
        equal(CallObservation.FrameWindow(pid: 50, title: nil, meeting: "Синк по бюджету").pick([messenger, away]), 1,
              "окно с названием встречи главнее мессенджера на виду")
        equal(target.pick([messenger, away], named: 1), 1, "окно, где уже видели имена, — дальше оно")
        equal(target.pick([messenger, away]), 0, "ничего не известно — окно на виду")
        equal(CallObservation.FrameWindow(pid: 20, title: nil).pick([W(pid: 20, title: "Zoom Workplace", width: 1900, height: 1200), zoomMeeting]), 1,
              "главное окно Zoom — не звонок")
    }

    // Chrome и Chrome Beta — разные кандидаты, хотя префикс справочника общий.
    do {
        let running = ["com.google.Chrome", "com.google.Chrome.beta", "us.zoom.xos", "us.zoom.CptHost"]
        func family(_ bundle: String, _ prefix: String, _ kind: CallPrecedence.Kind) -> String {
            CallObservation.family(bundleID: bundle, prefix: prefix, kind: kind, runningApps: running)
        }
        equal(family("com.google.Chrome.helper", "com.google.Chrome", .browser), "com.google.Chrome")
        equal(family("com.google.Chrome.beta.helper", "com.google.Chrome", .browser), "com.google.Chrome.beta")
        equal(family("com.google.Chrome.beta", "com.google.Chrome", .browser), "com.google.Chrome.beta")
        equal(family("us.zoom.CptHost", "us.zoom.", .known), "us.zoom.", "хелперы Zoom — тот же Zoom")
        equal(CallObservation.family(bundleID: "com.google.Chrome.helper", prefix: "com.google.Chrome", kind: .browser,
                                     runningApps: []), "com.google.Chrome", "браузер не найден — префикс справочника")
        check(!CallObservation.belongs("com.google.Chromebook", to: "com.google.Chrome"), "префикс — по границе компонента")

        typealias C = CallObservation.Candidate
        let chromeVideo = C(bundleID: "com.google.Chrome.helper", family: family("com.google.Chrome.helper", "com.google.Chrome", .browser),
                            kind: .browser, input: false, output: true)
        let betaMeet = C(bundleID: "com.google.Chrome.beta.helper",
                         family: family("com.google.Chrome.beta.helper", "com.google.Chrome", .browser),
                         kind: .browser, input: false, output: true)
        var order = CallObservation.Order()
        _ = order.rank([chromeVideo, betaMeet], detected: nil, at: 0)
        equal(order.rank([chromeVideo, betaMeet], detected: nil, at: 9),
              ["com.google.Chrome.helper", "com.google.Chrome.beta.helper"], "оба браузера в списке, наблюдатель переберёт их")
        // Звонок детектора в Chrome Beta — Beta первым, обычный Chrome звонком не считается.
        var detected = CallObservation.Order()
        let betaMic = C(bundleID: "com.google.Chrome.beta.helper", family: "com.google.Chrome.beta", kind: .browser,
                        input: true, output: true)
        equal(detected.rank([chromeVideo, betaMic], detected: "com.google.Chrome.beta.helper", at: 0),
              ["com.google.Chrome.beta.helper"], "слушатель Chrome ещё не выдержал паузу")
        let chromeMic = C(bundleID: "com.google.Chrome.helper", family: "com.google.Chrome", kind: .browser, input: true, output: true)
        var both = CallObservation.Order()
        equal(both.rank([chromeMic, betaMic], detected: "com.google.Chrome.beta.helper", at: 0),
              ["com.google.Chrome.beta.helper", "com.google.Chrome.helper"])
    }

    // Вебинар Meet во вкладке без микрофона, рядом Teams или Slack просто выводит звук (уведомления,
    // голосовое, видео): звонка у детектора нет, и окно субтитров не должно перебивать вкладку.
    do {
        typealias C = CallObservation.Candidate
        let teamsOut = C(bundleID: "com.microsoft.teams2", family: "com.microsoft.teams2", kind: .known, input: false, output: true)
        let slackOut = C(bundleID: "com.tinyspeck.slackmacgap.helper", family: "com.tinyspeck.slackmacgap", kind: .known,
                         input: false, output: true)
        let chromeOut = C(bundleID: "com.google.Chrome.helper", family: "com.google.Chrome", kind: .browser, input: false, output: true)
        let zoomOut = C(bundleID: "us.zoom.xos", family: "us.zoom.", kind: .known, input: false, output: true)
        var order = CallObservation.Order()
        _ = order.ranked([teamsOut, slackOut, chromeOut, zoomOut], detected: nil, at: 0)
        equal(order.ranked([teamsOut, slackOut, chromeOut, zoomOut], detected: nil, at: 9).map(\.bundleID),
              ["us.zoom.xos", "com.google.Chrome.helper", "com.microsoft.teams2", "com.tinyspeck.slackmacgap.helper"],
              "слушатели Teams и Slack — после браузера; Zoom-слушатель (вебинар в Zoom) — как раньше, первым")
        check(order.ranked([teamsOut, chromeOut], detected: nil, at: 10).allSatisfy { $0.via == .listener }, "все — слушатели")
        // Нет вкладки звонка — наблюдатель пропустит браузер и возьмёт Teams: вебинар в Teams без микрофона читается.
        var teamsOnly = CallObservation.Order()
        _ = teamsOnly.rank([teamsOut], detected: nil, at: 0)
        equal(teamsOnly.rank([teamsOut], detected: nil, at: 9), ["com.microsoft.teams2"])
        // Teams с микрофоном или звонок детектора в Teams — прежний порядок: известный клиент первым.
        let teamsMic = C(bundleID: "com.microsoft.teams2", family: "com.microsoft.teams2", kind: .known, input: true, output: true)
        var mic = CallObservation.Order()
        _ = mic.ranked([chromeOut, teamsMic], detected: "ru.example.other", at: 0)
        equal(mic.ranked([chromeOut, teamsMic], detected: "ru.example.other", at: 9),
              [CallObservation.Pick(bundleID: "com.microsoft.teams2", via: .microphone),
               CallObservation.Pick(bundleID: "com.google.Chrome.helper", via: .listener)])
        var call = CallObservation.Order()
        _ = call.ranked([chromeOut, teamsOut], detected: "com.microsoft.teams2", at: 0)
        equal(call.ranked([chromeOut, teamsOut], detected: "com.microsoft.teams2", at: 9),
              [CallObservation.Pick(bundleID: "com.microsoft.teams2", via: .call),
               CallObservation.Pick(bundleID: "com.google.Chrome.helper", via: .listener)])

        // Канарейка пишет, почему взято окно: ноль плиток у слушателя — не обязательно сломанные селекторы.
        var canary = CallCanary(selectors: .builtIn)
        canary.attach(source: "meet", bundleID: "com.google.Chrome", version: "131.0", via: .listener)
        canary.attach(source: "meet", bundleID: nil, version: nil)
        let meet = (canary.manifestValue["clients"] as? [String: [String: Any]])?["meet"]
        equal(meet?["via"] as? String, "listener", "attach без причины прежнюю не стирает")
        canary.attach(source: "meet", bundleID: nil, version: nil, via: .call)
        equal((canary.manifestValue["clients"] as? [String: [String: Any]])?["meet"]?["via"] as? String, "call")
    }
}
