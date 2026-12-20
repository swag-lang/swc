#global private

using Core, Gui, Pixel

// A window at its smallest, holding one text file in one tab.
func commandMenuWorkspace(host: *Testing.HeadlessHost)->*ViewerWorkspace
{
    let workspace = testWorkspace(host, width: ViewerWindow.MinWidth, height: 420)
    workspace.openDocument(scopeTestFixturePath("txt/comprehensive.txt"), newTab: true)
    openViews(host, workspace)
    return workspace
}

// Opens the command menu from the Commands glyph and runs `visit` once on the open popup.
func openCommandMenu(host: *Testing.HeadlessHost, workspace: *ViewerWorkspace, visit: func||(*MenuCtrl))
{
    var seen: bool
    host.app.sigFrame += func|host, visit = ref visit, seen = ref seen|(_)
    {
        if deref seen
        {
            return
        }

        let menu = host.capturedPopupMenu()
        if not menu
        {
            return
        }

        deref seen = true
        (deref visit)(menu)
    }

    let button = workspace.primary.commandsCaptionButton
    button.sigPressed.call(cast(*Button, button))
    host.app.sigFrame.clear()
    host.pump()
    Swag.require(seen)
}

// The Commands glyph opens a popup anchored under it, built from the lens's families, and the
// document stays undimmed behind it.
#test
{
    var host: Testing.HeadlessHost
    let workspace = commandMenuWorkspace(ref host)
    defer host.shutdown()
    let document = workspace.activeDocument()
    let button   = workspace.primary.commandsCaptionButton
    Swag.require(button.toolTip == Gui.strings().lens_Commands)

    openCommandMenu(ref host, workspace, func|host = ref host, document, button|(menu)
    {
        host.finishAnimations()
        let texts           = appStrings()
        let chooseDiskSpace = Viewers.DiskUsage.texts().ui_Choose
        let expected        = [texts.lens_File, texts.scene_SceneList, texts.lens_View, texts.lens_Find,
                               "", chooseDiskSpace, "", texts.lens_Playback, Gui.strings().lens_Application]
        Swag.require(menu.items.count == expected.count)
        for name, index in expected
        {
            let item = unwrap menu.items[index]
            if name.count == 0
            {
                Swag.require(item.separator)
                continue
            }

            Swag.require(not item.separator and item.name.text == name, name)
            Swag.require((item.popup != null) == (name != chooseDiskSpace), name)
        }

        let fileMenu = menu.items[0]!.popup
        var exploreGlyph: Icon
        for item in fileMenu.items where item and item.id == ViewerCommands.Explore
        {
            exploreGlyph = item.icon
        }

        Swag.require(exploreGlyph.isValid() and exploreGlyph.index == cast(s32, ThemeIcons.ExploreFolder))

        // The rows start under the glyph, past the anchor gap, and the popup is centred on it.
        let metrics = menu.themeMetrics()
        let anchor  = button.surfaceRect()
        let first   = menu.localToSurface(Math.Point{0, menu.items[0]!.pos})
        Swag.require(first.y >= anchor.bottom() + metrics.menuPopup_AnchorGap)
        Swag.require(first.y <= anchor.bottom() + metrics.menuPopup_AnchorGap + metrics.menuPopup_Padding + metrics.menuPopup_SpaceLines)

        // Near the leading edge the glyph sits too close to the window for the popup to centre on it:
        // the popup then rests against the window margin.
        let held = menu.surfaceRect().x <= host.surfaceWnd.surfaceRect().x + metrics.menuPopup_WindowMargin + metrics.menuPopup_ShadowSize + 1
        Swag.require(held or Math.abs(menu.surfaceRect().horzCenter() - anchor.horzCenter()) <= 1)
        Swag.require(not document.lens.isOpen())
        Swag.require(host.dismissPopupMenu())
    })

    Swag.require(host.capturedPopupMenu() == null and not document.lens.isOpen())
}

// Each family, and each of its subgroups, fits the smallest window and is the last level.
#test
{
    var host: Testing.HeadlessHost
    let workspace = commandMenuWorkspace(ref host)
    defer host.shutdown()
    let texts  = appStrings()
    let height = host.surfaceWnd.position.height
    for name in [texts.lens_File, texts.scene_SceneList, texts.lens_View, texts.lens_Find, texts.lens_Playback, Gui.strings().lens_Application]
    {
        var groups: Array!{String}
        openCommandMenu(ref host, workspace, func|host = ref host, name, height, groups = ref groups|(_)
        {
            Swag.require(host.openPopupSubMenu(name), name)
            host.finishAnimations()
            let family = unwrap host.capturedPopupMenu()
            Swag.require(family.surfaceRect().y >= 0 and family.surfaceRect().bottom() <= height, name)
            for item in family.items where item and not item.separator and item.popup != null
            {
                groups.add(item.name.text)
                for inner in item.popup.items where inner
                {
                    Swag.require(inner.popup == null, inner.name.text)
                }
            }

            Swag.require(host.dismissPopupMenu())
        })

        for group in groups
        {
            let label = group.toString()
            openCommandMenu(ref host, workspace, func|host = ref host, name, label, height|(_)
            {
                Swag.require(host.openPopupSubMenu(name) and host.openPopupSubMenu(label), label)
                host.finishAnimations()
                let sub = unwrap host.capturedPopupMenu()
                Swag.require(sub.surfaceRect().y >= 0 and sub.surfaceRect().bottom() <= height, label)
                Swag.require(host.dismissPopupMenu())
            })
        }
    }
}

