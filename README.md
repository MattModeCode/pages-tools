# Pages Tools

A Mac app that works alongside Apple Pages. It opens a Pages document, lets you edit its text, places files in it as clickable icons, and exports a PDF or Word file with those files inside.

- **Embedded files:** add PDFs, images and recordings as icons that open the file.
- **Ordered insert:** add many files at once, in an order read from their names.
- **PDF page import:** make PDF pages into pages of the document, with fit, fill, margins and crop.
- **Contents:** list embedded files with page numbers that stay up to date.

It opens a copy, so the original document never changes. [PLAN.md](PLAN.md) has the full scope, and [Help.html](Resources/Help.html) is the user guide.

## Requirements

- macOS 26 or later, on Apple Silicon or Intel
- Apple Pages
- Xcode 26 to build

## Build

```sh
scripts/build.sh        # build/Pages Tools.app
scripts/build.sh dmg    # also build/Pages Tools.dmg
```

The script signs with the first certificate it finds. To make an installer that opens on other Macs without a warning, set `SIGN_ID` to a Developer ID Application certificate and `NOTARY_PROFILE` to a `notarytool` profile.

The first time it opens a document, macOS asks whether Pages Tools may control Pages. It can't work without that.

## Test

```sh
swift test              # unit tests
PAGES=1 swift test      # also drives the real Pages app, about 3 minutes
```

## How it works

| Part | Where |
|---|---|
| Window, page view, sidebar and sheets | `Sources/PagesTools` |
| Document session, exports and file formats | `Sources/PagesToolsCore` |
| Talking to Pages | `PagesBridge.swift` |
| Unlocking and editing `.pages` files | `PagesLock.swift`, `IWA.swift` |

Pages does the layout, text changes and Word conversion. Pages Tools adds the icons, links, attachments and embedded objects. A `.pagestools` project holds the working copy and the original files, and is encrypted when it has a password.
