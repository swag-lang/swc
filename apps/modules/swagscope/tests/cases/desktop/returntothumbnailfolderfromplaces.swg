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
    let other  = journey.copyData("png/sample.png", "Other/Fresh.png")
    let second = unwrap Path.directoryName(other)
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    journey.waitFor("gallery listed", func|explorer|()->bool => not explorer.load.started and explorer.shown.count == 1)

    var input = Testing.DesktopInput.create(ref journey.app, journey.surface)
    input.shortcut(.F5, .None)
    journey.waitFor("gallery refreshed", func|explorer|()->bool => explorer.previewEpoch != 0 and not explorer.load.started)

    for destination in [second, folder]
    {
        // The house button opens the menu that holds the ancestors of the path, and Places.
        let crumb = explorer.address.breadcrumb
        let home  = explorer.paneForm.home
        let rect  = home.surfaceRect()
        var point = Math.Point{rect.horzCenter(), rect.vertCenter()}
        input.moveTo(home, point)
        journey.surface.surfaceToScreen(ref point)
        var accepted: bool

        // The menu runs its own modal loop: this only stops a journey that hangs.
        let deadline = Time.monotonicMilliseconds() + 600_000
        journey.app.sigFrame += func|input = ref input, crumb, ref accepted, deadline|(_)
        {
            Swag.require(Time.monotonicMilliseconds() < deadline, "the overflow did not complete")
            if crumb.mouseCapture() is MenuCtrl as menu where not accepted
            {
                accepted = true
                input.shortcut(.Home, .None)
                var found = false
                for item in menu.items
                {
                    let entry = unwrap item
                    if entry.id == ViewerCommands.Places
                    {
                        found = true
                        break
                    }

                    if not entry.separator and not entry.disabled
                    {
                        input.shortcut(.Down, .None)
                    }
                }

                Swag.require(found)
                input.shortcut(.Return, .None)
            }
        }

        input.clickDesktopPoint(point)
        journey.app.sigFrame.clear()
        Swag.require(accepted)
        journey.waitFor("Places shown", func|explorer|()->bool => explorer.showingPlaces())
        Swag.require(crumb.mouseCapture() == null)
        Swag.require(window.runWindowCommand(ViewerCommands.OpenPlace, [Format.toString("path: %", destination)]))
        Swag.require(not explorer.scroll.isLocallyVisible() and not explorer.list.isLocallyVisible())
        journey.waitFor("destination gallery ready", func|explorer, destination|()->bool
        {
            return not explorer.load.started and
                   explorer.isLocallyVisible() and
                   Path.equals(explorer.listing.path, destination)
        })
        Swag.require(explorer.shown.count == 1 and explorer.mode == .Medium)
    }
}