// A menu choice runs the command the lens offers under the same identifier.
#test
{
    var host: Testing.HeadlessHost
    let workspace = commandMenuWorkspace(ref host)
    defer host.shutdown()
    let document = workspace.activeDocument()
    Swag.require(not document.informationOpen())

    document.lens.open(Format.toString(">%", appStrings().cmd_Information))
    Swag.require(document.lens.chosenEntry()!.id == ViewerCommands.Information)
    document.lens.close()

    openCommandMenu(ref host, workspace, func|host = ref host|(_)
    {
        Swag.require(host.openPopupSubMenu(appStrings().lens_View))
        Swag.require(host.clickPopupMenuItem(ViewerCommands.Information))
    })

    Swag.require(host.capturedPopupMenu() == null)
    Swag.require(document.informationOpen())
}

// Quit is available from the general command menu and the searchable lens.
#test
{
    var host: Testing.HeadlessHost
    let workspace = commandMenuWorkspace(ref host)
    defer host.shutdown()
    let document = workspace.activeDocument()
    Swag.require(not document.needsSelectedCell(ViewerCommands.Quit))

    document.lens.open(appStrings().cmd_Quit)
    Swag.require(document.lens.chosenEntry()!.id == ViewerCommands.Quit)
    document.lens.close()

    openCommandMenu(ref host, workspace, func|host = ref host|(_)
    {
        Swag.require(host.openPopupSubMenu(Gui.strings().lens_Application))
        let application = unwrap host.capturedPopupMenu()
        let items       = application.items
        Swag.require(items.count == 7)
        Swag.require(items[0]!.id == ViewerCommands.GeneralOptions)
        Swag.require(items[1]!.separator)
        Swag.require(items[2]!.name.text == Gui.strings().appearance_Theme and items[2]!.popup != null)
        Swag.require(items[3]!.name.text == Gui.strings().appearance_Language and items[3]!.popup != null)
        Swag.require(items[4]!.separator)
        Swag.require(items[5]!.id == ViewerCommands.About)
        Swag.require(items[6]!.id == ViewerCommands.Quit and items[6]!.name.text == appStrings().cmd_Quit)
        Swag.require(host.dismissPopupMenu())
    })
}

// Alt+F4 is bound to the same application exit command as the lens.
#test
{
    var host: Testing.HeadlessHost
    let workspace = commandMenuWorkspace(ref host)
    defer host.shutdown()
    Swag.require(workspace.primary.keyShortcut(.Alt, .F4) == ViewerCommands.Quit)
}

// What cannot run now stays in place, faint, and cannot be chosen; a check shows the choice in force.
#test
{
    var host: Testing.HeadlessHost
    let workspace = commandMenuWorkspace(ref host)
    defer host.shutdown()

    openCommandMenu(ref host, workspace, func|host = ref host|(_)
    {
        Swag.require(host.openPopupSubMenu(appStrings().scene_SceneList))
        let tabs = unwrap host.capturedPopupMenu()
        var closeOthers: maybe *PopupMenuItem
        for item in tabs.items where item and item.id == TabCommands.CloseOthers
        {
            closeOthers = item
        }

        Swag.require(closeOthers and closeOthers.disabled and not closeOthers.hidden)
        Swag.require(not host.clickPopupMenuItem(TabCommands.CloseOthers))

        Swag.require(host.openPopupSubMenu(appStrings().scene_Layout))
        let layouts = unwrap host.capturedPopupMenu()
        Swag.require(layouts.items[0]!.id == SceneCommands.Layouts[0] and layouts.items[0]!.checked)

        // The two Explorer setups follow the generic layouts after a separator.
        var last:  u64
        var first: u64 = Swag.U64.Max
        var cut:   u64 = Swag.U64.Max
        for item, index in layouts.items where item
        {
            if item.separator
            {
                cut = index
            }
            else if item.id == SceneCommands.ExplorerFile and first == Swag.U64.Max
            {
                first = index
            }
            else if item.id == SceneCommands.ExplorerExplorerFile
            {
                last = index
            }
        }

        Swag.require(cut != Swag.U64.Max and first == cut + 1 and last == first + 1)
        Swag.require(layouts.items[cut - 1]!.id == SceneCommands.AutoLayout)
        Swag.require(host.dismissPopupMenu())
    })

    Swag.require(workspace.scenes.count == 1)
}

// Esc closes the menu without running anything, and Ctrl Space still opens the lens.
#test
{
    var host: Testing.HeadlessHost
    let workspace = commandMenuWorkspace(ref host)
    defer host.shutdown()
    let document = workspace.activeDocument()

    // The key reaches the menu as it would from the keyboard: the popup holds the input.
    // The key reaches the menu as it would from the keyboard: the popup holds the input.
    openCommandMenu(ref host, workspace, func|host = ref host|(_) { host.keyPress(.Escape) })
    Swag.require(host.capturedPopupMenu() == null and not document.lens.isOpen())

    host.keyPress(.Space, .Control)
    Swag.require(document.lens.isOpen() and document.lens.query() == "")
    host.keyPress(.Escape)
    Swag.require(not document.lens.isOpen())
}
