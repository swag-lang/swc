#global private

using Core, Gui, Pixel

// Open Explorer's folder dialog, use its history, and browse the selected folder on the native desktop.
#[Swag.TestTag("integration.application.journey")]
#test
{
    let root   = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-folder-history-%", Guid64.random()))
    var chosen = Path.combine(root, "Pictures")
    expect Directory.create(chosen, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)

    var app: Application
    app.setAppIcon(expect Image.decode(".png", AppIcon))
    app.setStatePath(Path.combine(root, "settings.scc"))
    registerAppStrings(ref app.resources)
    let surface = expect app.createSurface(40, 40, 960, 680, surfaceId: "scope-folder-history-journey")
    let window  = ViewerWindow.create(surface.wnd, createViewerPluginRegistry())
    window.fileDlgState.currentFolder = root
    window.fileDlgState.recentFolders.add(chosen)
    window.fileDlgState.recentFolders.add(Path.combine(root, "Offline"))
    surface.show()

    var watch: Time.Stopwatch
    watch.start()
    var stage: u32
    app.sigFrame += func|app = ref app, ref stage, ref watch, ref chosen|(_)
    {
        Swag.require(watch.elapsedMilliseconds() < 600_000, "folder-history journey exceeded its deadline")
        if stage == 2
        {
            return
        }

        var dialog: maybe *FileDlg
        for surface in app.surfaces
        {
            if surface.view() is FileDlg as candidate
            {
                dialog = candidate
                break
            }
        }

        if not dialog
        {
            return
        }

        if stage == 0
        {
            if not (expect Testing.verifyNativePresentation(unwrap dialog.surface))
            {
                return
            }

            Swag.require(dialog.browser.choiceLabel.text().count == 0)
            Swag.require(dialog.browser.pathBar.breadcrumb.toolTip.isEmpty())
            for _ in 2
            {
                stage = 1
                dialog.browser.historyButton.sigPressed.call(dialog.browser.historyButton)
                Swag.require(stage == 2 and dialog.selectedPath() == chosen)
            }

            discard dialog.closeWithResult(Dialog.BtnOk)
        }
        else if app.mouseCapture() is MenuCtrl as menu
        {
            Swag.require(menu.items.count == 2)
            Swag.require(menu.items[0]!.icon.color == app.theme.colors.fileKind_Folder)
            if not (expect Testing.verifyNativePresentation(unwrap dialog.surface))
            {
                return
            }

            stage = 2
            let item  = unwrap menu.items[0]
            var click = MouseEvent{kind: .Pressed, button: .Left,
                                   surfacePos: menu.localToSurface(Math.Point{menu.clientRect().horzCenter(), item.pos + item.size * 0.5})}
            menu.sendEvent(ref click)
            click.kind = .Released
            menu.sendEvent(ref click)
        }
    }

    window.sendCommandEvent(ViewerCommands.Explore)
    Swag.require(stage == 2 and window.isExploring())
    Threading.waitUntil("the chosen folder to be listed", func|app = ref app, window|()->bool
    {
        app.runFrame()
        return not window.explorer!.load.started
    })

    Swag.require(not window.explorer!.load.started and window.explorer.listing.path == chosen)
    Swag.require(surface.renderFailure.isEmpty())
}
