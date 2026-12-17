#global private

using Swag, Core, Gui

// A completed worker keeps its typed failure; the UI localizes it in the language active at presentation.
#test
{
    var window: MainWindow
    useReferenceVaultStrings()
    defer expect g_App.setLanguage(ReferenceLanguage)
    let path = Testing.tempFilePath("vault-operation-", ".bin")
    defer discard catch File.delete(path)

    window.operation.kind = .Create
    window.operation.path = path
    window.operation.size = MinimumSize - 1
    window.operation.task.submit(func|window = ref window|() { window.runOperation() })
    window.operation.task.wait()
    expect g_App.setLanguage("fr")
    let expectedFirst = Format.toString(appStrings().msg_SizeMinimum, (MinimumSize + 1024 * 1024 - 1) / (1024 * 1024))
    var firstMessage: String
    scope
    {
        var firstErrorOutcome: Swag.Error
        catch window.operation.error.raise() into firstErrorOutcome
        let firstError = firstErrorOutcome.value()
        Swag.require(firstError != null and not isCanceledError(firstError))
        firstMessage = caughtMessage(firstError)
        Swag.require(firstMessage == expectedFirst)
    }

    window.operation.error.reset()
    expect g_App.setLanguage(ReferenceLanguage)
    window.operation.size = MinimumSize
    window.operation.progress.cancel()
    window.operation.task.submit(func|window = ref window|() { window.runOperation() })
    window.operation.task.wait()
    scope
    {
        var canceledErrorOutcome: Swag.Error
        catch window.operation.error.raise() into canceledErrorOutcome
        let canceledError = canceledErrorOutcome.value()
        Swag.require(canceledError != null and isCanceledError(canceledError))
        let message = caughtMessage(canceledError)
        Swag.require(message == appStrings().msg_OperationStopped)
    }

    Swag.require(firstMessage == expectedFirst)
    Swag.require(not File.exists(path))

    window.operation.error.reset()
    window.operation.kind = .Unmount
    window.operation.task.submit(func|window = ref window|() { window.runOperation() })
    window.operation.task.wait()
    Swag.require(window.operation.error.isEmpty())
    window.operation.kind = .None
}

func useReferenceVaultStrings()
{
    Gui.registerLanguage("fr", "Français")
    registerAppStrings(ref g_App.resources)
    expect g_App.setLanguage(ReferenceLanguage)
}

// Key-file-only creation can be stopped during reading and retried with the same key.
#test
{
    let keyPath = Testing.tempFilePath("vault-key-", ".bin")
    defer discard catch File.delete(keyPath)
    let vaultPath = Testing.tempFilePath("vault-create-", ".bin")
    defer discard catch File.delete(vaultPath)

    const KeyFileSize = 128_u64 * 1024 * 1024
    scope
    {
        var file = expect File.open(keyPath, .CreateNew, .ReadWrite, .Read)
        expect file.resize(KeyFileSize)
    }

    useReferenceVaultStrings()
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    defer host.shutdown()
    window.showPage(.Create, animate: false)
    const MiB = 1024_u64 * 1024
    window.createPath.setText(vaultPath)
    window.createSize.setText(Format.toString("%", (MinimumSize + MiB - 1) / MiB))
    window.createKeyFiles.add(keyPath)
    window.submitCreate()

    Swag.require(window.page == .Progress)
    Swag.require(window.progressPage.what.text() == appStrings().ui_ReadingKeyFile)
    var deadline: Time.Stopwatch
    deadline.restart()
    var bytes = window.operation.progress.counts()
    while not bytes.done and not window.operation.task.isDone() and deadline.elapsedMilliseconds() < 5000
    {
        Threading.Thread.sleep(1_ms)
        bytes = window.operation.progress.counts()
    }

    Swag.require(bytes.phase == .KeyFile and bytes.total == KeyFileSize)
    Swag.require(bytes.done > 0 and bytes.done < bytes.total)
    window.reportProgress()
    Swag.require(window.progressPage.reading.text().count != 0)

    window.stopLongOperation()
    Swag.require(window.progressPage.what.text() == appStrings().msg_StopRequested)
    Swag.require(not window.progressPage.stop.isEnabled())
    window.finishOperation()

    bytes = window.operation.progress.counts()
    Swag.require(bytes.phase == .KeyFile and bytes.done < bytes.total)
    Swag.require(window.operation.kind == .None and window.statusMessage == .CreateCanceled)
    Swag.require(window.page == .Create and not File.exists(vaultPath))

    window.submitCreate()
    Swag.require(not window.operation.progress.isCanceled())
    window.finishOperation()
    Swag.require(window.operation.kind == .None and window.statusMessage == .Created)
    Swag.require(window.page == .List and File.exists(vaultPath))

    var access: VaultAccess
    access.setInputs("", window.unlockKeyFiles.toSlice())
    let credential = expect access.derive()
    var volume     = expect Volume.open(vaultPath, credential.toSlice())
    volume.close()
}

// Builds the real main window, at its smallest size, inside the frame of the shipped surface.
internal func testSetupMainWindow(host: *Testing.HeadlessHost, scale = 1.0_f32, width = cast(f32, MainWindow.MinWidth), height = cast(f32, MainWindow.MinHeight))->*MainWindow
{
    host.setup(width, height, scale)
    host.surface.updateFlags(SurfaceFlags.StandardWindow | SurfaceFlags.NoShadow)

    // The strip starts with the application's glyph, as the shipped window does.
    host.app.setAppIcon(expect Pixel.Png.decode(AppIcon))
    host.bindApplication(ref g_App)

    // The window resolves its application through its surface, so that is the one a language
    // switch travels through and the one that has to be able to find the translations. The
    // module global gets them too, because the code under test reads `g_App` directly.
    registerAppStrings(ref g_App.resources)
    registerAppStrings(ref host.app.resources)

    // Built on the surface root, the way the application builds it: the window installs itself
    // as the view of its surface, which destroys whatever view was there before.
    let result = MainWindow.create(ref host.surfaceWnd)

    result.applyLayout()
    return result
}

// Gives the window one mount destination of its own, so free host drives never change a result.
internal func useTestDestination(window: *MainWindow)
{
    window.mountDestinations.clear()
    window.mountDestinations.add(MountDestination{"D:", "D:"})
    window.drive.clear()
    window.drive.addItem("D:")
    window.drive.setSelectedIndex(0, notify: false)
}

// These in-memory display fixtures use the same POSIX paths on both targets.
const PictureMountedPath = "/home/vault/papiers.bin"
const PictureLockedPath  = "/vault.bin"
const PictureArchivePath = "/archives-2025.bin"

// Fills the list the way the charter pictures it: one vault mounted, two at rest.
internal func fillPictureList(window: *MainWindow)
{
    useTestDestination(window)
    window.privacyMode = false
    window.applyPrivacyControl()
    window.vaults.add(KnownVault{PictureMountedPath, "D:", false})
    window.vaults.add(KnownVault{PictureLockedPath, "D:", false})
    window.vaults.add(KnownVault{PictureArchivePath, "D:", false})
    window.mountedDrives.drives.add(MountedDrive{null, PictureMountedPath, "P:", "P:", true, false, false, 2 * 1024 * 1024 * 1024, 780 * 1024 * 1024})
    window.refreshVaults()
}

private func encodeTestState(fields: Serialization.Value)->Array!{u8}
{
    let schema   = expect Guid128.parse("f2a94db7-9e03-40d1-b9e3-1b00ea829fa5")
    var document = expect Serialization.Value.record(schema, 1)
    expect document.addField(1, fields)
    return expect Serialization.TagBin.encode(ref document)
}

// Writes and reads the state event at the same boundary the application state file uses.
internal func saveMainWindowState(window: *MainWindow)->String
{
    var fields:     Serialization.Value
    var serializer: Serialization.Serializer
    expect serializer.startNamed(ref fields, true)
    expect serializer.beginSection(.Unordered)
    expect window.serializeState(ref serializer)
    expect serializer.endSection()
    expect serializer.end()
    let wire = encodeTestState(fields)
    return String.from(cast(string, wire.toSlice()))
}

internal func loadMainWindowState(window: *MainWindow, bytes: [..] const u8)
{
    let document = expect Serialization.TagBin.decode(bytes)
    var fields   = expect document.field(0)
    var serializer: Serialization.Serializer
    expect serializer.startNamed(ref fields.value, false)
    expect serializer.beginSection(.Unordered)
    expect window.serializeState(ref serializer)
    expect serializer.endSection()
    expect serializer.end()
}

func containsStateBytes(bytes, needle: [..] const u8)->bool
{
    if not needle.count or needle.count > bytes.count
    {
        return false
    }

    for offset in bytes.count - needle.count + 1
    {
        if Swag.memcmp(bytes.buffer + offset, needle.buffer, needle.count) == 0
        {
            return true
        }
    }

    return false
}

// Reports whether the lens of `window` shows an entry titled `title`.
internal func lensHasEntry(window: *MainWindow, title: string)->bool
{
    for section in window.lens.results.sections
    {
        for ref entry in section!.entries where entry.title == title
        {
            return true
        }
    }

    return false
}

// Fails when `column` reaches past the bottom of `page`: a page at the window's smallest size
// still shows all it holds.
func assertColumnFits(page: *Wnd, column: *Wnd)
{
    let room = page.clientRect().height
    Swag.require(column.position.bottom() <= room + 0.5, "page column does not fit")
}

