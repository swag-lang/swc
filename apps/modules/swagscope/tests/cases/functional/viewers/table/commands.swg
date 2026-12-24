#global private

using Core, Gui, Viewers

// Every command of the table answers to its last segment alone, says what it is for, and stands
// in the lens with an icon.
#test
{
    let file = Testing.tempFilePath("scope-table-commands-", ".csv")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, "name,size\nBolt,3\nAnchor,40\n")
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, true)
    defer host.shutdown()

    let names = window.lens.commandNames()
    var found: u32
    for report in Lens.HandleReport.audit(CommandLine.argumentViews(names.toSlice()).toSlice()) where Utf8.startsWith(report.name, "scope.table.")
    {
        Swag.require(report.hasShort and report.shared.isEmpty(), report.name.toString())
        found += 1
    }

    Swag.require(found >= 24, Format.toString("% commands", found).toString())
    for info in window.lens.commandInfos() where Utf8.startsWith(info.name, "scope.table.")
    {
        Swag.require(not info.description.isEmpty() and info.description != info.title, info.name.toString())
    }

    window.lens.open(">")
    for section in window.lens.results.sections where section
    {
        for ref entry in section.entries where Utf8.startsWith(entry.commandId() orelse "", "scope.table.")
        {
            Swag.require(entry.glyph.isValid(), entry.title)
            Swag.require(window.sendComputeCommandStateEvent(unwrap entry.commandId()).accepted, entry.title)
        }
    }

    window.lens.close()
}
