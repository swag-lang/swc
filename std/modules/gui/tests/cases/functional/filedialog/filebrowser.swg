#global private

using Swag, Core, File

// Folder selection keeps a stable action and puts the chosen path in the leading slot.
#test
{
    let root = Testing.tempFilePath("swag-dialog-polish-", "")
    expect Directory.create(root, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    expect Directory.create(Path.combine(root, "Short"))
    let longName = "A folder with a very long name that must never displace the Cancel button"
    expect Directory.create(Path.combine(root, longName))

    var host: Testing.HeadlessHost
    host.setup(900, 700, dpiScale: 1.5)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    let dlg  = FileDlg.create(ref host.surface, {mode: .SelectFolder, initialFolder: root.toString(), showLocationsPane: false})
    var rect = dlg.surface!.position
    rect.width = 540 * dlg.surface.dpiScale
    dlg.surface.setPosition(rect)
    let primary     = unwrap dlg.surface.defaultButton
    let normalWidth = primary.position.width
    let normalText  = String.from(primary.name.text)

    for name in [longName, "Short", ""]
    {
        rect.width = 1400 * dlg.surface.dpiScale
        dlg.surface.setPosition(rect)
        dlg.browser.setFileName(name)
        Swag.require(primary.name.text == normalText and primary.position.width == normalWidth)
        Swag.require(name.count ? dlg.browser.selectedPath() == dlg.browser.choiceLabel.text() : dlg.browser.choiceLabel.text().count == 0)
        rect.width = 540 * dlg.surface.dpiScale
        dlg.surface.setPosition(rect)
        dlg.applyLayout()
        let slot   = unwrap dlg.leadingControl!.parent
        let cancel = unwrap dlg.cancelButton()
        Swag.require(slot.surfaceRect().right() + dlg.themeMetrics().dialog_BtnPadding <= cancel.surfaceRect().x)
        Swag.require(cancel.surfaceRect().right() < primary.surfaceRect().x)
        Swag.require(primary.surfaceRect().right() <= dlg.surfaceRect().right() - dlg.padding.z)
        Swag.require(not dlg.browser.listCtrl.scrollWnd.showBarH)
    }

    Swag.require(primary.position.width == normalWidth)
    let field = dlg.browser.pathField
    let path  = dlg.browser.pathBar
    Swag.require(path.position.y >= field.themeMetrics().focusRing_Size)
    Swag.require(path.position.bottom() <= field.position.height - field.themeMetrics().focusRing_Size)
    dlg.browser.pathField.setText("no matching folders")
    Swag.require(dlg.browser.listCtrl.lineCount() == 0)
    dlg.browser.listCtrl.scrollWnd.setScrollPos(100, 0)
    Swag.require(dlg.browser.listCtrl.scrollWnd.scrollPosition().x == 0)
    dlg.surface.destroy()
    host.pump()
}

// A breadcrumb popup sorts folder names naturally, marks the current branch, and navigates.
#test
{
    let root = Testing.tempFilePath("swag-path-menu-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    for name in ["Folder 10", "Folder 2", "Folder 1"]
    {
        expect Directory.create(Path.combine(root, name))
    }

    var host: Testing.HeadlessHost
    host.setup(700, 460)
    let current = Path.combine(root, "Folder 2")
    let browser = FileBrowserCtrl.create(ref host.root, {initialFolder: current.toString(), showLocationsPane: false}, {0, 0, 680, 420})
    var opened: bool
    host.app.sigFrame += func|host = ref host, ref opened|(_)
    {
        if opened
        {
            return
        }

        let menu = unwrap host.capturedPopupMenu()
        Swag.require(menu.items.count == 3)
        Swag.require(menu.items[0]!.name.text == "Folder 1")
        Swag.require(menu.items[1]!.name.text == "Folder 2" and menu.items[1]!.checked)
        Swag.require(menu.items[2]!.name.text == "Folder 10")
        for item in menu.items
        {
            let icon = item!.icon
            Swag.require(icon.isValid())
            Swag.require(icon.color == host.theme.colors.fileKind_Folder)
        }

        opened = true
        menu.setEndModal(menu.items[0]!.id)
    }

    browser.pathBar.breadcrumb.openMenu(browser.pathBar.breadcrumb.items.count - 2)
    Swag.require(opened)
    var expected = Path.combine(root, "Folder 1")
    Path.normalize(ref expected)
    Swag.require(browser.currentFolder == expected, Format.toString("expected %, found %", expected, browser.currentFolder))
}

// The file browser composite builds its sub-controls and resolves selections
// independently of any dialog/surface.
//
// The selection checks do not enumerate a real folder: they exercise name and filter
// resolution independently of the files present on the test machine.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 460)
    var opt: FileDlgOptions
    opt.mode = .SelectFile
    opt.showLocationsPane = false
    opt.filters.add({name: "Text", extensions: ".txt;.md"})

    let fb = FileBrowserCtrl.create(ref host.root, opt, {0, 0, 600, 400})
    Swag.require((fb.editFile != null))
    Swag.require((fb.comboType != null))
    Swag.require((fb.listCtrl != null))
    Swag.require((fb.pathField != null))
    Swag.require((fb.upButton != null))
    Swag.require((fb.historyButton != null))
    Swag.require((fb.newFolderButton != null))
    Swag.require(fb.placesBar == null)
    Swag.require(fb.comboType.items.count == 1)
    Swag.require(fb.options.shortcuts.count == 6)
    Swag.require(fb.options.shortcuts[2].type == Env.SpecialDirectory.Downloads)
    Swag.require(not fb.canGoBack())
    Swag.require(not fb.canGoForward())

    // The file list is multi-column: the date and size keep their narrower defaults, and the names
    // take the room they leave.
    Swag.require(fb.listCtrl.header.items.count == 3)
    Swag.require(fb.listCtrl.header.itemWidthAt(0) > 220)
    Swag.require(Math.abs(fb.listCtrl.header.itemWidthAt(1) - 110) < 0.5)
    Swag.require(Math.abs(fb.listCtrl.header.itemWidthAt(2) - 72) < 0.5)

    // selectedPath combines the folder + typed name and appends the active
    // filter extension when missing.
    fb.setFileName("notes")
    Swag.require(fb.fileName() == "notes")
    let name     = fb.selectedPath()
    let fileName = unwrap Path.fileName(name.toString())
    Swag.require(fileName == "notes.txt")

    // A name that already carries the extension is kept as-is.
    fb.setFileName("report.txt")
    let name2     = fb.selectedPath()
    let fileName2 = unwrap Path.fileName(name2.toString())
    Swag.require(fileName2 == "report.txt")

    // Every extension offered by one filter is accepted as-is, not only its first one.
    fb.setFileName("readme.md")
    let name3     = fb.selectedPath()
    let fileName3 = unwrap Path.fileName(name3.toString())
    Swag.require(fileName3 == "readme.md")
    Swag.require(not fb.setCurrentFolder("this-folder-does-not-exist"))
    Swag.require(not fb.createFolder("bad/name"))
}

// SelectFolder mode offers a single "Folders" type entry.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 460)
    var opt: FileDlgOptions
    opt.mode = .SelectFolder
    opt.showLocationsPane = false
    opt.shortcuts.add({type: Env.SpecialDirectory.Desktop, name: "Workspace"})

    let fb = FileBrowserCtrl.create(ref host.root, opt, {0, 0, 600, 400})
    Swag.require(fb.comboType.items.count == 1)
    Swag.require(fb.options.shortcuts.count == 6)
    Swag.require((fb.editFile != null))

    // selectedPath must not index the (empty) filter list in SelectFolder mode.
    fb.setFileName("myfolder")
    let name     = fb.selectedPath()
    let fileName = unwrap Path.fileName(name.toString())
    Swag.require(fileName == "myfolder")
}