// The window is built in the reference language, on the list, whatever the language of the account.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    Swag.require(activeLanguage() == ReferenceLanguage)
    Swag.require(window.page == .List)
    Swag.require(window.list.title.text() == "Vaults")
    Swag.require(window.createButton.text() == "Create Vault")
    Swag.require(window.language == ReferenceLanguage)

    // The caption and lens share the owner that keeps and applies the appearance choices.
    Swag.require(window.appearanceButton.parent == ref host.surfaceWnd)
    Swag.require(window.appearanceButton.isLocallyVisible())

    window.themeIndex = cast(u32, AppearanceTheme.Dark)
    window.applyTheme()
    Swag.require(window.appearanceButton.appearanceTheme == .Dark and host.theme.colors.ground == ThemeColors.encrePalette().ground)
    window.themeIndex = cast(u32, AppearanceTheme.Light)
    window.applyTheme()
    Swag.require(window.appearanceButton.appearanceTheme == .Light and host.theme.colors.ground == ThemeColors.papierPalette().ground)
    window.themeIndex = cast(u32, AppearanceTheme.System)
    window.applyTheme()
    Swag.require(window.appearanceButton.appearanceTheme == .System and host.theme.colors.ground == ThemeColors.encrePalette().ground)
}

// Private state leaves session vaults and the browse folder in memory when privacy is enabled.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    Swag.require(window.privacyMode and window.privacyModeControl.isChecked())
    Swag.require(host.surfaceWnd.name.text == "Swag Vault — Privacy Mode")
    Swag.require(not window.protectHiddenOnMount)

    const VaultPath    = "C:\\private\\unlisted"
    const BrowseFolder = "C:\\private\\browse-private"
    window.openVault(VaultPath)
    window.foldVault()
    Swag.require(window.chosenPath.isEmpty())
    Swag.require(window.vaults.count == 1 and window.list.rowOf(VaultPath)!.isLocallyVisible())

    window.privacyModeControl.toggle()
    Swag.require(not window.privacyMode)
    Swag.require(host.surfaceWnd.name.text == ProductName)
    window.startupVaults.add(StartupVault{"C:\\private\\startup", "mount-x", true, false})
    window.fileDlgState.currentFolder = BrowseFolder
    let persistent = saveMainWindowState(window)
    Swag.require(containsStateBytes(persistent.toSlice(), "unlisted"))
    Swag.require(containsStateBytes(persistent.toSlice(), "browse-private"))

    window.privacyModeControl.toggle()
    Swag.require(window.privacyMode and window.startupVaults.isEmpty())
    Swag.require(host.surfaceWnd.name.text == "Swag Vault — Privacy Mode")
    Swag.require(window.vaults.count == 1 and window.list.rowOf(VaultPath)!.isLocallyVisible())
    Swag.require(window.fileDlgState.currentFolder == BrowseFolder)
    let saved = saveMainWindowState(window)
    Swag.require(not containsStateBytes(saved.toSlice(), "unlisted"))
    Swag.require(not containsStateBytes(saved.toSlice(), "startup"))
    Swag.require(not containsStateBytes(saved.toSlice(), "browse-private"))

    host.shutdown()
    var restoredHost: Testing.HeadlessHost
    let restored = testSetupMainWindow(ref restoredHost)
    loadMainWindowState(restored, saved.toSlice())
    Swag.require(restored.privacyMode and restored.vaults.isEmpty() and restored.list.rows.isEmpty())
    Swag.require(restoredHost.surfaceWnd.name.text == "Swag Vault — Privacy Mode")
    Swag.require(restored.fileDlgState.currentFolder.isEmpty() and restored.startupVaults.isEmpty())
    loadMainWindowState(restored, persistent.toSlice())
    Swag.require(not restored.privacyMode and restoredHost.surfaceWnd.name.text == ProductName)
}

// About is a lens entry, and reaches the standard application box.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    Swag.require(not window.appearanceButton.sigAboutRequested.isEmpty())
    host.clickModalButtonWhenShown(Dialog.BtnCancel)
    window.showAbout()
    host.pump()

    Swag.require(host.autoHandled)
    Swag.require(host.openedSurfaceCount() == 0)
}

// Every page holds what it shows in every shipped language, at the window's smallest size and at
// the scales a display commonly uses: nothing is arranged smaller than the text it has to show,
// and no column runs past the bottom of its page.
#test
{
    defer discard catch g_App.setLanguage(ReferenceLanguage)
    for scale in [1.0_f32, 1.5_f32]
    {
        var host: Testing.HeadlessHost
        let window = testSetupMainWindow(ref host, scale)
        useTestDestination(window)
        window.openVault("C:\\vaults\\one")

        for ref one in languages()
        {
            expect g_App.setLanguage(one.tag)
            host.notify(.LanguageChanged)
            Swag.require(host.surfaceWnd.name.text == Format.toString("% — %", ProductName, appStrings().ui_PrivacyMode))
            if one.tag == "fr"
            {
                Swag.require(host.surfaceWnd.name.text == "Swag Vault — Mode privé")
            }

            window.showPage(.List, animate: false)
            Testing.assertContentFits(window)
            let card = ref window.list.card
            Swag.require(card.panel.isLocallyVisible())
            let modify = unwrap card.header.modify
            Swag.require(modify.icon.isValid() and modify.flags.has(.IconOnly))
            Swag.require(modify.toolTip == appStrings().ui_ModifyVault)
            Swag.require(modify.position.right() <= card.header.clientRect().right() - RowOutset + 0.5)
            Swag.require(card.form.position.bottom() <= card.options.position.y + 0.5)
            Swag.require(card.mount.position.bottom() <= card.panel.position.height + 0.5)
            for child in card.options.children where child.isLocallyVisible()
            {
                Swag.require(card.options.position.x + child.position.right() <= card.mount.position.x + 0.5)
            }

            window.showPage(.Create, animate: false)
            Testing.assertContentFits(window)
            assertColumnFits(window.createPage, window.createPage.column)
            let create = window.createPage
            Swag.require(create.cancel.position.right() <= create.createAction.position.x)
            Swag.require(create.keyFiles.position.right() <= create.cancel.position.x)

            window.progressPage.begin("C:\\vaults\\one", .Randomizing)
            window.showPage(.Progress, animate: false)
            Testing.assertContentFits(window)
            assertColumnFits(window.progressPage, window.progressPage.column)

            window.progressPage.setStage(.ReadingKeyFile)
            window.progressPage.setProgress(0.25, 4 * 1024 * 1024 * 1024_u64, 16 * 1024 * 1024 * 1024_u64)
            Testing.assertContentFits(window)
            assertColumnFits(window.progressPage, window.progressPage.column)

            window.showPage(.Options, animate: false)
            Testing.assertContentFits(window)
            let options = window.optionsPage
            assertColumnFits(options, options.headColumn)
            Swag.require(options.column.position.x == options.headColumn.position.x)
            Swag.require(options.column.position.width == options.headColumn.position.width)
            Swag.require(options.headColumn.position.bottom() < options.scroll.position.y)
            Swag.require(options.column.position.bottom() <= options.scroll.scrollSize.y + 0.5)
            options.scroll.setScrollPos(0, options.scroll.scrollSize.y)
            let last     = options.startup.surfaceRect()
            let viewport = options.scroll.view.surfaceRect()
            Swag.require(last.y >= viewport.y and last.bottom() <= viewport.bottom() + 0.5)
            options.scroll.setScrollPos(0, 0)
        }

        window.showPage(.List, animate: false)
    }
}

// A page change arrives quietly: the incoming page fades in from its side without choosing focus.
#[Swag.TestTag("animation.vault")]
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    host.setReducedMotion(false)
    host.settleAnimations(window)

    window.showPage(.Create)
    Swag.require(window.focusedWindow() == null)
    host.advanceAnimations(0.05)
    Swag.require(window.createPage.presentationOpacity > 0 and window.createPage.presentationOpacity < 1)
    host.app.animator.finishAll()
    Swag.require(window.createPage.presentationOpacity == 1)
    Swag.require(not window.list.scroll.isLocallyVisible())
}

// A language switch re-labels the complete surface.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    defer discard catch g_App.setLanguage(ReferenceLanguage)

    fillPictureList(window)
    let row = window.list.rows[0]

    window.chooseVault(PictureLockedPath)
    let card = ref window.list.card
    card.toggleKeyFiles()

    host.activateOptionRowWhenShown(Gui.strings().appearance_Language)
    host.thenActivateOptionRow("Français")
    host.clickWnd(window.appearanceButton)
    Swag.require(host.autoHandled)

    Swag.require(card.keyFileList.isLocallyVisible())
    Swag.require(card.keyFileList.empty.text() == "Aucun fichier clé")
    Swag.require(card.keyFileList.add.text() == "Ajouter…")
    Swag.require(window.list.title.text() == "Coffres")
    Swag.require(row.unmount.text() == "Démonter")
    Swag.require(row.open.text() == "P:" and row.open.toolTip == "Ouvrir P:")
    Swag.require(window.createButton.text() == "Créer le coffre")
    Swag.require(window.mountButton.text() == "Monter")
    Swag.require(window.optionsPage.head.title.text() == "Options")
    Swag.require(Utf8.startsWith(window.vaultIdentity(PictureMountedPath), "monté sur P:"))

    window.unlockKeyFiles.add("/first.key")
    window.unlockKeyFiles.add("/second.key")
    window.refreshVaults()
    let files = card.keyFileList.files
    files.selectLine(1)

    expect window.appearanceButton.setAppearanceLanguage(ReferenceLanguage, notify: true)
    Swag.require(row.unmount.text() == "Unmount")
    Swag.require(card.keyFileList.isLocallyVisible())
    Swag.require(files.selectedLine() == files.lineAt(1))
    Swag.require(card.keyFileList.add.text() == "Add Files…")

    let destination = "/media/alice/a-very-long-mounted-vault-destination"
    let drive       = unwrap window.mountedDrives.find(PictureMountedPath)
    drive.mountLabel = destination
    window.refreshVaults()
    Swag.require(row.open.toolTip == Format.toString(appStrings().ui_OpenDrive, destination))
    Swag.require(Utf8.endsWith(row.open.text(), "…"))
    Swag.require(row.open.position.width <= VaultRow.DriveMaxWidth + 1)
}

