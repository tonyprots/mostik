<div align="center">

<img src="Resources/AppIcon.iconset/icon_256x256.png" width="88" height="88" alt="Mostik app icon: a sound wave next to a text cursor">

<h1>Speak the way you think.<br>Mostik writes it clean.</h1>

Dictation in any app and meeting transcription for Mac.<br>
More than 50 languages, free, no word limit. Your audio never leaves your Mac.

<a href="https://github.com/tonyprots/mostik/releases/latest"><img src="docs/media/download-en.png" height="48" alt="Download Mostik for Mac"></a>

or with one command in Terminal:

```bash
curl -fsSL https://tonyprots.github.io/mostik/install.sh | bash
```

<sub>Apple silicon (M1 or later) · macOS 14.2 or later · MIT licence · [Русская версия](README.ru.md)</sub>

<img src="docs/media/hero-en.gif" width="880" alt="You say: Um, hi! Let’s meet on Wednesday, no wait, Thursday at three. I’ll, uh, send the estimate tomorrow, vera sokolov is on it. Mostik writes in Mail: Hi! Let’s meet on Thursday at three. I’ll send the estimate tomorrow, Vera Sokolova is on it.">

Mostik drops “um” and “uh” by itself and takes names from your glossary. Slips like “Wednesday, no wait” are fixed by polishing, which you can turn on.

</div>

<br>

<table>
<tr>
<td width="33%" valign="top"><b>Clean text</b><br><br>Pauses and filler words don’t make it into your email. The punctuation is already there.</td>
<td width="33%" valign="top"><b>The right model for your language</b><br><br>Whisper for English, Parakeet for German, French, Spanish and seven more, GigaAM for Russian. We <a href="docs/bench.md#какая-модель-лучше-слышит-ваш-язык">measured</a> before choosing.</td>
<td width="33%" valign="top"><b>Your names and terms</b><br><br>Fix a word, click Remember, and Mostik spells it right from then on.</td>
</tr>
<tr>
<td valign="top"><b>Dictation and meetings together</b><br><br>The same app records your calls, labels the speakers and writes a summary with tasks.</td>
<td valign="top"><b>Audio stays on your Mac</b><br><br>Speech is recognised on your computer. Mostik has no servers of its own and no analytics.</td>
<td valign="top"><b>All of it is free</b><br><br>No paid tier, no account, no word limit. The code is open.</td>
</tr>
</table>

## Dictate wherever your cursor is

Hold the right ⌥, speak, let go. The text appears in your email, chat, document or terminal.

<p align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/en/dictation-dark.png">
  <img src="docs/images/en/dictation.png" width="880" alt="Dictation tab: the clean text of an email, and below it what was actually said, with the ums and a slip">
</picture></p>

- **Spoken rules.** “New paragraph” starts a paragraph, “scratch that” removes the last sentence. No AI needed; works in English and Russian.
- **Polishing, if you want it.** Mostik fixes slips and sets the tone: business-like in Mail, brief in Slack. A local model does it, or your own Claude Code or Codex.
- **Translation.** Speak your language and get English in the field: press ⌃⌘E before you dictate. The polishing model does the translating.
- **Nothing gets lost.** Esc cancels a dictation, ⌃⌘Z removes what was pasted, and cancelled text stays in the history for 7 days.
- **Two languages.** Pick a second one in Settings, and Mostik recognises it from the first seconds of speech.

## Meetings you can come back to

Mostik records your microphone and the call on separate tracks. It works with Zoom, Google Meet and any other app that plays sound. No bot joins the call.

<p align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/en/meeting-dark.png">
  <img src="docs/images/en/meeting.png" width="880" alt="Summary of a meeting called Website launch: a short overview, your own notes, tasks with owners and what was discussed">
</picture></p>

- **A transcript with speakers.** Fix names right in the text, or click a timestamp to hear that moment.
- **A summary that fits the meeting.** Stand-up, 1:1, retro or client call: decisions, tasks and dates, linked to what was said. It needs the local model, or your own Claude Code or Codex.
- **Questions across the archive.** “What did we decide about the form?” The local model answers with links to the passages; without it, Mostik shows the passages it found.
- **A brief before the next call.** With a calendar connected, Mostik reminds you where you left off and who promised what.
- **Recordings you already have.** Drop an audio or video file on the window and get the same transcript.

## A glossary that learns from you

<p align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/en/glossary-dark.png">
  <img src="docs/images/en/glossary.png" width="880" alt="My words in the glossary: how each word is spelled and how recognition hears it">
</picture></p>

Names and projects come from your calendar and note folders; you add the rest with one click. Correct the same word twice, and Mostik offers to remember it. Words from Handy, Wispr Flow or a CSV file can be imported.

Want it stricter? Download a second model: it rechecks English or Russian speech and marks the words the two models disagree on. If Claude or Codex polishes your text, it picks the word that fits the meaning.

## What stays on your Mac and what leaves it

| | Where it goes |
|---|---|
| Audio of dictations and meetings | Nowhere, it stays on your Mac |
| Text | Nowhere, until you turn on Claude or Codex and give consent |
| Connected agents and calendars | If you connect them: an agent reads transcripts and sends them to its own service; your calendar service provides the list of meetings |
| Update check | Once an hour, to GitHub |
| Models | Downloaded from Hugging Face when you click |

