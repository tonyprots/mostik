# Протокол движка

Как приложение (Swift) и движок (Python) говорят друг с другом. Поля отдельных групп команд описаны в договорах по темам, ссылки ниже; здесь — рамка: формат строк, рукопожатие, ответы и ошибки, список команд и событий.

Код: движок — `engine/mostik_engine/server.py` (`Engine.cmd_<команда>`), версия и разбор снимка настроек — `engine_protocol.py`; приложение — `Sources/MostikKit/EngineClient.swift` и расширения `EngineClient+*.swift`, кодек — `Sources/MostikCore/EngineMessage.swift` (`EngineCodec`), версия и снимок — `Sources/MostikCore/EngineProtocol.swift`.

## Версия

Текущая версия протокола — **2**: `PROTOCOL_VERSION` в `engine_protocol.py` и `EngineProtocol.version` в приложении. Тест `engine/tests/test_engine_arch.py` следит, чтобы числа совпадали.

Версия растёт, когда меняется смысл существующей команды, поля или события. Новые необязательные поля и новые команды версию не меняют: незнакомое поле обе стороны пропускают, на незнакомую команду движок отвечает ошибкой `internal`.

Что поменялось в версии 2 (декабрь 2026): манифест встречи пишет только движок — новая команда `manifest_patch`, приложение больше не пишет `manifest.json` само; отменённая встреча получает `transcript.status: cancelled` вместо `failed` + `code: cancelled`. Совместимость: старое приложение (версия 1) с новым движком продолжает писать манифест само под тем же замком — движок его патчи не теряет, а старые `failed` + `cancelled` читает как `cancelled`. Новое приложение со старым движком получит на `manifest_patch` ошибку `internal` («неизвестная команда»). Старый движок журнал не разбирает, и его проверки (пометка «Только на этом Mac» перед облачной сводкой, MCP старой сборки) читают только `manifest.json`. Поэтому на такой отказ приложение само переносит ждущие строки журнала в `manifest.json` под тем же замком, как писало до версии 2 (`ManifestOutbox.legacyFlush`): id строк попадают в `outbox_applied`, и новый движок потом их второй раз не применит. Если манифеста ещё нет, строки ждут в журнале нового движка. Приложение и движок поставляются одним бандлом, так что смешанная пара — только при ручной подмене движка.

Каждая сторона шлёт свою версию в `hello` (приложение — поле `protocol` команды, движок — поле `protocol` ответа). Несовпадение — предупреждение в журнале (`engine.log`), не авария: обе стороны продолжают работать с тем, что понимают. Нет поля — собеседник старше версии 1; это тоже только запись в журнал.

## Строки

- Приложение → движок: одна команда — одна строка JSON в stdin движка, объект с полем `cmd` и, как правило, `id` (целое, растёт на стороне приложения).
- Движок → приложение: одна строка JSON в stdout — ответ на команду или событие.
- Ход работы и журнал движок пишет только в stderr; приложение складывает его в `~/Library/Logs/Mostik/engine.log`. Файловый дескриптор 1 движок при старте подменяет (`protect_stdout`), чтобы печать библиотек не ломала протокол.
- Кодировка UTF-8, `ensure_ascii` выключен.

Команды выполняются в порядке строк. Короткие команды движок обрабатывает прямо в потоке чтения stdin; длинные (распознавание, загрузка моделей, ИИ встреч, расшифровка встречи) уходят в свои очереди и потоки, а ответ приходит позже с тем же `id`.

## Ответы и ошибки

Ответ: `{"id": <id команды>, "ok": true, …поля}`.

Ошибка: `{"event": "error", "ok": false, "code": "<код>", "message": "<текст>", "id": <id>?, "session": "<сессия>"?}`. `id` есть, если ошибка про конкретную команду; `session` — если про сессию диктовки. Ошибка без `id` и сессии — общий сбой (неразборчивая строка, сбой фоновой задачи).

Коды, которые приложение показывает по-своему (`EngineErrorText`): `diarization_memory`, `model_missing`, `bad_audio`, `consent_required`, `sensitive`, `not_found`, `bad_request`, `speaker`, `import_failed`, `cancelled`; остальное — «Внутренняя ошибка (код)».

