# VibeNotch — how we build it

**Simple. Reliable. Light. Minimal. No over-engineering.**

This applies to everything: product, design, architecture, code, docs and
process. When in doubt, choose the option with fewer parts.

## Product

- VibeNotch answers one question: *what are my agents doing, and is anyone
  waiting for me?* Everything else is secondary and must stay small.
- Show only what is useful right now. No numbers, labels or timers that do not
  change what the user does next.
- A feature earns its place by being used every day. Rare cases do not get
  their own mode, screen or setting.
- Every provider behaves the same way. If something works for one agent only,
  it is a small extra, never the core of the UI.

## Design

- Recent macOS look: system font, concentric corners, quiet colors, black
  notch. Color always means status, never decoration.
- Motion is calm and continuous: one spring, nothing blinks, nothing jumps,
  elements that exist in two states stay in place. The mascot is the one
  character: it may pop, blink and hop on a bouncier spring, only on an event
  (hello, goodbye, a notice, the pointer), and stays still with Reduce Motion.
- Prefer removing an element over explaining it.
- Name and words: **VibeNotch**, one word; `vibenotch` where lowercase (cask,
  repository, `vibenotch-hook`). Short, plain, sure of itself: verbs and
  concrete nouns (dot, notch, chat, Allow); no "seamless", "powerful", no
  exclamation marks. One-liner: *Which agent needs you? Look up.* Under it:
  *A mini dashboard in your Mac's notch: every Claude, Codex and DeepSeek chat,
  sorted by who's waiting for you, with the schedule right under it.* Say what it
  shows and lets you do (see every chat, allow, jump, stop a port); never that it
  runs, manages or orchestrates agents. Speak of *your agents' chats*, not of one
  provider; where support is stated, name it: Claude, Codex and DeepSeek today,
  more agents are coming. Never that it already works with any agent.
- Icon and mascot: the black notch hanging from the top edge of a light tile
  (graphite in dark mode), its two eyes the status dots. It has no name of its
  own: it is VibeNotch's face. In the app it appears only where nothing is
  said about the agents, black and white; in marketing the eyes take the
  status colours. Source `Resources/AppIcon.icon`; `scripts/icon.sh` rebuilds the
  app icon and `docs/brand/icon-*.png`.
- Images for docs and GitHub come only from `--demo` data
  (`scripts/screenshots.sh`, `scripts/demo-gif.sh`), never a real screen.

## Settings

- Good defaults instead of options. A new setting needs a real reason; an
  existing one is removed if almost nobody would change it.
- Things that should just work (connecting to agents, choosing the screen) work
  automatically.

## Architecture and code

- The agent's app is the source of truth. VibeNotch only reads its data and
  never writes to it. Own state is kept to the minimum (e.g. "hidden by you").
- Events over polling: hooks, FSEvents, `NSWorkspace` notifications. Poll only
  when there is no event, and only while visible.
- Native AppKit/SwiftUI, no third-party dependencies unless unavoidable.
- One way to do each thing. No speculative abstractions, plugin systems or
  flags "for later" — add them when a real need appears.
- Fail quietly and safely: if a format is unknown or VibeNotch is not running,
  agents are never slowed down and the UI degrades to showing less.
- Small, readable files; delete code that no longer serves the product.
- Light, not a strict budget: ~0% CPU when idle, about 45 MB of memory on
  average, and nothing grows over time: no leaks, measured whenever a change
  animates or caches something.

## Process

- No process tooling for its own sake: build with `swift build`, run the tests
  locally, commit finished pieces.
- Which tests when: `make test` (about 20 s with the build) once, when a code
  change is finished. `make qa` (about a minute) only before a release or when
  the hook, the socket or the panel window changed. Docs and texts: nothing.
  `make gallery` if you want to look over a UI change. QA checks only what the
  unit tests cannot: the real hook, the agents' files, what is drawn, memory.
  A test earns its place by guarding a rule that can still break.
- History is public and kept as it is, never squashed or force-pushed: the
  repository is also the Homebrew tap, and a rewritten `main` leaves every
  user's tap stuck mid-rebase, so `brew upgrade` (and the Update line) fail. One finished piece per
  commit: the title says what changed for the user ("Fix: …" for a bug), the
  body says why in a line or two. A finished commit is pushed right away:
  users get it only with a release (the cask and the update line follow
  releases, not `main`). A release's notes are a few plain lines drawn from
  the titles since the last one.
  A release is notarized, and its cask is pushed before the release is
  published: the update line in the panel sends Homebrew to it.
- Privacy: nothing about the user leaves the machine (the one request is the
  update check: the latest version's number); no real user data in code, docs,
  screenshots, tests or commit messages.