macOS itself blocks network access for speech recognition: that process cannot open any connection, and Mostik checks the block at every launch. “Send nothing” in Settings pauses Claude and Codex, agents, online calendars and your after-meeting command with one switch.

Mostik never types into password fields. [PRIVACY.md](PRIVACY.md) has the full list of what is stored where and what leaves the Mac.

## If you work with an agent

Mostik installs as a plugin in **Claude Code** and **Codex**, and as a package in Claude Desktop. Your agent can find a meeting, prepare you for the next one and use your project’s terms. By default it can only read, and it never sees meetings marked sensitive.

- **CLI and MCP server:** `mostik search`, `mostik meetings`, `mostik mcp`.
- **Terms from your code:** names from the open repository are spelled as in the code, `parakeet_tdt` for example.
- **A task instead of a stream of thought:** ⌃⌘J turns a dictation into a task with a goal and acceptance criteria.
- **tmux:** text goes straight into your agent’s pane, and “send” at the end presses Enter.

[How to connect](docs/guide.md#coding-agents)

## Install

```bash
curl -fsSL https://tonyprots.github.io/mostik/install.sh | bash
```

The [script](scripts/install.sh) downloads the latest release, checks its signature and puts Mostik in Applications. On first launch Mostik asks for permissions and downloads the model for your language, 0.7 to 1.6 GB. After that it updates itself while you are away from your Mac.

<details>
<summary><b>Installing from the .dmg, and the “Mostik” Not Opened window</b></summary>

<br>

Mostik is signed with the project’s own certificate rather than through Apple, so macOS asks for confirmation once after a browser download.

1. Download the `.dmg` from [Releases](https://github.com/tonyprots/mostik/releases/latest) and drag Mostik to Applications.
2. Open Mostik. In the “Not Opened” window click **Done**, not Move to Trash.
3. Open **System Settings → Privacy & Security**, scroll down to **Security** and click **Open Anyway**.
4. Confirm with your password or Touch ID.

The button stays there for about an hour after the blocked launch. If it is gone, open Mostik again. Updates install without this window.

</details>

<details>
<summary><b>Which permissions it needs and why</b></summary>

<br>

| Permission | Why | When it is asked |
|---|---|---|
| Microphone | dictation and your side of a meeting | on first launch |
| Accessibility | to hear the dictation key and paste text | on first launch |
| System audio recording | the other side of a call | on your first meeting recording |
| Screen recording | snapshots of the call window and who is speaking in it | only if you turn snapshots on |
| Calendars | meeting titles and attendees | only if you choose macOS calendars |

</details>

<details>
<summary><b>How much space the models take</b></summary>

<br>

| Dictation language | Model | Size |
|---|---|---|
| English and most other languages | Whisper Turbo | 1.6 GB |
| German, French, Spanish, Italian, Polish, Dutch, Czech, Slovak, Croatian, Romanian | Parakeet v3 | 0.7 GB |
| Russian | GigaAM v4 | about 1 GB |

Optional: 3.6 GB for polishing and summaries on the Mac itself, 0.7 GB for rechecking English, 1.6 GB for rechecking Russian. Dictating in two languages at once also needs Whisper Turbo, which tells them apart.

</details>

## When something else fits better

- **macOS Dictation** is already on your Mac. It is enough if you dictate now and then and don’t record meetings.
- **Wispr Flow** is handier if you also dictate on your phone or on Windows. It recognises speech on its servers.
- **Handy** is simpler and local too, and also runs on Windows and Linux. It doesn’t record meetings.

Choose Mostik if you want clean text, your own glossary and meetings in one app, and your audio kept to yourself.

## FAQ

**Is it really free?**
Yes. It is open source under the MIT licence, with no account and no paid tier.

**Do I need an AI subscription?**
No. Recognition, the glossary and meeting transcripts work without one. Polishing and summaries can run on a local model.

**Which languages can I dictate in?**
More than 50, including Spanish, German, French, Portuguese, Italian, Polish, Ukrainian, Turkish, Japanese, Chinese and Korean. Accuracy depends on the language, and rarer ones get more mistakes. We have [measured](docs/bench.md#какая-модель-лучше-слышит-ваш-язык) about fifteen. Spoken rules, voice actions and the second-model check work in English and Russian so far. The interface is in those two as well.

**Does it work offline?**
Yes, once the models are downloaded. Claude, Codex, calendars and updates need a connection.

**Does it work on Intel Macs?**
No. The models run on MLX and CoreML, which need Apple silicon.

**Should I tell people I’m recording?**
Yes. By pressing Record you confirm that everyone knows. Mostik can copy a notice for the meeting chat.

**Where is my data?**
In `~/Library/Application Support/Mostik/`, as ordinary files.

## More

[Full guide](docs/guide.md) · [Keyboard shortcuts](docs/guide.md#keyboard-shortcuts) · [Build from source](docs/guide.md#build-from-source) · [Architecture](docs/architecture.md) · [What’s new](CHANGELOG.md) · [Security](SECURITY.md)

Bug reports and ideas are welcome in [Issues](https://github.com/tonyprots/mostik/issues), and so are pull requests.

Made by Anton Protsenko, [tonyprots.ru](https://tonyprots.ru). [MIT licence](LICENSE).