// File-browser history drops its forward branch after a new navigation.
#test
{
    var history: NavigationHistory
    history.push("C:/one")
    history.push("C:/two")
    history.push("C:/three")
    Swag.require(history.canGoBack())
    Swag.require(not history.canGoForward())
    Swag.require(history.goBack() == "C:/two")
    Swag.require(history.goBack() == "C:/one")
    Swag.require(history.canGoForward())
    Swag.require(history.goForward() == "C:/two")

    history.push("C:/other")
    Swag.require(history.entries.count == 3)
    Swag.require(history.entries[2] == "C:/other")
    Swag.require(not history.canGoForward())
}

// Recent-folder identity follows the target's path case policy.
#test
{
    let root = Testing.tempFilePath("swag-recent-case-", "")
    expect Directory.create(root, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)

    let upper = Path.combine(root, "Case")
    let lower = Path.combine(root, "case")
    expect Directory.create(upper)
    if not Path.equals(upper.toString(), lower.toString())
    {
        expect Directory.create(lower)
    }

    var state:   FileDlgState
    var options: FileDlgOptions
    options.mode              = .SelectFolder
    options.initialFolder     = upper.toString()
    options.showLocationsPane = false
    options.state             = ref state

    var host: Testing.HeadlessHost
    host.setup(640, 460)
    let browser = FileBrowserCtrl.create(ref host.root, options, {0, 0, 600, 400})
    browser.recordRecentFolder(upper.toString())
    browser.recordRecentFolder(lower.toString())

    let expectedCount = Path.equals(upper.toString(), lower.toString()) ? 1_u64 : 2_u64
    Swag.require(state.recentFolders.count == expectedCount)
}

