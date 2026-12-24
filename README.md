# Pages Tools

A Mac app that works alongside Apple Pages. It opens a Pages document, lets you edit its text, places files in it as clickable icons, and exports a PDF or Word file with those files inside.

- **Embedded files:** add PDFs, images and recordings as icons. In an exported PDF, clicking an icon opens that file as its own document. None of its pages are added.
- **PDF window:** opens exported PDFs so that their icons work, which Preview can't do. Adobe Acrobat can too.
- **Ordered insert:** add many files at once, in an order read from their names.
- **PDF page import:** make PDF pages into pages of the document, with fit, fill, margins and crop.
- **Contents:** list embedded files with page numbers that stay up to date.

It opens a copy, so the original document never changes. [PLAN.md](PLAN.md) has the full scope, and [Help.html](Resources/Help.html) is the user guide.

## Install

You need macOS 26 or later, on Apple Silicon or Intel, and Apple Pages.

1. Download an installer from [Releases](https://github.com/MattModeCode/pages-tools/releases/latest). Both work on either kind of Mac. Drag the app to Applications from the `.dmg`, or open the `.pkg` and follow its steps.
2. macOS blocks it the first time, because it isn't notarized by Apple. Open System Settings > Privacy & Security, scroll down and click **Open Anyway**.
3. The first time you open a document, macOS asks whether Pages Tools may control Pages. Allow it: Pages Tools can't work without that.

## Build

You need Xcode 26.

```sh
scripts/build.sh               # build/Pages Tools.app
scripts/build.sh installers    # also the .dmg and .pkg
```

To make a disk image that opens on other Macs without a warning, set `SIGN_ID` to a Developer ID Application certificate and `NOTARY_PROFILE` to a `notarytool` profile.

## Test

```sh
swift test              # unit tests
PAGES=1 swift test      # also drives the real Pages app, about 5 minutes
```

## How it works

| Part | Where |
|---|---|
| Window, page view, sidebar and sheets | `Sources/PagesTools` |
| Document session, exports and file formats | `Sources/PagesToolsCore` |
| Talking to Pages | `PagesBridge.swift` |
| Unlocking and editing `.pages` files | `PagesLock.swift`, `IWA.swift` |

Pages does the layout, text changes and Word conversion. Pages Tools adds the icons, links, attachments and embedded objects. A `.pagestools` project holds the working copy and the original files, and is encrypted when it has a password.
