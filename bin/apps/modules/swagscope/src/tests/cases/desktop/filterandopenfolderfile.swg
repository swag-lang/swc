#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui

// Type into the folder filter, choose the remaining row, and open it with Return.
#[Swag.TestTag("integration.desktop.input")]
#test
{
    var journey: ScopeJourney
    journey.setup()
    let window = journey.window
    let match  = journey.copyData("txt/comprehensive.txt", "Files/Beta.txt")
    discard journey.copyData("txt/comprehensive.txt", "Files/Alpha.txt")
    window.openExplorer(unwrap Path.directoryName(match))
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    journey.waitFor("both files listed", func|explorer|()->bool => not explorer.load.started and explorer.shown.count == 2)

    var input = Testing.DesktopInput.create(ref journey.app, journey.surface)
    input.click(explorer.searchButton)
    input.shortcut(.B, .None)
    input.shortcut(.E, .None)
    journey.waitFor("the folder filter applied", func|explorer|()->bool => explorer.shown.count == 1)
    Swag.require(explorer.filter.text() == "be" and Path.equals(explorer.entries[explorer.shown[0]].path, match))

    let list  = explorer.list.listView
    var point = list.localToSurface(explorer.list.cellTextRect(0, 0).center())
    input.moveTo(list, point)
    journey.surface.surfaceToScreen(ref point)
    input.clickDesktopPoint(point)
    Swag.require(explorer.selected == explorer.shown[0])
    input.shortcut(.Return, .None)
    journey.waitForFile(match)
    window.sendCommandEvent(ViewerCommands.ReturnToExplorer)
    journey.waitFor("the same filter restored", func|explorer|()->bool
    {
        return explorer.isLocallyVisible() and not explorer.load.started and explorer.shown.count == 1
    })
    Swag.require(explorer.filter.text() == "be" and explorer.selected == explorer.shown[0])
}
