# Pages Tools: project plan

Status: version 3, built. Version 1.0 is on the Releases page.

**Changed in this version:** tool 3 (PDF page import) and tool 4 (embedded files in the table of contents).

## What it is

Pages Tools is a Mac app that works alongside Apple Pages. It opens a Pages document, lets you edit its text and place files in it as clickable icons, and exports a PDF or Word file with those files inside. The recipient gets one file, with no loose attachments and no broken links.

It has four tools:

1. **Embedded files:** put whole PDFs, images and audio files in a document as icons.
2. **Ordered insert:** add many files at once, sorted by parts of their filenames.
3. **PDF page import:** drag in a PDF and every page becomes a page of the document, not only the first.
4. **Contents entries:** list embedded files in the table of contents as clickable items.

It runs on Intel and Apple Silicon Macs with macOS 26 or later, and needs Pages installed.

## How it works

1. **Open** a `.pages` file. If it is locked, enter its password.
2. **Edit** the text and icons in a working copy. The original file is never changed.
3. **Save** as a Pages Tools project, which keeps the document and its embedded files together.
4. **Export** as PDF or Word. There is no export back to Pages.

## User interface

The goal is for Pages Tools to feel like an extension of Pages.

- **Layout:** the same arrangement as Pages, with a toolbar across the top, page thumbnails on the left, the document in the centre and a Format sidebar on the right.
- **Liquid Glass:** Apple's own Liquid Glass toolbar, sidebars, sheets, menus and buttons, not an imitation. The page itself stays plain and readable, as in Pages.
- **Toolbar:** View, Zoom, Embed File, Ordered Insert, Import PDF Pages, Contents, Export and Format.
- **Format sidebar:** changes with the selection. Text shows font, size and colour. An icon shows its file, label, size and position.
- **Familiar behaviour:** Pages' keyboard shortcuts, alignment guides, drag and drop, undo, zoom and full screen.
- **Appearance:** follows the Mac's light or dark mode, accent colour, and Reduce Transparency and Increase Contrast settings. Works with VoiceOver and the keyboard.
- **App icon:** an original design in the same style. Apple's Pages icon and artwork are not copied.

Each screen is compared side by side with Pages before it counts as done.

## Text editing

Click text on the page and type. Changes go into the working copy through Pages, which redraws the page, so the layout stays true to Pages.

| In Pages Tools | Still done in Pages |
|---|---|
| Add, change and delete text in the body, text boxes and shapes | Alignment, line spacing, lists and paragraph styles |
| Font, size, colour, bold and italic | Tables, charts, headers and footers |
| Find and replace, spell check, undo | Page setup, columns and templates |

Pages doesn't let other apps change the items on the right. **Edit in Pages** opens the working copy there, and Pages Tools picks up the changes when you return.

## Opening protected documents

- The app detects a locked document and asks for the password in a Mac-style sheet, showing the hint if there is one.
- A wrong password gives a clear message and another try. Cancel closes the sheet and changes nothing.
- The password is used only to open the file. It is not saved or logged.
- Any unlocked temporary copy is private to the app and deleted when the document closes.
- A project made from a locked document is encrypted too, with the same password unless you choose another.
- On export, the app warns that the new file is not protected and offers to set a password.
- If an added PDF is locked, the app asks for that password as well.

## Tool 1: embedded files

| Type | Formats |
|---|---|
| PDF | All PDFs |
| Images | Any image format, including JPEG, PNG, HEIC, TIFF, GIF, WebP, AVIF, SVG, Photoshop and camera RAW |
| Audio and voice recordings | Any audio format, including Voice Memos, M4A, MP3, WAV, AIFF, FLAC, AAC, AMR and OGG |

The original file is embedded unchanged. A format macOS can't read, such as WMA, can still be embedded but has no preview.

- Drag a file onto a page, or select an existing image and choose **Replace with file icon**.
- Each type has its own icon. Images can show a thumbnail, and audio shows its length.
- Move, resize, rename, replace or remove an icon. Click it to preview the PDF or image, or play the audio.
- Placeholder icons already added in Pages are recognized and can be matched to files.
- Before export, the app lists any icon that has no file, and shows the final size if the files make it large.

### What the recipient gets

| Export | PDF or image icon | Audio icon | Works in |
|---|---|---|---|
| PDF, standard (default) | Jumps to the PDF or image, added at the back of the file, with a link back | Opens the recording as an attachment | PDFs and images: Preview, Acrobat, browsers. Audio: Acrobat |
| PDF, with attachments | Opens the original file | Opens the recording | Acrobat; reportedly not Preview |
| Word | Opens the original file | Opens the recording | Word on Windows; not Word on Mac |

