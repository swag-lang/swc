#global private

using Swag, Core, Gui

// The caption menu reads the lens registrations, opens three levels where a family needs them,
// and sends a chosen command through the application's normal route.
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, caption: true)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    Swag.require(main.menuLauncher.name.isEmpty())
    Swag.require(main.menuLauncher.position.x < main.position.width * 0.5)
    let menu = main.lens.createCommandMenu()
    menu.updateState()
    let expected = [appStrings().ui_MenuCapture, appStrings().ui_MenuFile, appStrings().ui_MenuEdit,
                    appStrings().ui_MenuImage, appStrings().ui_MenuView, Gui.strings().lens_Application]
    Swag.require(menu.items.count == expected.count)
    for name, index in expected
    {
        Swag.require(menu.items[index]!.name.text == name and menu.items[index]!.popup != null)
    }

    let capture       = menu.items[0]!.popup
    let captureDirect = 10 + 2 * main.monitors.count
    Swag.require(capture.items[0]!.id == ActionCapture.Area)
    Swag.require(capture.items[1 + CaptureModeIds.count + main.monitors.count]!.separator)
    Swag.require(capture.items[2 + CaptureModeIds.count + main.monitors.count]!.id == ActionCapture.RecordVideo)
    Swag.require(capture.items[3 + CaptureModeIds.count + main.monitors.count]!.id == ActionCapture.RecordScreen)
    Swag.require(capture.items[4 + CaptureModeIds.count + main.monitors.count]!.id == ActionCapture.RecordActiveWindow)
    Swag.require(capture.items[captureDirect - 2]!.separator)
    Swag.require(capture.items[captureDirect - 1]!.id == ActionCapture.Record)
    Swag.require(capture.items[captureDirect]!.separator)
    var delay: maybe *MenuCtrl
    for item in capture.items where item and item.name.text == appStrings().act_DelayBefore
    {
        delay = item.popup
    }

    Swag.require(delay and delay.items.count == CaptureDelayIds.count)

    let file = menu.items[1]!.popup
    Swag.require(file.items.count == 10)
    Swag.require(file.items[0]!.id == ActionFile.NewImage and
                 file.items[1]!.id == ActionFile.NewFromClipboard and
                 file.items[2]!.id == ActionFile.OpenImage and
                 file.items[3]!.separator)
    Swag.require(file.items[4]!.id == ActionFile.SaveAsImage and
                 file.items[5]!.id == ActionFile.SaveAsLinkedImage and
                 file.items[6]!.id == ActionFile.Print and
                 file.items[7]!.separator)

    let captureFile = file.items[8]!.popup
    Swag.require(file.items[8]!.name.text == appStrings().ui_MenuCaptureFile)
    Swag.require(captureFile.items.count == 5)
    Swag.require(captureFile.items[2]!.id == ActionFile.CaptureFileLocation and
                 captureFile.items[3]!.id == ActionFile.FileDetails and
                 captureFile.items[4]!.id == ActionFile.DeleteCapture)

    let linkedFile = file.items[9]!.popup
    Swag.require(file.items[9]!.name.text == appStrings().ui_MenuLinkedFile)
    Swag.require(linkedFile.items.count == 3)
    Swag.require(linkedFile.items[0]!.id == ActionFile.UpdateLinkedImage and
                 linkedFile.items[1]!.id == ActionFile.LinkedFileLocation and
                 linkedFile.items[2]!.id == ActionFile.UnlinkImage)

    let edit = menu.items[2]!.popup
    Swag.require(edit.items[0]!.id == ActionUndo.DoUndo and edit.items[2]!.separator)
    Swag.require(edit.items[3]!.id == ActionCopyPaste.Copy and edit.items[7]!.separator)
    var selection: maybe *MenuCtrl
    for item in edit.items where item and item.name.text == appStrings().lens_Selection
    {
        selection = item.popup
    }

    Swag.require(selection and selection.items.count == EditorSelectionIds.count)

    let image = menu.items[3]!.popup
    Swag.require(image.items[0]!.id == ActionCopyPaste.CopyAsImage)
    Swag.require(image.items[1]!.separator)
    Swag.require(image.items[2 + ImageGeometryIds.count]!.separator)
    Swag.require(image.items[3 + ImageGeometryIds.count + ImageFlattenIds.count]!.separator)
    for item in image.items where item and not item.separator
    {
        Swag.require(item.popup == null)
    }

    let view = menu.items[4]!.popup
    Swag.require(view.items[0]!.id == ActionView.Inspector)
    Swag.require(view.items[ViewPanelIds.count]!.id == ActionGlobal.ShowLibrary)
    Swag.require(view.items[ViewPanelIds.count + 1]!.separator)
    Swag.require(view.items.count == ViewPanelIds.count + 1 + ViewZoomIds.count + 1)
    for item in view.items where item and not item.separator
    {
        Swag.require(item.popup == null)
    }

    let application = menu.items[5]!.popup
    Swag.require(application.items.count == 8)
    Swag.require(application.items[1]!.separator and
                 application.items[4]!.separator and
                 application.items[6]!.separator)
    Swag.require(application.items[2]!.name.text == Gui.strings().appearance_Theme)
    Swag.require(application.items[3]!.name.text == Gui.strings().appearance_Language)
    Swag.require(application.items[2]!.popup.items.count == 3)
    Swag.require(application.items[3]!.popup.items.count == Gui.languages().count + 1)

    var chosen: bool
    host.app.sigFrame += func|host = ref host, chosen = ref chosen|(_)
    {
        if deref chosen
        {
            return
        }

        Swag.require(host.openPopupSubMenu(appStrings().ui_MenuCapture))
        Swag.require(host.openPopupSubMenu(appStrings().act_DelayBefore))
        Swag.require(host.clickPopupMenuItem(ActionCaptureDelay.Delay3))
        deref chosen = true
    }

    main.menuLauncher.sigPressed.call(cast(*Button, main.menuLauncher))
    host.app.sigFrame.clear()
    host.pump()
    Swag.require(chosen and main.captureOptions.delay == 3)
    let shortcuts = expect main.lens.listMcpCommands(#raw """{"query":"capture.options.shortcuts"}""")
    Swag.require(Utf8.contains(shortcuts, "capture.options.shortcuts"))
    host.clickModalButtonWhenShown(Dialog.BtnCancel)
    main.sendCommandEvent(ActionOptions.Shortcuts)
    Swag.require(host.autoHandled)
}