// The reusable dialog state receives the column widths on destruction, and the
// recent-folder history keeps unique existing folders, most recent first.
#test
{
    var state = FileDlgState{nameColumnWidth: 333, modifiedColumnWidth: 155, sizeColumnWidth: 77}

    var host: Testing.HeadlessHost
    host.setup(640, 460)
    with var opt: FileDlgOptions
    {
        .mode  = .SelectFile
        .showLocationsPane = false
        .state = ref state
        .filters.add({name: "Text", extensions: ".txt"})
    }

    let fb = FileBrowserCtrl.create(ref host.root, opt, {0, 0, 600, 400})
    Swag.require(Math.abs(fb.listCtrl.header.itemWidthAt(1) - 155) < 0.5)
    Swag.require(Math.abs(fb.listCtrl.header.itemWidthAt(2) - 77) < 0.5)

    // Recording the same existing folder twice keeps one entry at the front.
    let temp = Env.getSpecialDirectory(.Temp)
    fb.recordRecentFolder(temp.toString())
    fb.recordRecentFolder(temp.toString())
    Swag.require(state.recentFolders.count == 1)

    // A folder that does not exist is never recorded.
    fb.recordRecentFolder("Z:/this-folder-does-not-exist")
    Swag.require(state.recentFolders.count == 1)

    // Opening history must not probe every saved location, including offline folders.
    state.recentFolders.add("Z:/this-folder-does-not-exist")

    // The real history trigger must join its menu to the button, just like an options menu.
    host.root.applyLayout()
    host.pump()
    var checked: bool
    host.app.sigFrame += func|host = ref host, fb, checked = ref checked|(_)
    {
        if deref checked
        {
            return
        }

        let popup  = unwrap host.capturedPopupMenu()
        let anchor = fb.historyButton.surfaceRect()
        Swag.require(popup.popupAnchorButton == fb.historyButton)
        Swag.require(popup.popupBarItemSurfaceRect == anchor)
        Swag.require(popup.surfaceRect().y + popup.getPopupBodyRect().y == anchor.bottom() + popup.themeMetrics().menuPopup_AnchorGap)
        Swag.require(popup.items.count == 2)
        for item in popup.items
        {
            Swag.require(item!.icon.color == host.theme.colors.fileKind_Folder)
        }

        deref checked = true
        popup.setEndModal(null)
    }

    fb.historyButton.sigPressed.call(fb.historyButton)
    Swag.require(checked)

    // The name editor targets a folder only when its content names an existing one.
    fb.setFileName(temp.toString())
    Swag.require(not fb.typedFolderTarget().isEmpty())
    fb.setFileName("no-such-subfolder-anywhere")
    Swag.require(fb.typedFolderTarget().isEmpty())
}