// The visible progress reading follows the language switch, even while cancellation is pending.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    defer expect host.app.setLanguage(ReferenceLanguage)

    let progress = window.progressPage
    window.operation.kind = .Resize
    progress.begin(PictureMountedPath, .Resizing)
    progress.setProgress(0.25, 256 * 1024 * 1024, 1024 * 1024 * 1024, 12)
    window.showPage(.Progress, animate: false)
    expect window.appearanceButton.setAppearanceLanguage("fr")

    Swag.require(progress.what.text() == "Redimensionnement du coffre")
    Swag.require(progress.help.text() == appStrings().ui_NewCapacityHelp)
    Swag.require(progress.stop.text() == "Arrêter le redimensionnement")
    Swag.require(progress.reading.text() == "256 Mio sur 1 Gio · encore 12 s")
    Swag.require(progress.figure.percent == 25)
    Testing.assertContentFits(window)

    window.stopLongOperation()
    expect window.appearanceButton.setAppearanceLanguage(ReferenceLanguage)
    Swag.require(progress.what.text() == appStrings().msg_StopRequested)
    Swag.require(progress.reading.text() == "256 MiB of 1 GiB · 12 s left")
    Swag.require(not progress.stop.isEnabled())
    window.operation.kind = .None
}

// Picking a language remembers it, and the system entry restores "follow the account".
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    defer discard catch g_App.setLanguage(ReferenceLanguage)

    Swag.require(window.appearanceButton.language == ReferenceLanguage)
    Swag.require(window.list.newVault.text() == "New Vault")
    window.lens.open(">")
    Swag.require(lensHasEntry(window, "New Vault"))

    expect window.appearanceButton.setAppearanceLanguage("fr", notify: true)
    Swag.require(window.language == "fr")
    Swag.require(activeLanguage() == "fr")
    Swag.require(window.appearanceButton.language == "fr")
    Swag.require(window.list.newVault.text() == "Nouveau coffre")
    Swag.require(lensHasEntry(window, "Nouveau coffre"))
    window.lens.close()

    expect window.appearanceButton.setAppearanceLanguage("", notify: true)
    Swag.require(window.language.isEmpty())
    Swag.require(activeLanguage() == systemLanguage())
}

// With privacy mode off, the list remembers each vault with the drive and the read-only choice of
// its last mount, and never a credential.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    useTestDestination(window)

    window.privacyMode = false
    window.applyPrivacyControl()

    window.operation.path       = "C:\\vaults\\remembered"
    window.operation.mount      = "D:"
    window.operation.mountLabel = "D:"
    window.operation.readOnly   = true
    window.rememberMountedDrive()
    Swag.require(window.vaults.count == 1)
    Swag.require(window.vaults[0].drive == "D:" and window.vaults[0].readOnly)

    // Put unmistakable bytes in the password storage. Persistent state must never observe them.
    let secret = "not a setting"
    Swag.memcpy(ref window.mountPassword.storage[0], secret.buffer, secret.count)
    window.mountPassword.byteCount = secret.count

    var state       = saveMainWindowState(window)
    let secretBytes = cast([..] const u8, secret)
    Swag.require(not containsStateBytes(state.toSlice(), secretBytes))

    window.unlockKeyFiles.add("C:\\private\\access.key")
    state = saveMainWindowState(window)
    Swag.require(not containsStateBytes(state.toSlice(), "access.key"))

    window.mountedDrives.drives.clear()
    window.vaults.clear()
    window.forgetAccess()
    loadMainWindowState(window, state.toSlice())

    Swag.require(window.vaults.count == 1)
    Swag.require(window.vaults[0].path == "C:\\vaults\\remembered")
    Swag.require(window.vaults[0].drive == "D:" and window.vaults[0].readOnly)
    Swag.require(window.mountPassword.isEmpty())
    Swag.require(window.unlockKeyFiles.isEmpty())

    // Choosing it again starts from the choices of its last mount.
    window.chooseVault("C:\\vaults\\remembered")
    Swag.require(window.readOnly.isChecked())
    Swag.require(window.selectedMountPoint() == "D:")
}

// The last mount an earlier version saved joins the list once.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    var fields:     Serialization.Value
    var serializer: Serialization.Serializer
    var privacy  = false
    var settings = MountSettings{"C:\\vaults\\legacy", "mount-x", true}
    expect serializer.startNamed(ref fields, true)
    expect serializer.beginSection(.Unordered)
    expect serializer.serialize("MainWindow.privacyMode", ref privacy)
    expect serializer.serialize("MainWindow.mountSettings", ref settings)
    expect serializer.endSection()
    expect serializer.end()

    let bytes = encodeTestState(fields)
    loadMainWindowState(window, bytes.toSlice())
    Swag.require(window.vaults.count == 1 and
                 window.vaults[0].path == "C:\\vaults\\legacy" and
                 window.vaults[0].readOnly)
}

// Automatic-unmount choices are explicit persistent policy, and the timeout is only actionable
// while inactivity handling is enabled.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    Swag.require(window.unmountOnLock.isChecked())
    Swag.require(window.unmountOnSuspend.isChecked())
    Swag.require(not window.unmountOnIdle.isChecked())
    Swag.require(not window.idleTimeout.linksEnabled)

    window.unmountOnLock.toggle()
    window.unmountOnIdle.toggle()
    window.optionsPage.setTimeout(2)
    window.readAutoUnmountControls()
    var state = saveMainWindowState(window)

    window.autoUnmount = {}
    window.applyAutoUnmountControls()
    loadMainWindowState(window, state.toSlice())

    Swag.require(not window.autoUnmount.onSessionLock)
    Swag.require(window.autoUnmount.onSuspend)
    Swag.require(window.autoUnmount.onIdle)
    Swag.require(window.autoUnmount.idleMinutes == 30)
    Swag.require(window.idleTimeout.linksEnabled)

    // The switches are lens entries too, and the lens says which are on.
    discard window.runCommand(VaultCommands.UnmountOnSuspend)
    Swag.require(not window.autoUnmount.onSuspend)
}

// A configured event closes protected drives only. An unprotected container has no key to wipe
// and remains mounted, while startup marks remain policy for the next application start.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    window.mountedDrives.drives.add(MountedDrive{null, "C:\\protected", "mount-x", "X:", true, false, true, 0, 0})
    window.mountedDrives.drives.add(MountedDrive{null, "C:\\open", "mount-y", "Y:", false, false, false, 0, 0})
    window.addVault("C:\\protected")
    window.addVault("C:\\open")
    window.refreshVaults()
    window.handleAutoUnmount(.SessionLock)

    Swag.require(window.mountedDrives.drives.count == 1)
    Swag.require(window.mountedDrives.drives[0].path == "C:\\open")
    Swag.require(window.statusMessage == .AutoUnmounted)

    Swag.require(window.vaults.count == 2 and window.list.rows.count == 2)
    Swag.require(not window.isMounted("C:\\protected") and window.list.rowOf("C:\\protected")!.isLocallyVisible())

    window.autoUnmount.onSessionLock = false
    window.mountedDrives.drives.add(MountedDrive{null, "C:\\second", "mount-z", "Z:", true, false, false, 0, 0})
    window.handleAutoUnmount(.SessionLock)
    Swag.require(window.mountedDrives.drives.count == 2)
}

// A page begins without focus. Choosing a locked vault places the keyboard in its password,
// and Tab walks the access choices in reading order.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    useTestDestination(window)

    Swag.require(window.focusedWindow() == null)

    // The lens opened from the neutral list returns there. Its focused input disappearing must
    // not nominate the first quiet link and leave New Vault ringed.
    host.keyPress(Input.Key.Space, .Control)
    Swag.require(window.lens.isOpen())
    Swag.require(window.focusedWindow() != null)
    host.keyPress(Input.Key.Escape)
    Swag.require(not window.lens.isOpen())
    Swag.require(window.focusedWindow() == null)
    host.pump()
    Swag.require(window.focusedWindow() == null)
    Swag.require(not window.list.newVault.showsFocusRing())

    window.openVault("C:\\vaults\\one")
    Swag.require(window.mountPassword.hasFocus())
    Swag.require(window.mountButton.isEnabled())
    host.keyPress(Input.Key.Tab)
    Swag.require(window.drive.hasFocus())
    host.keyPress(Input.Key.Tab)
    Swag.require(window.list.card.keyFiles.hasFocus())
    host.keyPress(Input.Key.Tab)
    Swag.require(window.readOnly.hasFocus())
    host.keyPress(Input.Key.Tab)
    Swag.require(window.mountButton.hasFocus())

    // Escape folds the vault, and the keyboard goes back to the list.
    window.readOnly.setFocus()
    host.keyPress(Input.Key.Escape)
    Swag.require(window.chosenPath.isEmpty())
    Swag.require(not window.list.card.panel.isLocallyVisible())

    // Opening the create form leaves focus clear; editing its first field starts the keyboard path.
    window.showPage(.Create, animate: false)
    Swag.require(window.focusedWindow() == null)
    window.createPath.setFocus()
    Swag.require(window.createPath.hasFocus())
    host.keyPress(Input.Key.Tab)
    Swag.require(window.browseCreate.hasFocus())
    host.keyPress(Input.Key.Escape)
    Swag.require(window.page == .List)
}

