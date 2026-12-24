import AppKit

/// The menu bar, arranged like the one in Pages and with the same shortcuts.
@MainActor enum MainMenu {
    private static func item(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0, symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }
    private static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title), holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menu.items = items
        holder.submenu = menu
        return holder
    }

    static func make() -> NSMenu {
        let main = NSMenu(), line = { NSMenuItem.separator() }
        let services = menu("Services", [])
        NSApp.servicesMenu = services.submenu
        let recents = menu("Open Recent", [item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:)))])
        // AppKit fills this menu in once it knows which one it is.
        recents.submenu?.perform(NSSelectorFromString("_setMenuName:"), with: "NSRecentDocumentsMenu")
        typealias W = EditorWindowController

        let window = menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))), line(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.windowsMenu = window.submenu
        let help = menu("Help", [item("Pages Tools Help", #selector(AppDelegate.showHelp(_:)), "?")])
        NSApp.helpMenu = help.submenu

        main.items = [
            menu("Pages Tools", [
                item("About Pages Tools", #selector(AppDelegate.showAbout(_:))), line(), services, line(),
                item("Hide Pages Tools", #selector(NSApplication.hide(_:)), "h"), item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))), line(), item("Quit Pages Tools", #selector(NSApplication.terminate(_:)), "q"),
            ]),
            menu("File", [
                item("Open…", #selector(NSDocumentController.openDocument(_:)), "o", symbol: "arrow.up.right.square"), recents, line(),
                item("Close", #selector(NSWindow.performClose(_:)), "w"), item("Save", #selector(NSDocument.save(_:)), "s", symbol: "square.and.arrow.down"),
                item("Save As…", #selector(NSDocument.saveAs(_:)), "S", [.command, .shift]), item("Revert to Saved", #selector(NSDocument.revertToSaved(_:))), line(),
                item("Print…", #selector(NSDocument.printDocument(_:)), "p"), item("Export…", #selector(W.export(_:)), "e", [.command, .shift], symbol: "square.and.arrow.up"), line(),
                item("Set Password…", #selector(W.setPassword(_:)), symbol: "lock"), line(),
                item("Edit in Pages", #selector(W.editInPages(_:)), "e", [.command, .option], symbol: "square.and.pencil"),
            ]),
            menu("Edit", [
                item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "Z", [.command, .shift]), line(),
                item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"), item("Paste", #selector(NSText.paste(_:)), "v"),
                item("Delete", #selector(NSText.delete(_:))), item("Select All", #selector(NSResponder.selectAll(_:)), "a"), line(),
                menu("Find", [
                    item("Find…", #selector(W.find(_:)), "f", symbol: "magnifyingglass"), item("Find and Replace…", #selector(W.findAndReplace(_:)), "f", [.command, .option]),
                    item("Find Next", #selector(W.findNext(_:)), "g"), item("Find Previous", #selector(W.findPrevious(_:)), "G", [.command, .shift]),
                ]),
                menu("Spelling and Grammar", [
                    item("Show Spelling and Grammar", #selector(NSText.showGuessPanel(_:)), ":"), item("Check Document Now", #selector(NSText.checkSpelling(_:)), ";"), line(),
                    item("Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:))),
                ]),
            ]),
            menu("Insert", [
                item("Embed File…", #selector(W.embedFile(_:)), "V", [.command, .shift], symbol: "paperclip"),
                item("Ordered Insert…", #selector(W.orderedInsert(_:)), "o", [.command, .option], symbol: "list.number"),
                item("Import PDF Pages…", #selector(W.importPages(_:)), "i", [.command, .option], symbol: "document.on.document"),
                item("Embedded Files in Contents…", #selector(W.contentsEntries(_:)), symbol: "list.bullet.rectangle"),
            ]),
            menu("Format", [
                item("Show Fonts", #selector(NSFontManager.orderFrontFontPanel(_:)), "t"), item("Show Colours", #selector(NSApplication.orderFrontColorPanel(_:)), "C", [.command, .shift]), line(),
                item("Bold", #selector(NSFontManager.addFontTrait(_:)), "b", tag: Int(NSFontTraitMask.boldFontMask.rawValue)),
                item("Italic", #selector(NSFontManager.addFontTrait(_:)), "i", tag: Int(NSFontTraitMask.italicFontMask.rawValue)),
                item("Bigger", #selector(NSFontManager.modifyFont(_:)), "+", tag: Int(NSFontAction.sizeUpFontAction.rawValue)),
                item("Smaller", #selector(NSFontManager.modifyFont(_:)), "-", tag: Int(NSFontAction.sizeDownFontAction.rawValue)),
            ]),
            menu("Arrange", [
                item("Open Embedded File", #selector(W.openSelection(_:)), symbol: "arrow.up.forward.app"), item("Preview", #selector(W.previewSelection(_:)), "y", symbol: "eye"), item("Rename Icon", #selector(W.renameSelection(_:))),
                item("Replace File…", #selector(W.replaceSelection(_:))), item("Match Files to Icons…", #selector(W.matchFiles(_:))), line(),
                item("Page Placement and Crop…", #selector(W.adjustPlacement(_:)), symbol: "crop"),
            ]),
            menu("View", [
                item("Show Page Thumbnails", #selector(NSSplitViewController.toggleSidebar(_:)), "p", [.command, .option]),
                item("Show Format Sidebar", #selector(NSSplitViewController.toggleInspector(_:)), "i", [.command, .option, .shift]), line(),
                menu("Zoom", [
                    item("Zoom In", #selector(W.zoomIn(_:)), ">", [.command, .shift]), item("Zoom Out", #selector(W.zoomOut(_:)), "<", [.command, .shift]), line(),
                    item("Actual Size", #selector(W.actualSize(_:)), "0"), item("Fit Width", #selector(W.fitWidth(_:))), item("Fit Page", #selector(W.fitPage(_:))),
                ]), line(),
                item("Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), "t", [.command, .option]), item("Customize Toolbar…", #selector(NSWindow.runToolbarCustomizationPalette(_:))),
                item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
            ]),
            window, help,
        ]
        for title in ["Bold", "Italic", "Bigger", "Smaller"] { main.item(withTitle: "Format")?.submenu?.item(withTitle: title)?.target = NSFontManager.shared }
        return main
    }
}
