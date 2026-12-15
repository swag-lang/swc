#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui

// Browse a folder, read a selected document, then return after it has moved. The watcher and
// filter keep the listing useful and the renamed document can still be found and opened.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: ScopeJourney
    journey.setup()
    let window   = journey.window
    let original = journey.copyData("txt/comprehensive.txt", "Library/Report.txt")
    let neighbor = journey.copyData("txt/comprehensive.txt", "Library/Notes.txt")
    let folder   = unwrap Path.directoryName(original)
    let renamed  = Path.combine(folder, "Report revised.txt")
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    journey.waitFor("folder listed", func|explorer|()->bool => not explorer.load.started and explorer.shown.count == 2)

    explorer.setMode(.Details)
    window.showSearch()
    window.searchBox.setText("report")
    Swag.require(explorer.shown.count == 1 and Path.equals(explorer.entries[explorer.shown[0]].path, original))
    explorer.activate(explorer.shown[0])
    journey.waitForFile(original)
    window.sendCommandEvent(ViewerCommands.ReturnToExplorer)
    journey.waitFor("filtered folder shown again", func|explorer|()->bool
    {
        return explorer.isLocallyVisible() and not explorer.load.started and explorer.watchTimer != null
    })
    Swag.require(window.searchBox.text() == "report")

    expect File.move(renamed, original)
    journey.waitFor("renamed file listed", func|explorer, renamed = renamed.toString()|()->bool
    {
        return not explorer.load.started and explorer.shown.count == 1 and
               Path.equals(explorer.entries[explorer.shown[0]].path, renamed)
    })
    Swag.require(explorer.mode == .Details and explorer.filter.text() == "report" and File.exists(neighbor))
    Swag.require(explorer.history.entries.count == 1)
    explorer.activate(explorer.shown[0])
    journey.waitForFile(renamed)
}