// The file box is opened, backed out of, and left behind without the keyboard going missing.
//
// This is the whole browse gesture done from the keyboard: Tab to the action, Space to open the
// box, Escape to leave it, and the form resumes at the control the box was opened from.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    window.showPage(.Create, animate: false)
    Swag.require(window.focusedWindow() == null)
    window.createPath.setFocus()
    Swag.require(window.createPath.hasFocus())
    host.keyPress(Input.Key.Tab)
    Swag.require(window.browseCreate.hasFocus())

    // The box runs a nested loop, so the way out is armed before it opens. Escape first leaves
    // the path field and then reaches the cancel action. A box that
    // does not answer it is closed by hand after a few frames, so this fails on its assertion
    // rather than pumping frames until the runner gives up on it.
    var frames = 0_s32
    var forced: bool
    host.app.sigFrame += func|host = ref host, window, frames = ref frames, forced = ref forced|(app)
    {
        if not host.openedSurfaceCount()
        {
            return
        }

        deref frames += 1
        if deref frames <= 2
        {
            let focused = unwrap window.focusedWindow()
            Swag.require(focused.surface != window.surface, "dialog did not take keyboard focus")
            host.keyPress(Input.Key.Escape)
        }
        else if deref frames > 30
        {
            deref forced = true
            app.exitModal(Gui.Dialog.BtnCancel)
        }
    }

    host.keyPress(Input.Key.Space)

    // A zero frame count means the browse action never opened the box; `forced` means the box
    // opened and Escape was not what closed it.
    Swag.require(frames != 0)
    Swag.require(not forced)
    Swag.require(host.openedSurfaceCount() == 0)

    // Nothing was chosen, the page is still up, and the keyboard is back where it was.
    Swag.require((window.createPath.text()).count == 0)
    Swag.require(window.page == .Create)
    Swag.require(window.browseCreate.hasFocus())
}

// The notice line is named, not written, so it says the same thing in the new language; with
// nothing to say, it is not there.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    defer discard catch g_App.setLanguage(ReferenceLanguage)

    Swag.require(window.statusText() == "Ready — create a vault or choose one to open.")
    Swag.require(not window.list.notice.isLocallyVisible())

    window.statusDrive = "Z:"
    window.setStatus(.Mounted)
    Swag.require(Utf8.contains(window.statusText(), "Z:"))
    Swag.require(window.list.notice.isLocallyVisible())

    expect g_App.setLanguage("fr")
    Swag.require(Utf8.startsWith(window.statusText(), "Lecteur chiffré monté sur Z:"))
}

// A mount error leaves one summary and a wrapping explanation after its dialog is closed.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    defer host.shutdown()
    fillPictureList(window)
    window.chooseVault(PictureLockedPath)

    host.clickModalButtonWhenShown(Dialog.BtnOk)
    window.finishMount(volumeError(.PasswordOrDamaged))
    Swag.require(host.autoHandled)

    let notice = window.list.notice
    Swag.require(notice.isLocallyVisible() and notice.tone == .Stopped)
    Swag.require(notice.heading.text() == appStrings().msg_MountFailed)
    Swag.require(notice.detail.text() == appStrings().msg_ErrPasswordOrDamaged)
    Swag.require(notice.detail.position.y >= notice.heading.position.bottom())
    Swag.require(notice.detail.position.bottom() <= notice.position.height)
    Swag.require(notice.measureHeight(240) > notice.position.height)

    defer expect host.app.setLanguage(ReferenceLanguage)
    expect window.appearanceButton.setAppearanceLanguage("fr")
    Swag.require(notice.heading.text() == "Impossible de monter le disque virtuel.")
    Swag.require(notice.detail.text() == "Le mot de passe ou les fichiers clés sont incorrects, ou le conteneur est endommagé.")
    Swag.require(notice.detail.position.bottom() <= notice.position.height)

    expect window.appearanceButton.setAppearanceLanguage(ReferenceLanguage)
    Swag.require(notice.heading.text() == appStrings().msg_MountFailed)
    Swag.require(notice.detail.text() == appStrings().msg_ErrPasswordOrDamaged)

    window.setStatus(.Ready)
    Swag.require(not notice.isLocallyVisible() and not notice.detail.isLocallyVisible())
}

// A failure says its sentence in the active language, not the diagnostic the layer wrote.
//
// The volume layer reports an ErrorKind and an English diagnostic for whoever reads a
// report; what the reader is shown comes from the string table.
#test
{
    useReferenceVaultStrings()
    defer expect g_App.setLanguage(ReferenceLanguage)

    // The English diagnostic never reaches the reader, in either language.
    Swag.require(kindMessage(.PasswordOrDamaged) == "The password or key files are incorrect, or the container is damaged.")
    Swag.require(kindMessage(.Corrupted) == "The container is damaged.")
    Swag.require(kindMessage(.PasswordRequired) == "A password is required.")
    Swag.require(kindMessage(.Canceled) == "The operation stopped.")
    Swag.require(kindMessage(.General) == appStrings().msg_SystemError)

    // Every way a container can refuse to open answers the same sentence: telling wrong access
    // from a damaged container is exactly what the format refuses to do.
    Swag.require(kindMessage(.PasswordOrDamaged) != kindMessage(.Corrupted))

    expect g_App.setLanguage("fr")
    Swag.require(kindMessage(.PasswordOrDamaged) == "Le mot de passe ou les fichiers clés sont incorrects, ou le conteneur est endommagé.")
    Swag.require(kindMessage(.PasswordRequired) == appStrings().msg_PasswordRequired)
    Swag.require(kindMessage(.DiskFull) == appStrings().msg_ErrDiskFull)
    Swag.require(kindMessage(.General) == appStrings().msg_SystemError)

    // A kind that means nothing to a reader reads as the generic damaged-container wording.
    Swag.require(kindMessage(.DirectoryNotEmpty) == appStrings().msg_ErrDamaged)
    Swag.require(kindMessage(.NotDirectory) == appStrings().msg_ErrDamaged)
}

// A form with no password in it is a form that can act: an empty password is a vault that
// opens without one, not a field left blank.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    useTestDestination(window)

    Swag.require(not window.canCreate())
    Swag.require(not window.createButton.isEnabled())
    window.createPath.setText("C:\\open")
    Swag.require(window.canCreate())
    Swag.require(window.createButton.isEnabled())

    // A vault the list unfolds can be mounted and changed with nothing else typed.
    Swag.require(not window.canModifyVault())
    window.openVault("C:\\open")
    Swag.require(window.canModifyVault())
    Swag.require(window.canMount())
    Swag.require(window.mountButton.isEnabled())
}

// Every command of the window is an entry of the lens, and the vaults it knows answer it too.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    useTestDestination(window)
    window.privacyMode = false
    window.applyPrivacyControl()

    let texts = appStrings()
    Swag.require(not window.lensLauncher.captionButton.isLocallyVisible())
    let commandIds = [VaultCommands.NewVault, VaultCommands.OpenFile, VaultCommands.Vaults, VaultCommands.Options,
                      VaultCommands.Mount, VaultCommands.Unmount, VaultCommands.OpenDrive, VaultCommands.ReadOnly,
                      VaultCommands.ProtectHidden, VaultCommands.AtStartup, VaultCommands.ChangePassword,
                      VaultCommands.ChangeKeyFiles, VaultCommands.Resize, VaultCommands.CreateHidden,
                      VaultCommands.Forget, VaultCommands.Stop, VaultCommands.PrivacyMode,
                      VaultCommands.UnmountOnLock, VaultCommands.UnmountOnSuspend, VaultCommands.UnmountOnIdle]
    for id in commandIds
    {
        let state = window.sendComputeCommandStateEvent(id)
        Swag.require(state.updatedFields.has(.Icon) and state.icon.isValid())
    }

    let lockedPath = Path.combine(Env.getSpecialDirectory(.Temp), "vaults", "locked")
    let otherPath  = Path.combine(Env.getSpecialDirectory(.Temp), "vaults", "other.bin")
    window.openVault(lockedPath)
    window.lens.open(">")
    for title in [texts.ui_NewVault, texts.ui_OpenFile, texts.ui_VaultsTitle, texts.cmd_Options,
                  texts.ui_Mount, texts.ui_ReadOnly, texts.ui_ProtectHidden, texts.ui_ChangePassword,
                  texts.ui_ChangeKeyFiles, texts.ui_Resize, texts.ui_CreateHidden, texts.ui_Forget,
                  texts.ui_PrivacyMode, texts.ui_UnmountOnLock, texts.ui_UnmountOnSuspend, texts.ui_UnmountOnIdle]
    {
        Swag.require(lensHasEntry(window, title))
    }

    window.lens.close()

    // A mounted vault offers what applies to a drive instead.
    window.mountedDrives.drives.add(MountedDrive{null, lockedPath, "D:", "X:", true, false, false, 0, 0})
    window.refreshVaults()
    window.lens.open(">")
    Swag.require(lensHasEntry(window, texts.ui_Unmount))
    Swag.require(lensHasEntry(window, Format.toString(texts.ui_OpenDrive, "X:")))
    Swag.require(lensHasEntry(window, texts.ui_MountAtStartup))
    Swag.require(not lensHasEntry(window, texts.ui_Mount))
    window.lens.close()

    // At rest the lens keeps file actions first, then what the chosen vault can do under its name, and
    // another vault.
    window.lens.open()
    Swag.require(window.lens.results.sections[0]!.label == texts.lens_File and window.lens.results.sections[1]!.label == "locked")
    Swag.require(lensHasEntry(window, texts.ui_Unmount) and lensHasEntry(window, Format.toString(texts.ui_OpenDrive, "X:")))
    Swag.require(lensHasEntry(window, texts.ui_NewVault) and lensHasEntry(window, texts.ui_OpenFile))
    Swag.require(not lensHasEntry(window, texts.ui_MountAtStartup) and not lensHasEntry(window, texts.ui_Mount))
    window.lens.close()

    // The vaults answer a query by name.
    window.addVault(otherPath)
    window.lens.open("other")
    Swag.require(lensHasEntry(window, "other.bin"))
    window.lens.close()

    // Protecting the hidden volume is a choice of the next mount, said on the vault's line.
    window.sendCommandEvent(VaultCommands.SelectVault, ["--path", otherPath.toString()])
    Swag.require(window.chosenPath == otherPath and not window.lens.isOpen())
    discard window.runCommand(VaultCommands.ProtectHidden)
    Swag.require(window.protectHiddenOnMount)
    Swag.require(Utf8.contains(window.vaultIdentity(otherPath), texts.ui_StateProtected))
}

