// Создано из Resources/call-selectors.json — правится вместе с ним (тест runCallSelectorsTests сверяет).

extension CallSelectors {
    /// Встроенная копия реестра на случай, если файла в бандле нет или он не прошёл проверку.
    public static let builtInJSON = #"""
{
  "schema_version": 1,
  "version": "2027-01-02.1",
  "note": "Селекторы окон ВКС для имён говорящих (VKS-3). Формат и порядок обновления: docs/call-selectors.md. Пустой ru — строки русского интерфейса не сняты: заполнять только по снимку дерева axDump с живого звонка.",
  "clients": {
    "zoom": {
      "note": "Подписи плиток и контейнер субтитров в дереве Accessibility приложения Zoom.",
      "selectors": {},
      "locales": {
        "en": {
          "status": "verified",
          "source": "Zoom 7.2, снимок дерева; meeting-capture (MIT), Granola, meeting-notes",
          "fields": {
            "captions_container": ["Closed caption subtitles"],
            "mute_me": ["mute my audio", "mute"],
            "unmute_me": ["unmute my audio", "unmute"],
            "active": ["active speaker"],
            "audio": ["computer audio", "no audio connected", "phone audio", "device audio", "telephone", "call me"],
            "muted": ["muted"],
            "unmuted": ["unmuted"],
            "self": ["(me)"],
            "role": ["(host)", "(co-host)", "(guest)"]
          }
        },
        "ru": {
          "status": "unverified",
          "source": "догадка по переводу до снятия дерева русского Zoom",
          "note": "captions_container пуст: подпись контейнера субтитров в русском Zoom не снята. Заполнить из ax-dump-zoom-*.txt звонка с включёнными субтитрами (desc у контейнера со строками AXRow), остальные строки сверить там же и поставить status verified.",
          "fields": {
            "captions_container": [],
            "mute_me": ["выключить звук", "выключить микрофон"],
            "unmute_me": ["включить звук", "включить микрофон"],
            "active": ["активный докладчик", "активный оратор", "говорит"],
            "audio": ["звук компьютера", "звук не подключен", "звук не подключён", "звук телефона", "звук устройства", "телефон"],
            "muted": ["выключен", "выкл"],
            "unmuted": ["включен", "включён", "вкл"],
            "self": ["(я)"],
            "role": ["(организатор)", "(соорганизатор)", "(гость)"]
          }
        }
      }
    },
    "meet": {
      "note": "Google Meet во вкладке Chromium: DOM-классы страницы (генерируются сборкой Meet и меняются с выкладками) и подписи. name_slot_classes — не «любой из», а набор: у подписи с именем должны быть все классы сразу; сменившийся класс заменяют, а не дописывают, и в locales это поле не кладут.",
      "selectors": {
        "tile_class": ["oZRSLe"],
        "name_slot_classes": ["XEazBc", "adnwBd"],
        "signal_classes": ["DYfzY", "cYKTje"],
        "speaking_classes": ["Oaajhc", "HX2H7", "wEsLMd", "OgVli"]
      },
      "locales": {
        "en": {
          "status": "verified",
          "source": "дерево страницы с реального звонка, seashell (MIT)",
          "fields": {
            "self": ["(you)"],
            "people_list": ["participants"],
            "captions_container": ["Captions"]
          }
        },
        "ru": {
          "status": "unverified",
          "source": "догадка по переводу",
          "note": "captions_container пуст: подпись группы субтитров в русском Meet не снята. Заполнить из ax-dump-meet-web-*.txt звонка с включёнными субтитрами (desc группы, внутри которой чередуются блоки имени и реплик).",
          "fields": {
            "self": ["(вы)"],
            "people_list": ["участники"],
            "captions_container": []
          }
        }
      }
    },
    "telemost-web": {
      "note": "Телемост во вкладке Chromium: обводка плитки говорящего, класс rootStroke_<хеш> (разведка Vexa, через Accessibility не проверено).",
      "selectors": {
        "speaking_class_prefix": ["rootStroke"]
      },
      "locales": {}
    },
    "teams": {
      "note": "Новый Teams (WebView2): плитки по DOM-классам (pennel, issue 182; hex, issue 3346 — с живых звонков) и субтитры, DOM-класс тела реплики [говорящий, текст]. speaking_class сравнивается целиком: vdi-occlusion есть у каждой плитки.",
      "selectors": {
        "captions_class": ["fui-ChatMessageCompact__body"],
        "tile_class": ["vdi-occlusion", "vdi-dynamic-occlusion", "vdi-frame-occlusion"],
        "name_slot_class": ["lpc-hover-target-container"],
        "speaking_class": ["vdi-frame-occlusion"],
        "self_class": ["vdi-dynamic-occlusion"]
      },
      "locales": {
        "en": {
          "status": "verified",
          "source": "подпись гостя на плитке, hex, issue 3346",
          "fields": {
            "guest": ["(guest)"]
          }
        },
        "ru": {
          "status": "empty",
          "note": "Пометка гостя в русском Teams не снята; плитки и субтитры находятся по DOM-классам. Если в русском Teams класс или порядок текстов другие, снять ax-dump-teams-*.txt с включёнными субтитрами и добавить поля сюда."
        }
      }
    },
    "slack": {
      "note": "Slack huddle (Electron): только субтитры, DOM-класс события [говорящий, «:», текст].",
      "selectors": {
        "captions_class": ["p-huddle_closed_caption_event__wrapper"]
      },
      "locales": {
        "ru": {
          "status": "empty",
          "note": "Зависящих от языка строк сейчас нет: субтитры находятся по DOM-классу. Если в русском Slack класс или порядок текстов другие, снять ax-dump-slack-*.txt с включёнными субтитрами и добавить поля сюда."
        }
      }
    }
  }
}
"""#
}
