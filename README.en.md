<p align="center">
  <img src="docs/images/icon.png" alt="Knot" width="128" />
</p>

<h1 align="center">Knot (结绳)</h1>

<p align="center">A menu-bar notebook for macOS: jot down a few keywords, and AI turns them into a complete memory saved as Markdown.</p>

<p align="center">
  <a href="https://github.com/deconrecon/knot-memo/actions/workflows/test.yml"><img alt="tests" src="https://github.com/deconrecon/knot-memo/actions/workflows/test.yml/badge.svg"></a>
  <img alt="platform" src="https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey">
  <img alt="license" src="https://img.shields.io/badge/license-MIT-green">
</p>

<p align="center"><a href="README.md">简体中文</a> · English</p>

![Capture, follow-up questions, preview](docs/images/en/flow.png)

The name comes from the ancient Chinese practice of *jiéshéng jìshì*: tying a knot in a cord to remember something.

Press a hotkey and the panel drops down from the menu bar. Type a few words such as "Wed dentist". The AI first asks for what is missing (what time? which clinic?), then writes a memory with a title, category and tags into a folder you choose. Every memory is a separate Markdown file that Obsidian, any editor, or another AI agent can read directly.

The interface is available in Simplified Chinese and English.

## Features

- **Capture** (the **Note** tab): starts as one line and grows as you type. `⌘↩` is **AI Organize**; `⌘⇧↩` is **Just Save**, which keeps your raw text without AI. Drop or paste images and files.
- **Follow-up questions**: when information is missing, the AI asks a few questions first (up to 3 rounds, configurable). Press Return for the next question, or `⌘↩` to organize with what you have. Images and files work as answers too (the AI only sees their names).
- **Preview**: shows the file name and category first. Click the title or body to edit, `⌘L` to change the category, `⌘T` to add a tag, Return to save.
- **Find**: `⌘F` opens search; the panel widens into a list on the left and the full note on the right. If nothing matches, Return turns your query into a new memory. `⌘E` edits the title and body in place; right-click to reveal a memory in Finder, archive it (undoable) or move it to the Trash. Tables in a note are shown as tables and scroll sideways when they are too wide. File names are the title, with (2) added on a clash.
- **Supplement**: click **+ Supplement** at the end of a preview or right-click **Supplement...** to add or correct details, with images and files if you like; AI merges them into the note for you to review before saving, or append them directly without AI.
- **Version history**: before AI changes a memory, or you edit or supplement it in Find, the previous version is kept (up to 30 per memory, in `.knot/history/`). In Find, click "Changed …" under the preview title to see the differences, and press `⌘↩` to restore. Ticking a to-do or changing importance keeps no version.
- **To-dos**: any `- [ ]` in a note is a to-do, no separate category needed. The **☐ To-Dos** filter in Find gathers unfinished items from every category, sorted by due date (`📅 2026-12-23`); click a checkbox in the preview to tick it off, in the same format as the Obsidian Tasks plugin.
- **Importance**: each memory is ★ Important, Normal or ⏳ Temporary. AI suggests a level when organizing; change it before saving or via right-click in Find. Important memories rank first in search and INDEX.md, with a **★ Important** filter in Find. Temporary ones are moved to `.knot/archive/` inside the library when they expire (30 days by default, extended when edited) — never deleted, and one click undoes it. Memories with open to-dos or referenced by others are kept.
- **Pin**: the panel hides when you click elsewhere; click the pin at the bottom right to keep it on screen.
- **Resize**: drag any edge or corner of the panel. Capture and Find remember their own size; drag Capture to its lowest and it follows your text again.
- **Background organizing**: press `esc` while the AI is working to hide the panel. When it finishes, a dot appears on the menu-bar icon until you confirm.
- **Three looks**: Paper (素笺), Ruler (绳尺) and Clear (澄明), each in light and dark; the Settings window follows the theme.
- **Agent-friendly**: the memory folder keeps an `INDEX.md` and an `AGENTS.md` up to date, and the bundled `knot-mcp` server lets Claude Code and other MCP clients search, read, add and change memories.
- **Any model**: any OpenAI-compatible endpoint works, such as a local Ollama, LM Studio or oMLX, or a cloud service. Thinking effort is configurable.

![Find](docs/images/en/find.png)

![Version history and supplement](docs/images/en/history.png)

![Three looks, light and dark](docs/images/en/themes.png)

## Install

