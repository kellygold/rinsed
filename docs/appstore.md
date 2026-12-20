# Mac App Store submission

The App Store build is the same app with three differences: it runs in the macOS sandbox, it has no updater (the
store updates it), and it has no permission to use the network, so it cannot download models. Models are added from
a folder (`rinsed.app/models/` lists the files). `RINSED_APPSTORE=1` selects it; see `Package.swift`.

## Building and uploading

```
scripts/package-appstore.sh --check          # says what is missing
RINSED_MAS_PROFILE=~/Downloads/Rinsed_Mac_App_Store.provisionprofile scripts/package-appstore.sh
```

The result is `build/dist/appstore/Rinsed-<version>-appstore.pkg` and the signed app beside it. To upload, either:

- `scripts/appstore/upload-with-xcode.sh build/dist/appstore/Rinsed.app <the profile>`, which uses the account signed
  in to Xcode (no key needed; Apple validates the build first and the script prints any refusal). 0.9 went up this way.
- set `RINSED_ASC_KEY` and `RINSED_ASC_ISSUER` when packaging (an App Store Connect API key, which an individual
  account has to request from Apple first), or
- drop the package on Apple's Transporter app.

Each upload for the same version needs a higher build number (`CFBundleVersion` in `make_app.sh`).

Screenshots: `scripts/appstore/screenshots.sh <made-up PDF> <details.json>` writes three 2880×1800 images to
`build/appstore-listing/screenshots/`. It needs an unlocked screen.

## What only the account holder can do

1. **Certificates.** Xcode > Settings > Accounts > the team > Manage Certificates > `+` > *Apple Distribution*, and
   again for *Mac Installer Distribution*.
2. **App ID.** developer.apple.com > Identifiers > `+` > App IDs > App > bundle ID `tools.burner.rinsed`, explicit,
   macOS. No capabilities need ticking.
3. **Profile.** developer.apple.com > Profiles > `+` > Distribution > *Mac App Store Connect* > that App ID > the
   Apple Distribution certificate. Download it and give its path as `RINSED_MAS_PROFILE`.
4. **App record.** appstoreconnect.apple.com > Apps > `+` > New App > macOS, name and bundle ID as below, SKU `rinsed`.
5. **Upload** as above, then choose the build on the version page.
6. **Fill in the listing** from the fields below, add the screenshots, answer the privacy and age questions, set the
   price, and submit for review.

The seller name the store shows is the legal name on the developer account. An individual account shows a person's
name; only an organisation account shows a company name.

## Listing

| Field | Value |
| --- | --- |
| Name | Rinsed: PDF Redactor |
| Subtitle (30) | Private redaction, on your Mac |
| Bundle ID | tools.burner.rinsed |
| SKU | rinsed |
| Primary category | Productivity |
| Secondary category | Utilities |
| Copyright | 2026 Burner Tools |
| Support URL | https://rinsed.app/ |
| Marketing URL | https://rinsed.app/ |
| Privacy policy URL | https://rinsed.app/privacy/ |
| Age rating | 4+ (answer "None" or "No" to every question) |
| Uses encryption | No (the app declares `ITSAppUsesNonExemptEncryption = false`) |
| Sign-in required for review | No |

**Promotional text (170)**

Local AI finds names, addresses and account numbers in your PDFs. What you redact is permanently removed. It all runs on your Mac, so nothing leaves it.

**Keywords (100)**

redact,redaction,pdf,privacy,black out,censor,pii,sanitize,anonymize,local ai,offline,ssn,document

**Description**

Rinsed finds personal details in a PDF and saves a copy with them permanently removed. Everything happens on your Mac. This version has no permission to use the network at all.

WHAT IT FINDS
• By their shape, built in: SSNs, phone numbers, emails and routing numbers.
• Your own details: save your name, address and account numbers once and Rinsed finds them exactly. They are kept in your Mac's Keychain behind Touch ID.
• With the optional detection model: names, addresses and account numbers it has never seen, other people's included.

YOU DECIDE
Everything found is listed and nothing is hidden behind your back. Switch any item back on, draw your own box, or add the optional assistant model and type what you want, like "don't redact the transactions".

PERMANENT
Each page of the copy is an image with black pixels where the details were. There is nothing under the bar to select, copy or recover. After saving, Rinsed reads the new file back and tells you if anything readable is left. Your original is not changed.

PRIVATE BY DESIGN
• No account, no analytics, no ads.
• Runs in the macOS sandbox with no network permission.
• Open source under the GPLv3: github.com/kellygold/rinsed

THE OPTIONAL MODELS
The two AI models are not part of this download. Get the files from rinsed.app/models and add the folder in Settings. Rinsed checks every file before it uses it. The detection model is about 600 MB and the assistant about 2.3 GB. Without them the app still works with its built-in finders, your saved details and boxes you draw yourself.

AI and text recognition can miss things. Review the redacted copy before you share it.

Requires a Mac with Apple silicon.

**What's new in this version**

First release on the Mac App Store.

**App privacy answers**

Data collection: *No, we do not collect data from this app.* The store then shows "Data Not Collected".

**Notes for App Review**

No account or sign-in is needed.

To try it: open any PDF (File > Add PDFs…, or drop one on the window). At the "Basic" level in Settings the app works with nothing else installed: it finds SSNs, phone numbers, emails and routing numbers, and you can draw boxes by hand. Press Export to save a redacted copy.

The app has no network entitlement and makes no network requests. Its two optional machine-learning models are therefore not downloaded by the app. To try them, download the files listed at https://rinsed.app/models/ into a folder and press "Add from folder…" beside the model in Settings. The app verifies each file against a SHA-256 checksum built into it, then copies it into its container. The models are data, not code: an ONNX model run by the bundled ONNX Runtime, and model weights run by the bundled MLX library.

"My details" stores values the user types in the Keychain and asks for Touch ID or the login password before showing or using them.

## Checked before submission

- The sandboxed build was run on macOS 14.8.7: both models added from a folder through the system folder chooser,
  a document read, the assistant asked, a redacted copy exported through the save dialog and read back.
- Not checked: "My details" in the sandboxed build as signed for the store (the Keychain treats a store-signed app as
  a different app from a local build). TestFlight is the place to check it.
- Apple's validation accepted build 0.9 (3) at upload, after the PDF document type was given a name.

## What was submitted

0.9 (build 3) was submitted for review on 20 December 2026 with the listing below and these choices:

- Price: free. It can be changed to paid later, which first needs Apple's Paid Applications agreement.
- Availability: 147 countries and regions. China mainland is left out (it needs a security assessment and an
  AI-content declaration) and so are the 27 EU states (they need the account's trader status under the Digital
  Services Act). Both can be added later on the Pricing and Availability page.
- Release: manual. Approval does not put the app on sale; pressing release does.
- Privacy: "Data Not Collected". Age rating: 4+. Content rights: no third-party content.
- Review contact email: hello@burner.tools.
