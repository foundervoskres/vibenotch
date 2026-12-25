<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/header-dark.png">
    <img src="docs/brand/header-light.png" width="680" alt="The VibeNotch mascot: the notch hanging from the top of the page, its eyes the status dots">
  </picture>
</p>

<h1 align="center">VibeNotch</h1>

<p align="center">
  <b>Which agent needs you? Look up.</b><br>
  A mini dashboard in your Mac's notch: every Claude, Codex and DeepSeek chat,<br>
  sorted by who's waiting for you, with the schedule right under it.<br>
  <b>Zero setup. Zero permissions. Zero tracking.</b>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B%20%C2%B7%20Apple%20silicon-black" alt="macOS 14 or later on Apple silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-black" alt="MIT license"></a>
</p>

<p align="center">
  <img src="docs/images/hero.png" width="680" alt="The open panel: a chat on its plan with a sub-chat waiting for permission, a failed run, a chat in the background with its command and subagent, a Codex chat, the schedule and the Mac">
</p>

```sh
brew tap foundervoskres/vibenotch https://github.com/foundervoskres/vibenotch
brew install --cask foundervoskres/vibenotch/vibenotch
```

Install it and your chats are there. No macOS permissions, no account, no tracking:
your chats never leave your Mac. Free and open source. Works with Claude,
Codex and DeepSeek today; more agents are coming.

<p align="center">
  <img src="docs/images/demo.gif" width="680" alt="The panel opening from the notch: every chat, its background work, the schedule and the Mac">
</p>

## What you get

### Every chat, one glance

<p align="center"><img src="docs/images/collapsed.png" width="680" alt="The closed notch: provider icons and one dot per chat"></p>

One dot per chat in the notch — as many as fit, the most urgent first — or in
the menu bar on a display without one. Nothing going on — the notch looks like
the hardware one. Hover to open the panel: whoever waits for you is on top, then
what's done or failed, then what still works. Side sessions and subagent threads
fold under the chat that started them; a working chat with a task list shows the
step in progress and a thin bar of all steps, and opens to the whole plan. On
macOS 26 the panel grows out of the notch as Liquid Glass; Settings → Look
switches to the classic all-black notch.

### The schedule and its history

<p align="center"><img src="docs/images/schedule.png" width="680" alt="The Scheduled line open: each task with how its last run ended, one opened to its latest runs"></p>

When the next one runs, what runs now, a red dot if a last run failed and an
amber one if it waits for you, until you open that run. Click it for the list,
the same rows as your chats: a task opens its page in Claude's Scheduled, its
chevron shows its last five runs — each with what came of it, in Claude's own
words — and a run opens on a click.

### Its plan, step by step

<p align="center"><img src="docs/images/plan.png" width="680" alt="A chat opened to its plan: one step done, one in progress, one to go, and the sub-chat it started waiting for permission"></p>

The chevron by a chat's title opens its whole plan: what's done, the step in
progress, what's next — and the sub-chats it started, right under it.

### A chat is done

<p align="center"><img src="docs/images/done.png" width="680" alt="Under the notch: a Codex chat is done, with its last answer"></p>

The notch says so, with the agent's last words. Click it to open the chat; its
dot stays teal until you do.

### Done means done

<p align="center"><img src="docs/images/background.png" width="680" alt="A chat in the background: the command and the subagent it still runs, and for how long"></p>

An agent ends its turn while tests, a build or a subagent still run. The app
says finished; the work isn't. VibeNotch lists that work under the chat — what
it does and how long it has run — keeps the chat *in the background*, and says
*done* only when it's over and the agent doesn't pick up again. An answer to
what you wrote never waits for that: the notch says *answered* at once, and the
chat is teal until you read it. A command that hangs or was left running can be
stopped from its row (point at it, Stop): the command and what it started end, and
the agent sees it end. A question to you stays open until you reply: a monitor or a
command that wakes the agent answers nothing. A chat that set itself a timer, once
read, stays and shows when it wakes.

