#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// The start of a part ends between two tokens, whether the member is stored or compressed, and a short part is whole.
#test
{
    var text: String = "\uFEFF<root>"
    for i in 50_000
    {
        text += Format.toString("<item>Été %</item>", i)
    }

    text += "</root>"
    var entries: [2] ZipFixtureEntry
    for ref entry, index in entries
    {
        entry.name = index ? "packed.xml" : "stored.xml"
        entry.plain.add(text.toSlice())
        entry.packed = entry.plain
    }

    var deflater: Compress.Deflate
    deflater.init(.BestSpeed, flags: .Zero)
    entries[1].packed.clear()
    entries[1].method = 8
    expect deflater.compress(ref entries[1].packed, text.toSlice())

    let path = Testing.tempFilePath("scope-part-start-", ".zip")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries).toSlice())
    let archive = expect Archive.Zip.load(path)
    let parts   = Package.PartReader{path, ref archive, "invalid", "too large"}
    let whole   = text.toString()[3 to]
    for name in ["stored.xml", "packed.xml"]
    {
        for limit in [1000_u64, 1001, 1002, 1003, 1004, 1005, 200_000]
        {
            let start = expect parts.textStart(name, limit)
            Swag.require(start.count < limit and start.count + 40 > limit)
            Swag.require(whole[until start.count] == start and whole[start.count] == '<'_u8)
        }

        Swag.require((expect parts.textStart(name, 0)).isEmpty() and (expect parts.textStart(name, 4)).isEmpty())
        Swag.require((expect parts.textStart(name, text.count)) == whole)
    }

    requireError(try parts.textStart("missing.xml", 1000), Errors.InvalidFormatError)
}
