#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui

// The real overflow opens Places and releases capture. Revisiting the same place can use the
// overflow again without losing that folder's presentation.
#[Swag.TestTag("integration.desktop.input")]
#test
{
    var journey: ScopeJourney
    journey.setup()
    let window = journey.window
    let file   = journey.copyData("png/sample.png", "Gallery/Picture.png")
    let folder = unwrap Path.directoryName(file)
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    journey.waitFor("gallery listed", func|explorer|()->bool => not explorer.load.started and explorer.shown.count == 1)

    var input = Testing.DesktopInput.create(ref journey.app, journey.surface)
    input.shortcut(.F5, .None)
    journey.waitFor("gallery refreshed", func|explorer|()->bool => explorer.previewEpoch != 0 and not explorer.load.started)

    for 2
    {
        let crumb = explorer.address.breadcrumb
        let rect  = crumb.surfaceRect()
        var point = Math.Point{rect.x + crumb.themeMetrics().control_DialogHeight * 0.5, rect.vertCenter()}
        input.moveTo(crumb, point)
        journey.surface.surfaceToScreen(ref point)
        var accepted: bool
        let deadline = Time.monotonicMilliseconds() + 5_000
        journey.app.sigFrame += func|input = ref input, crumb, ref accepted, deadline|(_)
        {
            Swag.require(Time.monotonicMilliseconds() < deadline, "the overflow did not complete")
            if crumb.mouseCapture() is MenuCtrl as menu where not accepted
            {
                Swag.require(menu.items.back()!.id == ViewerCommands.Places)
                accepted = true
                input.shortcut(.End, .None)
                input.shortcut(.Return, .None)
            }
        }

        input.clickDesktopPoint(point)
        journey.app.sigFrame.clear()
        Swag.require(accepted)
        journey.waitFor("Places shown", func|window|()->bool => not window.isExploring() and window.home.isLocallyVisible())
        Swag.require(crumb.mouseCapture() == null)
        Swag.require(window.runWindowCommand(ViewerCommands.OpenPlace, [Format.toString("--path=%", folder)]))
        journey.waitFor("gallery restored", func|explorer, folder|()->bool
        {
            return not explorer.load.started and explorer.isLocallyVisible() and Path.equals(explorer.listing.path, folder)
        })
        Swag.require(explorer.shown.count == 1 and explorer.mode == .Medium)
    }
}