// Dialogs create the composite before assigning its Center dock. The fields
// must acquire a useful width once the parent performs its first layout.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 460)
    var opt: FileDlgOptions
    opt.mode = .CreateFile
    opt.showLocationsPane = false
    opt.filters.add({name: "Encrypted container", extensions: ".scv"})

    let fb = FileBrowserCtrl.create(ref host.root, opt)
    fb.dockStyle = .Center
    host.root.applyLayout()
    fb.applyLayout()

    Swag.require(fb.editFile.position.width > 300)

    // Under the list, the name of a save, then the type filter as wide as its longest name.
    let form    = unwrap fb.editFile.parent
    let typeRow = unwrap fb.comboType.parent
    Swag.require(form.position.y >= fb.listCtrl.position.bottom())
    Swag.require(typeRow.position.y >= form.position.bottom())
    Swag.require(typeRow.position.bottom() <= fb.position.height)
    Swag.require(fb.comboType.position.width > 0 and fb.comboType.position.width < 300)
}

// The path field filters the rows by the words typed after the path, browses to a typed path on
// Enter, and climbs to the parent on Backspace when nothing is typed.
#test
{
    let root = Testing.tempFilePath("swag-filebrowser-field-", "")
    let sub  = Path.combine(root.toString(), "sub")
    expect Directory.create(sub.toString(), recurse: true)
    defer discard catch Directory.delete(root.toString(), recurse: true)
    discard expect File.writeAllText(Path.combine(root.toString(), "notes.md").toString(), "notes")
    discard expect File.writeAllText(Path.combine(root.toString(), "plan.txt").toString(), "plan")

    var host: Testing.HeadlessHost
    host.setup(640, 460)
    let fb = FileBrowserCtrl.create(ref host.root, {mode: .SelectFile, showLocationsPane: false, initialFolder: root.toString()}, {0, 0, 600, 400})
    Swag.require(fb.listCtrl.lines.count == 3)

    fb.pathField.setText("md")
    Swag.require(fb.listCtrl.lines.count == 1)

    fb.pathField.setText("sub/")
    Swag.require(fb.listCtrl.lines.count == 3)
    fb.pathField.sigSubmitted.call(fb.pathField)
    Swag.require((Path.fileName(fb.currentFolder.toString()) orelse "") == "sub")
    Swag.require(fb.pathField.text().count == 0)

    fb.pathField.setFocus()
    host.keyPress(.Back)
    Swag.require(fb.listCtrl.lines.count == 3)
}

// Preferred places stay first on the row, and built-in folders remain reachable in the overflow menu.
#test
{
    let root = Testing.tempFilePath("swag-filebrowser-places-", "")
    expect Directory.create(root.toString(), recurse: true)
    defer discard catch Directory.delete(root.toString(), recurse: true)

    var host: Testing.HeadlessHost
    host.setup(640, 460)
    var opt: FileDlgOptions
    opt.mode          = .SelectFile
    opt.showDrives    = false
    opt.initialFolder = root.toString()
    opt.shortcuts.add({type: Env.SpecialDirectory.Temp, name: "Current"})
    let fb     = FileBrowserCtrl.create(ref host.root, opt, {0, 0, 180, 300})
    let places = unwrap fb.placesBar
    for name in ["Documents", "Downloads", "Pictures", "Music", "Videos"]
    {
        let folder = Path.combine(root.toString(), name)
        expect Directory.create(folder.toString())
        places.addPlace(name, folder.toString())
    }

    host.root.applyLayout()
    places.arrange()
    Swag.require(places.visibleCount == 1)
    let target = places.stops[places.visibleCount].path.toString()

    var opened: bool
    host.app.sigFrame += func|host = ref host, places, target, opened = ref opened|(_)
    {
        if deref opened
        {
            return
        }

        let popup = unwrap host.capturedPopupMenu()
        Swag.require(popup.items.count == places.stops.count - places.visibleCount)
        deref opened = true
        popup.setEndModal(target)
    }

    let moreButton = unwrap places.moreButton
    moreButton.sigPressed.call(moreButton)
    Swag.require(opened)
    Swag.require(fb.currentFolder.toString() == target)
}