// Theme and language choices are commands in the shared menu, without opening the appearance sheet.
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, caption: true)
    defer
    {
        discard catch main.appearanceButton.setAppearanceLanguage(Gui.ReferenceLanguage)
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var selected: bool
    host.app.sigFrame += func|host = ref host, selected = ref selected|(_)
    {
        if deref selected or not host.capturedPopupMenu()
        {
            return
        }

        deref selected = true
        Swag.require(host.openPopupSubMenu(Gui.strings().lens_Application))
        Swag.require(host.openPopupSubMenu(Gui.strings().appearance_Theme))
        let theme = unwrap host.capturedPopupMenu()
        Swag.require(host.clickPopupMenuItem(unwrap theme.items[1]!.id))
    }

    main.menuLauncher.sigPressed.call(cast(*Button, main.menuLauncher))
    host.pump()
    host.app.sigFrame.clear()
    Swag.require(selected and main.appearanceButton.appearanceTheme == .Light)
    Swag.require(host.capturedOptionSheet() == null)

    selected = false
    host.app.sigFrame += func|host = ref host, selected = ref selected|(_)
    {
        if deref selected or not host.capturedPopupMenu()
        {
            return
        }

        deref selected = true
        Swag.require(host.openPopupSubMenu(Gui.strings().lens_Application))
        Swag.require(host.openPopupSubMenu(Gui.strings().appearance_Language))
        let languages = unwrap host.capturedPopupMenu()
        var french: maybe WndId
        for item in languages.items where item and item.name.text == "Français"
        {
            french = item.id
        }

        Swag.require(french != null)
        Swag.require(host.clickPopupMenuItem(french))
    }

    main.menuLauncher.sigPressed.call(cast(*Button, main.menuLauncher))
    host.pump()
    host.app.sigFrame.clear()
    Swag.require(selected and main.appearanceButton.language == "fr")
    Swag.require(host.capturedOptionSheet() == null)

    main.lens.open(">")
    var quit = ""
    for section in main.lens.results.sections where section
    {
        for ref entry in section.entries where entry.id == ActionGlobal.Exit
        {
            quit = entry.title
        }
    }

    Swag.require(quit == "Quitter")
    main.lens.close()
}