// Each action from the unfolded card opens its dialog without mounting the vault.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    defer host.shutdown()

    let path = Testing.tempFilePath("vault-modify-", ".bin")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, "container")
    window.openVault(path)

    let modify = unwrap window.list.card.header.modify
    Swag.require(modify.isVisible() and modify.isEnabled())
    for id in [VaultCommands.ChangePassword, VaultCommands.ChangeKeyFiles, VaultCommands.Resize]
    {
        host.clickPopupMenuItemWhenShown(id)
        host.thenClickModalButton(Dialog.BtnCancel)
        host.clickWnd(modify)
        Swag.require(host.autoHandled and window.operation.kind == .None)
        Swag.require(window.chosenLockedPath() == path)
    }
}

// The context menu runs each edit once from both the resting row and the unfolded header.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    defer host.shutdown()
    window.privacyMode = false
    window.applyPrivacyControl()

    let path = Testing.tempFilePath("vault-context-edit-", ".bin")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, "container")
    window.openVault(path)

    func cancelFromContextMenu(host: *Testing.HeadlessHost, target: *Wnd, id: WndId)
    {
        host.clickPopupMenuItemWhenShown(id)
        host.thenClickModalButton(Dialog.BtnCancel)
        host.clickWnd(target, .Right)

        // Any duplicate command left in the queue would open an unexpected second dialog.
        host.pump()
        Swag.require(host.autoHandled)
    }

    for id in [VaultCommands.ChangePassword, VaultCommands.ChangeKeyFiles, VaultCommands.Resize]
    {
        window.foldVault()
        host.finishAnimations()
        cancelFromContextMenu(ref host, unwrap window.list.rowOf(path), id)
        Swag.require(window.chosenLockedPath() == path)

        host.finishAnimations()
        cancelFromContextMenu(ref host, window.list.card.header, id)
        Swag.require(window.chosenLockedPath() == path and window.operation.kind == .None)
    }
}

// Boxes contain only the change being made. Current password and key files stay on the unfolded
// vault, where mounting, resizing, and both access changes read the same input once.
#test
{
    var host: Testing.HeadlessHost
    host.setup(520, 360)
    registerAppStrings(ref host.app.resources)

    let texts = appStrings()

    var options: FormDlgOptions
    let change = FormDlg.create(ref host.surface, options)
    let fields = buildPasswordChangeForm(change)

    Swag.require(change.form.rows.count == 2)
    Swag.require(change.form.rows[0].field == cast(*Wnd, fields.replacement))
    Swag.require(change.form.rows[0].label.name.text == texts.ui_NewPassword)
    Swag.require(change.form.rows[1].field == cast(*Wnd, fields.confirm))

    let resize       = FormDlg.create(ref host.surface, options)
    let resizeFields = buildVaultResizeForm(resize)

    Swag.require(resize.form.rows.count == 2)
    Swag.require(resize.form.rows[0].field == cast(*Wnd, resizeFields.keepCapacity))
    Swag.require(resize.form.rows[1].field == cast(*Wnd, resizeFields.capacity))
    Swag.require(resize.form.rows[1].label.name.text == texts.ui_NewCapacity)
    Swag.require(resizeFields.capacity.text().count == 0)
    Swag.require(resizeFields.unit.selectedIndex == 0)
    Swag.require(resizeFields.keepCapacity.isChecked())
    Swag.require(not resizeFields.capacity.isEnabled())
    Swag.require(not resizeFields.unit.isEnabled())
    resizeFields.keepCapacity.toggle()
    Swag.require(resizeFields.capacity.isEnabled())
    Swag.require(resizeFields.unit.isEnabled())

    var currentFiles: Array!{String}
    currentFiles.add("C:\\keys\\first.key")
    let keyFiles      = FormDlg.create(ref host.surface, options)
    let keyFileFields = buildKeyFileChangeForm(keyFiles, currentFiles.toSlice())
    Swag.require(keyFiles.form.rows.count == 1)
    Swag.require(keyFiles.form.rows[0].field == cast(*Wnd, keyFileFields))
    Swag.require(keyFileFields.samePaths(currentFiles.toSlice()))
}

// Every change box ends up as tall as what it asks for, in every language.
//
// A dialog height is measured, not authored: a help paragraph takes one more line in a language
// that says the same thing in more words, and a box tuned on English cuts that line off with
// nothing reporting it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(520, 360)
    registerAppStrings(ref host.app.resources)
    defer expect g_App.setLanguage(ReferenceLanguage)

    func assertFormFits(host: *Testing.HeadlessHost, dialog: *FormDlg)
    {
        host.clickModalButtonWhenShown(Dialog.BtnCancel)
        let modalResult = dialog.doModal()
        Swag.require(modalResult == Dialog.BtnCancel and host.autoHandled)
        let form   = dialog.form
        let needed = form.measure(Math.Point{form.position.width, 0}).preferred.y
        Swag.require(needed <= form.position.height + 0.5, "form does not fit inside its dialog")
    }

    for ref one in languages()
    {
        expect host.app.setLanguage(one.tag)

        var options: FormDlgOptions

        let change = FormDlg.create(ref host.surface, options)
        discard buildPasswordChangeForm(change)
        assertFormFits(ref host, change)

        let resize = FormDlg.create(ref host.surface, options)
        discard buildVaultResizeForm(resize)
        assertFormFits(ref host, resize)

        var currentFiles: Array!{String}
        currentFiles.add("C:\\keys\\first.key")
        let keyFiles = FormDlg.create(ref host.surface, options)
        let field    = buildKeyFileChangeForm(keyFiles, currentFiles.toSlice())
        assertFormFits(ref host, keyFiles)
        Swag.require(field.remove.position.right() <= field.actions.clientRect().right() + 0.5)

        options.title = appStrings().dlg_TitleCreateHidden
        let hidden = FormDlg.create(ref host.surface, options)
        discard buildHiddenCreateForm(hidden)
        assertFormFits(ref host, hidden)

        options.title = appStrings().ui_ProtectHidden
        let protection = FormDlg.create(ref host.surface, options)
        discard buildHiddenProtectionForm(protection)
        assertFormFits(ref host, protection)
    }
}

// A mounted vault stands on its own ground with its actions; a locked one says where it is.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    fillPictureList(window)
    Swag.require(window.list.rows.count == 3)

    let mounted = window.list.rows[0]
    Swag.require(mounted.open.isLocallyVisible() and mounted.unmount.isLocallyVisible())
    Swag.require(mounted.unmount.position.right() <= mounted.position.width - RowOutset + 0.5)
    Swag.require(not window.list.rows[1].open.isLocallyVisible())
    Swag.require(window.vaultIdentity(PictureMountedPath) == "mounted on P: · 2 GiB · read and write")
    Swag.require(Utf8.endsWith(window.vaultIdentity(PictureArchivePath), "locked"))

    // In the list, the line under a name leaves out what the row already shows: the drive is the
    // large figure, the room is the thread, the state is the dot and its group.
    Swag.require(window.vaultPlace(PictureMountedPath, 0) == "/home/vault · read and write")
    Swag.require(window.vaultPlace(PictureArchivePath, 0) == "/")
    Swag.require(window.vaultPlace(PictureArchivePath, 4 * 1024 * 1024 * 1024) == "/ · 4 GiB")
    Swag.require(mounted.position.height == VaultRow.MountedHeight and window.list.rows[1].position.height == VaultRow.Height)

    // The rows stand under the title, one under the other, in the order of the list.
    Swag.require(window.list.rows[0].position.y > window.list.title.position.bottom())
    Swag.require(window.list.rows[1].position.y >= window.list.rows[0].position.bottom())

    // Unfolding a locked vault lays the card over its row and the others recede.
    window.chooseVault(PictureLockedPath)
    Swag.require(window.list.card.panel.isLocallyVisible())
    Swag.require(not window.list.rows[1].isLocallyVisible())
    Swag.require(window.list.card.panel.position.y == window.list.rows[1].position.y)
    Swag.require(window.list.rows[2].position.y >= window.list.card.panel.position.bottom())

    // Choosing the mounted one folds the card: a mounted vault has nothing to unlock.
    host.clickWnd(mounted)
    Swag.require(not window.list.card.panel.isLocallyVisible())
    Swag.require(window.chosenPath == PictureMountedPath and window.automaticMountTimer == null)
}