Приватность: команда облачного бэкенда без поля `consent: true` получает `consent_required` до выполнения (`privacy.refusal`). Поле ставит приложение по согласиям из Настроек (`CloudConsentStamp`).

## Рукопожатие

1. Приложение запускает процесс (`EngineClient.launch`). **Первая строка** нового процесса — `hello` со снимком настроек:

   ```json
   {"cmd": "hello", "id": 1, "protocol": 1, "settings_only": true,
    "settings": {"voice_memory": false, "owner_voice": false, "hidden_terms": ["…"], "polish_cli": "auto",
                 "power": {"thermal": "nominal", "on_battery": false, "low_power": false, "battery": 80}}}
   ```

   Движок применяет снимок в потоке stdin, то есть раньше любой следующей строки, и сразу отвечает `{"id": 1, "ok": true, "version": "…", "protocol": 1}` — без опроса бэкендов причёсывания. Следом идут команды, придержанные, пока процесса не было (например, `meeting` из очереди после перезапуска): они уже видят голосовую память и скрытые термины.

2. Приложение шлёт обычный `hello` (`protocol`, `polish_cli`) и ждёт полный ответ: `version`, `protocol`, `python`, `models` (какие модели есть в кэше), `verifier_enabled`, `polish` (состояние бэкендов), `home`, `diarization`, `network_blocked` (macOS закрыла движку сеть, и движок это проверил: `network_ban.active()`). Этот ответ движок собирает в своём потоке: опрос `claude auth status` стоит секунды.

3. Дальше — `warmup`, `power`, словари, календарь, `hidden_terms`, источники, `meetings_migrate`, `voices_config` (`AppController.handshake`).

**Снимок настроек** (`settings`, все ключи необязательны, неизвестные и неверного типа пропускаются):

| Ключ | Тип | То же, что команда |
|---|---|---|
| `voice_memory` | bool | `voices_config` (`enabled`); `true` — только после экрана согласия |
| `owner_voice` | bool | `owner_voice_config` (`enabled`): отпечаток своего голоса из диктовок (ASR-5), по умолчанию `false`; `false` стирает отпечаток |
| `developer_terms` | bool | `developer_terms_config` (`enabled`): русская диктовка через GigaAM-Dev, если она скачана; по умолчанию `false` |
| `hidden_terms` | [строка] | `hidden_terms` (`terms`) |
| `power` | объект | `power` (поля как у команды) |
| `polish_cli` | строка | `polish_cli` в `hello` |

Отдельные команды остаются для живых изменений. Приложение держит снимок в `EngineClient.settingsSnapshot`: его сеют Настройки (`seedSettings`), а каждая живая команда из таблицы обновляет его, поэтому следующий процесс получает последнее состояние.

Полоса встреч в движке ждёт снимок до 10 секунд после старта (`SETTINGS_WAIT_S`). Не дождалась (старое приложение) — расшифровка идёт с настройками по умолчанию, в журнале — запись.

## Команды

Группы и где описаны поля:

| Группа | Команды | Подробно |
|---|---|---|
| Рукопожатие и служебное | `hello`, `power`, `shutdown` | этот документ |
| Модели | `models`, `models_download`, `models_cancel`, `warmup`, `developer_terms_config` | `docs/packaging.md`, «Модели» |
| Диктовка | `start`, `audio`, `stop`, `cancel`, `skip_verifier`, `transcribe_file`, `context` | ниже |
| Словари | `remember`, `forget`, `glossary_list`, `glossary_import`, `hidden_terms`, `project_glossary`, `sources`, `rescan`, `calendar`, `learn_edit`, `learn_suggestions`, `learn_decide`, `doubt_reject` | `docs/stage-a-contract.md` |
| Причёсывание и команды голосом | `styles`, `polish_text`, `edit`, `intent` | `docs/polish-contract.md` |
| Встречи | `meeting`, `meeting_cancel`, `manifest_patch`, `meeting_glossary`, `meetings_migrate`, `meeting_question`, `meeting_questions`, `meeting_questions_finalize`, `meeting_hint`, `meeting_lookup`, `meeting_save_answer`, `meeting_retitled` | `docs/meeting-folder.md`, `docs/stage-a-contract.md` |
| ИИ встреч | `meeting_ai`, `meeting_recipe`, `meeting_templates` | `docs/polish-contract.md`, «ИИ встреч» |
| Говорящие | `voices_config`, `owner_voice_config`, `voices_status`, `voices_rename`, `voices_forget`, `voices_wipe`, `speaker_rename`, `speaker_confirm`, `speaker_reject`, `speaker_turn`, `speaker_merge`, `speaker_unname` | `docs/voice-memory.md` |
| Архив | `archive_brief`, `archive_people`, `archive_digest`, `archive_cards` | `docs/meeting-archive.md` |
| Предложения (G3+) | `proposals {op: list \| claim \| release \| decide \| scan \| brief}` | ниже, `engine/mostik_engine/proposals.py` |