// Audit the live command catalog rather than a second list that could miss a newly added action.
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    for library in [false, true]
    {
        if library
        {
            main.swapLibraryMode()
        }

        main.lens.open(">")
        var commands: u32
        for section in main.lens.results.sections where section
        {
            if section.inline
            {
                continue
            }

            for ref entry in section.entries where (entry.id or entry.run) and entry.lead.isEmpty() and not entry.paint
            {
                Swag.require(entry.glyph.isValid(), entry.title)
                commands += 1
            }
        }

        Swag.require(commands > 20)
        main.lens.close()
    }
}

// The same destructive command reaches menus, sheets, buttons and both lens sources.
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    for id in [ActionFile.DeleteCapture, ActionSelection.DeleteSelection, ActionEdit.ClearImageInside, ActionPixSel.Clear]
    {
        let state = main.sendComputeCommandStateEvent(id)
        Swag.require(state.updatedFields.has(.RenderingHint) and state.renderingHint.has(.Critical))
        Swag.require(state.updatedFields.has(.Icon) and state.icon.isValid())
    }

    for id in [ActionLibTrash.Toggle, ActionLibTrash.Empty, ActionLibTrash.Restore, ActionLibTrash.DeleteForever, ActionLibFilter.Reset]
    {
        let state = main.libWnd.sendComputeCommandStateEvent(id)
        let removesContent = id == ActionLibTrash.Empty or id == ActionLibTrash.DeleteForever
        Swag.require(state.renderingHint.has(.Critical) == removesContent)
        Swag.require(state.updatedFields.has(.Icon) and state.icon.isValid())
    }

    var results: Lens.Results
    main.libWnd.describeCommands(ref results, "", "Trash", [ActionLibTrash.Toggle, ActionLibTrash.Empty, ActionLibTrash.Restore, ActionLibTrash.DeleteForever])
    Swag.require(results.sections.count == 1 and results.sections[0]!.entries.count == 4)
    for ref entry, index in results.sections[0]!.entries
    {
        Swag.require(entry.glyph.isValid())
        Swag.require(entry.critical == (index == 1 or index == 3))
    }

    let menu = MenuCtrl.createPopup(main, owner: main)
    let item = menu.addItem(ActionSelection.DeleteSelection)
    menu.updateState()
    Swag.require(item.critical and item.icon.isValid())
    var page: OptionSheet.Page
    page.addCommand(ActionSelection.DeleteSelection, main)
    Swag.require(page.rows.count == 1 and page.rows[0].critical and page.rows[0].icon.isValid())

    main.lens.open("delete")
    Swag.require(not main.lens.rows.isEmpty())
    for section in main.lens.results.sections where section
    {
        for ref entry in section.entries where entry.id == ActionSelection.DeleteSelection or entry.id == ActionFile.DeleteCapture
        {
            Swag.require(entry.critical and entry.glyph.isValid())
        }
    }

    main.lens.close()
}

// Exercise the actual folder popup, including actions that are built directly without an id provider.
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupSurfaceMain(ref host)
    g_Library.loaded = true
    main.swapLibraryMode()
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var inspected: bool
    host.app.sigFrame += func|host = ref host, inspected = ref inspected|(_)
    {
        if deref inspected
        {
            return
        }

        let menu = unwrap host.capturedPopupMenu()
        var actions: u32
        for item in menu.items where item and not item.separator
        {
            Swag.require(item.icon.isValid(), item.id)
            Swag.require(item.critical == (item.id == ActionLibTrash.Empty))

            // The recycle bin is a tab of the page: the menu only empties it.
            Swag.require(item.id != ActionLibTrash.Toggle)
            actions += 1
        }

        Swag.require(actions == 5)
        deref inspected = true
        Swag.require(host.dismissPopupMenu())
    }

    main.libWnd.folderBtn.sigPressed.call(cast(*Button, main.libWnd.folderBtn))
    Swag.require(inspected)
    host.pump()
}

