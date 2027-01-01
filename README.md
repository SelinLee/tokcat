<div align="center">

# tokcat

**A launcher that follows your cursor**

Type to find an app. Hold **⌘** (Mac) or **Ctrl** (Windows), point at the app, then release to launch.<br />
Long queries open a list under your cursor. Press **Tab** to switch layouts.

**[Download for macOS][mac]** · **[Windows preview][win]** · [中文](README.zh-CN.md)

<a href="https://github.com/SelinLee/tokcat/raw/refs/heads/main/docs/assets/demos/wheel-list-en.mp4">
  <img src="docs/assets/demos/wheel-list-en.webp" alt="Typing tran lighthouses fills the input arc. The wheel breaks into stars, then forms a text field with Translate and Search below it. Deleting text brings back the wheel." width="864" />
</a>

New layout available in [source builds](#build-from-source) only · [60 fps MP4][switch]

[Setup](#cyber-wheel) · [AI task monitoring](#ai-task-monitoring) · [17s macOS tour][demo]

</div>

<a name="quick-launcher"></a>
<a name="get-started"></a>

## Cyber Wheel

For the layout in the demo, change the default **Classic** skin to **Cyber Wheel** (赛博轮盘).

| Platform | Skin settings | Default shortcut |
|---|---|---|
| macOS | Settings → General → Application Launcher | **Control + Space** |
| Windows | Quick launcher → General, then save | **Alt + Space** |

Type `chr` to find Chrome. The closest match sits on the inner ring. You can select it with the pointer or use the arrow keys and press **Enter**. [Watch the wheel follow the pointer and find Chrome](docs/assets/demos/launcher-chrome.gif)

Type `github` to open GitHub or `tran hello` to look up a word. Enter `sqrt(9)+2^3` to see `11` and press **Enter** to copy it.

### Longer queries

In the demo, the last letter of `tran lighthouses` fills the arc. The wheel dissolves into stars that gather into a text field below the pointer. You can see up to four lines of text, with results and dictionary definitions underneath.

- **Keep the list still** by holding **⌘** on Mac or **Ctrl** on Windows while you click a result or scroll a definition. Release the key to follow the pointer again.
- **Return to the wheel** by shortening the query or pressing **Tab**. Pressing **Tab** mid-transition reverses it. Your text, selection, and results stay in place.
- **Switch manually** by turning off **输入超出圆弧时自动切换为横排** in the launcher settings above.

The stars match your color palette. Enable Reduce Motion on Mac or turn off animation effects on Windows to switch instantly.

<details>
<summary>Keyboard controls, pinyin search, and Windows file search</summary>

Search by app name, pinyin, or initials. The wheel opens with the input field selected.

| What you want to do | Keys |
|---|---|
| Edit your input | **← / →** move the caret. |
| Navigate the list | Press **↓** to enter the list, **↑ / ↓** to choose a result, and **Enter** to run it. Clear the query or reopen the launcher to reset the layout. |
| Browse earlier inputs | **↑** steps back through history and **↓** returns through newer entries to your draft. The text flips like a small scroll wheel. Press **↑** again at the oldest entry to select the result above, or **↓** again at your draft to select the result below. |
| Skip history | From the input, press **⌘ + ↑ / ↓** on macOS or **Ctrl + ↑ / ↓** on Windows to select the result above or below. |
| Choose and run a result | Use the arrow keys to change the selection or return to the input field. Press **Enter** to run the highlighted result. Keep holding **⌘** on macOS or **Ctrl** on Windows while navigating and pressing **Enter**. For Windows file results, **Ctrl + Enter** reveals the file in Explorer. |

On **Windows**, the wheel matches pinyin before you choose a Chinese character and displays results across up to three rings. Paste a file path and press Enter to reveal the file in Explorer, or choose the second result to open it in its default app. Install and run Everything to search local files by name. [Windows launcher guide](windows/README.md#quick-launcher)

</details>

<details>
<summary>macOS launcher controls, examples and settings</summary>

The **Classic** skin opens as a compact input field. Results appear as you type and the field closes when you press Return. You can also open the launcher from the magnifying glass in the menu bar.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/readme-launcher-input-dark.png" />
  <img src="docs/assets/screenshots/readme-launcher-input-light.png" alt="The tokcat launcher initially shows only a compact rounded input field" width="640" />
</picture>

| Try typing | Feature | Press Return to |
|---|---|---|
| `Chrome` | Match English/Chinese app names, pinyin, or initials | Open the selected app |
| `sqrt(9)+2^3` | See the result `11` live | Copy the result |
| `tran+hello` / `tran hello` | Show a system dictionary definition for a word; offer web translators for phrases or missing entries | Copy the definition or open the selected translator |
| `> pwd` | Terminal commands | Open Terminal and execute |
| `sky` | ChatGPT Skydive on macOS | Open the composer |
| `sky Summarize this page` | Pass the text after the space to Skydive | Send the instruction immediately |
| `baidu artificial intelligence` | Web search; `google` and `bing` work too | Search in your default browser |
| `example.com` | Recognize a domain or full HTTP(S) URL | Open the website |
| `待处理` | Find tasks waiting for an answer or approval and unread failures locally | Open the selected task |
| `task project-name` / `任务 keyword` | Search local titles, directories, tools or models without saving the query in launcher history | Open the conversation or show it in Tasks |
| `setup` | Settings shortcut | Open tokcat Settings |
| `empty` | Editable preset for emptying Trash | Confirm, then empty Trash |
| `gg` | Editable preset for quitting other apps | Confirm by default, then request quitting |

- **Command dialogs** use Return to confirm and Esc to cancel by default, including when emptying the Trash. Turn off **回车默认确认** in **Settings → Commands** to make Return cancel instead.
- **Skydive** works in all three skins. Toggle it in **Settings → General → Skydive**. First set up [Skydive in ChatGPT for Mac](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) and allow tokcat in **System Settings → Privacy & Security → Accessibility**. If both apps use Control + Space, change the Skydive shortcut in ChatGPT.
- **Sending instructions** uses macOS Accessibility. tokcat checks the target and text before submitting, leaves existing drafts intact, and excludes Skydive requests from launcher history and web search. An enabled custom command or website named `sky` takes precedence. Changes to the ChatGPT interface may affect this integration.
- **History appears in the input itself:** the latest 50 entries stay on your Mac. Press **↑** in an empty field, then **↑ / ↓** to browse. Each entry replaces the input text so you can edit it or press Return to reuse it.
- **Frequently used options rank higher:** successful app launches add a bounded frequency boost to text matching, while exact names stay first. Recent use breaks frequency ties. Translation keeps the configured default first and ranks alternatives by frequency. Counts persist locally across restarts, separately from the 50 recent inputs. Clear history and frequency in General settings to reset them. Older versions did not retain counts; accumulation starts after upgrading.
- **Remembered position:** Classic and Cyber Floating can be dragged by the background or search icon. Reopening or restarting preserves the location; display changes keep it visible.
- **List first, details on click:** **Settings → Commands** and **Settings → Websites** show names, keywords, and enabled states. Click an item for details. Save applies an edit; Cancel keeps the previous configuration.
- **Record your shortcut:** change or disable the global key combination in **Settings → General → Application Launcher**. Registration conflicts appear there.
- **Choose a launcher skin:** select Classic, Cyber Floating, or Cyber Wheel in **Settings → General → Application Launcher**. Cyber Floating and Cyber Wheel use a borderless, feathered, continuous background blur. On macOS 14 or later, enable automatic text color there and grant Screen & System Audio Recording access to adapt text to the backdrop. It samples a small area only while the launcher is open and does not save captures; without access, text colors follow the macOS appearance.
- **Cyber Wheel:** the upper input arc and the highest-weight result’s lower 180° arc form the innermost circle. Other choices expand into concentric rings above and below the pointer, with balanced centers and progressively shorter weighted arcs. Text and icons stay readable on the upper rings. During reflow, circular boundaries stay regular. Neighboring sectors on the same center and radius squeeze, fuse and separate along the circle, with blur flowing only within that ring. Icons and labels retain their spring motion; new choices swell in and removed choices shrink and fade; rapid edits continue from the current positions. Reduce Motion disables this transition. Ranking and accumulated usage determine priority. Down enters a lower pair on the left, then prefers a deeper row; with no deeper result, it scans to the right sibling. Hover/click or press Return. Hold Command to keep the wheel still. The ray follows the tip of the pointer. Release Command to select the highlighted result. A Command tap, the center/input arc, Escape, or an editing shortcut cancels selection. Opening or clearing shows only the input arc; web search appears after typing.
- **Concentric results and translation:** the neutral prompt serves apps, calculations, commands, URLs, and translation. A single word offers a Translate action alongside app matches; selecting it queries and opens its definition. Changing the input closes it and offers translation for the new word. Dictionary definitions open beside the wheel; hold Command and scroll vertically with two fingers to read. Releasing Command after scrolling returns to input without selecting a result. The arcs offer copying a definition, web translation, and web search. Available definitions and their language follow the dictionaries enabled in macOS.
- **Configure translation:** **Settings → Translation** lets you add, edit, remove, enable, and choose a default translation URL. Google Translate is the initial default, alongside Bing. Use `{query}` for the URL-encoded text. Presets translate into Chinese; edit the URL to change the target language. Select a provider with **↑ / ↓** and press Return. Dictionary definitions scroll inline and include a web translation option; their language follows macOS Dictionary settings.
- **Search when no app matches:** choose a fallback search engine in **Settings → Websites**, then press Return to search the input in your default browser.

<details>
<summary>See calculator, web search, and settings previews</summary>

**Live calculation** supports parentheses, arithmetic, `^` / `**` powers, postfix percentages (`200*10%`), scientific notation, and the constants `pi` / `π` and `e`. Functions include `sqrt`, `abs`, `pow`, `min`, `max`, `round`, `floor`, `ceil`, `exp`, `ln`, `log` / `log10`, `log2`, and `sin` / `cos` / `tan` (radians). Prefix with `=` for explicit calculator mode. Incomplete expressions, division by zero, and invalid arguments show inline hints.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/readme-launcher-calculator-dark.png" />
  <img src="docs/assets/screenshots/readme-launcher-calculator-light.png" alt="Typing sqrt(9)+2^3 shows the live result 11, ready to copy with Return" width="640" />
</picture>

**Website keywords** open a favorite site or perform a search. Use `{query}` in the search URL, such as `https://www.baidu.com/s?wd={query}`. Search terms are URL-encoded as text. The `github` preset opens GitHub directly.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/readme-launcher-search-dark.png" />
  <img src="docs/assets/screenshots/readme-launcher-search-light.png" alt="The baidu keyword followed by search terms produces a web search action" width="640" />
</picture>

**Custom commands** support terminal commands, emptying Trash, and quitting other applications. Emptying Trash requires confirmation. Quitting preserves tokcat and Finder and lets each app prompt to save unfinished work. macOS may ask for Automation permission on the first Terminal or Finder action.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/readme-launcher-websites-dark.png" />
  <img src="docs/assets/screenshots/readme-launcher-websites-light.png" alt="Compact website settings list with names, keyword badges, toggles, and click-to-edit details" width="900" />
</picture>

</details>

</details>

<a name="task-status-dots"></a>

## AI task monitoring

Keep working while Codex or Claude Code runs. A dot in the macOS menu bar or Windows taskbar shows when a task needs your input or a reply is ready. Each dot represents an active task or an unread update. Click the dots to see session titles and details.

Type `task project-name` in the launcher to find a conversation by project, or `待处理` for pending questions, approval requests, and unread failures. Monitoring reads local records and needs no API key. Task searches stay out of your launcher history.

| Task state | macOS menu bar | Windows taskbar |
|---|---|---|
| Running | Pulsing yellow | Gold |
| Needs input or approval | Alternating yellow and red | Orange-red |
| Turn complete | Green | Green |
| Failed | Solid red | Red |

Beside the dots, `tok/s` shows combined output speed and `wk` shows the last reported weekly Codex quota remaining. Open **Usage** to compare tokens and costs by agent, model, or provider. [See the Windows taskbar](#windows-taskbar)

<details>
<summary>Set up Codex and Claude Code monitoring</summary>

- **Codex CLI** — Open tokcat, start a task, then switch back to your editor. A yellow dot appears while the task runs and turns green when the reply is ready.
- **Claude Code** — Enable hooks in **Settings → Agent** on macOS or follow the [Windows hook setup](windows/README.md#optional-claude-code-monitoring). Restart existing Claude Code sessions to see approval requests.

</details>

## Install

### Install for macOS

Get the DMG from the [macOS release][mac], drag `tokcat.app` into Applications, and open it. The same download runs on Apple Silicon and Intel Macs with macOS 13 or later. A ZIP and checksums are also available. Builds are ad-hoc signed and unnotarized. [Apple’s first-launch guide](https://support.apple.com/en-us/102445)

### Install for Windows

On Windows 10 or 11, [download the preview ZIP][win], extract the entire archive, and double-click `tokcat-windows/Tokcat.cmd`. It uses the Windows PowerShell 5.1 included with the system. [Release notes and SHA-256 checksum][win-notes]

## Windows taskbar

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="windows/docs/taskbar-dark.png" />
  <img src="windows/docs/taskbar-light.png" alt="Windows taskbar with status dots, 209 tok/s above 38% weekly quota remaining, and upload and download speeds." width="900" />
</picture>

Click the taskbar dots to open task details, then double-click a task to read its conversation. Choose the readings beside them in **Settings → Edit metric layout**. [Windows guide](windows/README.md)

## Supported agents

Codex, Claude Code, WorkBuddy, and DeepSeek Harness provide task status and conversations. Codex Work tasks open in ChatGPT. OpenClaw and Kimi provide activity and usage records. On macOS, optional adapters read usage from compatible Cursor and Gemini CLI logs.

<details>
<summary>macOS support matrix and setup notes</summary>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/readme-agents-dark.png" />
  <img src="docs/assets/screenshots/readme-agents-light.png" alt="Agent support grouped by live state and conversations, activity and usage, and optional usage adapters" width="1040" />
</picture>

| Agent | Live task state | Recent tasks | Conversation | Usage / cost |
|---|---|---|---|---|
| **Codex** | Local lifecycle events | Per turn | ✓ | ✓ |
| **Claude Code** | Automatic local registry; optional hooks | ✓ | ✓ | ✓ |
| **WorkBuddy** | Local database state | Per session | ✓ | ✓ |
| **WorkBuddy AI** | Local database state | Per session | ✓ | ✓ |
| **DeepSeek Harness** | Local session projection | Per session | ✓ | ✓ |
| **OpenClaw** | Activity records only | Activity | — | ✓ |
| **Kimi** | Activity records only | Activity | — | ✓ |
| **Cursor** | — | — | — | Compatible JSONL logs, optional |
| **Gemini CLI** | — | — | — | Compatible JSONL logs, optional |

**CC Switch** is a billing integration for provider attribution and reported costs. It does not supply task lifecycle states.

Claude Code running state is read automatically from the local session registry when available. Optional hooks add approval waits, failures and explicit turn ends; idle alone does not mean completion. DeepSeek Harness covers `dsh web` and DSH Desktop; waiting prompts require the harness's **timed ask-user** mode. Cursor and Gemini CLI adapters are disabled by default and require compatible local usage records. [Setup and data sources](docs/AgentSupport.md)

tokcat displays what local sources report. A quiet log does not prove completion, and a finished turn does not prove the whole project is done. Missing metrics stay unavailable; no invented progress percentages are shown.

</details>

[Windows setup](windows/README.md) · [Local data sources](docs/AgentSupport.md)

## macOS interface tour

<details>
<summary>See the task list, menu bar, conversations, and usage</summary>

### Follow multiple agents in one place

See who is running, who needs an answer, and whose reply is ready. The shared task list brings work across agents together, with the selected conversation taking most of the window.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/readme-tasks-dark.png" />
  <img src="docs/assets/screenshots/readme-tasks-light.png" alt="Multi-agent tasks beside the selected local conversation" width="1180" />
</picture>

- **Live tasks:** running, waiting for input, waiting for approval, completed, failed, or interrupted.
- **Recent work:** filter by agent, keyword, or 24 hours / 7 days / 30 days. Codex history separates individual turns.
- **Local conversations:** read prompts and replies, copy text, follow new messages, or open a separate reading window.

### Glance at the menu bar

The default macOS menu-bar column shows the combined output rate in `tok/s` above the remaining weekly Codex quota (`wk`). In **Settings → Menu Bar**, add or remove columns and select each row independently. Both rows are centered, and their column stays the same width as the readings change.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/readme-menubar-dark.png" />
  <img src="docs/assets/screenshots/readme-menubar-light.png" alt="The menu bar shows 209 tok/s above 38% weekly Codex quota remaining, next to network speeds and task status dots." width="1040" />
</picture>

`tok/s` measures average output tokens per second. Counts are whole numbers, but rates can be fractional: five tokens over two seconds average 2.5 tok/s.

| Indicator | Meaning |
|---|---|
| Pulsing yellow | Running |
| Alternating yellow / red | Needs your input or approval |
| Green | The turn finished; background replies remain until viewed |
| Solid red | Failed |
| Hollow red | Running task with no new activity for 2 minutes; stays visible until activity resumes or the turn ends |
| Hollow gray | Unknown state or interrupted; see details for context |

The strip shows up to six dots, then `+N`. Reduce Motion uses steady colors. CPU, GPU, memory, network, token throughput, spend rate and local Codex quota are optional.

macOS and Windows protect unread reminders by default. Viewing a local conversation for three seconds in a single Codex window clears that conversation’s completion or failure dot. tokcat also clears a completion when Codex marks that exact turn as read. With multiple windows or an unknown conversation, bringing Codex to the foreground alone leaves the dots in place. For other tools, three seconds in the foreground clears a completion or failure when the tool has just one status dot. You can always mark reminders read in tokcat.

On Windows, double-click a task or press Enter to open the conversation in its registered client. ChatGPT Work uses its web link. Other supported tasks fall back to the local transcript, which you can also open directly from the context menu.

On macOS, click a dropdown task card to open its conversation in Codex, ChatGPT Work, Claude Code, WorkBuddy, or WorkBuddy AI. DeepSeek Harness conversations open in tokcat’s local viewer. Once the client accepts the request or the local transcript loads, tokcat clears only the selected turn’s reminder. Details and Mark as read remain separate controls. Scheduled Codex checks that explicitly return `DONT_NOTIFY` do not trigger a completion reminder.

### Click for context

The macOS dropdown puts tasks and unread reminders first. Click **Mark all as read** in the top right to clear the completion, failure, and interruption reminders in the menu. Running tasks and requests for input or approval stay visible. The collapsed **Recently finished** section sits above the system metrics and shows up to three tasks you’ve already read. The combined output rate (`tok/s`) for all enabled agents appears beside the Codex quota or in the menu header when the quota is hidden.

Task cards show conversation titles, source agents, current states, elapsed time, and waiting time. Below elapsed time, each task shows estimated output tok/s over the last 60 seconds (including reasoning output, excluding input and cache; `—` means insufficient data). After 30 seconds without activity, it shows the silent interval; after 2 minutes, a red inactivity warning appears. Long tools and network waits can trigger this warning without the task having failed. Expand a task, open its conversation or project, mark a completion as read, or jump to the main window.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/readme-dropdown-dark.png" />
  <img src="docs/assets/screenshots/readme-dropdown-light.png" alt="Named multi-agent tasks and waiting durations in the dropdown" width="430" />
</picture>

### Inspect each task

Open **Monitor** for timing, the latest phase, observed tool calls, model, available per-turn tokens, and the activity timeline. Switch between newest and oldest first. Each time gap measures the interval since the preceding event in chronological order, including waits. Open the source conversation, project folder, or local log from the same view.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/readme-monitor-dark.png" />
  <img src="docs/assets/screenshots/readme-monitor-light.png" alt="Task timing, waiting, tool calls, model and activity timeline" width="600" />
</picture>

### Understand usage and costs

Compare daily, weekly or monthly usage, cost and speed by **agent, model, provider or project**. Today's token count in Usage includes uncached input, cache reads, cache writes and output. Reported costs and pricing estimates are labeled separately. Rates are editable locally.

Hover over the trend chart to see tokens, cost and output speed for an hour or day. The current interval is marked as ongoing, and future intervals stay blank. A streamed Claude response is attributed to its earliest recorded usage timestamp.

Projects use the working directory recorded by Codex and Claude Code. Rows without a directory appear in a separate group. Project time sums the portion of each finished turn inside the selected period, including waits. Only turns with both timestamps in local task history count. Concurrent turns count separately.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/readme-usage-dark.png" />
  <img src="docs/assets/screenshots/readme-usage-light.png" alt="Weekly token trends and usage breakdown across five agents" width="1180" />
</picture>

<details>
<summary>See the cost view</summary>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/readme-costs-dark.png" />
  <img src="docs/assets/screenshots/readme-costs-light.png" alt="Cost trends and per-agent reported cost breakdown" width="1180" />
</picture>

CC Switch can add provider attribution, reported charges, and pricing multipliers. On macOS, tokcat reads the 5-hour and weekly Codex quotas from local logs and queries the desktop client's bundled App Server when the reading is missing or stale. The last reading stays visible after the client quits and across tokcat restarts.

</details>

The usage database lives in `~/Library/Application Support/Tokcat/`. Task caches and optional Claude hooks live in `~/Library/Application Support/TokenCat/`. Upgrades preserve usage history and monitoring preferences.

On macOS you can also show task alerts at the screen edge in **Settings → Desktop companion**. [Desktop companion settings](docs/DesktopCompanion.md)

</details>

## Build from source

<details>
<summary>Build commands and repository layout</summary>

**Windows** · Run `windows\Tokcat.cmd` from the repository root. To build a distributable ZIP, run `powershell.exe -NoProfile -File .\windows\Package.ps1`.

**macOS**

```sh
git clone https://github.com/SelinLee/tokcat.git
cd tokcat
swift build
swift test
swift run TokcatApp
```

Package a release with `bash scripts/package_app.sh`. Build artifacts stay in `dist/`.

| Location | Purpose |
|---|---|
| `windows/` | Windows taskbar monitor, quick launcher, settings and packaging scripts |
| `App/` | Menu bar, task/conversation views, usage dashboard and settings |
| `App/Companion/` | Transparent companion window, bubbles, ticker and attachment |
| `Sources/TokcatKit/` | Local adapters, task lifecycle/history, pricing and usage persistence |
| `Tests/` | Monitor, adapter, usage, settings and companion regression checks |
| `scripts/docs_screenshots/` | Reproducible native documentation previews |

</details>

Use **Star** at the top of this page to save tokcat on GitHub.

The demos use native views and sample data. The English demo uses translated labels for this guide. The launcher currently uses Chinese. Screenshots follow your GitHub theme. [How the demos are made](scripts/docs_screenshots/README.md)

[MIT](LICENSE). Companion interaction is inspired by [DeepSeek Balance Whale Widget](https://github.com/MeteorNOX/DeepSeek-Balance-Whale-Widget); original toki / biti artwork uses the project's character references.

[mac]: https://github.com/SelinLee/tokcat/releases/latest
[win]: https://github.com/SelinLee/tokcat/releases/download/windows-2026.12.13.1/tokcat-windows-2026.12.13.1.zip
[win-notes]: https://github.com/SelinLee/tokcat/releases/tag/windows-2026.12.13.1

[switch]: https://github.com/SelinLee/tokcat/raw/refs/heads/main/docs/assets/demos/wheel-list-en.mp4
[demo]: https://github.com/SelinLee/tokcat/raw/refs/heads/main/docs/assets/demos/launcher-chrome.mp4?v=5
