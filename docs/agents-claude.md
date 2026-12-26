# Claude Code и Claude Desktop: плагин, переход, пакет .mcpb

Волна 5, решения 7–9 (21 декабря 2026). Codex подключается так же, плагином, — [agents-codex.md](agents-codex.md).

## Плагин Claude Code — основной путь

В ресурсах приложения лежит локальный маркетплейс `integrations/claude-plugin/` с одним плагином `mostik`:

| Часть | Файл | Что делает |
|---|---|---|
| Скилл `/mostik` | `mostik/skills/mostik/SKILL.md` | Бриф перед встречей и разбор после; совпадает с `integrations/claude-code/skills/mostik/SKILL.md` (проверяет `ClaudePluginTests`) |
| MCP встреч | `mostik/.mcp.json` | `bin/mostik mcp --proposals --allow-notes ${user_config.allow_notes}` |
| Хук SessionStart | `mostik/hooks/hooks.json` | `bin/mostik hook session-start`; молчит, пока подсказка не включена в Настройках |
| Настройка `allow_notes` | `mostik/.claude-plugin/plugin.json`, `userConfig` | По умолчанию `false` — MCP только на чтение |

Пути к CLI идут от `${CLAUDE_PLUGIN_ROOT}` на три уровня вверх, к `Resources/bin/mostik`. Маркетплейс из локальной папки Claude Code читает на месте (`readFromFolder` в `claude plugin list --json`), поэтому скилл и список инструментов обновляются вместе с приложением.

**Запись заметок.** Движок открывает `add_note` только при точном значении `true` у `--allow-notes` (`cli.mcp_read_only`). Любое другое значение, в том числе неподставленная строка `${user_config.allow_notes}` у старого Claude Code, — только чтение. `--read-only` всегда сильнее. `--proposals` открывает агенту очередь предложений (`propose_*`) и в режиме только чтения, но лишь при включённой настройке «Агент может предлагать действия» (`proposals.agent_proposals_enabled`). Включить запись: `/config` в Claude Code или `claude plugin configure mostik@mostik --values-stdin` с `{"allow_notes":"true"}`; выключить — то же с `"false"` (команду показывает строка Claude Code в Настройках).