**Download**: get `Knot-x.x.x-arm64.dmg` from [Releases](https://github.com/deconrecon/knot-memo/releases/latest) (Apple silicon, macOS 14 or later), open it and drag Knot into Applications. If Knot is already installed, its version is at the bottom of **Settings → General**.

The app is not signed with an Apple Developer ID or notarized, so macOS blocks the first launch:

1. When you see "Apple could not verify…", click **Done** (not "Move to Trash").
2. Open **System Settings → Privacy & Security**, find Knot near the bottom, click **Open Anyway** and confirm.

If macOS says the app "is damaged", make sure you downloaded it from Releases, then run:

```bash
xattr -dr com.apple.quarantine /Applications/Knot.app
```

**Or build from source** with Xcode or the Command Line Tools (Swift 6 toolchain):

```bash
git clone https://github.com/deconrecon/knot-memo.git
cd knot-memo
bash scripts/build-app.sh      # produces build/Knot.app
open build/Knot.app
```

## First run

Knot lives in the menu bar and has no Dock icon. On first launch it opens Settings:

1. **Library**: pick a folder for your memories. It can be inside an Obsidian vault.
2. **AI**: enter the endpoint, for example `http://127.0.0.1:11434/v1` for a local Ollama, plus an API key if needed (the key is stored in the macOS Keychain). Click ↻ to fetch the model list, then **Test Connection**.
3. Press `⌃⌥K` to open the panel and start writing. You can change the shortcut under **General**.

If the folder is inside Documents or Desktop, macOS asks for folder access the first time Knot reads or writes it. Click **Allow**.

![Settings](docs/images/en/settings.png)

## Shortcuts

| Where | Keys | Action |
|---|---|---|
| Anywhere | `⌃⌥K` | Show or hide the panel (alternatives: `⌃Space`, `⌥Space`, `⌘⇧K`) |
| Anywhere | `⌃⇧Space` | Voice dictation (turn on **Voice Input** in Settings) |
| Capture | `⌘↩` / `⌘⇧↩` | AI Organize / Just Save |
| Capture | `⌘F` or `⌘2` | Open Find |
| Questions | `↩` / `⌘↩` / `⌘K` | Next question / organize now / skip questions |
| Preview | `↩` / `⌘L` / `⌘T` | Save / change category / add tag |
| Find | `↑↓` / `↩` | Select / open in the default app |
| Find | `⌘C` / `⌘⇧C` | Copy body (only the selected text after a drag) / copy file path |
| Find | `⌘E` | Edit the selected memory |
| Editing | `⌘S` / `esc` | Save / cancel (press `esc` twice to discard changes) |
| Supplement | `⌘↩` / `⌘⇧↩` | Merge with AI / append directly |
| Version history | `⌘↩` / `esc` | Restore this version / go back |
| Find | `⌘N` | Back to Capture |
| Panel | `esc` | Hide (organizing continues in the background); hold to discard the draft |

## What a memory looks like

Each memory is one file at `<library>/<category>/<title>.md`; images and other attachments go to `<library>/assets/<year>-<month>/`:

```markdown
---
id: knot-20261215-140313-b1d2
title: 2026-12-23 Dentist cleaning
category: Life
tags: [dentist, schedule]
summary: Teeth cleaning at the downtown clinic, Wed 2026-12-23 at 3 pm.
created: 2026-12-15T14:03:13+08:00
updated: 2026-12-15T14:03:13+08:00
status: organized
model: local-model
source: knot
---

- **When**: Wednesday 2026-12-23, 3 pm
- **What**: teeth cleaning
- **Where**: downtown clinic

## Original Record

> Wed dentist

- Q: What time on Wednesday?
  A: Next Wednesday at 3 pm, downtown clinic
```

The default categories are Work, Research, Gotchas, Ideas, Reference, Life and Inbox. You can add, remove and describe categories in Settings (up to 15). The AI files each memory by these descriptions; anything it cannot place goes to Inbox.

## Use from other agents (MCP)

`Knot.app` contains an MCP server, `knot-mcp`, with five tools: `remember` (add a memory), `update_memory` (change an existing one), `search_memories`, `read_memory` and `list_categories`. It uses the library folder from Knot's settings by default; override it with `--root <path>` or the `KNOT_ROOT` environment variable.

`update_memory` is meant to be used only when you ask: it can replace a few sentences, append at the end, tick off to-dos, and change the title and tags. Your original words (the "Original Record") cannot be changed, and the previous version is kept before every change.

For Claude Code:

```bash
claude mcp add knot -- /Applications/Knot.app/Contents/MacOS/knot-mcp
```

Or skip the command: click **Copy** in the **Advanced** tab of Settings and send the setup instructions to Claude Code, Codex or another agent. It connects Knot for you.

## Privacy

- Memories stay in the folder you choose; Knot uploads nothing.
- Your text is sent only to the model endpoint you configure, and only when you choose **AI Organize**. Use a local model to keep everything on your Mac.
- The API key is stored in the macOS Keychain, not in the settings file or the library.

## Development

```bash
bash scripts/test.sh                        # run tests
bash scripts/build-app.sh                   # build build/Knot.app
KNOT_DEBUG_GALLERY_DIR=/tmp/knot-gallery \
  build/Knot.app/Contents/MacOS/Knot        # render every state and theme offscreen, without touching your library
```

Each rebuild gets a new ad-hoc signature, so macOS asks for folder access again. A local self-signed certificate keeps the signature stable (it only works on your Mac and must not be used for distribution):

```bash
bash scripts/create-local-signing-identity.sh
```

`build-app.sh` then signs with it automatically. The first time, macOS asks whether codesign may use the key; choose **Always Allow**.

Layout:

```
KnotCore/        storage, index, search, model client, prompts (no UI)
KnotMCPCore/     MCP tool implementations
KnotMCP/         the knot-mcp executable
Flytrap/KnotUI/  panel, settings window, themes
Flytrap/         the upstream Flytrap app shell (menu bar, hotkeys, dictation); edits are marked KNOT-HOOK
packaging/       Info.plist, icon
```

## Origins and credits

Knot is built on [Flytrap](https://github.com/jakobtfaber/flytrap) by Jakob Faber (MIT) and keeps its menu-bar shell, global hotkeys and voice dictation. Flytrap itself grew out of [malecks/zoidberg](https://github.com/malecks/zoidberg).

Because so much was rewritten (the capture flow, storage format, UI and themes), this repository is published on its own rather than as a GitHub fork. The full upstream commit history is preserved here. Some folders and types still use the upstream `Flytrap` name to make comparing with upstream easier.

## License

[MIT](LICENSE). The original Flytrap copyright notice is retained.
