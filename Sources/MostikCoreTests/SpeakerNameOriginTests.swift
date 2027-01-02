import Foundation
import MostikCore

/// VKS-4: откуда имя говорящего и кандидаты `speaker_hints` — до окна встречи. Имена вымышленные.
func runSpeakerNameOriginTests() {
    let saved = UIText.isRussian
    defer { UIText.isRussian = saved }
    UIText.isRussian = true

    // Разбор строк, которые пишет движок.
    typealias K = SpeakerNameOrigin.Kind
    let cases: [(String, K, [String], Bool)] = [
        ("manual", .manual, [], false),
        ("calendar", .calendar, [], true),
        ("zoom", .callWindow, ["zoom"], false),
        ("meet,telemost", .callWindow, ["meet", "telemost"], false),
        ("telemost-desktop", .callWindow, ["telemost-desktop"], false),
        ("timeline", .callWindow, [], false),
        ("captions", .captions, [], false),
        ("captions:teams,zoom", .captions, ["teams", "zoom"], false),
        ("zoom:roster", .roster, ["zoom"], true),
        ("roster", .roster, [], true),
        ("telemost-desktop:count+calendar", .countAndCalendar, ["telemost-desktop"], true),
        ("count+calendar", .countAndCalendar, [], true),
        ("telemost-desktop:count+title", .countAndTitle, ["telemost-desktop"], true),
        ("context", .context, [], true),
        ("context:address", .context, [], true),
        ("voice", .voiceMemory, [], true),
        ("unknown", .unknown, [], true),
        ("zoom:что-то-новое", .unknown, ["zoom"], true),
    ]
    for (raw, kind, apps, guess) in cases {
        let origin = SpeakerNameOrigin.parse(raw)
        equal(origin?.kind, kind, "вид: \(raw)")
        equal(origin?.apps, apps, "клиенты: \(raw)")
        equal(origin?.isGuess, guess, "догадка: \(raw)")
    }
    check(SpeakerNameOrigin.parse(nil) == nil && SpeakerNameOrigin.parse("  ") == nil, "пусто — источника нет")
    // Догадка — то же правило, что у агента: маркеры из meeting_store._GUESS_MARKERS.
    check(SpeakerNameOrigin.parse("zoom:overlap")?.isGuess == true, "незнакомое с маркером — догадка")

    // Подписи коротки и различимы; Телемост из веба и десктопа — один раз.
    equal(SpeakerNameOrigin.parse("manual")?.label, "вы назвали")
    equal(SpeakerNameOrigin.parse("telemost,telemost-desktop")?.label, "плитки Телемоста")
    equal(SpeakerNameOrigin.parse("zoom")?.label, "окно Zoom")
    equal(SpeakerNameOrigin.parse("captions:teams")?.label, "субтитры Teams")
    equal(SpeakerNameOrigin.parse("zoom:count+calendar")?.label, "счётчик и календарь")
    check(SpeakerNameOrigin.parse("calendar")!.help.contains("догадка"), "у догадки пояснение говорит, что это догадка")
    check(!SpeakerNameOrigin.parse("captions:zoom")!.help.contains("догадка"), "увиденное — не догадка")
    UIText.isRussian = false
    equal(SpeakerNameOrigin.parse("captions:teams")?.label, "Teams captions")
    equal(SpeakerNameOrigin.parse("telemost")?.label, "Telemost tiles")
    equal(SpeakerNameOrigin.parse("context")?.label, "from the conversation")
    UIText.isRussian = true

    // transcript.json волны 2: источники, кандидаты, сложенный человек.
    let json = """
    {"speaker_names": {"Собеседник 1": "Пётр Иванов", "Собеседник 2": "Ольга", "Собеседник 4": "Пётр Иванов"},
     "speaker_name_sources": {"Собеседник 1": "telemost-desktop:count+calendar", "Собеседник 2": "manual",
                              "Собеседник 4": "captions:zoom"},
     "speaker_hints": {"Собеседник 1": ["Павел Сидоров", "пётр  иванов", "Павел Сидоров"],
                       "Собеседник 2": ["Мария"], "Собеседник 3": ["Глеб Орлов", ""]},
     "turns": [
      {"speaker": "Пётр Иванов", "label": "Собеседник 1", "source": "system", "start": 0, "end": 5, "text": "а"},
      {"speaker": "Ольга", "label": "Собеседник 2", "source": "system", "start": 5, "end": 8, "text": "б"},
      {"speaker": "Собеседник 3", "label": "Собеседник 3", "source": "system", "start": 8, "end": 9, "text": "в"},
      {"speaker": "Пётр Иванов", "label": "Собеседник 4", "source": "system", "start": 9, "end": 10, "text": "г"}
     ]}
    """
    let parsed = MeetingSpeakers.parse(Data(json.utf8))
    equal(parsed.speakers.map(\.name), ["Пётр Иванов", "Ольга", "Собеседник 3"])
    let petr = parsed.speakers[0]
    equal(petr.labels, ["Собеседник 1", "Собеседник 4"])
    equal(petr.nameSource, "captions:zoom", "у сложенного человека — увиденное надёжнее догадки")
    check(petr.origin?.isGuess == false)
    equal(petr.alternatives, ["Павел Сидоров"], "без нынешнего имени и повторов")
    equal(parsed.speakers[1].origin?.kind, .manual)
    equal(parsed.speakers[1].alternatives, [], "имя назвал человек — альтернатив нет")
    let third = parsed.speakers[2]
    check(third.origin == nil, "неназванная метка — без источника")
    equal(third.alternatives, ["Глеб Орлов"], "кандидат к неназванной метке, пустое отброшено")

    // Старый файл без speaker_name_sources: источник из ленты, если имя то же; иначе неизвестно.
    let old = """
    {"speaker_names": {"Собеседник 1": "Пётр Иванов", "Собеседник 2": "Ольга"},
     "speaker_timeline": {"Собеседник 1": {"name": "Пётр Иванов", "source": "zoom"},
                          "Собеседник 2": {"name": "Мария", "source": "zoom"}},
     "turns": [
      {"speaker": "Пётр Иванов", "label": "Собеседник 1", "source": "system", "start": 0, "end": 1, "text": "а"},
      {"speaker": "Ольга", "label": "Собеседник 2", "source": "system", "start": 1, "end": 2, "text": "б"}
     ]}
    """
    let legacy = MeetingSpeakers.parse(Data(old.utf8))
    equal(legacy.speakers.map { $0.origin?.kind }, [.callWindow, .unknown], "лента — только при совпадении имени")
    check(legacy.speakers[1].origin?.isGuess == true, "неизвестный источник — догадка, как у агента")
    // Есть speaker_name_sources, но метки в нём нет — неизвестно (имя правили до волны 1).
    equal(MeetingSpeakers.nameSource(label: "A", name: "X", sources: [:], timeline: ["A": ["name": "X", "source": "zoom"]]),
          "unknown")
    // Без имён и подсказок всё как раньше.
    let plain = MeetingSpeakers.parse(Data(#"{"turns": [{"speaker": "Собеседник 1", "start": 0, "end": 1, "text": "x"}]}"#.utf8))
    check(plain.speakers.first?.origin == nil && plain.speakers.first?.alternatives == [], "старая расшифровка без имён")
    // Приглашённые, которых ещё нет среди говорящих, — именем в одно нажатие; почта показывается именем.
    let calendar = MeetingSpeakers.parse(Data("""
    {"attendees": ["Пётр Иванов", "ольга", "dina.belova@example.com", "gorlov@example.com"],
     "speaker_names": {"Собеседник 1": "Ольга"}, "speaker_hints": {"Собеседник 2": ["Пётр Иванов"]},
     "turns": [
      {"speaker": "Ольга", "label": "Собеседник 1", "source": "system", "start": 0, "end": 1, "text": "а"},
      {"speaker": "Собеседник 2", "label": "Собеседник 2", "source": "system", "start": 1, "end": 2, "text": "б"}
     ]}
    """.utf8))
    equal(calendar.invited, ["Пётр Иванов", "Dina Belova", "gorlov"], "без уже названной Ольги")
    equal(calendar.invited(for: calendar.speakers[1]), ["Dina Belova", "gorlov"], "без тех, кто уже в «Возможно»")
}
