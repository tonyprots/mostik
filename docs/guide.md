# Mostik: the full guide

For a short introduction and installation, see the [README](../README.md). This page covers every feature in detail, the shortcuts and building from source.

- [Dictation](#dictation)
- [Glossary](#glossary)
- [Meetings](#meetings)
- [Styles, translation and voice commands](#styles-translation-and-voice-commands)
- [Coding agents](#coding-agents)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Build from source](#build-from-source)

## Dictation

- **Recognised while you talk.** Mostik transcribes your speech in short windows as you go. After you release the
  key, it finishes the text, rechecking it if you downloaded a second model and polishing it if you turned that on, and pastes it.
- **An optional second model.** Settings → Recognition → “Second pass for terms” shows its size and downloads it when you turn it on. In its own process (Whisper Turbo for Russian, Parakeet
  TDT v3 for English) it rechecks what the main model heard. Where the two disagree, the word is marked in the history: **Remember** fixes it and adds it to your
  glossary, **Dismiss** stops Mostik from suggesting that pair again.
- **Speech rules.** Say "new paragraph", "new line" or "scratch that", and Mostik breaks the line or removes the
  last sentence. These work even with polishing off. "First, second" can become a list and spoken numbers digits,
  if you turn that on. The spoken rules and the second model work in English and Russian so far.
- **More than 50 languages.** Whisper Turbo recognises English and most other languages; Parakeet v3
  handles German, French, Spanish, Italian and six more European languages; GigaAM v4, a model built
  for Russian, recognises Russian. If you dictate in two languages, pick a second one and Mostik tells them apart
  from the first seconds of speech.

<img src="images/en/hud-recording.png" width="460" alt="Mostik recording pill at the bottom of the screen: a waveform, the timer, 'Release right Option' and 'Cancel esc' hints, and the language switch EN">

**Text goes where your cursor is.** Hold the right ⌥ and talk, or press ⌥Space to start and stop hands-free.
Mostik remembers the field you started in: if the focus moved elsewhere, the text waits in the clipboard instead of
landing in the wrong window. Esc cancels at any stage, and in the first 3 seconds after a paste it restores the
field. ⌃⌘Z undoes the last paste, ⌃⌘R swaps in the raw transcript. Nothing is typed into a password field.

## Glossary

- **My words.** The Glossary opens on your own words. Each entry has two columns, "how it is spelled" and "how recognition hears it".
  Replacement works on whole words, and the longer rule wins.
- **Names and projects** come from your calendar (meetings and attendees) and from folders of notes you add.
- **Terms from your code** (developer option, off by default). Turn on “Terms from code” in Settings, and Mostik
  takes the open repository's identifiers, README headings and dependencies, so `parakeet_tdt` comes out spelled as
  in the code.
- **It learns from your edits.** For a minute after pasting, Mostik compares the field with what it typed (password
  fields are never read). Correct a word the same way a second time, and it offers to remember it. Only what you confirm
  goes into the glossary.
- **Import** your words from Handy, Wispr Flow, a CSV file or the clipboard, with a preview of what is new: press “Import words…” in My words.

<img src="images/en/hud-learn-suggestion.png" width="480" alt="Mostik suggestion card: You corrected this twice, cloud code to Claude Code, with No and Remember buttons">

## Meetings

- **Two tracks.** Your microphone and the call audio are recorded separately. Works with Zoom, Google Meet, Yandex
  Telemost and any other app that plays sound. Mostik does not join the call as a bot.
- **A transcript with speakers.** Name them in place; voice memory can suggest names next time (off by default,
  behind a consent screen).
- **Marks and a live draft** during the call, a "text only" mode that discards the audio, and a meeting folder in an
  open format: `meeting.md`, `transcript.json`, `notes.md`.
- **Summaries that fit the meeting:** templates for a stand-up, a 1:1, a retro and a client call, plus formal minutes,
  tasks with owners and follow-up drafts. They are made by the local model or by Claude or Codex with your consent. Nothing is
  sent or created on its own.
- **Call slides.** On by default once Mostik has Screen Recording access; turn them off in Settings → Meetings or during a meeting. Every 3 seconds Mostik looks at the call window and saves a frame when the slide changes, even if the call is on another desktop. Other windows are never captured: in a browser only while the call tab is open, a messenger’s window only while the call is in that messenger. If that window shows your chats, Mostik asks first: click “Capture here too” during the call, or turn slides on yourself in Settings. Chats may then end up in the slides, and Mostik says so during the recording and on the meeting page. If slides aren’t being captured, it says why there too. The meeting page shows the frames in time order. Click one to enlarge it, play the recording from that moment or jump to the transcript; ⌫ moves an extra slide to the Trash.
- **In-person meetings.** Open the list next to “Record meeting” and choose “In-person meeting” to record with a shared microphone. Mostik separates speakers on-device when diarization is available. You can name them afterwards.
- **Notes and live transcript.** While a meeting is being recorded, its page shows the time, Pause, Finish and a note field that grows as you type: Return saves the note at the second you started typing. The live transcript runs right below it; on Macs with 8 GB of memory it is off until you turn it on there. Retries reuse the meeting’s dictionary. Timestamped notes and unfinished drafts remain in the meeting folder.
- **Ask.** The “Ask or find…” field above the list (or ⌘K) answers across the archive; the field in a meeting answers from that meeting only. Answers link to passages you can open and play. The local model answers by default; without it, Mostik shows the matching passages instead of guessing. A cloud AI answers only if you turn on “Cloud AI for questions” and gave the cloud meeting consent; this-Mac-only meetings never go to the cloud. A finished meeting can also draft an email from its summary and tasks.
- **Suggestions.** Above the meeting list, “Suggestions: N”: after transcription Mostik finds tasks from the summary (Keep or Not a task), new glossary terms and speaker names from call-window hints; before a calendar meeting a quiet brief lands there too. Nothing runs until you press Accept. Switches in Settings → Meetings: “Suggestions after a meeting” and “Pre-meeting brief”; notifications only in working hours.
- **A brief before the next call.** With a calendar connected, Mostik writes a Markdown file to `briefs/` 10 minutes
  before a meeting: what was agreed last time and who promised what. Your agent can read it through MCP.

<img src="images/en/meeting.png" width="880" alt="Mostik meeting summary: a short overview, notes built from the user's marks, tasks and what was discussed">

## Styles, translation and voice commands

<img src="images/en/settings-text.png" width="460" align="right" alt="Mostik Text settings: polishing on this Mac with the Business style, speech rules, text around the cursor, and per-app scenarios for Slack, Mail and a task for an agent">

- **A style per app.** Plain, Business, Brief or List: brief in Slack, business-like in Mail. Scenarios set the
  language, style and translation for an app or a site.
- **Polish on your terms:** a local model (Gemma 4 E2B on MLX) that keeps text on the Mac, or Claude through your own
  `claude -p` or Codex through `codex exec`, only after you agree.
- **Translate** what you say into English with one shortcut.
- **Voice commands** turn a sentence into a calendar event, a reminder or an email draft (enable in Settings).
- **A task for your agent:** the dictation becomes a task with a goal, context and acceptance criteria.

<br clear="right">

## Coding agents

<img src="images/en/agent-tools-install-claude.png" width="420" align="right" alt="The Mostik plugin for Claude Code: the two claude plugin commands Mostik runs, shown before anything changes">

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
  [agents-codex.md](agents-codex.md).
- **Claude Desktop:** Install… opens `Mostik.mcpb` (built with the app, unsigned) in Claude Desktop — a read-only
  meetings server that runs from the installed Mostik.app. What Claude reads through it goes to Anthropic's cloud
  with the conversation.
- **tmux.** Dictation can go straight into the pane where your agent runs, and "send" at the end presses Enter.

Meetings marked sensitive are invisible to agents.

<br clear="right">

For a read-only agent connection, copy the read-only MCP configuration in Settings or run `mostik mcp --read-only`.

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

Build the `.app` with an embedded Python, as in a release ([packaging.md](packaging.md)):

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

Screens with demo data, as in the README:

```bash
swift run MostikSnapshots /tmp/mostik-snapshots --lang en
```

The app is Swift and SwiftUI; the engine is Python. How it fits together: [architecture.md](architecture.md).
The full feature reference is in Russian: [guide.ru.md](guide.ru.md).