**«Подключить…».** Mostik находит команду `claude` (PATH приложения и привычные места: `~/.local/bin`, `~/.claude/local`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.npm-global/bin`, `~/.bun/bin`, `~/.volta/bin`) и после листа с командами запускает без оболочки:

```bash
claude plugin marketplace add '<Mostik.app>/Contents/Resources/integrations/claude-plugin'
claude plugin install mostik@mostik --scope user
```

Команда `claude` не найдена — лист показывает те же строки для Терминала, а Mostik ничего не меняет.

`CLAUDE_CONFIG_DIR` приложение из Finder обычно не видит. Если её нет в окружении Mostik, а в `~/.claude` нет ни `settings.json`, ни `~/.claude.json`, лист предупреждает: Claude Code, возможно, работает с другой папкой, и тогда команды лучше выполнить в Терминале самому. Угадывать папку из файлов оболочки Mostik не берётся.

Путь копии `settings.json` в листе и настоящая копия совпадают: исполнитель берёт пути копий из подготовленного плана, а не считает время заново.

**Состояние** читается из файлов Claude Code (`CLAUDE_CONFIG_DIR` или `~/.claude`), без запуска `claude`: `plugins/installed_plugins.json` (стоит ли), `settings.json` → `enabledPlugins["mostik@mostik"]` (включён ли) и `pluginConfigs["mostik@mostik"].options.allow_notes`, `plugins/known_marketplaces.json` (откуда читается маркетплейс). «Подключено» — плагин стоит на уровне пользователя, включён и читается из папки этого приложения. Запись в `installed_plugins.json` со `scope: local` или `project` (с `projectPath`) не считается: такой плагин виден только в одном проекте, и «Подключить…» ставит его на уровне пользователя. Плагин из другой копии Mostik — «Обновить…» перенаправляет маркетплейс (`marketplace add` с новым путём). Выключен — «Включить…» (`claude plugin enable`). Маркетплейс с именем `mostik` не из папки (чужой) Mostik не перенаправляет и ничего не ставит.

**«Отключить…»** — `claude plugin uninstall mostik@mostik --scope user` и `claude plugin marketplace remove mostik`. Прежняя установка, если она осталась, и чужие плагины не меняются; из чужого маркетплейса с именем `mostik` ничего не снимается.

## Переход с прежней установки

Прежняя установка — три части, и считаются только записи Mostik:

- папка `skills/mostik` с `SKILL.md`, у которого во frontmatter `name: mostik`;
- регистрация MCP `mostik` в `.claude.json` (уровень пользователя или проекта), у которой команда — файл `mostik`, а первый аргумент — `mcp`; сервер с тем же именем, но другой командой, не трогается;
- хук SessionStart в `settings.json`, опознанный `AgentIntegration.isOwnHook` (`mostik` и `hook session-start` в команде).

Кнопка «Перейти на плагин…» выполняет план `AgentIntegration.claudePluginPlan` через `AgentPluginRunner`:

1. `claude plugin marketplace add …` и `claude plugin install mostik@mostik --scope user` — всегда без `--config allow_notes=true`. Прежняя регистрация без `--read-only` не считается выбором записи: прежние версии приложения сами регистрировали MCP так по умолчанию. Если она открывала запись, лист перехода и итог говорят об этом и показывают команду `echo '{"allow_notes":"true"}' | claude plugin configure mostik@mostik --values-stdin`. Сбой — остановка, прежнее не тронуто.
2. Папка скилла переносится в `<папка Claude>/mostik-backups/skills-mostik-<ГГГГММДД-ччммсс>`: вне `skills/`, иначе Claude Code нашёл бы копию как второй скилл. Не удаляется.
3. `claude mcp remove --scope user mostik`; проектные регистрации — `claude mcp remove --scope local mostik` из папки проекта. Папки проекта нет — регистрация остаётся, это сказано в итоге.
4. Из `settings.json` вырезаются только байты нашего хука с их запятой (`JSONSpan`); группа без других хуков уходит целиком. Порядок ключей, отступы, экранирование и числа остального файла не меняются. Перед записью рядом кладётся копия `settings.json.mostik-backup-<время>`. Если вырезание не сходится по смыслу с эталоном, файл пишется заново, как при установке хука. Файл-ссылка из dotfiles правится по ссылке, ссылка остаётся.

Сбой на шагах 2–4 не останавливает остальные: каждый касается только своей записи. Повторное нажатие строит план заново по файлам — сделанное в него не попадает. Без команды `claude` файлы (шаги 2 и 4) Mostik снимает сам, а команды MCP показывает для Терминала; если и плагина ещё нет, прежнее не снимается вовсе.

Проверки — `Sources/MostikCoreTests/ClaudePluginSetupTests.swift`: синтетические конфиги с чужими хуками и серверами, выполнение на временной папке с заглушкой вместо `claude`.

## Пакет .mcpb для Claude Desktop

`scripts/build-mcpb.py` собирает `Mostik.mcpb` (zip по спецификации MCPB, `manifest_version` 0.3):

- `manifest.json`: `server.type = binary`, `entry_point = server/mostik-mcp`, команда `${__dirname}/server/mostik-mcp`, аргумент `${user_config.mostik_app}`; список инструментов — из движка (`mcp.tools_for(..., read_only=True)`), поэтому `add_note` в нём нет; `compatibility.platforms = ["darwin"]`; значок — `Resources/AppIcon.iconset/icon_512x512.png`.
- `user_config.mostik_app` (необязательная, по умолчанию `/Applications/Mostik.app`): где лежит приложение, если не в «Программах».
- `server/mostik-mcp` — запускалка: берёт путь из настройки, затем `/Applications/Mostik.app` и `~/Applications/Mostik.app`, сверяет bundle id `app.mostik.mac` и запускает `Contents/Resources/bin/mostik mcp --read-only`. Spotlight не спрашивает: он находит и старые копии из архивов.

**Предложений в пакете нет — так задумано.** Запускалка не передаёт `--proposals`: пакет обещает «только чтение», его список инструментов статичен (в манифесте `.mcpb`), а Mostik не видит, установлен ли пакет. Поэтому `propose_*` и `list_proposals` Claude Desktop не получает даже при включённой настройке «Агент может предлагать действия», и `proposalsReachable` пакет не учитывает: подсказка в Настройках о том, что предложения агенту недоступны, для Claude Desktop верна. Предложения — через плагин Claude Code или Codex.

`bundle.sh` кладёт пакет в `Contents/Resources/integrations/claude-desktop/Mostik.mcpb`; `release.sh` пересобирает его с версией выпуска и кладёт копию `Mostik-<версия>.mcpb` рядом с `.dmg`. Сборка воспроизводима: фиксированное время в zip.

Пакет **не подписан** (`mcpb sign` не используется): Claude Desktop ставит его с предупреждением. Манифест проверен официальным CLI: `npx -y @anthropic-ai/mcpb validate manifest.json` — «Manifest schema validation passes!».

Строка «Claude Desktop» в Настройках → Агенты открывает пакет именно в Claude Desktop (`com.anthropic.claudefordesktop`); установку подтверждает пользователь в его окне. Установлен ли пакет, Mostik не видит — в папку расширений Claude Desktop он не заглядывает. Поэтому после первого открытия пакета Mostik запоминает это (`agentTools.claudeDesktopOpened` в настройках приложения) и в тексте согласия на запись встречи считает облачного агента подключённым. Удаляется пакет в Claude Desktop → Настройки → Расширения.

**Приватность.** Сервер работает на этом Mac и только читает, но всё, что Claude прочитает через него по запросу (расшифровки с именами говорящих, названия встреч, участники), Claude Desktop отправит в облако Anthropic вместе с разговором. Об этом говорят подсказка строки, её пояснение и `long_description` манифеста.
