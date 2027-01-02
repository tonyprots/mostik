# Codex: плагин и переход с прежней установки

Волна 5, 21 декабря 2026. Для Codex сделано то же, что для Claude Code ([agents-claude.md](agents-claude.md)): плагин — основной путь, переход с прежней установки одной кнопкой, прежний способ остаётся запасным. Проверено на `codex-cli 0.177.1`.

## Зачем

Раньше Mostik копировал скилл в `~/.codex/skills/mostik`, дописывал хук в `~/.codex/hooks.json` и блок `[mcp_servers.mostik]` в `~/.codex/config.toml`. Копия скилла устаревала после обновления приложения, а убрать Mostik можно было только правкой общего конфига руками. Плагином Codex управляет сам: `codex plugin add` и `codex plugin remove`.

## Плагин

В ресурсах приложения лежит локальный маркетплейс `integrations/codex-plugin/`:

| Часть | Файл | Что делает |
|---|---|---|
| Маркетплейс | `.agents/plugins/marketplace.json` | Имя `mostik`, один плагин из `./mostik` (`source: local`) |
| Манифест | `mostik/.codex-plugin/plugin.json` | Имя, описание, `skills`, `mcpServers`, `hooks`, `interface`. Поля `version` нет: копия в кэше лежит в папке `local`, и её путь не меняется от выпуска к выпуску |
| Скилл `mostik` | `mostik/skills/mostik/SKILL.md` | Совпадает с `integrations/codex/skills/mostik/SKILL.md` байт в байт (проверяют `CodexPluginTests` и `test_codex_plugin.py`) |
| MCP встреч | `mostik/.mcp.json` | `./bin/mostik-app mcp --read-only --proposals`, рабочая папка — корень плагина; предложения агента — только при включённой настройке «Агент может предлагать действия» |
| Хук SessionStart | `mostik/hooks/hooks.json` | `"${PLUGIN_ROOT}"/bin/mostik-app hook session-start`, `matcher: startup`, таймаут 5 с |
| Запускалка | `mostik/bin/mostik-app` | Находит Mostik.app и запускает его `bin/mostik` |

**Почему запускалка, а не путь к CLI.** Claude Code читает локальный маркетплейс на месте, поэтому его плагин ссылается на CLI относительным путём внутрь приложения. Codex так не делает: `codex plugin add` копирует плагин в `$CODEX_HOME/plugins/cache/mostik/mostik/local`, и MCP-сервер запускается уже из копии (рабочая папка и `PLUGIN_ROOT` — папка копии; проверено на временной `CODEX_HOME`). Путь до приложения копия не знает. `bin/mostik-app` ищет `Mostik.app` в `/Applications` и `~/Applications`, сверяет bundle id `app.mostik.mac` и запускает `Contents/Resources/bin/mostik`. Так же устроен пакет `.mcpb` для Claude Desktop. Spotlight не спрашивается: он находит старые копии в архивах и загрузках.

Запускалка выполняет только две команды: `mcp --read-only --proposals` (голый `mcp --read-only` — для копий плагина прежних версий) и `hook session-start`. Любые другие аргументы — код 2, CLI не запускается. Без Mostik хук молча выходит с 0 и не мешает старту сессии; MCP пишет в stderr, где искать приложение, и выходит с 1.

**Запись заметок.** MCP плагина всегда только на чтение: настройки вроде `allow_notes` у Claude Code в плагинах Codex нет. Заметку по-прежнему можно добавить командой `mostik meetings note`.

## Хуки плагинов в Codex 0.177

Флаг `plugin_hooks` в `codex features list` помечен `removed`, но хуки сторонних плагинов при этом работают: отдельный флаг больше не нужен, их включает общий `hooks` (stable). Проверено опытом на временной `CODEX_HOME` с поддельным провайдером модели:

- хук SessionStart из `hooks/hooks.json` плагина запускается, `PLUGIN_ROOT` и `CLAUDE_PLUGIN_ROOT` указывают на копию в кэше, на stdin приходит JSON с `source: "startup"` и `cwd`, как у Claude Code;
- без доверия хук не запускается. Это касается и прежнего хука из `~/.codex/hooks.json`: Codex 0.177 выполняет любые не управляемые администратором хуки только после проверки в `/hooks` (в приложении — «Review hooks» или Настройки → Hooks). Доверие привязано к хэшу определения, поэтому `hooks.json` и запускалку без нужды не меняем.

Поэтому хук перенесён в плагин с той же командой движка (`mostik hook session-start`): рабочие часы, выключатель «Рассказать агенту о ближайшей встрече» и имена участников работают как у Claude Code. Подсказка по умолчанию выключена в Настройках Mostik, так что доверенный хук ничего не передаёт, пока вы её не включите.

## Кнопки в Настройках → Агенты

Mostik ищет команду `codex` в PATH приложения, `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.npm-global/bin`, `~/.bun/bin`, `~/.volta/bin`, `~/.cargo/bin` и в приложении ChatGPT (`/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex`). Команды запускаются без оболочки, после листа с каждой командой.

**«Подключить…»**:

```bash
codex plugin marketplace add '<Mostik.app>/Contents/Resources/integrations/codex-plugin'
codex plugin add mostik@mostik
```

**Состояние** читается из файлов Codex (`CODEX_HOME` или `~/.codex`), без запуска `codex`:

- `config.toml` → `[marketplaces.mostik]` (`source_type = "local"`, `source` — папка маркетплейса) и `[plugins."mostik@mostik"]` (`enabled`);
- копия плагина в `plugins/cache/mostik/mostik/*` сравнивается с плагином приложения: те же файлы, те же байты, тот же бит запуска.