### Диктовка

- `start {session, language, project?, sources?, verify, agent, polish?, languages?}` → `{ok, verifier}`. Звук ещё не нужен: движок готовит словарь и модель.
- `audio {session, pcm}` — PCM int16 LE, 16 кГц, моно, base64; кусками по 100 мс. Ответа нет, ошибка формата — `error` с кодом `bad_audio`.
- `stop {session, wait_verifier_ms}` — досчитать хвост и ответить событием `final`. `wait_verifier_ms` — сколько ждать проверяющую: приложение шлёт 5000 для агентных приложений и 0 для остальных.
- `cancel {session}` — бросить сессию без результата. `skip_verifier {session}` — перестать ждать проверяющую («Вставить быструю версию»).
- `transcribe_file {session?, path, wait_verifier_ms?, …}` — распознать WAV целиком, итог — тоже `final` с этой сессией.

### Встречи: название после правки

`meeting_retitled {folder}` → `{title, title_source}`. Приложение уже положило в журнал манифеста (`manifest_patch`, ARCH-2) новое название (`title_source: manual`) или событие («Не эта встреча», «Выбрать событие…», ответ на «Это …?»). Движок сначала разбирает журнал (команда `manifest_patch` могла ещё не дойти), потом переписывает по манифесту `transcript.json` (поле `title`), `transcript.md` и `meeting.md`. Снятое событие (или висящий вопрос) убирает из `transcript.json` участников события и имена меток с источником `calendar`; выбранное человеком событие ставит своих участников, а догадку по прежнему событию снимает. Имена из ВКС и введённые человеком остаются. Если правка пришла посреди расшифровки, `after_transcript` сверяет расшифровку с манифестом сам. Встреча без расшифровки получает только `meeting.md`, если он уже есть. Нет папки — `error` с кодом `meeting`.

### Встречи: очередь и отмена

`meeting {mic, system, out_dir, language, speakers?, max_speakers?, speaker_hint?, marks?, title?, attendees?, owner?, diarize?, owner_voice?, echo_cancel?, echo_mask?}` ставит встречу в отдельную полосу (одна встреча за раз, после текущей диктовки). Итог — событие `meeting_done` с `id` команды или `error` с ним же. Пути `mic`, `system` и файлы сегментов — имена, под которыми дорожки записывались (`mic.wav`); если звук после расшифровки сжат (REC-8), движок находит `mic.flac` или `mic.caf` по основе имени и декодирует его во временную папку встречи. Сжатая дорожка не декодируется — `error` с кодом `bad_audio`.

- `speakers` — точное число голосов системной дорожки, `max_speakers` — верхняя граница (FluidAudio `--max-speakers`); с `speakers` граница не передаётся.
- `speaker_hint` — движок сам считает подсказку числа голосов из календаря и ленты окна звонка (ASR-1, `speaker_timeline.speaker_count_hint`). Без поля — умолчание движка `meeting.SPEAKER_HINT`; приложение поле не шлёт.
- `owner_voice` — отпечаток голоса владельца включён (ASR-5): на очной встрече его метка становится «Я». Без поля движок берёт свою настройку из снимка или `owner_voice_config`.
- `echo_cancel` и `echo_mask` (REC-4, по умолчанию `true`) приложение не шлёт: это выключатели для стенда и диагностики — `echo_cancel: false` распознаёт сырой микрофон, `echo_cancel: "mask"` — сырой микрофон с сигнальной маской эха, `echo_mask: false` — без маски в `split_echo`.

