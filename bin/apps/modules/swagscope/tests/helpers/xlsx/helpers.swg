#global internal

using Core, Gui

// Repackages a producer-style workbook with one controlled XML change.
func formattedWorkbookVariant(part: string, before, after: string, replacePart = false, otherPart = "", otherText = "")->String
{
    let source  = scopeTestFixturePath("xlsx/formats.xlsx")
    let archive = expect Archive.Zip.load(source)
    var entries: Array!{ZipFixtureEntry}
    for item in archive.entries
    {
        var entry: ZipFixtureEntry
        entry.name  = item.path
        entry.plain = expect Archive.Zip.loadEntry(source, item)
        if item.path == part
        {
            var text = String.from(cast(string, entry.plain.toSlice()))
            if replacePart
            {
                text = after
            }
            else
            {
                text.replace(before, after)
            }

            entry.plain.clear()
            entry.plain.add(text.toSlice())
        }

        if otherPart.count and item.path == otherPart
        {
            entry.plain.clear()
            entry.plain.add(String.from(otherText).toSlice())
        }

        entry.packed = entry.plain
        entries.add(entry)
    }

    let path = Gui.Testing.tempFilePath("scope-xlsx-formats-", ".xlsx")
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    return path
}

// Fires the timer of a workbook search until it completes.
func completeWorksheetFind(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    for 64 where window.searchTimer
    {
        host.fireTimer(window.searchTimer)
    }

    Swag.require(window.searchTimer == null)
}

