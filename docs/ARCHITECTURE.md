# How Rinsed works, and why

## The path of a document

```
PDF ─▶ read each page ─▶ find details ─▶ group into items ─▶ person reviews ─▶ export ─▶ read back and check
       (text, form        (saved details,  (one item per     (click, drag,     (image-only   (text recognition on
        fields, pixels)    patterns, model)  thing, per kind)  or ask)           pages)        the saved file)
```

### Reading (`RedactKit/PageText.swift`, `Engine.read`)

A page is read three ways because each misses things the others catch: the text layer misses scans, text recognition
misreads small print, and form-field values are in neither until the page is drawn. Each reading produces words with
rectangles. A form field is one indivisible word, so hiding any part of a field hides all of it.

All rectangles are converted once into the page's display space (crop box, rotation applied, origin at zero) by
`Engine.Geometry`. Everything downstream (finders, the screen, export, the check) uses that one space. Before this,
rotated and cropped pages put boxes in the wrong place.

If any page cannot be drawn or read, the document fails. Skipping would shift every later box to the wrong page.

### Finding (`RedactKit/Detectors.swift`, `RedactModels/Gliner2Detector.swift`)

- `PresetDetector`: the person's saved details, matched exactly but tolerant of spacing and punctuation.
- `PatternDetector`: number shapes (phone, SSN, card, routing and so on).
- `Gliner2Detector`: the optional model, for names and addresses nobody listed.

A hit always covers whole words. A "repeat pass" then looks for every found value elsewhere in the document.

### Parts and items (`Engine.detect`, `Engine.grouped`, `Engine.repeats`, `Array<Finding>.rescanned`)

Every finder result is kept exactly as found, as a `Part`: its box (always whole words), its kind, the text matched
and the words the box covers. A part is only dropped when another part has the same box and the same words.

A `Finding` is what the person sees: one row, one bar on the page, one switch. It is a group of parts:

- parts that overlap on a line, whatever each finder called them (one piece of text, one bar);
- parts of the same kind that touch on a line (a first name and a surname);
- lines of an address directly under each other.

Two different things side by side stay two items. Grouping loses nothing: the item's text lists every part, export
covers each part's box (never the bounding box of the group), and an item is visible by default only if every kind in
it is. The repeat pass searches for each model-found part as found. After a re-scan, an item keeps its id and the
choice made on it only if it is made of exactly the same parts; otherwise it starts hidden again.

### Review (`RedactApp`)

Where things are: `AppState.swift` is the state the window shows, and `Doc.swift` one open document. The work is in
extensions by topic: `AppState+Details` (saved details and Touch ID), `AppState+Models` (the two optional models),
`AppState+Assistant` (typed requests and undo) and `AppState+Export` (saving and reading back). Each part of the
window has its own file: `DocRail`, `PageCanvas`, `PromptBar`, `FoundSidebar`, `SetupSheet`, `DetailsSheet`.


The app holds, per document, the findings and whether each is hidden. Page pictures are drawn when a page scrolls
into view and only recent ones are kept (`RedactKit/PageCache.swift`), so memory does not grow with page count.

The prompt bar (`RedactAssist`) gives the assistant an outline of the page (sections and the found items in them) and
asks which types and sections the request is about. The reply is resolved to a set of existing items; a request that
matches nothing changes nothing. The model cannot add items or produce text that goes anywhere.

### Export (`Engine.export`)

Each page is drawn to a bitmap, the hidden rectangles are filled black, and the bitmap becomes the page. Nothing of
the original text, fonts, form data or metadata is copied. The file is written beside its destination under a
temporary name and moved into place only when complete.

### Check (`Engine.verify`)

The saved file is read back with text recognition. The check reports any word still readable inside a hidden
rectangle, and any saved detail or number pattern still visible anywhere. If the file cannot be read back, the app
says it was not checked.

## Saved details (`RedactKit/ProfileStore.swift`)

Details are encrypted (AES-GCM) with a key agreed against a Secure Enclave key that requires user presence. The
encrypted blob is a Keychain item. Saving needs no prompt; reading needs Touch ID or the Mac password every time the
app starts using them. If the person declines, the app runs without saved details.

## Models

Neither model ships in the app. `ModelFetch` downloads a fixed list of files from a pinned revision into a staging
folder, checks size and SHA-256 for each, and only then moves the folder into place. It refuses to replace a folder
it did not create.

The assistant runs on MLX, whose Metal shaders come prebuilt in the app. The build of those shaders for macOS 15
does not load on macOS 14, and the build for 14 lacks a part MLX uses on 15 and later, so each system gets its own.
The two files are nearly the same: the app carries the one for macOS 15 and a 4 MB patch (`BinaryPatch`). On macOS 14
only, the first time the assistant is loaded, `LocalLLM/Shaders.swift` puts the macOS 14 build together in the app's
support folder and uses it only if its SHA-256 is the one the patch states. That check is repeated before every use.
No network is involved, and nothing of MLX is touched on macOS 14 before this is done.

## Updates (`RedactApp/Updates.swift`)

Sparkle, with automatic checks off by default. A check fetches `appcast.xml` from the website. An update installs
only if it is signed with this project's update key and notarised by Apple.

## Builds

`make_app.sh` assembles the app bundle from the SwiftPM build. Development builds define `RINSED_TESTHOOKS`, which
enables launch arguments used by the UI check (open this file, use this details file, export here). Release builds
(`RINSED_RELEASE=1`) do not contain that code, contain no models and no links out of the bundle.

## Known limits

- The detection model needs a lot of working memory on dense pages (several gigabytes at peak).
- Export pages are images: the output is not searchable and is larger than the original.
- Whole-word and whole-field coverage hides some amounts and dates that did not need hiding.