`meeting_cancel {out_dir}` → `{ok, cancelled: "running" | "queued" | "none"}`:

- `running` — идёт расшифровка: процесс transcriber получает SIGTERM всей группой (с детьми: `ffmpeg`, модель голосов), через 5 с — SIGKILL группе (и когда сам transcriber уже вышел, а ребёнок остался); встреча завершается `error` с кодом `cancelled`. Отмена после последней дорожки (сведение, имена) тоже срабатывает: полоса проверяет её между фазами до записи расшифровки;
- `queued` — ждала в очереди: снимается сразу, манифест получает «отменена», и `error` с кодом `cancelled` и `id` своей команды `meeting` уходит раньше ответа, не дожидаясь текущей встречи;
- `none` — движок о такой встрече не знает (уже готова или процесс перезапускался); приложение снимает задание у себя.

Приложение сопоставляет `meeting_done` с заданием по `id` команды: итог задания, которое приложение уже сняло у себя, другому заданию не достаётся.

В манифесте отменённой встречи — `transcript.status: cancelled` (до версии 2 — `failed` + `code: cancelled`): восстановление брошенных встреч её не подхватит. Звук не трогается; если это был повтор готовой расшифровки, её файлы остаются, а снимок прежнего блока лежит в `transcript.previous` — приложение возвращает его патчем манифеста («Вернуть прежнюю расшифровку»). Повтор — обычной командой `meeting` («Расшифровать снова»).

### Манифест встречи

`manifest_patch {out_dir, patch, replace?, patch_id?}` → `{ok, manifest}` (версия 2). Движок — единственный писатель `manifest.json`: приложение сначала дописывает патч строкой в журнал папки `.manifest-outbox.jsonl`, потом шлёт эту команду. Движок под замком манифеста применяет ждущие строки журнала по порядку; если строки с этим `patch_id` там нет и она ещё не применялась, накладывает присланный `patch`. `replace` — ключи верхнего уровня, которые заменяются целиком. Ответ — манифест после записи. Ошибки: `bad_request` (нет папки, `patch` не объект, `replace` не список строк). Команды идут одним своим потоком по порядку прихода, поток stdin замок не ждёт. Ошибка или отсутствие процесса не страшны: строка ждёт в журнале и разберётся при старте движка (`meetings_migrate`). Подробно — `docs/meeting-folder.md`, «Кто и как пишет манифест».

Пока идёт расшифровка встречи, проверяющая диктовки выключена на Mac с памятью до 16 ГБ; на большем диктовка, начатая посреди расшифровки, получает проверяющую. На Mac до 16 ГБ полоса ещё и выгружает модели диктовки и локальную LLM, а после встречи поднимает модели диктовки в фоне (`memory_policy.py`, там же замер холодного старта).

### Вопрос и предложения

`meeting_lookup {query, meeting?, answer?, backend?, consent?, cloud_ask?}`. С `meeting` — ответ по одной встрече. Без `meeting` и без `answer` — поиск фразы по архиву (`status: found | not_found`, модель не зовётся) — это режим «Найти фразу» в окне вопроса (⌘K). Без `meeting` и с `answer: true` — вопрос по архиву: поиск по основам слов и ответ модели со ссылками `[n]` (`status: done | not_found | off | …`, поле `backend`). Облачный `backend` — и для встречи, и для архива — действует только вместе с `consent: true` (иначе отказ `consent_required`) и `cloud_ask: true` (иначе понижается до `off`); облаку не уходят реплики встреч «Только на этом Mac». `mlx` не требует отдельного согласия: вопрос задаёт сам человек, с Mac ничего не уходит.

`proposals` — лента «агент или Mostik предлагает, человек решает» (`<MOSTIK_HOME>/proposals/queue.json`, межпроцессный замок: пишет и MCP):