// Place membership follows target path case rules without confusing case-only siblings.
#test
{
    let root   = Testing.tempFilePath("swag-place-case-", "")
    let place  = Path.combine(root, "Case")
    let lower  = Path.combine(root, "case")
    let folder = Path.combine(lower, "child")
    expect Directory.create(place, recurse: true)
    if not Path.equals(place.toString(), lower.toString())
    {
        expect Directory.create(lower)
    }

    expect Directory.create(folder, recurse: true)
    defer discard catch Directory.delete(root.toString(), recurse: true)

    var host: Testing.HeadlessHost
    host.setup(640, 460)
    var options: FileDlgOptions
    options.mode          = .SelectFile
    options.showDrives    = false
    options.initialFolder = folder.toString()
    let browser = FileBrowserCtrl.create(ref host.root, options, {0, 0, 600, 400})
    let places  = unwrap browser.placesBar
    places.addPlace("Case", place.toString())

    let expectedIndex = Path.equals(place.toString(), lower.toString()) ? places.stops.count - 1 : Swag.U64.Max
    Swag.require(places.currentIndex() == expectedIndex)
}

// Drives stay on the main row, and choosing Downloads from More Places navigates to its folder.
#test
{
    var host: Testing.HeadlessHost
    host.setup(1600, 460)
    host.app.fixedDriveRoots.clear()
    for letter in ["C:/", "D:/", "E:/"]
    {
        host.app.fixedDriveRoots.add(letter)
    }

    let temp = Env.getSpecialDirectory(.Temp)
    var opt: FileDlgOptions
    opt.mode = .SelectFile
    opt.initialFolder = temp.toString()
    let fb     = FileBrowserCtrl.create(ref host.root, opt, {0, 0, 1400, 300})
    let places = unwrap fb.placesBar
    let drives = ref host.app.fixedDriveRoots
    Swag.require(drives.count > 0 and places.visibleCount > 0)

    for drive, idx in deref drives
    {
        var name = String.from(drive.toString())
        if name.count > 1
        {
            name.removeBack()
        }

        var path = String.from(drive.toString())
        Path.normalize(ref path)
        Swag.require(places.stops[idx].name == name)
        Swag.require(places.stops[idx].path == path)
    }

    var downloads = Env.getSpecialDirectory(.Downloads)
    Path.normalize(ref downloads)
    Swag.require(Directory.exists(downloads.toString()))

    var downloadsIndex = Swag.U64.Max
    for ref stop, idx in places.stops where stop.path == downloads
    {
        downloadsIndex = idx
    }

    Swag.require(downloadsIndex != Swag.U64.Max and downloadsIndex >= places.visibleCount)

    var opened: bool
    host.app.sigFrame += func|host = ref host, downloads = ref downloads, opened = ref opened|(_)
    {
        if deref opened
        {
            return
        }

        let popup = unwrap host.capturedPopupMenu()
        var found: bool
        for idx in 0 until popup.items.count
        {
            let item = popup.itemAt(cast(u32, idx))
            if item.name.text.toString() == strings().browser_Downloads
            {
                Swag.require((item.id orelse "") == downloads.toString())
                found = true
            }
        }

        Swag.require(found)
        deref opened = true
        popup.setEndModal(downloads.toString())
    }

    let moreButton = unwrap places.moreButton
    moreButton.sigPressed.call(moreButton)
    Swag.require(opened)
    Swag.require(fb.currentFolder == downloads)
}