### Allow without switching windows

<p align="center"><img src="docs/images/permission.png" width="680" alt="A permission request in the notch: the full command, Deny and Allow"></p>

The full command, path or plan, with Deny and Allow — under the notch, or in the
waiting row of the menu bar's list on a display without one. Claude's own dialog
is there all along: the first answer counts, yours in the notch or yours in
Claude. Several requests at once come one after another. What only Claude itself
can ask — access to an app on your Mac, a tool that wants its own confirmation —
waits in amber without buttons: click to answer there. *(Claude, in the app or in
a terminal)*

<p align="center"><img src="docs/images/question.png" width="680" alt="Under the notch: Claude asks which payment provider the form should use"></p>

When Claude stops mid-turn to ask you something, the chat waits in amber and
shows the question — click to answer in Claude. An answer that ends by asking
something is simply done.

### Your Mac in the same panel

<p align="center"><img src="docs/images/mac.png" width="680" alt="The Mac line open: what loads the Mac, your chats' processes first, and the open ports with Open and Stop"></p>

When dev servers listen on ports or the Mac is busy, one line with CPU and
memory, and the number of open ports; "Memory low", with a red ring, only when
macOS really runs short; heat only when the Mac really runs hot, with what heats
it. Click for what is loading the Mac — your chats' processes and the heaviest
apps — and the ports your dev servers listen on: each by its project or service
(Redis, Postgres), your agent's mark if a chat started it, how long it runs and
its memory; Open and Stop when you point at it.

### Keyboard

