#global #[Swag.StrictSafety]
#global private

using Core

// Orders two entries by reading both at each comparison. This is the order the prepared keys must
// give, stated without them.
private func compareEntries(a, b: *const ExplorerEntry, column: u32, descending: bool, archive: maybe *const Viewers.Archive.Zip)->s32
{
    if a.directory != b.directory
    {
        return a.directory ? -1 : 1
    }

    var order: s32
    switch column
    {
    case 1:
        order = Text.compareNames(entryExtension(a.name) orelse "", entryExtension(b.name) orelse "")

    case 2:
        order = (a.directory ? a.folderSize.bytes : a.size) <=> (b.directory ? b.folderSize.bytes : b.size)

    case 3:
        order = Latin1.compareNatural(a.modified, b.modified)

    case 5:
        order = Latin1.compareNatural(a.created, b.created)

    case 6:
        order = Latin1.compareNatural(a.accessed, b.accessed)

    case 7:
        order = a.attributes <=> b.attributes

    case 8:
        order = cast(u64, a.width) * cast(u64, a.height) <=> cast(u64, b.width) * cast(u64, b.height)

    case 9:
        order = a.lines <=> b.lines

    case 10:
        order = Text.compareNames(a.location, b.location)

    case 11, 12, 13:
        if archive
        {
            order = Viewers.Archive.compareMembers(a.archiveMember(archive), b.archiveMember(archive), SortColumnValues[column])
        }
    }

    if order == 0
    {
        order = Text.compareNames(a.name, b.name)
    }

    return descending ? -order : order
}

// Names the natural order treats apart: numbers, leading zeros, case, accents, spaces, signs that
// sort on both sides of the digits, names that compare equal, and names that start others.
private const TrickyNames = [
    "file2.txt", "file10.txt", "file02.txt", "file002.txt", "FILE2.TXT", "File 2.txt", "file2", "file", "file2a.txt",
    "file2-1.txt", "file2.1.txt", "file2 1.txt", "2.txt", "10.txt", "0.txt", "00.txt", "01.txt", "1.txt",
    "9999999999999999999999.txt", "10000000000000000000000.txt", "\u00C9t\u00E9.md", "\u00E9t\u00E9.md", "Ete.md", "Zed.md", "zed.MD",
    "\u0160koda.md", "\u4E2D\u6587 2.md", "\u4E2D\u6587 10.md", " leading.md", "leading.md", "trailing .md", "a:b", "a/b", "a0b", "a1b",
    "\u00A0a1b", ".hidden", "no extension", "a.b.c", "", "IMG_20240312_123456 (3).jpg", "IMG_20240312_123456 (10).jpg"]

private func trickyEntries(rounds: u64)->Array!{ExplorerEntry}
{
    const Dates = ["2026-01-02 10:00", "2026-01-02 09:59", "", "2025-12-31 23:59", "2026-10-02 10:00"]
    var result: #returntype
    for round in rounds
    {
        for name, index in TrickyNames
        {
            // A step prime with the count of each set mixes the fields without repeating a pattern.
            let mixed = index * 7 + round * 11
            result.add({name: name, path: Format.toString("%/%", round, index), directory: mixed % 5 == 0,
                        size: mixed % 4, folderSize: {bytes: mixed % 3}, modified: Dates[mixed % 5],
                        created: Dates[(mixed + 1) % 5], accessed: Dates[(mixed + 3) % 5],
                        attributes: mixed % 6, width: cast(u32, mixed % 3), height: cast(u32, mixed % 4),
                        lines: mixed % 7, location: TrickyNames[mixed % TrickyNames.count],
                        archiveIndex: mixed % 6 ? mixed % 40 : Swag.U64.Max})
        }
    }

    return result
}

// The prepared keys leave every entry where comparing the entries themselves would, in each column
// and both directions. Even names that compare equal keep the place the sort gives them.
#test
{
    var archive: Viewers.Archive.Zip
    for index in 40
    {
        archive.entries.add({path: Format.toString("%", index), compressedSize: index % 5, isDirectory: index % 9 == 0,
                             method: cast(u16, index % 3 * 8), unixModeKnown: index % 4 != 0, unixMode: cast(u16, index % 7)})
    }

    // One set is short enough for the insertion sort alone; the other goes through the partitions.
    var few = trickyEntries(1)
    few.resize(12)
    for entries in [few, trickyEntries(8)]
    {
        for column in cast(u32, SortColumnValues.count)
        {
            for descending in [false, true]
            {
                for inArchive in [false, true]
                {
                    let zip:      maybe *const Viewers.Archive.Zip = inArchive ? ref archive : null
                    var expected: Array!{ExplorerEntry} = entries
                    expected.sort(func|column, descending, zip|(a, b)->s32 => compareEntries(ref a, ref b, column, descending, zip))

                    let order = explorerSortOrder(entries.toSlice(), column, descending, zip)
                    var sorted: Array!{ExplorerEntry} = entries
                    sortExplorerEntries(sorted.toSlice(), column, descending, zip)
                    Swag.require(order.count == entries.count and sorted.count == entries.count)
                    for ref entry, index in expected
                    {
                        Swag.require(entries[order[index]].path == entry.path)
                        Swag.require(sorted[index].path == entry.path and sorted[index].name == entry.name)
                    }
                }
            }
        }
    }
}

// Nothing and a single entry sort to themselves.
#test
{
    var entries: Array!{ExplorerEntry}
    sortExplorerEntries(entries.toSlice(), 0, false)
    Swag.require(explorerSortOrder(entries.toSlice(), 0, true).isEmpty())
    entries.add({name: "alone.txt"})
    sortExplorerEntries(entries.toSlice(), 0, false)
    Swag.require(entries.count == 1 and entries[0].name == "alone.txt")
}