// Opening a file from another folder works through the modal box's path field, not only in an
// embedded browser. Enter changes the folder; choosing a row then returns that file's full path.
#test
{
    let root   = Testing.tempFilePath("swag-filedlg-navigation-", "")
    let folder = Path.combine(root.toString(), "sub")
    expect Directory.create(folder.toString(), recurse: true)
    defer discard catch Directory.delete(root.toString(), recurse: true)
    discard expect File.writeAllText(Path.combine(folder.toString(), "notes.txt").toString(), "notes")

    var host: Testing.HeadlessHost
    host.setup(640, 460)
    let dlg = FileDlg.create(ref host.surface, {mode: .SelectFile, showLocationsPane: false, initialFolder: root.toString()})

    var browsed: bool
    host.app.sigFrame += func|host = ref host, dlg, folder = ref folder, browsed = ref browsed|(_)
    {
        if deref browsed
        {
            return
        }

        dlg.browser.pathField.setText("sub/")
        dlg.browser.pathField.sigSubmitted.call(dlg.browser.pathField)
        Swag.require(dlg.browser.currentFolder == deref folder)
        Swag.require(dlg.browser.listCtrl.lines.count == 1)
        dlg.browser.listCtrl.selectLine(0)
        let clicked = host.clickModalButton(Dialog.BtnOk)
        Swag.require(clicked)
        deref browsed = true
    }

    Swag.require(dlg.doModal() == Dialog.BtnOk)
    Swag.require(browsed and dlg.selectedPath() == Path.combine(folder.toString(), "notes.txt"))
    host.pump()
}

// The places at the top of the modal file box are real navigation controls: clicking Documents
// leaves Desktop and updates the folder the dialog will open from.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 460)
    var options: FileDlgOptions
    options.mode       = .SelectFile
    options.showDrives = false
    options.shortcuts.add({type: Env.SpecialDirectory.Desktop, name: "Desktop"})
    options.shortcuts.add({type: Env.SpecialDirectory.UserDocuments, name: "Documents"})
    let dlg = FileDlg.create(ref host.surface, options)
    var navigated: bool

    host.app.sigFrame += func|host = ref host, dlg, navigated = ref navigated|(_)
    {
        if deref navigated
        {
            return
        }

        let places = unwrap dlg.browser.placesBar
        Swag.require(places.stops.count >= 2)
        Swag.require(places.currentIndex() == 0)
        let documentPlace = ref places.stops[1]
        var point         = places.surfaceRect().topLeft()
        point.x += documentPlace.rect.x + documentPlace.rect.width * 0.5
        point.y += documentPlace.rect.vertCenter()
        Swag.require(not dlg.surface!.wnd.hitTestCaption(point))
        dlg.surface.surfaceToScreen(ref point)
        host.click(point)

        var expected = Env.getSpecialDirectory(.UserDocuments)
        Path.normalize(ref expected)
        if expected.back() == '/' and expected.length > Path.rootLength(expected.toString())
        {
            expected.removeBack()
        }

        Swag.require(dlg.browser.currentFolder == expected and places.currentIndex() == 1)
        let clicked = host.clickModalButton(Dialog.BtnCancel)
        Swag.require(clicked)
        deref navigated = true
    }

    Swag.require(dlg.doModal() == Dialog.BtnCancel)
    Swag.require(navigated)
    host.pump()
}

// The title of the modal file box is a native caption hit target, so the operating system can drag
// the floating sheet from it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 700)
    let dlg = FileDlg.create(ref host.surface, {mode: .SelectFile, showLocationsPane: false})
    var checked: bool

    host.app.sigFrame += func|host = ref host, dlg, checked = ref checked|(_)
    {
        if deref checked
        {
            return
        }

        let surface = unwrap dlg.surface
        var start   = surface.wnd.view.surfaceRect().topLeft()
        start.x += dlg.themeMetrics().dialog_Padding + 100
        start.y += dlg.themeMetrics().dialog_Padding + 5
        Swag.require(surface.wnd.hitTestCaption(start))
        let clicked = host.clickModalButton(Dialog.BtnCancel)
        Swag.require(clicked)
        deref checked = true
    }

    Swag.require(dlg.doModal() == Dialog.BtnCancel)
    Swag.require(checked)
    host.pump()
}