- `op: list {status?, meeting?, limit?}` → `{items, counts: {pending, agent}}`; `status: all` — со решёнными; `pending` включает `accepting`;
- `op: claim {proposal}` → `{item}` со статусом `accepting` — «Принять», шаг первый: под замком проверяется срок, устаревшее или решённое — ошибка `conflict`, и приложение ничего не выполняет. Взятая запись не устаревает посреди выполнения; не решённая за 5 минут (приложение вышло) снова становится `pending`;
- `op: release {proposal, detail?}` → `{item}` — выполнить не вышло (запись уже идёт, движок перезапускался): запись снова `pending`, причина в `detail`;
- `op: decide {proposal, decision: accepted | rejected | failed, detail?}` → `{item}`. Вызывает только приложение: `accepted` — после `claim` и выполнения принятого своим кодом, `rejected` — сразу; движок сам ставит отметку задачи (`close_action` принято → «сделано», `action_found` отклонено → «снято»);
- `op: scan {meeting}` → `{added}` — свои предложения по готовой встрече: открытые задачи сводки, термины латиницей, прозвучавшие дважды и не из словаря, имена по `speaker_hints`; решённое раньше не возвращается;
- `op: brief {event}` → `{added}` — справка перед событием календаря в ту же ленту.

Виды: `close_action`, `action_found`, `glossary_term`, `speaker_name`, `recording`, `brief`; источник `agent` или `mostik`. Предложения агента появляются только через MCP (`propose_*`) и только при `settings.json → agentContext.proposals: true`; лимит 20 ждущих, запись устаревает через 10 минут, справка — через 3 часа, остальное от агента — через неделю. Те же сроки приложение проверяет у себя (`AgentProposal.isExpired`): устаревшее не показывается и не принимается, даже если файл очереди давно не перечитывался. MCP: в обычном режиме и в `mostik mcp --read-only --proposals` (так подключают приложение и плагин Claude); с голым `--read-only` инструментов предложений нет.

## События

| Событие | Когда | Поля |
|---|---|---|
| `partial` | готово очередное окно диктовки | `session`, `text` |
| `final` | итог `stop` или `transcribe_file` | `session`, `text`, `raw_text`, `doubts`, `corrections`, `language`, `verifier` (`done`, `late`, `off`, …), `polished`, тайминги; при сбое — `error` и спасённый текст |
| `polish_partial` | кусок причёсанного текста по ходу | `session`, `text` |
| `polished` | причёсанный текст пришёл после вставки сырого | `session`, `text`, `polished`, `polish.status`, `doubts` — что осталось под вопросом: решённое по смыслу приложение снимает и в истории |
| `progress` | ход длинной задачи | `task` (`meeting`, `meeting_ai`, `dictation`, …), `stage`, `done`, `total`, `model`?, `track`?; у `dictation` — `eta_ms`? |
| `models_progress` | загрузка моделей | `key`, `file`?, `done`, `total` (байты), `installed`? |
| `meeting_done` | встреча расшифрована | `id`, `transcript_md`, `transcript_json`, `meeting_md`, `manifest`, `speakers`, `seconds` |
| `meeting_ai_done` | заметки или сводка готовы | `id` и поля из `docs/polish-contract.md` |
| `edit_done` | голосовая правка выделенного | см. `docs/polish-contract.md` |
| `error` | см. «Ответы и ошибки» | |

## Жизненный цикл процесса

Приложение поднимает движок одним процессом (`EngineSupervisor`): при падении перезапускает с паузой, несколько быстрых падений подряд — статус «ошибка». Команды, пришедшие, пока процесса нет, но он будет, ждут в `EngineOutbox` и уходят сразу после первой строки `hello`. Неотвеченные правки словаря отдаются новому процессу один раз. Встречи из очереди приложение шлёт новому процессу заново (`MeetingPipeline.engineRunning()` в `MostikCore`, один повтор по `MeetingRetryPolicy`); встречу, чья отмена ждала ответа, не шлёт, а снимает как отменённую. Задание, уже отданное именно этому процессу (поставлено между его запуском и доставкой статуса «работает»), второй раз не уходит: у каждого задания записан номер процесса (`EngineClient.liveProcess`). Выход — `shutdown` или закрытие stdin.