// The list opens with page navigation above its title and vault actions at the far edge, then the
// vaults in two groups under their labels: mounted ones first, whatever the order of the list.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    fillPictureList(window)

    // A vault mounted after the others still heads the list.
    window.vaults.removeAtOrdered(0)
    window.vaults.add(KnownVault{PictureMountedPath, "D:", false})
    window.refreshVaults()

    let list = window.list
    Swag.require(list.title.isLocallyVisible() and not list.welcome.isLocallyVisible())
    Swag.require(list.rows[0].path == PictureMountedPath)
    Swag.require(list.rows[1].path == PictureLockedPath and list.rows[2].path == PictureArchivePath)
    Swag.require(list.mountedCount == 1)

    // Options stands above the title; the two vault actions keep the far end of its line.
    Swag.require(list.newVault.form == .Normal and list.openFile.form == .Flat)
    Swag.require(list.options.position.x > list.title.position.x)
    Swag.require(list.options.position.bottom() < list.title.position.y)
    Swag.require(Math.abs(list.newVault.position.right() - list.title.position.right()) < 0.5)
    Swag.require(list.openFile.position.right() < list.newVault.position.x)
    Swag.require(list.newVault.position.y >= list.title.position.y and list.newVault.position.bottom() <= list.title.position.bottom())

    // Each group opens with its label, on the column's edge, above its first row.
    Swag.require(list.mountedHead.x == list.title.position.x)
    Swag.require(list.mountedHead.bottom() <= list.rows[0].position.y)
    Swag.require(list.lockedHead.y >= list.rows[0].position.bottom())
    Swag.require(list.lockedHead.bottom() <= list.rows[1].position.y)

    // Without a mounted vault, the list has one group only.
    window.mountedDrives.drives.clear()
    window.refreshVaults()
    Swag.require(list.mountedCount == 0 and list.mountedHead.width == 0 and list.lockedHead.width > 0)
}

// Without a vault, the page is the home: the mark at its centre, a title and two lines, a new vault
// as its one primary action with opening a file beside it, and a foot under a hairline. In French as
// in English, it fits.
#test
{
    defer discard catch g_App.setLanguage(ReferenceLanguage)
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    let list   = window.list

    for french in [false, true]
    {
        expect host.app.setLanguage(french ? "fr" : ReferenceLanguage)
        host.notify(.LanguageChanged)
        window.applyLayout()

        let texts = appStrings()
        Swag.require(list.rows.isEmpty())
        Swag.require(not list.title.isLocallyVisible() and
                     list.heading.isLocallyVisible() and
                     list.welcome.isLocallyVisible())
        Swag.require(list.heading.text() == texts.ui_HomeTitle)
        let welcome = Format.toString("%\n%", texts.ui_HomeWelcome, texts.ui_HomeKeeps)
        Swag.require(list.welcome.text() == welcome.toString())
        Swag.require(list.newVault.form == .Strong and list.openFile.form == .Normal)

        // The mark, the words, the ways and the hairline stand one under the other, on the page's
        // centre line, above the foot of the page.
        let center = list.clientRect().horzCenter()
        Swag.require(Math.abs(list.markRect.horzCenter() - center) < 1)
        Swag.require(list.heading.position.y >= list.markRect.bottom())
        Swag.require(list.welcome.position.y >= list.heading.position.bottom())
        Swag.require(list.newVault.position.y >= list.welcome.position.bottom())
        Swag.require(list.newVault.position.right() < list.openFile.position.x)
        Swag.require(Math.abs((list.newVault.position.x + list.openFile.position.right()) * 0.5 - center) < 1)
        Swag.require(list.ruleRect.y > list.openFile.position.bottom())
        Swag.require(Math.abs(list.ruleRect.horzCenter() - center) < 1)
        Swag.require(list.ruleRect.y + VaultList.RuleToFoot < list.clientRect().height)
        Testing.assertContentFits(window)
    }

    // The empty window uses the same wording in either mode.
    window.privacyModeControl.toggle()
    Swag.require(not window.privacyMode)
    Swag.require(list.heading.text() == appStrings().ui_HomeTitle)
    let welcome = Format.toString("%\n%", appStrings().ui_HomeWelcome, appStrings().ui_HomeKeeps)
    Swag.require(list.welcome.text() == welcome.toString())

    // A container dropped on the home is what its foot says: it joins the list, unfolded.
    let path = createProtectedVaultFixture()
    defer discard catch File.delete(path)
    Swag.require(host.dropFilesOnWnd(list, [path.toString()]) != DropEffect.None)
    finishAutomaticMountRequest(ref host, window)
    Swag.require(window.chosenPath == path.toString() and list.card.panel.isLocallyVisible())
    window.foldVault()
    Swag.require(list.rows.count == 1)
}

// The card opens its height over the place of its vault while the rows below follow it, and
// closes back to a row when the vault folds; the keyboard is on the password at once.
#[Swag.TestTag("animation.vault")]
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    fillPictureList(window)
    host.setReducedMotion(false)
    host.settleAnimations(window)

    let list   = window.list
    let first  = unwrap list.rowOf(PictureLockedPath)
    let second = unwrap list.rowOf(PictureArchivePath)
    window.chooseVault(PictureLockedPath)
    Swag.require(window.mountPassword.hasFocus())
    let extra = list.card.measureHeight(list.rowWidth()) - VaultRow.Height
    host.advanceAnimations(0.05)
    Swag.require(first.expansion > 0 and first.expansion < extra)
    Swag.require(Math.abs(list.card.panel.position.height - (VaultRow.Height + first.expansion)) < 0.5)
    Swag.require(Math.abs(second.position.y - (first.position.bottom() + first.expansion + VaultList.RowGap)) < 0.5)
    host.app.animator.finishAll()
    Swag.require(first.expansion == extra)

    let secondTop = second.position.y
    window.chooseVault(PictureArchivePath)
    Swag.require(second.position.y == secondTop and window.mountPassword.hasFocus())
    host.advanceAnimations(0.05)
    Swag.require(first.expansion > 0 and first.expansion < extra)
    Swag.require(second.expansion > 0 and second.expansion < extra)
    let firstShown  = first.expansion
    let secondShown = second.expansion
    window.chooseVault(PictureLockedPath)
    Swag.require(first.expansion == firstShown and second.expansion == secondShown)
    host.app.animator.finishAll()
    Swag.require(first.expansion == extra and second.expansion == 0)

    window.foldVault()
    host.advanceAnimations(0.05)
    Swag.require(first.expansion > 0 and first.expansion < extra)
    Swag.require(Math.abs(second.position.y - (first.position.bottom() + first.expansion + VaultList.RowGap)) < 0.5)
    host.app.animator.finishAll()
    Swag.require(first.expansion == 0)
    Swag.require(Math.abs(second.position.y - (first.position.bottom() + VaultList.RowGap)) < 0.5)

    let firstTop = first.position.y
    window.setStatus(.StartingDriver)
    Swag.require(first.position.y == firstTop)
    host.advanceAnimations(0.05)
    Swag.require(first.position.y > firstTop and list.noticeExtent < list.noticeTarget)
    host.app.animator.finishAll()
    Swag.require(first.position.y == firstTop + list.noticeExtent)
    window.setStatus(.Ready)
    host.app.animator.finishAll()
    Swag.require(first.position.y == firstTop)
}

// A protected startup vault unfolds in the list for its access, on the drive and the read-only
// choice it was marked with. Leaving it skips it and brings up the next one; a reader who chose
// another vault keeps it.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    useTestDestination(window)
    window.privacyMode = false
    window.applyPrivacyControl()

    let folder = Env.getSpecialDirectory(.Temp)
    let first  = Path.combine(folder.toString(), "swagvault_startup_first.bin")
    let second = Path.combine(folder.toString(), "swagvault_startup_second.bin")
    let third  = Path.combine(folder.toString(), "swagvault_startup_third.bin")
    discard expect File.writeAllText(first, "container")
    discard expect File.writeAllText(second, "container")
    discard expect File.writeAllText(third, "container")
    defer
    {
        discard catch File.delete(first)
        discard catch File.delete(second)
        discard catch File.delete(third)
    }

    window.startupQueue.add(StartupVault{first, "D:", true, true, false})
    window.startupQueue.add(StartupVault{second, "D:", true, false, false})
    window.startupQueue.add(StartupVault{third, "D:", true, false, false})
    window.pumpStartupQueue()
    Swag.require(window.operation.kind == .None)
    Swag.require(window.chosenLockedPath() == first.toString() and window.startupWaiting == first)
    Swag.require(window.readOnly.isChecked() and window.selectedMountPoint() == "D:")
    Swag.require(window.list.card.panel.isLocallyVisible())

    window.foldVault()
    Swag.require(window.chosenLockedPath() == second.toString() and window.startupWaiting == second)
    Swag.require(not window.readOnly.isChecked())

    window.chooseVault(first)
    Swag.require(window.chosenLockedPath() == first.toString() and window.startupQueue.isEmpty())
}

// Marking a mounted vault puts it in the list Swag Vault mounts at its next start, and unmarking
// it takes it back out. Unmounting the drive afterwards leaves the mark alone.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    window.privacyMode = false
    window.applyPrivacyControl()

    window.mountedDrives.drives.add(MountedDrive{null, "C:\\one", "mount-x", "X:", true, false, false, 0, 0})
    window.addVault("C:\\one")
    window.chooseVault("C:\\one")

    discard window.runCommand(VaultCommands.AtStartup)
    Swag.require(window.startupVaults.count == 1)
    Swag.require(window.startupVaults[0].path == "C:\\one")
    Swag.require(window.startupVaults[0].drive == "mount-x")
    Swag.require(window.startupVaults[0].needsPassword)
    Swag.require(Utf8.endsWith(window.vaultIdentity("C:\\one"), appStrings().ui_StateAtStartup))

    discard window.mountedDrives.detach(0)
    Swag.require(window.startupVaults.count == 1)
    Swag.require(Utf8.endsWith(window.vaultIdentity("C:\\one"), appStrings().ui_StateAtStartup))

    window.mountedDrives.drives.add(MountedDrive{null, "C:\\one", "mount-x", "X:", true, false, true, 0, 0})
    discard window.runCommand(VaultCommands.AtStartup)
    Swag.require(window.startupVaults.isEmpty())

    window.privacyModeControl.toggle()
    let startup = window.sendComputeCommandStateEvent(VaultCommands.AtStartup)
    Swag.require(not startup.hidden and startup.disabled)
    discard window.runCommand(VaultCommands.AtStartup)
    Swag.require(window.startupVaults.isEmpty())

    // Forgetting a vault takes its mark with it.
    window.mountedDrives.drives.clear()
    window.startupVaults.add(StartupVault{"C:\\one", "mount-x", true, false})
    window.forgetVault("C:\\one")
    Swag.require(window.startupVaults.isEmpty() and window.vaults.isEmpty())
}