«Подключено» — плагин стоит, включён, читается из этого приложения и его копия совпадает с плагином приложения.

**После обновления Mostik** копия в кэше Codex устаревает. Если плагин стоит из этого же приложения и включён, Mostik сам один раз за запуск выполняет `codex plugin add mostik@mostik`: это та же установка, что пользователь уже разрешил, и тот же путь `local`. Не вышло — строка показывает «Обновить…». Если приложение переехало (маркетплейс читается из другой папки), Mostik ничего не делает молча: «Обновить…» выполнит `codex plugin marketplace remove mostik`, `marketplace add` с новой папкой и `plugin add`. Codex не разрешает добавить маркетплейс с тем же именем из другого источника, пока прежний не снят. Выключенный плагин «Включить…» включает тем же `codex plugin add`.

**«Отключить…»** — `codex plugin remove mostik@mostik` и `codex plugin marketplace remove mostik`. Codex убирает свои таблицы из `config.toml` и копию из кэша; прежняя установка, если она осталась, не трогается.

Маркетплейс `mostik` не из локальной папки (Git, npm) — чужой: Mostik его не перенаправляет и ничего не ставит. `CODEX_HOME` приложение из Finder обычно не видит: если её нет в окружении, а в `~/.codex` нет `config.toml`, лист предупреждает, что команды лучше выполнить в Терминале самому. Если Mostik запущен не из `/Applications` или `~/Applications`, лист предупреждает, что MCP плагина приложение не найдёт.

## Переход с прежней установки

Прежняя установка — три части, и считаются только записи Mostik:

- папка `skills/mostik` с `SKILL.md`, у которого во frontmatter `name: mostik`;
- хук SessionStart в `hooks.json`, опознанный `AgentIntegration.isOwnHook`;
- раздел `[mcp_servers.mostik]` в `config.toml`, над которым стоит метка приложения `# Mostik: MCP-сервер встреч и словаря (добавлено приложением Mostik)` или у которого `command` — файл `mostik`, а первый аргумент — `mcp`. Сервер `mostik` с другой командой и без метки не трогается, а лист предупреждает, что он помешает MCP плагина.

«Перейти на плагин…» выполняет `AgentIntegration.codexPluginPlan` через `AgentPluginRunner`:

1. `codex plugin marketplace add …` и `codex plugin add mostik@mostik`. Сбой — остановка, прежнее не тронуто.
2. Папка скилла переносится в `~/.codex/mostik-backups/skills-mostik-<ГГГГММДД-ччммсс>`: вне `skills/`, иначе Codex нашёл бы копию как второй скилл.
3. Из `hooks.json` вырезается только наш хук, как у Claude Code; рядом — копия `hooks.json.mostik-backup-<время>`.
4. Из `config.toml` вырезается только наш блок: метка, заголовок, его ключи и подтаблицы `[mcp_servers.mostik.*]`. Рядом — копия `config.toml.mostik-backup-<время>`.

Сбой на шагах 2–4 не останавливает остальные. Без команды `codex`, если плагин уже стоит, Mostik снимает прежнее сам (ему `codex` не нужен); если плагина нет — прежнее не снимается.

**Как вырезается блок из `config.toml`** (`TOMLLines`, `AgentIntegration.removeCodexMCP`). Файл не пересобирается: он разбирается по строкам, и удаляются только строки нашего блока. Разбор учитывает многострочные массивы (строка `[…]` внутри `args` — не заголовок), многострочные строки `"""`/`'''`, кавычки в ключах заголовка (`[mcp_servers."mostik"]`) и CRLF. Пустые строки и комментарии в конце блока к нему не относятся — обычно это подпись следующего раздела, и она остаётся. Пустая строка, которую приложение ставило перед меткой, уходит вместе с блоком, если после блока тоже пустая строка или конец файла. `[mcp_servers.mostik_notes]` и другие серверы с похожими именами не задеваются. Блок без `--read-only` (запись заметок) снимается так же; лист предупреждает, что MCP плагина только читает. Codex при `plugin add` дописывает свои таблицы в конец `config.toml` и прежний блок оставляет байт в байт — это проверено настоящим `codex` на временной `CODEX_HOME`.

Попутно исправлено: прежний способ на файле с CRLF ставил перед блоком две пустые строки вместо одной (`hasSuffix("\n")` не видит `\r\n` как отдельный символ).

## Прежний способ — запасной

Когда команды `codex` нет и плагин не стоит, «Подключить…» показывает прежний план: скилл в `~/.codex/skills/mostik/SKILL.md`, хук в `~/.codex/hooks.json`, блок MCP только на чтение в `~/.codex/config.toml`. Лист говорит, что `codex` не найден и что после его установки можно перейти на плагин.

## Проверки

- `Sources/MostikCoreTests/CodexPluginTests.swift` — разбор TOML по строкам, снятие блока (в конце и посередине файла, CRLF, подтаблицы, чужой `mostik`, вариант с записью и только на чтение, круг «дописать → снять» на разных файлах), состояние по `config.toml` и кэшу, сравнение копии в кэше, планы, файлы плагина и выполнение перехода на временной папке с заглушкой вместо `codex`.
- `scripts/check-codex-plugin.py` — форма маркетплейса, `plugin.json`, `.mcp.json` и хука; запускается из `bundle.sh` на копии в собранном приложении.
- `engine/tests/test_codex_plugin.py` — та же проверка формы, запускалка на поддельном Mostik.app и установка настоящим `codex` на временной `CODEX_HOME` (пропускается, если `codex` не установлен).