**⌃`** from anywhere opens the panel, or closes it. ↑↓ choose a chat, Return
opens it, Esc closes. Change the keys in Settings → Shortcuts.

Takes about 45 MB of memory on average and ~0 % CPU at rest: it waits for
events instead of polling.

## Works with

| | Claude<br><sub>desktop app's Code tab</sub> | Claude Code<br><sub>in a terminal</sub> | Codex<br><sub>in the ChatGPT app</sub> | DeepSeek<br><sub>DeepSeek Harness app</sub> |
|---|:---:|:---:|:---:|:---:|
| Live status, sub-chats, the agent's plan | ✓ | ✓ | ✓ | no sub-chats |
| Background commands and subagents (*done means done*) | ✓ | ✓ | — | — |
| Click to open the exact chat | ✓ | brings Claude forward | ✓ | brings DeepSeek forward |
| Allow / Deny from the notch or the menu bar | ✓ | ✓ | asks in ChatGPT | not shown |
| A question mid-turn counts as waiting | ✓ | ✓ | — | ✓ |
| Scheduled tasks | ✓ | — | — | — |

DeepSeek Harness is new and does not say when a chat waits for a permission, so such a chat reads as
working.

The standalone Codex CLI is not supported. Any other agent or script can report to VibeNotch over a local
socket — see [Other agents](#other-agents).

## What the dots mean

| Dot | Means |
|---|---|
| White, breathing | **Working** |
| White ring, breathing slowly | **In the background** — the turn is over, work it started still runs, or you read it and it wakes by its own timer (Claude) |
| Amber, pulsing | **Waiting for you** — a permission request, a question asked mid-turn, or a scheduled run that stopped on something only you can do, until you open it (Claude) |
| Teal | **Done**, not read yet |
| Red | **Failed**, not read yet |

Read chats have no dot in the notch. A chat with sub-chats shows the most
urgent state among them: waiting, failed, working, done.

A read chat leaves the list after half an hour (Settings → Chats). **Earlier**,
under the last chat, opens the ones of the last day that left, and those you hid;
of a scheduled task, its latest run.
↩ on a read chat keeps it in the list until you reply or hide it; in Earlier it
puts the chat back, and the bin takes it off Earlier (the chat itself stays in
its app).

## Install

```sh
brew tap foundervoskres/vibenotch https://github.com/foundervoskres/vibenotch
brew install --cask foundervoskres/vibenotch/vibenotch
```

Needs macOS 14 or later on Apple silicon. Best on a MacBook with a notch;
elsewhere it lives in the menu bar. On first launch VibeNotch connects to
Claude's hooks and says so once in the notch. Codex and
DeepSeek need no setup.

**Updates.** When a new version is out, a line at the bottom of the panel says
so. **Update** installs it through Homebrew and starts VibeNotch again.

**From source** (Xcode or just the Command Line Tools):

```sh
git clone https://github.com/foundervoskres/vibenotch && cd vibenotch
make run          # builds build.noindex/VibeNotch.app and opens it
```

## Uninstall

```sh
brew uninstall --cask vibenotch      # removes VibeNotch's hook entries, then the app
```

Installed by hand: remove the hooks first, then drag the app to the Trash.

```sh
/Applications/VibeNotch.app/Contents/MacOS/VibeNotch --uninstall-hooks
```

The agents' configs go back to how they were; other hooks are untouched.
`--zap` with Homebrew also deletes VibeNotch's settings and backups. If the app
is already gone, leftover hook entries do nothing.

## Privacy

- Everything stays on your Mac. No account, no analytics.
- Its only request: at launch and when the panel opens, at most every six hours,
  it asks GitHub which version is the latest (one HEAD request, signed only
  "VibeNotch"). Nothing about you or your chats is sent.
- No macOS permissions: no Accessibility, Screen Recording or Full Disk Access.
- The agents' apps are only read, never written to. VibeNotch keeps only a few
  view preferences of its own, such as the chats you hid.
- Tool arguments are cut to a short label and kept in memory only.
- Before touching an agent's config, VibeNotch backs it up, adds its entries
  next to yours and removes only its own. The rest keeps its order; a file
  formatted by hand is laid out the way Claude writes it.

## How it works

- **The agents' own files** — Claude's session registry and transcripts,
  Codex's rollouts, DeepSeek's chat summaries. Only newly appended bytes are read, woken by FSEvents and
  kqueue.
- **The apps' local state, read-only** — titles, read/unread, archive and pins,
  so the notch agrees with the app.
- **Hooks** (Claude) — the instant *needs permission* signal and the background
  tasks of a turn. The hook helper writes one line to a local socket and exits;
  every hook but one is fire-and-forget. The permission hook waits for your
  click in the notch, up to ten minutes, next to Claude's own dialog.

<details>
<summary><b>Other agents</b></summary>
<a id="other-agents"></a>

Any agent or script can report to VibeNotch: one JSON object per line on the
Unix socket `~/Library/Application Support/VibeNotch/events.sock`, fire and
forget (if VibeNotch isn't running, nothing happens). The bundled helper does
it for you:

```sh
H=/Applications/VibeNotch.app/Contents/MacOS/vibenotch-hook
$H emit --agent my-agent --session 42 --event turn.start --cwd "$PWD" --pid $$
$H emit --agent my-agent --session 42 --event turn.end --message "Done"
```

Events: `turn.start`, `tool.start`, `tool.end`, `permission.request`,
`input.request`, `turn.end`, `turn.error`, `session.start`, `session.end`,
`heartbeat`. Send at least `turn.start` and `turn.end`; with `--pid` the chat
goes away exactly when the agent exits. `$H` with no arguments lists the
options.

</details>

<details>
<summary><b>Development</b></summary>

`make test` runs the tests. `make gallery` shows the main states of the notch,
its events and the open panel side by side. `make qa` runs the release app end
to end with made-up chats in a folder of its own and writes
`build.noindex/qa-report/report.md` with screenshots of its own window. The installed
VibeNotch keeps running; the run takes no mouse, keyboard or focus.

`VibeNotch --demo <scenario> [state]` shows made-up chats — every image in this
README comes from it (`scripts/screenshots.sh`, `scripts/demo-gif.sh`).
How the project is built and what it refuses to become: [AGENTS.md](AGENTS.md).

</details>

## License

MIT — see [LICENSE](LICENSE).