A PDF page can't hold a recording the way it holds an image, so audio needs an app that opens attachments. The app says this before exporting a document with audio.

## Tool 2: ordered insert

1. Add a batch of PDFs, images or audio files. The app splits a sample filename into parts:
   `Export | NC | CP | 2022 | 03 | 29`
2. Label the parts: year, month, day, text, number or ignore. Adjust a split by dragging across the characters.
3. Choose the sort order, such as date and then region, each ascending or descending. Text can also use a custom order, such as NC before MC.
4. Check the live preview. Files that don't fit the pattern are flagged, never skipped silently.
5. Insert them all as icons, in order.

Patterns can be saved and reused. Dates can be in any order, with two- or four-digit years and month names.

Example, sorted by date: `NC-CP-20220329`, `NC-JP-20220405`, `MC-JC-20230222`.

## Tool 3: PDF page import

1. Drag a PDF onto the page thumbnails, or choose **Import PDF Pages**. Dropping a PDF on a page asks whether to embed it as an icon or import its pages.
2. Choose which pages to import and where they go. Each one becomes its own page in the document.
3. Set how the pages are placed, for all of them together or one at a time:

| Setting | What it does |
|---|---|
| Fit | Shows the whole PDF page, as large as the document page allows |
| Fill | Covers the whole document page and trims what doesn't fit |
| Manual | Drag and resize the PDF page, or type exact margins |

4. Crop by dragging the edges, or by typing exact amounts for the top, bottom, left and right. For example, keep only the top half of a page.

A live preview shows the result. The original PDF stays in the project, so placement and crop can be changed later without losing quality. A locked PDF asks for its password.

## Tool 4: embedded files in the table of contents

- Choose which embedded files to list, add an optional heading, and pick where the list goes, such as below an existing table of contents.
- Each entry shows the file's name and the page its icon is on. Names and page numbers update when icons are renamed, moved or removed.
- In an exported PDF, clicking an entry opens the file the same way its icon does. The files also appear in the PDF's own contents sidebar.
- In Word, clicking an entry jumps to the file's icon.

Pages doesn't let other apps add lines to its automatic table of contents, so these entries are a matching list that Pages Tools maintains.

## Build order

| Stage | Result | Done when |
|---|---|---|
| 1. Proof | Small tests of the risky parts | A locked file opens, a text edit keeps its formatting, and all exports are tried with a PDF, an image and a recording in Preview, Acrobat, and Word on Mac and Windows |
| 2. App and interface | Window, Liquid Glass design, password sheet, page view, projects | A real document opens, saves and reopens, and the window holds up beside Pages |
| 3. Editing | Text and embedded icons | Text and icons can be changed without disturbing the rest of the page |
| 4. Export | PDF and Word | Every icon works, in the apps listed above, on a computer without the original files |
| 5. Ordered insert | Filename patterns, sorting, preview | The example files and several other naming styles sort correctly |
| 6. PDF page import | Fit, fill, manual placement and crop | A multi-page PDF arrives with every page in order, and each setting works per page and for all pages |
| 7. Contents entries | Clickable list that stays up to date | Every entry opens the right file in an exported PDF |
| 8. Release | Polish, accessibility, signed installer | It installs and runs on Intel and Apple Silicon |

If stage 1 shows that something here can't work, the plan is revised before stage 2.

## Main risks

- **Text editing:** this is now the largest part of the project. Pages lets other apps change text, but speed and formatting in long documents are untested. Fallback: edit text in a side panel instead of directly on the page.
- **Locked files:** Apple doesn't document the format. Open-source projects have worked it out, but it must be tested with current Pages. Fallback: Pages shows its own password prompt.
- **Audio on Mac:** recipients who use only Preview or Word on Mac can't play embedded recordings. Tested: neither opens embedded files.
- **Word on Mac:** embedded files show an icon but don't open. Tested in Word 16, so the app says so before a Word export.
- **Word layout:** Pages does the conversion, so complex layouts may shift.
- **Page-sized images:** Pages may push text aside to make room for a full-page PDF image. This is tested before tool 3 is built.
- **Finding icons:** Pages lets other apps read an image's position, size and description. Images that sit inline with text still need testing.

## Technology

Native Swift and SwiftUI, with Apple's PDFKit for pages and its built-in image and audio support. Pages itself does the text changes and the PDF and Word conversion. macOS 26 is the minimum because Liquid Glass and the current version of Pages both require it.

## Not in version 1

- Recording audio inside the app. Existing recordings are added as files.
- Exporting back to `.pages`.
- Embedding video or other file types.
- iPhone and iPad versions.
