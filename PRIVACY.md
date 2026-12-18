# Privacy

pluma (full name: plumafina) is designed so most writing stays on your Mac.
There is no account system, no analytics SDK, and no pluma backend.

## Default path (on-device)

- **Apple Intelligence** rewrites, completions, and dictation cleanup use
  Apple’s on-device Foundation Models. pluma does not send that text to the
  app developer.
- **Ollama** (optional) sends text only to `http://127.0.0.1:11434` on this
  Mac. Pluma refuses redirects and checks the local catalog before each request.
  Models need a positive size, digest and format. Pluma excludes remote entries
  and cloud tags. This relies on the local server accurately reporting its models.
- **Apple Speech** dictation (default) transcribes on-device. Audio is not
  written to disk and is not transmitted by pluma.
- **Reader** speaks selected (or clipboard) text with Apple’s on-device
  voices by default (including Premium / Enhanced voices you download in
  System Settings). Optional "Summarize, then read" processing uses the
  configured Apple Intelligence or Ollama writing provider before speech.
  Neither the source nor summary is stored.

## Optional OpenAI path

Settings → AI & models controls the shared cloud destination and API key.
The key lives in the macOS Keychain. You can use the Apple engines or local
Ollama without a cloud key.

- **Transcription** sends audio to the selected service. With Screen context
  enabled, it can also send terms from the focused window to improve recognition.
  If streaming fails, Pluma may retry with the recorded audio as a file.
  A destination or credential change stops the retry.
- **Speech cleanup** sends the transcript and editing instructions. Incomplete
  responses or refusals leave the transcript available for plain dictation.
- **Draft replies** use the cleanup engine even when ordinary cleanup is off.
  Cloud drafts can include spoken intent, the visible conversation, accepted
  phrases when style learning is on, and an imported style profile.
- **Reader speech** sends the selection, clipboard fallback, sample text or
  summary to the chosen speech engine. Reader checks that the original
  window and field still have focus before using a copied selection.
- **Model checks** send the key to the selected destination to request its
  model list. They do not send text, audio or screen context.
- **Developer comparison** sends a sample recording and transcripts to the
  selected cloud service even when regular dictation uses Apple. It excludes
  screen context. The comparison writes a temporary WAV file and attempts to
  delete it when the run ends. A crash can leave a temporary file behind.

## Optional custom endpoint

OpenAI is the default cloud destination. Choosing a custom HTTPS endpoint
sends the same inputs and stored key to that service. Use a service you trust.
A blank custom URL blocks requests until you enter an address or explicitly
select OpenAI. For cloud edits, the endpoint must return a completed Responses
result. Pluma rejects partial text.

## What pluma reads

| Capability | What it reads | Stored? |
|---|---|---|
| Rewrite selection | Selected text on demand. In Rex, Pluma can use a fresh copy from the drag, check the text under the drag, or invoke Copy and restore the clipboard. | Rex drag positions, a text fingerprint and clipboard version stay in memory briefly. No selection text is saved. |
| Autocomplete | Focused field text before the caret | In memory for the active suggestion only |
| Screen context (opt-in) | Text recognized in the focused window when Pluma can identify it unambiguously | In memory for the request |
| Conversation awareness (requires Screen context) | Visible thread in the focused window via Accessibility, with OCR fallback | Per request. Developer preview remains visible until dismissed or disabled. |
| Style memory (opt-in) | Accepted suggestion phrases only | Local JSON, capped at 300 entries |
| Spelling memory (on by default with spelling correction) | Accepted misspelling → correction pairs | Local JSON, capped at 200 entries |
| Style profile (opt-in) | Imported writing guide | Local markdown, capped at 3,000 characters |
| Dictation | Microphone while the shortcut is held | In memory during normal dictation. Developer comparison uses a temporary WAV file. |
| Reader | Selection or clipboard fallback, optionally summarized before speech | In memory during playback |

Password fields (`AXSecureTextField`) are never read for autocomplete or Reader.

## Diagnostics

A local diagnostics log under Application Support records operational events
(permission state, lengths, errors). It does not record field contents,
screen OCR text, conversation text, or suggestion text.

## Contact

Open a GitHub issue or use
[private vulnerability reporting](https://github.com/SLatz18/pluma/security)
for security-sensitive privacy questions.
