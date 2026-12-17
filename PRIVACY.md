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

Dictation can use OpenAI for live transcription and/or cleanup when you choose
those providers and save an API key on Settings → AI. Reader can also send text
to OpenAI for speech synthesis when you choose OpenAI as the Reader speech
engine. One credential is shared by those opt-in features. In those modes:

- Microphone audio and/or transcript text are sent to OpenAI (dictation).
- Selected or summarized text is sent to OpenAI for speech synthesis (Reader).
- The API key is stored in the macOS Keychain, not in preferences files.
- When you save or check the key, pluma requests OpenAI's model list to verify
  access. That validation sends the credential but no selected text, transcript,
  microphone audio, or other user content.
- Apple Intelligence / Ollama / on-device voices remain available; OpenAI is
  never required.

The AI control center and the Dictation and Reader pages state which path is
active before you talk or listen.

## Optional custom endpoint

The OpenAI path's destination is configurable: by default requests go to
OpenAI's API, or you can point the same features at a custom OpenAI-compatible
endpoint you run or trust (a base URL entered on Settings → AI). The one
stored key authenticates against whichever endpoint is selected. Everything
above about what is sent — and when — applies unchanged to a custom endpoint.

## What pluma reads

| Capability | What it reads | Stored? |
|---|---|---|
| Rewrite selection | Selected text on demand. In Rex, Pluma can use a fresh copy from the drag, check the text under the drag, or invoke Copy and restore the clipboard. | Rex drag positions, a text fingerprint and clipboard version stay in memory briefly. No selection text is saved. |
| Autocomplete | Focused field text before the caret | In memory for the active suggestion only |
| Screen context (opt-in) | Frontmost window OCR at request time | No — discarded after the request |
| Conversation awareness (opt-in, requires screen context) | Visible conversation text in the frontmost window via Accessibility, OCR fallback, at request time | No — used for one request and discarded |
| Style memory (opt-in) | Accepted suggestion phrases only | Local JSON, capped at 300 entries |
| Spelling memory (opt-in) | Accepted misspelling → correction pairs | Local JSON, capped at 200 entries |
| Style profile (opt-in) | Imported writing guide | Local markdown, capped at 3,000 characters |
| Dictation | Microphone while the shortcut is held | No audio on disk; transcript in memory for one insertion |
| Reader | Selected text, or the clipboard if nothing is selected; optional in-memory summary; optional cloud speech request (OpenAI or your configured endpoint) | No — spoken in memory, not stored |

Password fields (`AXSecureTextField`) are never read for autocomplete or Reader.

## Diagnostics

A local diagnostics log under Application Support records operational events
(permission state, lengths, errors). It does not record field contents,
screen OCR text, conversation text, or suggestion text.

## Contact

Open a GitHub issue or use
[private vulnerability reporting](https://github.com/SLatz18/pluma/security)
for security-sensitive privacy questions.