// A capacity is read back the way a reader wrote it, and refused when it says nothing.
#test
{
    useReferenceVaultStrings()

    Swag.require(capacityText(256 * 1024 * 1024) == "256 MiB")
    Swag.require(capacityText(2 * 1024 * 1024 * 1024) == "2 GiB")

    // A size that is not a whole gibibyte stays in mebibytes rather than growing a decimal.
    Swag.require(capacityText(1536 * 1024 * 1024) == "1536 MiB")

    Swag.require(parseCapacity("256", 0).bytes == 256 * 1024 * 1024)
    Swag.require(parseCapacity("2", 1).bytes == 2 * 1024 * 1024 * 1024)
    Swag.require(parseCapacity("", 0).error != null)
    Swag.require(parseCapacity("0", 0).error != null)
    Swag.require(parseCapacity("12x", 0).error != null)
    Swag.require(parseCapacity("18446744073709551615", 1).error != null)
}

// The creation dialog preserves the exact filename; a vault has no required extension.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    let path = Testing.tempFilePath("vault-vault-", "")
    host.acceptModalFileDialog(path)
    window.chooseContainer(window.createPath, true)

    Swag.require(host.autoHandled)
    Swag.require(path == window.createPath.text())
}

// An inactivity timeout is the same command in the lens, in the picker and by identifier.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    defer host.shutdown()
    let id = VaultCommands.IdleTimeout
    if window.autoUnmount.onIdle
    {
        window.sendCommandEvent(VaultCommands.UnmountOnIdle)
    }

    Swag.require(window.sendComputeCommandStateEvent(id).disabled)
    let previous = window.autoUnmount.idleMinutes
    window.sendCommandEvent(id, ["--minutes=60"])
    Swag.require(window.autoUnmount.idleMinutes == previous)

    window.sendCommandEvent(VaultCommands.UnmountOnIdle, ["--enabled=true"])
    Swag.require(not window.sendComputeCommandStateEvent(id).disabled)
    let catalog = expect window.lens.listMcpCommands(#raw """{"query":"vault.idleTimeout"}""")
    Swag.require(Utf8.contains(catalog, "vault.idleTimeout") and Utf8.contains(catalog, "--minutes"))
    let call = expect window.lens.runMcpCommand(#raw """{"name":"vault.idleTimeout","arguments":["--minutes","60"]}""")
    Swag.require(Utf8.contains(call, "queued"))
    host.pumpPostedEvents()
    Swag.require(window.autoUnmount.idleMinutes == MainWindow.IdleChoices[3])
    window.lens.open(Format.toString(">%", Format.toString(appStrings().ui_Minutes, 60)))
    let row = unwrap window.lens.chosenEntry()
    Swag.require(row.commandId() == id and
                 row.checked and
                 row.arguments.count == 1 and
                 row.arguments[0] == "--minutes=60")
    window.lens.close()
}

// Opening a protected vault unfolds its access form. The picker remembers its folder during the run.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    let path = createProtectedVaultFixture(".vault")
    defer discard catch File.delete(path)

    host.acceptModalFileDialog(path)
    Swag.require(window.runCommand(VaultCommands.OpenFile))
    Swag.require(host.autoHandled)
    host.fireTimer(unwrap window.automaticMountTimer)
    Swag.require(window.operation.kind == .CheckEmptyAccess)
    Swag.require(window.list.openFile.isEnabled() and window.list.newVault.isEnabled())
    Swag.require(window.mountButton.isEnabled() and window.mountPassword.hasFocus())
    Swag.require(not window.list.notice.isLocallyVisible() and not window.list.notice.busy.isLocallyVisible())
    let cardPosition = window.list.card.panel.position
    window.finishOperation()
    Swag.require(window.list.card.panel.position == cardPosition and not window.list.notice.isLocallyVisible())
    Swag.require(window.chosenLockedPath() == path.toString() and window.vaults.count == 1)
    Swag.require(window.list.card.panel.isLocallyVisible())
    Swag.require(window.mountButton.isEnabled() and window.statusMessage == .Ready)
    Swag.require(Path.equals(window.fileDlgState.currentFolder, Path.directoryName(path) orelse ""))

    host.clickModalButtonWhenShown(Dialog.BtnCancel)
    Swag.require(window.runCommand(VaultCommands.OpenFile))
    Swag.require(host.autoHandled)
    Swag.require(window.automaticMountTimer == null)
    Swag.require(Path.equals(window.fileDlgState.currentFolder, Path.directoryName(path) orelse ""))
}

// Two file selections before the mount timer fires still leave both vaults available.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    let first  = createProtectedVaultFixture()
    defer discard catch File.delete(first)
    let second = createProtectedVaultFixture()
    defer discard catch File.delete(second)

    for path in [first.toString(), second.toString()]
    {
        host.acceptModalFileDialog(path)
        window.openVaultFile()
        Swag.require(host.autoHandled and window.chosenPath.isEmpty())
    }

    finishAutomaticMountRequest(ref host, window)
    Swag.require(window.privacyMode and window.vaults.count == 2)
    Swag.require(window.chosenLockedPath() == second)
    Swag.require(window.list.rowOf(first)!.isLocallyVisible())
}

// A pending access check cannot take selection or keyboard focus back from the next file.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    let first  = createProtectedVaultFixture()
    defer discard catch File.delete(first)
    let second = createProtectedVaultFixture()
    defer discard catch File.delete(second)

    window.openForAutomaticMount(first)
    Swag.require(window.operation.kind == .CheckEmptyAccess)
    host.acceptModalFileDialog(second)
    Swag.require(window.runCommand(VaultCommands.OpenFile) and host.autoHandled)
    host.fireTimer(unwrap window.automaticMountTimer)
    Swag.require(window.chosenLockedPath() == second and window.operation.path == first)
    Swag.require(window.mountPassword.hasFocus() and window.mountButton.isEnabled())
    window.finishOperation()
    Swag.require(window.chosenLockedPath() == second and window.mountPassword.hasFocus())
    Swag.require(window.operation.kind == .CheckEmptyAccess and window.operation.path == second)
    Swag.require(not window.list.notice.isLocallyVisible())
    window.finishOperation()
    Swag.require(window.vaults.count == 2 and window.list.rowOf(first)!.isLocallyVisible())
}

// An unsuccessful mount leaves the first vault available after another file is opened.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    let first  = createProtectedVaultFixture()
    defer discard catch File.delete(first)
    let second = createProtectedVaultFixture()
    defer discard catch File.delete(second)

    host.acceptModalFileDialog(first)
    window.openVaultFile()
    Swag.require(host.autoHandled)
    host.fireTimer(unwrap window.automaticMountTimer)
    Swag.require(window.chosenLockedPath() == first and window.operation.kind == .CheckEmptyAccess)

    // The wrong password fails before the filesystem driver starts.
    window.preferPortableWinFsp = true
    host.sendRune(.X, 'x')
    Swag.require(not window.mountPassword.isEmpty())
    window.mountContainer()
    Swag.require(window.operation.kind == .CheckEmptyAccess)
    window.finishOperation()
    host.clickModalButtonWhenShown(Dialog.BtnOk)
    Swag.require(window.operation.kind == .Mount)
    window.finishOperation()
    Swag.require(host.autoHandled and window.statusMessage == .MountStopped)
    Swag.require(window.list.notice.detail.text() == appStrings().msg_ErrPasswordOrDamaged)

    host.acceptModalFileDialog(second)
    window.openVaultFile()
    Swag.require(host.autoHandled)
    finishAutomaticMountRequest(ref host, window)
    Swag.require(window.chosenLockedPath() == second and window.vaults.count == 2)
    Swag.require(window.statusMessage == .Ready and not window.list.notice.isLocallyVisible())
    Swag.require(window.list.rowOf(first)!.isLocallyVisible())

    window.chooseVault(first)
    Swag.require(window.chosenLockedPath() == first and window.mountPassword.isEmpty())
    let forget = window.sendComputeCommandStateEvent(VaultCommands.Forget)
    Swag.require(not forget.hidden and not forget.disabled)
    discard window.runCommand(VaultCommands.Forget)
    Swag.require(window.vaults.count == 1 and window.list.rowOf(second)!.isLocallyVisible())
}

