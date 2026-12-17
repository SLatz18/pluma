# pluma

**pluma** is a native macOS writing layer — on-device by default, cross-app by design.

Select text anywhere and rewrite it. Get ghost-text completions as you type.
Hold a shortcut and dictate at the caret. Select text and hear it read aloud. Built in Swift 6 for macOS 26 with
Apple Intelligence first, optional local Ollama, and an optional OpenAI path
for dictation only.

Full name: **plumafina** (fine pen). Everyday name: **pluma**.

[![CI](https://github.com/SLatz18/pluma/actions/workflows/ci-full.yml/badge.svg)](https://github.com/SLatz18/pluma/actions/workflows/ci-full.yml)

[Privacy](PRIVACY.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [License](LICENSE)

> Status: **early open source (`0.1.x`)**. The core workflows work; polish,
> packaging, and app coverage are active work. Contributions welcome.

<p align="center">
  <img src="docs/images/overview-window.png" alt="pluma's Overview page: Rewrite, Autocomplete, Dictation, and Reader with live health states" width="70%">
</p>

## Why this exists

Most writing tools either live inside one editor or ship your prose to a
cloud. pluma is an experiment in the other direction: a small resident Mac
app that meets you in whatever field you are already in, keeps the default
path on-device, and makes every permission and network hop explicit.

It is also a concrete showcase of modern macOS systems work — Accessibility,
Carbon hotkeys, ScreenCaptureKit OCR, Speech, Foundation Models, Keychain,
and a deliberate AppKit overlay — under Swift 6 strict concurrency.

## Features

| | |
|---|---|
| **Rewrite** | Stack recipes (Improve, Shorten, Fix Grammar, Professional) into a pipeline. Run it from a global hotkey, the in-app playground, or the clipboard fallback (copy, press ⇪R, paste) for apps where selection fails, like Google Docs. |
| **Autocomplete** | Gray suggestions appear inline with a dark shortcut bar at the bottom of the active display. Tab accepts one word, Shift-Tab accepts all, and Escape dismisses. Editors with limited caret information use a suggestion chip. |
| **Dictation** | Push to talk with a live meter and timer. If your microphone disconnects, Pluma uses an available input and checks for your preferred mic on the next recording. On-device speech is the default. Cleanup and OpenAI transcription are optional. Hold ⇪D and speak an intent to draft a reply from the visible conversation. |
| **Reader** | Speak the selection verbatim, or summarize it with the configured writing model first. Apple on-device voices (with Premium setup help) by default; optional cloud TTS (OpenAI, or any OpenAI-compatible endpoint you configure). Press again to stop. |
| **Screen context** | Opt-in OCR of the frontmost window so names on screen bias dictation and completions. Nothing stored. |
| **Style memory** | Opt-in local phrases from accepted suggestions (capped). Clear anytime. |

<p align="center">
  <img src="docs/images/rewrite-window.png" alt="The Rewrite page: WHEN → THEN → RESULT flow, stackable recipes, and an on-device playground" width="70%">
</p>

In Rex, drag to highlight text and press your selection rewrite shortcut.
If Rex copies on selection, Pluma can use that copy for 30 seconds in the
same terminal. The preview offers **Copy** so you control where to paste it.
Choose **Popup** under Autocomplete to show suggested words and shortcuts
together, or **Inline** to place words at the caret. Dictation has its own
**Live transcript** choice. The two settings start with your previous
preference and can now be changed independently.

Default hotkeys use Caps Lock chords (⇪E rewrite, ⇪R rewrite what I copied,
⇪Space dictate, ⇪D draft a reply, ⇪L read, ⇪4 clipboard history). Turn on
**Caps Lock shortcuts** in Settings → Keyboard, or keep using
[Hyperkey](https://hyperkey.app), or record any ordinary shortcut in-app with
**Change…**.

Compact is the default window. Click the gear, press **⌘,** or use the menu
bar to open Settings in place. Click **Done**, press **Esc** or click the
gear again to return to your last tool. You can also switch tabs directly.
Overview shows the active microphone and Reader voice when those tools
are ready. Open **Review permissions** to see access and processing details.

In Rewrite, **Next sample** cycles through examples until you edit the
original. **Reset** restores the recipe you had when you opened the tab and
keeps your draft. In Autocomplete, click **Tab Word** or **⇧ Tab All** in
the preview to try accepting a suggestion. In Reader, **Play sample** uses
the selected voice. Type your own text to read it instead. Your Reader draft
stays in memory while you navigate.

- **AI & models** is the first section in Settings. You can also open it
  from Overview. Rewrite, Autocomplete and Reader summaries share a writing
  engine. Dictation transcription, speech cleanup and Reader speech each
  have their own engine. Writing and cleanup share the selected Ollama model
  when both use Ollama.
- **Cloud access** under AI & models manages the shared endpoint and API key.
  Choosing Custom URL requires a valid HTTPS address before cloud requests can
  run. Switching back to OpenAI keeps your saved custom address.
- **Writing & style** groups screen context, conversation awareness, learned
  style, spelling engine and the style profile. Autocomplete and Dictation
  link here directly.
- **Keyboard** lets you change all six shortcuts. With Caps Lock shortcuts
  and Tap for Caps Lock enabled, adjust the longest press counted as a tap.
- **Privacy & permissions** shows access, processing and stored writing data.

To restore the original layout, open **Settings → Developer**, turn on
**Developer mode**, then enable **Use classic sidebar**. In Classic, turn off
**General → Use classic sidebar** to return to Compact. Both layouts share
your settings, shortcuts and recipes.

## Privacy in one screen

| Path | Leaves this Mac? |
|---|---|
| Apple Intelligence rewrite / complete / cleanup | No |
| Ollama at `127.0.0.1` | No (loopback only) |
| Apple Speech dictation | No |
| Apple speech synthesis (Reader) | No |
| Cloud Reader TTS (opt-in; OpenAI or your configured endpoint) | **Yes — only when you choose it** |
| OpenAI dictation / cleanup (opt-in) | **Yes — only when you choose it** |
| Analytics / accounts / pluma servers | None |

Full detail: [PRIVACY.md](PRIVACY.md).

## Developer mode

Turn on **Developer mode** under **Settings → Developer** in Compact or
**General** in Classic. You can also toggle it with **↑ ↑ ↓ ↓ ← → ← →**
while the pluma window has focus. Select **Open diagnostics** in Compact
or **Developer** in the classic sidebar.

It holds the things worth having when a feature misbehaves in another app:

- **Caret inspector** — what the ghost-text code sees in the last field you
  typed in: which Accessibility probe found the caret, the rect it returned,
  the font size derived from it, the width budget, and why ghost text was
  allowed or refused. pluma's own fields are skipped, so switching to this
  page doesn't clear the reading.
- **Draw caret box on screen** — outlines the caret rect in red and the ghost
  text's actual frame in blue, so a few points of misalignment is something you
  see rather than something you calculate.
- **Recipe prompts** — edit every recipe directive and the high-leverage system
  instructions (rewrite, autocomplete, draft reply, spelling). Changes apply on
  the next run; Reset restores shipped text.
- **Prompt A/B** — same fixture text through two prompt variants on the active
  rewrite provider. Compare outputs, inspect the composed system + user payload,
  and promote a winner into Recipe prompts. Results stay in the sheet.
- **Diagnostics log** — a live tail of `autocomplete-debug.log` with a text
  filter, a Clear button, and three detail levels. **Verbose** adds per-probe
  caret results and every overlay presentation; **quiet** keeps only failures
  and state changes. Open in editor is still there.
- **Compare transcription and cleanup** — moved here from the Dictation page,
  where a benchmarking tool never belonged.

Nothing here runs until it is switched on. The inspector's poll and the log
watcher exist only while the Developer page is open, the trace panel is built
when its switch goes on and released when it goes off, and locking developer
mode tears all of it down and resets the log level. Verbose log calls sit
behind an autoclosure, so at any other level they cost one integer compare and
build no string — which is what makes it safe to trace code that runs on every
keystroke.

## Requirements

- macOS 26 or later, Xcode 26 or later
- Apple Intelligence on-device model (for the default provider)
- Accessibility permission for cross-app rewrite / autocomplete / insertion
- Microphone for dictation; Screen Recording only if you enable screen context
- Optional: [Hyperkey](https://hyperkey.app) (if you prefer an external Caps remapper), [Ollama](https://ollama.com/), OpenAI API key

## Build

```sh
brew install xcodegen
./scripts/bootstrap.sh
open Pluma.xcodeproj
```

Or from Terminal:

```sh
xcodebuild \
  -project Pluma.xcodeproj \
  -scheme Pluma \
  -configuration Debug \
  -derivedDataPath DerivedData \
  build
```

Install a debug build without needing admin rights:

```sh
./scripts/install-local.sh
```

The installer verifies the signature and compares the new app’s designated
requirement with the installed copy. It asks Pluma to quit, waits for exit,
backs up the old bundle under `~/Library/Application Support/pluma/Updates/`,
then launches the replacement from `~/Applications/Pluma.app`. If quitting
fails, the installer leaves the current app in place.

Keep the original **Local Self-Signed** certificate and its private key.
Recreating a certificate with the same name changes the app’s identity and
can trigger new permission requests. macOS may still require confirmation.
For local tests, pass `PLUMA_APP_ID=com.scottlatz.Pluma.TestHost` to xcodebuild
so the test copy has a separate identity.

Hardened runtime is off for that local identity (library
validation breaks the test bundle without a Developer ID). Distribution builds
should use Developer ID + hardened runtime + notarization. See
[CONTRIBUTING.md](CONTRIBUTING.md).

## Use it

1. Build and open pluma; grant Accessibility when asked.
2. Pick a recipe pipeline on the Rewrite page; try it in the playground.
3. Select text in another app and press **Caps Lock E** (or your shortcut). Review the preview, then choose **Replace** or **Keep original**. Return applies the rewrite when the preview shows ↵. Undo is available after replacing.
4. Enable Autocomplete / Dictation / Reader from their tabs as needed.

**Edit with pluma** remains available as a macOS Service (right-click →
Services) for apps where Accessibility insertion misbehaves. The Service returns plain text. Use it only where losing formatting such as links or bold text is acceptable.

## Architecture

| Area | Role |
|---|---|
| `Providers/` | Apple Intelligence, Ollama, OpenAI chat; shared `RewriteRunner` |
| `Autocomplete/` | Focused-field tracking, caret probing, ghost-text overlay (AppKit) |
| `Dictation/` | Push-to-talk capture, Apple / OpenAI transcription, cleanup |
| `Reader/` | Speech synthesis of the selection or clipboard (Apple voices or optional OpenAI TTS) |
| `Hotkey/` | Slot-based Carbon hotkeys; Caps Lock expander + Caps-aware chord display |
| `Developer/` | Cheat-code unlock, caret inspector, trace panel, log viewer |
| `DesignSystem/` | Shared tokens, WHEN → THEN → RESULT grammar, components, and overlay presentations |
| `Services/Preferences.swift` | UserDefaults keys + migrations |

Agent-oriented notes and toolchain traps: [CLAUDE.md](CLAUDE.md).

## Contributing

Bug reports, app-coverage fixes, prompt/tests, and docs are the highest
leverage. Please read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a PR —
especially the privacy house rules.

## License

[MIT](LICENSE) © 2026 Scott Latz · **plumafina**