// About is one row of the lens, with its glyph, as in the other applications.
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    main.lens.open("about")
    var rows: u32
    for section in main.lens.results.sections where section
    {
        for ref entry in section.entries where entry.title == strings().appearance_About
        {
            Swag.require(entry.glyph.isValid())
            rows += 1
        }
    }

    main.lens.close()
    Swag.require(rows == 1)
}

// Search returns the same timeline commands as the context menu, and the editor commands
// operate only on an open document.
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let nudge = main.sendComputeCommandStateEvent(ActionMoveSel.Right)
    Swag.require(nudge.name == Format.toString(appStrings().act_NudgeRight, NudgeFar))
    Swag.require(nudge.shortcut == Input.formatKeyShortcut(.Shift, .Right))
    main.lens.open(nudge.name)
    var found: bool
    for section in main.lens.results.sections where section
    {
        for ref entry in section.entries where entry.id == ActionMoveSel.Right
        {
            found = entry.shortcut == nudge.shortcut and not entry.disabled
        }
    }

    Swag.require(found)
    main.lens.close()

    Swag.require(main.sendComputeCommandStateEvent(ActionTimeline.TrimStart).hidden)
    let capture = Memory.new!{Capture}()
    capture.file = testTempCapturePath()
    let file = String.from(capture.file)
    defer catch Capture.deleteFiles(file)
    defer capture.closeMedia()
    expect testWriteFrames(Capture.mediaPathOf(file), [testFramePicture(10, 0), testFramePicture(40, 8)], 400_000)
    expect capture.adoptRecording()
    main.editWnd.editView.setCapture(capture)
    main.lens.open(appStrings().act_TrimStart)
    found = false
    for section in main.lens.results.sections where section
    {
        for ref entry in section.entries where entry.id == ActionTimeline.TrimStart
        {
            found = entry.shortcut == Input.formatKeyShortcut(.Shift, .I) and not entry.disabled
        }
    }

    Swag.require(found)
    main.lens.close()
}

// Every command of the window has a handle the console of the lens reads, shorter than its stable
// name, and no other command ends with the same segment as it does.
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, caption: true)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let names = main.lens.commandNames()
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
    var host: Gui.Testing.HeadlessHost
    let window = testSetupEditorSurface(ref host, dark: true, caption: true)
    defer
    {
        window.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    for info in window.lens.commandInfos()
    {
        Swag.require(not info.description.isEmpty() and info.description != info.title, info.name.toString())
    }
}

// The in-place editor has a lens of its own, whose commands say what they are for as well.
#test
{
    var host: Gui.Testing.HeadlessHost
    let editor = testSetupInPlace(ref host, dark: false)
    defer
    {
        g_Main?.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var count = 0
    let lens  = unwrap editor.lens
    for info in lens.commandInfos()
    {
        Swag.require(not info.description.isEmpty() and info.description != info.title, info.name.toString())
        count += 1
    }

    Swag.require(count > 0)
}

// With a shape selected the window offers the commands of its properties as well, and they say
// what they are for like the others.
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let capture = unwrap main.getCapture()
    discard testAddShape(capture, 0, 100, 48, 24)
    capture.selection.add(0)
    capture.selectionHasChanged()
    main.updateState()
    host.finishAnimations()

    var count = 0
    for info in main.lens.commandInfos()
    {
        Swag.require(not info.description.isEmpty() and info.description != info.title, info.name.toString())
        if Utf8.startsWith(info.name.toString(), "capture.properties.")
        {
            count += 1
        }
    }

    Swag.require(count > 0)
}
