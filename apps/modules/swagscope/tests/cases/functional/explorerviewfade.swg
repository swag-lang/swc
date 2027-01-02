#global private

using Core, Gui

// Every change of view fades the picture of the former page over the new one.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(scopeTestFixtureDirectory())
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(window.runCommand(ViewerCommands.Modes[2]))
    Swag.require(explorer.mode == .Small and not explorer.viewPicture)
    host.finishAnimations()
    host.setReducedMotion(false)
    let fade = explorer.themeMetrics().motion_PageSeconds
    for mode, index in [ExplorerMode.Names, .Details, .Small, .Medium, .Large]
    {
        let former = host.render(window)
        Swag.require(window.runCommand(ViewerCommands.Modes[index]))

        // The view and the mark in its menu change at once.
        Swag.require(explorer.mode == mode)
        Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.Modes[index]).checked)

        // The picture is the former page, pixel for pixel, and the path stays in view.
        let picture = unwrap explorer.viewPicture
        Swag.require(picture.isVisible() and picture.opacity == 1)
        Swag.require(picture.position.y >= explorer.header.position.bottom())
        let shown = host.render(window)
        Swag.require(picture.opacity == 1)
        let at   = picture.surfaceRect()
        var same = true
        for x in 46
        {
            for y in 32
            {
                let px = cast(s32, at.x) + 5 + cast(s32, x) * 20
                let py = cast(s32, at.y) + 5 + cast(s32, y) * 17
                if shown.pixelColor(px, py).argb != former.pixelColor(px, py).argb
                {
                    same = false
                }
            }
        }

        Swag.require(same)
        host.advanceAnimations(fade * 0.5)
        Swag.require(picture.opacity > 0 and picture.opacity < 1)
        host.finishAnimations()
        Swag.require(not picture.isLocallyVisible() and not picture.picture.colorBuffer.isValid())
    }

    // The tree passes the same way, and a change asked during the fade applies at once as well.
    let picture = unwrap explorer.viewPicture
    Swag.require(window.runCommand(ViewerCommands.TreeMode))
    Swag.require(explorer.treeMode and picture.isVisible())
    host.advanceAnimations(fade * 0.3)
    host.paint(window)
    Swag.require(window.runCommand(ViewerCommands.Modes[3]))
    Swag.require(not explorer.treeMode and explorer.mode == .Medium and picture.opacity == 1)
    host.finishAnimations()
    Swag.require(not picture.isLocallyVisible())
}
