# Notes for coding assistants

Rinsed redacts personal details from PDFs on the user's Mac. Read `README.md` first, then `docs/ARCHITECTURE.md`.

## Rules that must not be broken

- **Nothing leaves the Mac.** No new network request without a matching, explicit user action. The only ones today:
  two model downloads and the update check. No analytics, no logging of document text or saved details.
- **Never export a wrong or partial file.** A page that cannot be drawn, read or checked fails the document. Do not
  skip a page: later boxes would land on the wrong page.
- **A failed check is not a pass.** If the saved file cannot be read back, say so; never report "nothing readable".
- **Saved details need authentication** to view, change or use. Do not cache them anywhere readable without it.
- **The assistant only chooses among found items.** It never invents rectangles and never sees a way to send text out.
- **Nothing a finder found is merged away or altered.** Each result is kept as a part (its own box, kind and text).
  An item in the list is a group of parts; its text lists all of them, and export covers each part's box.
- **An item's switch only controls what its row names.** Parts are grouped only when they overlap on a line, or are
  the same kind and touch. Two different things side by side stay two items.
- **A choice carries across a re-scan only to an item made of exactly the same parts.** Anything that changed starts
  hidden again.
- **Test launch options exist only in development builds** (`RINSED_TESTHOOKS`). A release must not read them.

## Working here

- Build with full Xcode: `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` if `swift build` fails.
- `./scripts/fetch-deps.sh` once, then `swift test` and `./make_app.sh`.
- All page coordinates are in one "display space" per page: the crop box, rotated as shown, origin bottom-left at
  zero, in points. `Engine.Geometry` is the only place that converts. Do not mix in raw PDFKit bounds.
- A change to detection can trade recall for over-hiding. Add a unit test for the case, and say in the change what
  you measured.
- Comments explain why, in plain words. Keep them true when you change the code.