// Only an explicit folder selection appears at the foot; multiple selection keeps its count.
#test
{
    let root = Testing.tempFilePath("swag-filebrowser-choice-", "")
    expect Directory.create(Path.combine(root.toString(), "design").toString(), recurse: true)
    defer discard catch Directory.delete(root.toString(), recurse: true)
    discard expect File.writeAllText(Path.combine(root.toString(), "a.md").toString(), "aaaa")
    discard expect File.writeAllText(Path.combine(root.toString(), "b.md").toString(), "bb")

    var host: Testing.HeadlessHost
    host.setup(640, 460)

    let folders = FileBrowserCtrl.create(ref host.root, {mode: .SelectFolder, showLocationsPane: false, initialFolder: root.toString()}, {0, 0, 600, 400})
    Swag.require(not folders.comboType.isLocallyVisible())
    Swag.require(folders.typeRow.isLocallyVisible())
    Swag.require(folders.choiceLabel.text().count == 0)
    Swag.require(folders.selectedPath() == folders.currentFolder)
    folders.listCtrl.selectLine(0)
    Swag.require(folders.selectedPath() == folders.choiceLabel.text())
    Swag.require((unwrap Path.fileName(folders.selectedPath())) == "design")
    Swag.require(folders.listCtrl.header.itemWidthForColumn(2) == 0)
    Swag.require(folders.listCtrl.lines[0]!.items[1]!.horzAlign == .Right)
    folders.listCtrl.selectLine(0, false)
    Swag.require(folders.choiceLabel.text().count == 0)

    let files = FileBrowserCtrl.create(ref host.root, {mode: .SelectFiles, showLocationsPane: false, initialFolder: root.toString()}, {0, 0, 600, 400})
    Swag.require(files.choiceLabel.text().count == 0)
    files.listCtrl.selectLine(1)
    files.listCtrl.selectLine(2)
    Swag.require(files.listCtrl.isLineChecked(1) and files.listCtrl.isLineChecked(2))
    Swag.require(Utf8.startsWith(files.choiceLabel.text(), "2 "))

    // A checkbox unchecked lets its row go.
    files.listCtrl.setLineChecked(1, false)
    Swag.require(files.selectedPaths().count == 1)
}

// The chosen rows are the answer whatever their names hold, and nothing else once they are let go.
#test
{
    let root = Testing.tempFilePath("browser-names-", "")
    expect Directory.create(root, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    for name in ["a;b.txt", " c.txt", "d.txt"]
    {
        expect File.writeAllText(Path.combine(root, name), name)
    }

    var host: Testing.HeadlessHost
    host.setup(720, 260)
    let browser = FileBrowserCtrl.create(ref host.root, {mode: .SelectFiles, initialFolder: root, showLocationsPane: false}, {0, 0, 700, 240})
    Swag.require(browser.listCtrl.lines.count == 3)
    Swag.require(not browser.hasValidSelection())
    for line in 3_u32
    {
        browser.listCtrl.selectLine(line)
    }

    Swag.require(browser.selectedPaths().count == 3 and browser.hasValidSelection())
    for line in 3_u32
    {
        browser.listCtrl.selectLine(line, false)
    }

    Swag.require(browser.selectedPaths().isEmpty() and not browser.hasValidSelection())

    // Another content of the list lets the choice go too.
    browser.listCtrl.selectLine(2)
    Swag.require(browser.hasValidSelection())
    browser.pathField.setText("a;b")
    Swag.require(browser.listCtrl.selectedLines().isEmpty() and not browser.hasValidSelection())

    // A typed name stays when a folder is shown again.
    browser.pathField.setText("")
    browser.setFileName("d.txt; a.txt")
    browser.refresh()
    Swag.require(browser.selectedPaths().count == 2)
}
