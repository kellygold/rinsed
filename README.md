# Rinsed: PDF Redactor

Rinsed is a Mac app that removes personal details from PDFs before you share them, for example before giving a tax
document to an AI assistant. Everything runs on your Mac. Your documents, the text read from them and what you type
are never sent anywhere.

It finds names, addresses, phone numbers, account and ID numbers, shows you every one, lets you change the selection
by hand or by typing a request ("don't redact the transactions"), and saves a new PDF in which the hidden areas are
black pixels with nothing underneath.

Status: 0.9. Apple silicon, macOS 14 or later.

**[Download Rinsed 0.9](https://github.com/kellygold/rinsed/releases/download/v0.9/Rinsed-0.9-arm64.dmg)** (signed and notarised disk image), or see [rinsed.app](https://rinsed.app).

## What it does

1. **Reads each page three ways**: the PDF's text, its form fields, and the pixels (Apple Vision text recognition),
   so scans and filled forms are covered.
2. **Finds details** with three finders that work together:
   - your own saved details, matched exactly (optional; kept sealed behind Touch ID),
   - built-in patterns for numbers such as phone, SSN and card numbers,
   - an optional on-device model (GLiNER2 PII) that recognises names, addresses and accounts it has never seen.
3. **Lets you review**: click an item on the page or in the list to show or hide it, drag to hide anything the
   finders missed, or ask the optional on-device assistant (Qwen3 4B) to change the selection.
4. **Exports a new file**. Every page is redrawn as an image with the hidden areas painted black, so the original
   text and form data are not in the file. The original PDF is left as it was.
5. **Checks its own work**: the saved file is read back with text recognition, and anything still readable under a
   box, or any saved detail or number pattern still visible, is reported.

No finder is perfect. Review the result before you share it.

## Privacy, concretely

- No account, no analytics, no crash reporting.
- The app makes a network request in exactly three cases, each started by you: downloading the detection model,
  downloading the assistant model, and checking for an update. Automatic update checks are off unless you turn them
  on in Settings.
- Model downloads fetch a fixed list of files from a pinned revision, and every file is checked against a SHA-256
  recorded in the source (`Sources/ModelFetch/ModelFetch.swift`).
- Saved details are encrypted with a key that lives in the Mac's Secure Enclave and can only be used after Touch ID
  or the Mac password (`Sources/RedactKit/ProfileStore.swift`). Without that, the app runs without your details.

## How the assistant is contained

The prompt assistant is a language model, so the app treats it as untrusted:

- It is given no tools. There is no tool-calling code in the app, and the app never launches another process.
- It sees the text of the page with the found items marked, and your request. Nothing else.
- Its reply is generated under a schema and can only be `{"action": "show" | "hide", "types": […], "sections": […],
  "items": […]}`. A URL, a command or a file path cannot appear in it. The app reads the numbers and flips those
  switches on items that were already found (`Sources/LocalLLM/LocalLLM.swift`, `Sources/RedactAssist/Assistant.swift`).
- Its weights are a safetensors file (data, no code), from a pinned revision, checked against a SHA-256.

The full design, with diagrams and the known limits, is at [rinsed.app/security](https://rinsed.app/security/).

## Build and run

Requires Xcode 26 or later (Swift 6.2) on an Apple silicon Mac.

```sh
./scripts/fetch-deps.sh     # ONNX Runtime and the MLX shader library, pinned and checksummed
swift test                  # unit tests: no models, no network beyond this machine
./make_app.sh               # builds build/Rinsed.app
open build/Rinsed.app
```

The models are not in the repository or the app. Settings offers to download each one, or to use a folder you
already have. The app works without them (patterns, your saved details and manual redaction).

There is also a command-line tool, built alongside the app:

```sh
swift run -c release redact in.pdf out.pdf --profile details.json
```

## Layout

| Path | What it is |
|---|---|
| `Sources/RedactKit` | The engine: reading pages, the detail and pattern finders, grouping what they find into items, export, the read-back check, the sealed details store. No UI, no models. |
| `Sources/RedactModels` | The GLiNER2 detection model on ONNX Runtime, and its tokenizer. |
| `Sources/RedactAssist` | Turns a typed request into "show or hide these found items". The model only ever chooses among items already found. |
| `Sources/LocalLLM` | Runs the assistant model with MLX. On macOS 14 it first puts together the shaders that system needs (`Shaders.swift`). |
| `Sources/BinaryPatch` | One file written as its difference from another, checked by SHA-256. Used for those shaders, so the app carries 4 MB instead of a second 153 MB copy. |
| `Sources/ModelFetch` | Downloads a model: fixed file list, checksums, staged install. |
| `Sources/RedactApp` | The SwiftUI app. One file per part of the window (`DocRail`, `PageCanvas`, `PromptBar`, `FoundSidebar`, `SetupSheet`, `DetailsSheet`); `AppState` holds what the window shows, with its work in `AppState+Details`, `+Models`, `+Assistant` and `+Export`; `Doc` is one open document. |
| `Sources/redact` | The command-line tool. |
| `Tests` | Unit tests for the engine, the assistant's selection logic and downloads. |
| `scripts` | Dependency fetch, release packaging, icon generation, the accessibility-driven UI check. |
| `site` | The public website (GitHub Pages) and the update feed. |

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how the pieces fit and why they are built the way they are.
[AGENTS.md](AGENTS.md) is the short version for coding assistants. [THIRD-PARTY.md](THIRD-PARTY.md) lists what ships
in the app and under which licence.

## Known limits

Rinsed finds a lot, not everything. Read the result before you share it; that is what the review step is for.

- **Organisation names are not hidden.** A bank, employer or clinic's name stays unless you hide it by hand. Their
  addresses, phone numbers and account numbers are looked for.
- **It is best with your details saved.** On our synthetic test documents it hid 98 to 100% of the owner's saved
  details, and about 85 to 94% of the same details when none were saved and the model had to find them.
- **Other people's addresses can be cut short**, especially where one wraps onto a second line inside a sentence.
- **Some amounts and dates are hidden that need not be** (a few in a hundred, more on statements), because a model
  took them for something else. Click one to show it.
- **Scans depend on the text recognition.** A faint or skewed scan is read less well than a typed PDF.
- **The prompt bar changes what is already found; it finds nothing new.** It is a small on-device model, and it
  declines when it is not sure what you meant. When it shows something, the reply says what it showed.
- **The check after saving looks for your saved details and number patterns** in the exported file. It cannot know
  about something no finder recognised in the first place.
- **English-language, US-style documents are what it was built and tested on.** Australian and UK formats are in the
  test set; other languages are not.

## Licence

Rinsed is open source under the [GNU General Public License, version 3](LICENSE). You may use, study, change and
share it; if you distribute a changed version, it must be under the same licence with its source.
Copyright © 2026 Burner Tools (burner.tools). To send a change, see [CONTRIBUTING.md](CONTRIBUTING.md).

The name "Rinsed" and the app icon are not covered by that licence: a changed version needs its own name.

## Testing

- `swift test` runs the unit tests (a few seconds).
- `scripts/ui-check.sh <pdf> <details.json>` drives the built app through the accessibility interface and checks what
  a person would see: export and read-back, Settings, grouping, toggling, the prompt bar, undo. It needs both models
  installed and Accessibility permission for the terminal.

## Releasing

`scripts/package-dmg.sh` builds a release with no models and no test options, signs it with a Developer ID, has
Apple notarise it and produces a DMG. The comments at the top of the script list what it needs.
