<div align="center">

<img src="Resources/AppIcon.iconset/icon_256x256.png" width="96" height="96" alt="Mostik app icon: a sound wave next to a text cursor">

# Mostik

**Free, open-source dictation and meeting transcription for Mac.**

Hold the right ⌥, speak, let go: the text lands at your cursor, in any app.
Recognition runs on your Mac, Mostik learns your names and terms, transcribes your calls,
and lets you set how the text comes out in each app.

[![Latest release](https://img.shields.io/github/v/release/tonyprots/mostik?color=2b6b61&label=release)](https://github.com/tonyprots/mostik/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/tonyprots/mostik/total?color=2b6b61)](https://github.com/tonyprots/mostik/releases)
[![macOS 14.2+](https://img.shields.io/badge/macOS-14.2%2B-2b6b61?logo=apple&logoColor=white)](#requirements)
[![Apple silicon](https://img.shields.io/badge/Apple_silicon-M1_and_later-2b6b61)](#requirements)
[![On-device speech recognition](https://img.shields.io/badge/speech_recognition-on_your_Mac-2b6b61)](PRIVACY.md)
[![MIT licence](https://img.shields.io/badge/licence-MIT-1a1d1c)](LICENSE)
[![CI](https://github.com/tonyprots/mostik/actions/workflows/ci.yml/badge.svg)](https://github.com/tonyprots/mostik/actions/workflows/ci.yml)

<a href="https://github.com/tonyprots/mostik/releases/download/v0.1.0/mostik-promo.mp4"><img src="docs/media/hero.gif" width="720" alt="Mostik demo: you dictate a prompt to your coding agent and say parakeet_tdt; plain dictation types parakeet, Mostik types parakeet_tdt"></a>

<sub>A few seconds from the 1:03 film. Watch the whole thing with sound: <a href="https://github.com/tonyprots/mostik/releases/download/v0.1.0/mostik-promo.mp4">MP4, 16:9</a>.</sub>

**[Download for Mac](https://github.com/tonyprots/mostik/releases/latest)** · [Install](#install) · [Privacy](#privacy) · [FAQ](#faq) · [Русская версия](README.ru.md)

</div>

---

## Quick start

**Apple silicon (M1 or later), macOS 14.2+.** Dictate in [more than 50 languages](#faq). No Mostik
account is needed.

```bash
curl -fsSL https://tonyprots.github.io/mostik/install.sh | bash
```

On first launch, grant the requested permissions and download a speech model. Open a text field, hold the right
⌥, speak and release it. Mostik finishes processing and inserts the text. Optional polishing and rechecking can
take additional time.

[Manual installation and permissions](#install) · [Model sizes](#requirements) · [Privacy](#privacy)

## Why Mostik

Typing is slow, and voice is faster. But ordinary dictation trips on the words that matter most: a colleague's
name, a project, a term from your code. You end up fixing them by hand.

Mostik is dictation for macOS built to get those words right. A glossary learns your names, projects and terms, and, for developers, the
identifiers of the repository you have open. If you like, download a second model: it checks the first one and marks the
words they disagree on. The same app records your calls, with you and the other side on
separate tracks, and gives you a transcript with speakers. Styles, translation and voice commands let you set it up
your way. Recognition runs on the Mac: your audio never leaves it.

## Features

### Dictation with a second check

<img src="docs/images/en/main-dictation.png" width="880" alt="Mostik Dictation tab: a dictated prompt for Claude Code with parakeet_tdt and warm_mic highlighted, and an Unsure words card offering Dismiss or Remember for each">

- **Recognised while you talk.** Mostik transcribes your speech in short windows as you go. After you release the
  key, it finishes the text, rechecking it if you downloaded a second model and polishing it if you turned that on, and pastes it.
- **An optional second model.** It is a separate download in Settings → Privacy & Data → Advanced. In its own process (Whisper Turbo for Russian, Parakeet
  TDT v3 for English) it rechecks what the main model heard. Where the two disagree, the word is marked in the history: **Remember** fixes it and adds it to your
  glossary, **Dismiss** stops Mostik from suggesting that pair again.
- **Speech rules.** Say "new paragraph", "new line" or "scratch that", and Mostik breaks the line or removes the
  last sentence. These work even with polishing off. "First, second" can become a list and spoken numbers digits,
  if you turn that on. The spoken rules and the second model work in English and Russian so far.
- **More than 50 languages.** Whisper Turbo recognises English and most other languages; Parakeet v3
  handles German, French, Spanish, Italian and six more European languages; GigaAM v4, a model built
  for Russian, recognises Russian. If you dictate in two languages, pick a second one and Mostik tells them apart
  from the first seconds of speech.

<img src="docs/images/en/hud-recording.png" width="460" alt="Mostik recording pill at the bottom of the screen: a waveform, the timer, 'Release right Option' and 'Cancel esc' hints, and the language switch EN">

**Text goes where your cursor is.** Hold the right ⌥ and talk, or press ⌥Space to start and stop hands-free.
Mostik remembers the field you started in: if the focus moved elsewhere, the text waits in the clipboard instead of
landing in the wrong window. Esc cancels at any stage, and in the first 3 seconds after a paste it restores the
field. ⌃⌘Z undoes the last paste, ⌃⌘R swaps in the raw transcript. Nothing is typed into a password field.

### It learns your words

<img src="docs/images/en/main-glossary-personal.png" width="880" alt="Mostik Glossary tab: Mostik listens for 16 words grouped into names, projects, tech terms, acronyms and code words; sources are the mostik repository, a notes folder, the calendar and the personal glossary with warm_mic, SwiftPM, diarization and parakeet_tdt">

- **Personal glossary.** Each entry has two columns, "how it is spelled" and "how recognition hears it".
  Replacement works on whole words, and the longer rule wins.
- **Names and projects** come from your calendar (meetings and attendees) and from folders of notes you add.
- **Terms from your code** (developer option, off by default). Turn on “Terms from code” in Settings, and Mostik
  takes the open repository's identifiers, README headings and dependencies, so `parakeet_tdt` comes out spelled as
  in the code.
- **It learns from your edits.** For a minute after pasting, Mostik compares the field with what it typed (password
  fields are never read). Correct the same word twice in a week, and it offers to remember it. Only what you confirm
  goes into the glossary, and learning can be turned off.
- **Import** your words from Handy, Wispr Flow, a CSV file or the clipboard, with a preview of what is new.

<img src="docs/images/en/hud-learn-suggestion.png" width="480" alt="Mostik suggestion card: You corrected this twice, cloud code to Claude Code, with No and Remember buttons">

### Meetings, transcribed

<img src="docs/images/en/main-meetings-speakers.png" width="880" alt="Mostik Meetings tab: a 30-minute call called Project glossary sync; the speakers Me, Anna, Speaker 2 and Vera, with a suggestion that Speaker 2 sounds like Boris, above a transcript with timestamps and two pinned marks">

- **Two tracks.** Your microphone and the call audio are recorded separately. Works with Zoom, Google Meet, Yandex
  Telemost and any other app that plays sound. Mostik does not join the call as a bot.
- **A transcript with speakers.** Name them in place; voice memory can suggest names next time (off by default,
  behind a consent screen).
- **Marks and a live draft** during the call, a "text only" mode that discards the audio, and a meeting folder in an
  open format: `meeting.md`, `transcript.json`, `notes.md`.
- **Summaries that fit the meeting:** templates for a stand-up, a 1:1, a retro and a client call, plus formal minutes,
  tasks with owners and follow-up drafts. They are made by the local model or by Claude or Codex with your consent. Nothing is
  sent or created on its own.
- **In-person meetings.** Choose room recording for a shared microphone. Mostik separates speakers on-device when diarization is available. You can name them afterwards.
- **Meeting vocabulary and notes.** Pin expected spellings before recording. Retries reuse the meeting’s dictionary. Timestamped notes and unfinished drafts remain in the meeting folder.
- **Ask.** The “Ask about your meetings…” field above the list (or ⌘K) answers across the archive; the field in a meeting answers from that meeting only. Answers link to passages you can open and play. The local model answers by default; without it, Mostik shows the matching passages instead of guessing. A cloud AI answers only if you turn on “Cloud AI for questions” and gave the cloud meeting consent; this-Mac-only meetings never go to the cloud. A finished meeting can also draft an email from its summary and tasks.
- **Suggestions.** Above the meeting list, “Suggestions: N”: after transcription Mostik finds tasks from the summary (Keep or Not a task), new glossary terms and speaker names from call-window hints; before a calendar meeting a quiet brief lands there too. Nothing runs until you press Accept. Switches in Settings → Meetings: “Suggestions after a meeting” and “Pre-meeting brief”; notifications only in working hours.
- **A brief before the next call.** With a calendar connected, Mostik writes a Markdown file to `briefs/` 10 minutes
  before a meeting: what was agreed last time and who promised what. Your agent can read it through MCP.

<img src="docs/images/en/main-meetings-summary-sections.png" width="880" alt="Mostik meeting summary: a short overview of the call, sections with timestamps, a decision, and notes built from the user's marks">

### Make it yours

<img src="docs/images/en/settings-text.png" width="460" align="right" alt="Mostik Text settings: polishing on this Mac with the Business style, speech rules, text around the cursor, and per-app scenarios for Slack, Mail and a task for an agent">

- **A style per app.** Plain, Business, Brief or List: brief in Slack, business-like in Mail. Scenarios set the
  language, style and translation for an app or a site.
- **Polish on your terms:** a local model (Gemma 4 E2B on MLX) that keeps text on the Mac, or Claude through your own
  `claude -p` or Codex through `codex exec`, only after you agree.
- **Translate** what you say into English with one shortcut.
- **Voice commands** turn a sentence into a calendar event, a reminder or an email draft (enable in Settings).
- **A task for your agent:** the dictation becomes a task with a goal, context and acceptance criteria.

<br clear="right">

### For your coding agent

<img src="docs/images/en/agent-tools-install-claude.png" width="420" align="right" alt="The Mostik plugin for Claude Code: the two claude plugin commands Mostik runs, shown before anything changes">

- **CLI.** `mostik history`, `doubts`, `meetings`, `search`, `glossary`, `calendar`: every answer is one JSON
  envelope, and errors carry the command to run next.
- **MCP server.** `mostik mcp` gives an agent your meetings, calendar, open action items, briefs, digests, the glossary
  and recent unsure words, plus `mostik://meeting/{id}` resources and brief, debrief and weekly-digest prompts. Long
  answers are capped at 40,000 characters and come with a cursor to continue. Unsure words come only from terminals
  and code editors, with 60 characters of context, unless the agent asks for more. Agents can add notes to a meeting
  and change nothing else. If you turn on “The agent may suggest actions” (off by default), the MCP
  connection also gets `propose_close_action`, `propose_glossary_term`, `propose_speaker_name`, `propose_recording`
  and `list_proposals`: they only queue a suggestion, and you accept or reject it in Mostik. Connections made from
  Mostik and the Claude plugin run with `--proposals` (`mostik mcp --read-only --proposals`; the plugin adds its
  `allow_notes` option): meetings stay read-only, proposals appear only with the setting on, in a new agent session.
  Plain `--read-only` (older connections and the Claude Desktop package) has no proposal tools; Settings show how to
  update. An expired proposal (recording after 10 minutes, brief after 3 hours, agent's after a week) never runs.
- **Claude Code plugin** — the main way to connect Claude Code. Connect… runs `claude plugin marketplace add` for the
  local marketplace shipped inside the app (`integrations/claude-plugin`) and `claude plugin install mostik@mostik`:
  the `/mostik` skill (pre-meeting brief and debrief), the meetings MCP and a session-start hook with the current
  project's glossary. Claude Code reads the plugin from the app in place, so the skill and tool list update with
  Mostik. Its MCP is read-only (plus proposals, if you allow them) until you turn on the plugin's `allow_notes`
  option. The sheet shows every command before it runs; without the `claude` command it shows them for Terminal
  instead.
- **Switch to plugin.** If Claude Code was connected the old way (skill folder, `claude mcp add`, hook in
  `settings.json`), one button installs the plugin first and then removes only Mostik's own entries: the skill
  folder goes to a dated backup in `~/.claude/mostik-backups/`, `claude mcp remove` drops the `mostik` server, and
  the Mostik hook is cut out of `settings.json` after a backup copy — other hooks, servers and keys stay byte for
  byte; if the cut can't be matched, the whole file is rewritten (sorted keys) and the backup copy stays next to it.
  The plugin is installed read-only even if the old registration could write notes (older builds registered it
  without `--read-only` by default); the sheet shows the command to turn on `allow_notes` if you want writing.
  Only a user-level plugin install counts as connected: one installed with `--scope local` in a single project
  doesn't.
- **Codex plugin — the main route.** Connect… runs `codex plugin marketplace add` for the local marketplace inside
  the app (`integrations/codex-plugin`) and `codex plugin add mostik@mostik`: the `mostik` skill, a read-only
  meetings MCP (plus proposals, if you allow them) and the same session-start hook as Claude Code. Codex keeps its own copy of the plugin, so after a
  Mostik update the app lays down a fresh copy with the same command; if the app moved, the row offers Update….
  The plugin's MCP and hook find Mostik.app in `/Applications` or `~/Applications`; Codex runs the plugin's hook
  only after you trust it in `/hooks`. Remove… runs `codex plugin remove` and `codex plugin marketplace remove`.
- **Switch Codex to the plugin.** If Codex was connected the old way, one button installs the plugin first, then
  removes only Mostik's own entries: the `~/.codex/skills/mostik` folder goes to a dated backup, the Mostik hook is
  cut out of `hooks.json` and the marked `[mcp_servers.mostik]` block out of `config.toml`, each after a backup
  copy. Other servers, comments, Codex's own entries and line endings stay as they are; a `mostik` server with a
  foreign command is left alone. Without the `codex` command the old route stays: the app writes the skill, the
  hook and the read-only MCP block (with proposals) to `~/.codex` itself, showing every file first. Details:
  [docs/agents-codex.md](docs/agents-codex.md).
- **Claude Desktop:** Install… opens `Mostik.mcpb` (built with the app, unsigned) in Claude Desktop — a read-only
  meetings server that runs from the installed Mostik.app. What Claude reads through it goes to Anthropic's cloud
  with the conversation.
- **tmux.** Dictation can go straight into the pane where your agent runs, and "send" at the end presses Enter.

Meetings marked sensitive are invisible to agents.

<br clear="right">

For a read-only agent connection, copy the read-only MCP configuration in Settings or run `mostik mcp --read-only`.

## Install

**One command** in Terminal:

```bash
curl -fsSL https://tonyprots.github.io/mostik/install.sh | bash
```

The script downloads the latest `.dmg` from GitHub Releases, checks that the app is signed by the pinned
"Mostik Release" certificate, and only then copies Mostik to Applications and opens it. If the signature does not match, it
installs nothing. Because `curl` does not mark the file as downloaded from the internet, macOS opens the app without
the Gatekeeper prompt. The script uses only tools that ship with macOS: [scripts/install.sh](scripts/install.sh).

If you work with a coding agent, tell Claude Code or Codex: *Install Mostik: `curl -fsSL https://tonyprots.github.io/mostik/install.sh | bash`*.

**Or install the `.dmg` by hand.** The first launch needs one extra step:

> [!IMPORTANT]
> On first open macOS shows **"Mostik" Not Opened** with two buttons, **Move to Trash** and **Done**.
> Click **Done**, not Move to Trash. Then:
>
> 1. Download the `.dmg` from [GitHub Releases](https://github.com/tonyprots/mostik/releases/latest) and drag Mostik
>    to Applications first.
> 2. Open Mostik from Applications. In the "Not Opened" window, click **Done**.
> 3. Open **System Settings → Privacy & Security** and scroll down to **Security**. Next to
>    "Mostik was blocked to protect your Mac", click **Open Anyway**.
> 4. Confirm **Open Anyway** and enter your password or use Touch ID.
>
> You do this once. Mostik is signed with the project's own certificate rather than through Apple, so macOS asks for
> confirmation the first time. Updates are signed with the same certificate and install without this window.
> The Open Anyway button stays in Privacy & Security for about an hour after the blocked launch; if it is gone,
> open Mostik again and repeat step 3. On macOS 15 Sequoia and later, Control-clicking the app no longer does this.

On first launch Mostik shows which models it needs and how much they weigh, and downloads them from huggingface.co
when you click. After that it checks for updates once a day, downloads a new version by itself and installs it when you are away from
your Mac and nothing is being dictated, recorded or transcribed. To get it sooner, click **Update** in the menu or the window.
Every release is signed with the same certificate, so macOS keeps your permissions. Details:
[docs/release.md](docs/release.md).

### Requirements

- A Mac with Apple silicon (M1 or later). Intel Macs are not supported: the models run on MLX and CoreML.
- macOS 14.2 or later, the first version that can record other apps' audio without screen recording.
- Disk space for the speech model of your language: 1.6 GB for English and most languages, about 1 GB for Russian, 0.7 GB for
  German, French, Spanish, Italian, Polish, Dutch, Czech, Slovak, Croatian and Romanian. The second pass for English (0.7 GB) and the local polish model (3.6 GB) are optional.

The interface is in English and Russian and follows your system language.

### Permissions

Mostik asks only for what the features you turn on need.

| Permission | Why | When it is asked |
|---|---|---|
| Microphone | dictation and your side of a meeting | on first launch |
| Accessibility | to hear the dictation key, paste text and see where to paste it | on first launch |
| System audio recording | the other side of a meeting | on your first meeting recording |
| Screen recording | snapshots of the call window | requested when you enable snapshots; not needed for dictation |
| Calendars | meeting titles and attendees from the macOS calendars you pick | only if you choose that source |

## Privacy

<img src="docs/images/en/settings-privacy.png" width="560" align="right" alt="Mostik Privacy and Data settings: what leaves this Mac, with dictated text, text around the cursor and meeting transcripts all staying on this Mac, and update checks sending the version number once a day">

- **No account, no analytics, no telemetry**, no servers of our own.
- **Speech recognition runs on your Mac.** Dictation and meeting audio is never sent anywhere.
- **Text reaches the cloud only if you opt in**, and only through `claude -p` or `codex exec`: Claude Code or Codex that you
  installed and signed in to yourself. With the local model, polish and summaries work offline.
- **What does go online:** the model download from Hugging Face when you click, a daily update check (your IP address
  and the Mostik version) to GitHub Pages, and your Google or Yandex calendar if you connect it.
- History is kept for 7 days by default; dictation audio for one day, so you can re-transcribe.

The full list of what is stored where and what leaves the Mac is in [PRIVACY.md](PRIVACY.md).

<br clear="right">

## How Mostik compares

Mostik is not the only good way to dictate on a Mac. Pick by what you need:

- **macOS Dictation** is built in and free, with nothing to install. It does not know the words of your codebase,
  and it does not record meetings.
- **Cloud dictation services** such as Wispr Flow are polished and work across devices, with recognition done on
  their servers. If you already use one, Mostik can import its dictionary.
- **Local Whisper-based apps** such as Handy keep recognition on the Mac, like Mostik. Mostik can import Handy's
  words too.

What Mostik focuses on: a glossary that learns your names,
projects and code terms, meeting recording on separate tracks with speakers and summaries, settings per app, and a
CLI and MCP server so your agent can use all of it. It is free and MIT-licensed.

## FAQ

**Is it really free?**
Yes. Mostik is open source under the MIT licence, with no account and no paid tier.

**Why does macOS block the first launch?**
Releases are signed with the project's own certificate instead of a paid Apple Developer ID. A `.dmg` downloaded in a
browser therefore needs one confirmation in Privacy & Security; the one-command installer checks the signature itself
and skips that step. Updates are signed with the same certificate and install without asking again.

**Does it work on Intel Macs?**
No. The speech models run on MLX and CoreML, which need Apple silicon.

**Which languages can I dictate in?**
More than 50: English, Spanish, German, French, Portuguese, Italian, Polish, Ukrainian, Turkish, Japanese, Chinese,
Korean, Russian and others. The full list is in Settings → General → Language. Mostik starts with the language of
your Mac and downloads only the model it needs. Accuracy depends on the language: expect more
mistakes in rarer ones. We have measured about fifteen languages on open recordings. Chinese comes out in simplified characters.
Spoken rules ("new paragraph", numbers as digits), voice actions and the second-model check work in English and
Russian so far. The interface is in English and Russian.

**Do I need Claude Code or an AI subscription?**
No. Recognition, the glossary and meeting transcripts work without any model in the cloud. Polish and meeting
summaries are optional and can run on a local model.

**Does Mostik join my calls?**
No. It records your microphone and the audio your Mac plays. By pressing Record you confirm that everyone knows
the meeting is recorded; Mostik can copy a notice for the meeting chat.

**Where is my data?**
In `~/Library/Application Support/Mostik/`: history, meetings, glossaries and settings as ordinary files. Logs are in
`~/Library/Logs/Mostik/` and never leave the Mac.

## Keyboard shortcuts

| Keys | Action |
|---|---|
| Right ⌥ (hold) | Dictate while you hold it |
| ⌥Space | Start or stop dictation without holding |
| Esc | Cancel at any stage; within 3 s after a paste, restore the field. A cancelled dictation stays in History for 7 days; the pill has a Copy button |
| ⌃⌘Y | Next polish style |
| ⌃⌘E | Translate the next dictation to English |
| ⌃⌘J | Make the next dictation a task for an agent |
| ⌃⌘K | Next dictation is a voice command: event, reminder or email draft (enable in Settings) |
| ⌃⌘V | Paste the last dictation again |
| ⌃⌘Z | Undo the last paste |
| ⌃⌘R | Replace the last paste with the raw transcript |
| ⌃⌘M | Start or stop a meeting recording |

Click a dictation in the menu, or Paste in the window, to put its text into the field you were working in. The text also stays on the clipboard. Password fields and selected text are left alone.

## Build from source

You need a Mac with Apple silicon and macOS 14.2+, the Command Line Tools with Swift 6 (`xcode-select --install`;
Xcode is not required) and Python 3.14.

Command Line Tools 27 (Swift 6.4) without Xcode cannot run a plain `swift build` yet. Use `scripts/swift.sh` with the
same arguments (`scripts/swift.sh run MostikCoreTests`): it switches to the native build system and the macOS 26 SDK
only when it has to.

The engine runs in its own virtual environment:

```bash
python3.14 -m venv engine/.venv
```

```bash
engine/.venv/bin/pip install -r engine/requirements-apple.txt -r engine/requirements-test.txt
```

Run a debug build with that Python:

```bash
MOSTIK_PYTHON=engine/.venv/bin/python swift run Mostik
```

Build the `.app` with an embedded Python, as in a release ([docs/packaging.md](docs/packaging.md)):

```bash
scripts/bundle.sh
```

```bash
open dist/Mostik.app
```

This build is signed ad hoc, so macOS may ask for permissions again after a rebuild.

Tests:

```bash
swift run MostikCoreTests
```

```bash
cd engine && .venv/bin/python -m pytest tests -m "not slow"
```

Screens with demo data, as in this README:

```bash
swift run MostikSnapshots /tmp/mostik-snapshots --lang en
```

The app is Swift and SwiftUI; the engine is Python. How it fits together: [docs/architecture.md](docs/architecture.md).
The full feature reference is in Russian: [README.ru.md](README.ru.md).

## Contributing and security

Issues and pull requests are welcome. Report vulnerabilities privately as described in [SECURITY.md](SECURITY.md).
Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## Author

Made by Anton Protsenko · [tonyprots.ru](https://tonyprots.ru). MIT licence, see [LICENSE](LICENSE).
