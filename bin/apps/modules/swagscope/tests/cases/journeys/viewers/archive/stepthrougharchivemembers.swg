#global private

using Core, Gui

// Read a filtered archive in descending order and return to the last member, keeping its archive identity.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: ScopeJourney
    journey.setup()
    let archive = Path.combine(journey.root, "documents.zip")
    let names   = ["docs/01-field.txt", "docs/02-field.md", "docs/03-field.txt", "docs/04-reference.txt", "outside.txt"]
    var entries: [5] ZipFixtureEntry
    for name, index in names
    {
        entries[index].name = name
        entries[index].plain.add("# Notes from the archive\n")
        entries[index].packed = entries[index].plain
    }

    expect File.writeAllBytes(archive, buildZipEntries(entries).toSlice())
    let window = journey.window
    window.openFile(archive)
    journey.waitFor("archive root", func|window|()->bool => window.isExploring() and not window.explorer!.load.started)
    let explorer = unwrap window.explorer
    explorer.navigate(archive, "docs/")
    journey.waitFor("archive subfolder", func|explorer|()->bool => not explorer.load.started and explorer.shown.count == 4)
    explorer.sortBy(0, true)
    window.sendCommandEvent(ViewerCommands.Find)
    window.searchBox.setText("field")
    Swag.require(explorer.shown.count == 3)
    Swag.require(explorer.entries[explorer.shown[0]].name == "03-field.txt", explorer.entries[explorer.shown[0]].name.toString())
    explorer.revealRow(0)
    Swag.require(explorer.selected == explorer.shown[0])
    explorer.activate(explorer.selected)
    Swag.require(Utf8.endsWith(window.desiredFile(), "/docs/03-field.txt"), window.desiredFile())

    journey.waitFor("first member presented", func|window|()->bool =>
                    window.currentView != null and
                    not window.hasFileRequest() and
                    Utf8.endsWith(window.logicalFile(), "/docs/03-field.txt"))
    Swag.require(not (window.currentView is ViewerErrorView) and File.exists(window.currentFile))
    let firstCopy = String.from(window.currentFile)
    let steps     = window.readingLine.fileSteps
    Swag.require(steps.ordinal.text() == "1 / 3" and not steps.previous.isEnabled())
    let rejected = expect window.lens.runMcpCommand(#raw """{"name":"scope.previousFile"}""")
    Swag.require(Utf8.contains(rejected, "disabled"))

    for name, index in ["02-field.md", "01-field.txt"]
    {
        let queued = expect window.lens.runMcpCommand(#raw """{"name":"scope.nextFile"}""")
        Swag.require(Utf8.contains(queued, "queued"))
        let suffix = Format.toString("/docs/%", name)
        journey.waitFor("next archive member presented", func|window, suffix = suffix.toString()|()->bool =>
                        window.currentView != null and
                        not window.hasFileRequest() and
                        Utf8.endsWith(window.logicalFile(), suffix))
        Swag.require(not (window.currentView is ViewerErrorView) and
                     File.exists(window.currentFile) and
                     window.currentFile != firstCopy and
                     steps.ordinal.text() == Format.toString("% / 3", index + 2))
    }

    Swag.require(not steps.next.isEnabled() and
                 window.recent.count == 1 and
                 Path.equals(window.recent[0], archive))
    window.sendCommandEvent(ViewerCommands.ReturnToExplorer)
    journey.waitFor("return to filtered archive", func|window, explorer|()->bool =>
                    window.isExploring() and
                    not explorer.load.started and
                    explorer.selected < explorer.entries.count and
                    explorer.entries[explorer.selected].name == "01-field.txt")
    Swag.require(explorer.folder == "docs/" and
                 explorer.filter.text() == "field" and
                 explorer.descending and
                 explorer.shown.count == 3 and
                 explorer.selected == explorer.shown[2])
}