// The key-file field can add an existing key file, generate a cryptographically random one, and
// remove either selection without storing the paths anywhere else.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    let field  = KeyFileField.create(window)
    Swag.require(not field.remove.isEnabled())
    Swag.require(field.empty.isLocallyVisible() and not field.files.isLocallyVisible())

    let existing = Testing.tempFilePath("vault-key-existing-", ".key")
    defer discard catch File.delete(existing)
    discard expect File.writeAllBytes(existing, [1_u8, 2, 3])

    host.acceptModalFileDialog(existing)
    field.add.sigPressed.call(cast(*Button, field.add))
    Swag.require(host.autoHandled)
    Swag.require(field.paths.count == 1)
    Swag.require(field.paths[0] == existing)
    Swag.require(field.remove.isEnabled())
    Swag.require(field.files.isLocallyVisible() and not field.empty.isLocallyVisible())

    let generated = Testing.tempFilePath("vault-key-random-", ".key")
    defer discard catch File.delete(generated)
    host.acceptModalFileDialog(generated)
    field.generate.sigPressed.call(cast(*Button, field.generate))
    Swag.require(host.autoHandled)
    Swag.require(field.paths.count == 2)
    Swag.require((expect File.info(generated)).size == 64)

    field.files.selectLine(0)
    field.remove.sigPressed.call(cast(*Button, field.remove))
    Swag.require(field.paths.count == 1)
    Swag.require(field.paths[0] == generated)
}

// Mount key files are edited on the unfolded card and stay in the access used by Mount.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    // A Linux mount destination can be a long absolute path.
    let destination = "/home/user/.local/share/swag/vault/mounts/a-very-long-mounted-vault-destination"
    window.mountDestinations.clear()
    window.mountDestinations.add(MountDestination{destination, destination})
    window.drive.clear()
    window.drive.addItem(destination)
    window.drive.setSelectedIndex(0, notify: false)
    window.openVault("C:\\vaults\\keyed")

    let card = ref window.list.card
    Swag.require(card.options.position.x + card.readOnly.position.right() <= card.mount.position.x)
    Swag.require(card.keyFiles.arrowPosition == .RightDownward)
    host.clickWnd(card.keyFiles)
    Swag.require(card.keyFileList.isLocallyVisible() and card.keyFiles.arrowPosition == .RightUpward)

    let path = Testing.tempFilePath("vault-mount-key-", ".key")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, [1_u8, 2, 3])
    host.acceptModalFileDialog(path)
    card.keyFileList.add.sigPressed.call(cast(*Button, card.keyFileList.add))

    Swag.require(window.unlockKeyFiles.count == 1)
    Swag.require(window.unlockKeyFiles[0] == path)
    Swag.require(card.keyFiles.text() == Format.toString(appStrings().ui_UnlockKeyFilesCount, 1))
    Swag.require(window.mountButton.isEnabled())
    card.keyFileList.remove.sigPressed.call(cast(*Button, card.keyFileList.remove))
    Swag.require(window.unlockKeyFiles.isEmpty())
    Swag.require(card.keyFileList.isLocallyVisible())
    host.clickWnd(card.keyFiles)
    Swag.require(not card.keyFileList.isLocallyVisible() and card.keyFiles.arrowPosition == .RightDownward)
}

// A container dropped on the location field fills it, exactly as browsing to it would.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    window.showPage(.Create, animate: false)
    Swag.require(host.dropFilesOnWnd(window.createPath, ["c:/vaults/private"]) == DropEffect.Copy)
    Swag.require(window.createPath.text() == "c:/vaults/private")

    // Filling the field is what makes the action live, whether a dialog or a drop wrote it.
    Swag.require(window.createButton.isEnabled())
}

func createProtectedVaultFixture(extension = ".bin")->String
{
    let path   = Testing.tempFilePath("vault protected open-", extension)
    var volume = expect Volume.create(path, "password", MinimumSize)
    volume.close()
    return path
}

func finishAutomaticMountRequest(host: *Testing.HeadlessHost, window: *MainWindow)
{
    host.fireTimer(unwrap window.automaticMountTimer)
    if window.operation.kind != .None
    {
        window.finishOperation()
    }
}

// A protected container dropped on the window unfolds and waits for its access.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    let path   = createProtectedVaultFixture()
    defer discard catch File.delete(path)

    window.showPage(.Options, animate: false)
    var point = window.surfaceRect().center()
    window.surface!.surfaceToScreen(ref point)
    Swag.require(host.dragFilesOver(point, [path.toString()]) == DropEffect.Copy)
    Swag.require(window.dropHighlight.isLocallyVisible())
    Swag.require(window.dropHighlight.parent == window)
    Swag.require(window.dropHighlight.prompt.text() == appStrings().ui_DropTitle)
    Swag.require(window.dropHighlight.prompt.isLocallyVisible())
    Swag.require(window.dropHighlight.wndFlags.has(.Disabled))
    Swag.require(window.dropHighlight.clientRect().width == window.clientRect().width)
    Swag.require(window.dropHighlight.clientRect().height == window.clientRect().height)
    host.cancelDrag()
    Swag.require(not window.dropHighlight.isLocallyVisible())

    Swag.require(host.dropFilesOnWnd(window, [path.toString()]) == DropEffect.Copy)
    finishAutomaticMountRequest(ref host, window)

    Swag.require(not window.dropHighlight.isLocallyVisible())
    Swag.require(window.page == .List)
    Swag.require(window.chosenLockedPath() == path.toString())
    Swag.require(window.mountPassword.hasFocus())
    Swag.require(window.mountButton.isEnabled() and window.statusMessage == .Ready)
}

// A filename extension never decides whether a dropped file is a container.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    let path   = createProtectedVaultFixture(".anything")
    defer discard catch File.delete(path)

    Swag.require(host.dropFilesOnWnd(window, [path.toString()]) == DropEffect.Copy)
    finishAutomaticMountRequest(ref host, window)
    Swag.require(window.chosenLockedPath() == path.toString())

    // Two files name no single vault to open.
    window.foldVault()
    Swag.require(host.dropFilesOnWnd(window, ["c:/vaults/a", "c:/vaults/b"]) == DropEffect.None)
    Swag.require(not window.dropHighlight.isLocallyVisible())
    Swag.require(window.chosenPath.isEmpty() and window.vaults.count == 1)
    Swag.require(window.list.rowOf(path)!.isLocallyVisible())
    Swag.require(host.dropFilesOnWnd(window, [path.toString()], allowed: .Move) == DropEffect.None)
    Swag.require(window.automaticMountTimer == null)
}

// Activating a remembered protected vault opens its access form.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    let path   = createProtectedVaultFixture()
    defer discard catch File.delete(path)

    window.privacyMode = false
    window.addVault(path)
    window.refreshVaults()
    let row = unwrap window.list.rowOf(path)
    host.clickWnd(row)
    finishAutomaticMountRequest(ref host, window)

    Swag.require(window.chosenLockedPath() == path.toString())
    Swag.require(window.list.card.panel.isLocallyVisible() and window.mountPassword.hasFocus())
    Swag.require(window.mountButton.isEnabled() and window.statusMessage == .Ready)

    window.foldVault()
    host.finishAnimations()
    row.setFocus()
    host.keyPress(Input.Key.Return)
    finishAutomaticMountRequest(ref host, window)
    Swag.require(window.chosenLockedPath() == path.toString() and window.mountPassword.hasFocus())
}

// A saved startup choice asks for hidden access again; neither its bytes nor the protection of a
// next mount become ordinary saved settings.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    window.privacyMode = false
    window.startupVaults.add(StartupVault{PictureLockedPath, "mount-x", true, false, true})
    var keyFiles: Array!{String}
    window.operation.hiddenAccess.setInputs("private hidden credentials", keyFiles.toSlice())
    window.protectHiddenOnMount = true
    let state = saveMainWindowState(window)
    Swag.require(not containsStateBytes(state.toSlice(), "private hidden credentials"))
    window.startupVaults.clear()
    window.protectHiddenOnMount = false
    loadMainWindowState(window, state.toSlice())
    Swag.require(window.startupVaults.count == 1 and window.startupVaults[0].protectHidden)
    Swag.require(not window.protectHiddenOnMount)
}

// Common task vocabulary reaches the real command in either shipped language.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    defer discard catch g_App.setLanguage(ReferenceLanguage)
    for french in [false, true]
    {
        expect g_App.setLanguage(french ? "fr" : ReferenceLanguage)
        host.notify(.LanguageChanged)
        window.lens.open(french ? "nouveau conteneur" : "new container")
        Swag.require(window.lens.chosenEntry()!.id == VaultCommands.NewVault)
        window.lens.close()
        window.lens.open(french ? "ouvrir conteneur" : "open container")
        Swag.require(window.lens.chosenEntry()!.id == VaultCommands.OpenFile)
        window.lens.close()
    }
}

// A first mouse-only visit can start a new vault and return to the list without a hidden key.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    host.settleAnimations(window)
    host.click(window.list.newVault.surfaceRect().center())
    host.settleAnimations(window)
    Swag.require(window.page == .Create and window.createPage.path.isVisible())
    host.click(window.createPage.head.back.surfaceRect().center())
    host.settleAnimations(window)
    Swag.require(window.page == .List and window.list.openFile.isVisible())
    window.openVault("C:\\vaults\\example")
    host.settleAnimations(window)
    Swag.require(window.list.card.panel.isVisible() and window.list.card.mount.isVisible())
    window.lens.open()
    Swag.require(window.lens.chosenEntry()!.id == VaultCommands.NewVault)
}

// Every command of the window has a handle the console of the lens reads, shorter than its stable
// name, and no other command ends with the same segment as it does.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    let names  = window.lens.commandNames()
    Swag.require(names.count > 10)
    for report in Lens.HandleReport.audit(CommandLine.argumentViews(names.toSlice()).toSlice())
    {
        Swag.require(report.hasShort and report.shared.isEmpty())
    }
}

// Every command of the window says what it is for, in words of its own: the lens shows that
// purpose under the command line, and a description that only repeats the title tells nothing.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    for info in window.lens.commandInfos()
    {
        Swag.require(not info.description.isEmpty() and info.description != info.title, info.name.toString())
    }
}
