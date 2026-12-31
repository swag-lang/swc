#global #[Swag.StrictSafety]
#global private

using Core, Gui, Gui.Testing, Viewers

// TAR.GZ files enter the shared Explorer archive listing with indexed member rows.
#test
{
    let listing = expect ExplorerListing.load(scopeTestFixturePath("gz/field-kit.tar.gz"))
    Swag.require(listing.isArchive and listing.archive.entries.count == 3)
    let notes = listing.children("notes/")
    Swag.require(notes.count == 1 and notes[0].path == "notes/README.txt")
    Swag.require(notes[0].archiveIndex < listing.archive.entries.count)
}

// A single GZIP member retains its header name, recorded CRC and exact Deflate source range.
#test
{
    let source  = scopeTestFixturePath("gz/field-notes.txt.gz")
    let archive = expect Archive.Zip.load(source)
    let entry   = unwrap archive.tryFindEntry("field-notes.txt")
    var range: Archive.MemberRange
    let bytes   = expect Archive.Zip.loadEntry(source, entry, sourceRange: ref range)
    Swag.require(cast(string, bytes.toSlice()) == "Generated watershed field notes.\nRainfall: 12 mm\n")
    Swag.require(entry.gzipMembers == 1 and entry.crc32 == 0x391F_00B9)
    Swag.require(range.known and range.offset + range.length + 8 == archive.compressedSize)
    Swag.require(range.length == entry.compressedSize)
}

// Standalone GZIP exposes one concatenated stream with disjoint encoded spans.
#test
{
    let source = scopeTestFixturePath("gz/field-notes.txt.gz")
    var packed = expect File.readAllBytes(source)
    var gzip: Compress.Gzip
    let tail   = expect gzip.compress("tail\n")
    packed.add(tail.toSlice())
    let path = Testing.tempFilePath("scope-gzip-concat-", ".gz")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, packed.toSlice())

    let archive = expect Archive.Zip.load(path)
    let entry   = unwrap archive.tryFindEntry("field-notes.txt")
    var range: Archive.MemberRange
    let bytes   = expect Archive.Zip.loadEntry(path, entry, sourceRange: ref range)
    Swag.require(archive.entries.count == 1 and entry.gzipMembers == 2)
    Swag.require(not range.known and entry.compressedSize < archive.compressedSize)
    Swag.require(cast(string, bytes.toSlice()) == "Generated watershed field notes.\nRainfall: 12 mm\ntail\n")
}

// A TAR header can cross the GZIP boundary without changing listing or extraction.
#test
{
    let plain = scopeTestFixturePath("tar/field-kit.tar")
    let tar   = expect File.readAllBytes(plain)
    const Split = 1024 + 150
    var gzip: Compress.Gzip
    var packed = expect gzip.compress(tar.toSlice()[until Split])
    let last   = expect gzip.compress(tar.toSlice()[Split to])
    packed.add(last.toSlice())
    let path = Testing.tempFilePath("scope-gzip-split-tar-", ".tar.gz")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, packed.toSlice())

    let listing = expect ExplorerListing.load(path)
    Swag.require(listing.isArchive and listing.archive.entries.count == 3)
    let member      = unwrap listing.archive.tryFindEntry("notes/README.txt")
    let expected    = expect Archive.Zip.load(plain)
    let original    = expect Archive.Zip.loadEntry(plain, unwrap expected.tryFindEntry("notes/README.txt"))
    let destination = Testing.tempFilePath("scope-gzip-extracted-", ".txt")
    defer discard catch File.delete(destination)
    var origin: Archive.MemberRange
    expect Archive.Zip.extractEntry(path, member, destination, sourceRange: ref origin)
    let extracted = expect File.readAllBytes(destination)
    Swag.require(not origin.known and Slice.equals(extracted.toSlice(), original.toSlice()))

    // Keep both streams intact except for the second member's stored CRC-32.
    let damaged = Testing.tempFilePath("scope-gzip-bad-second-", ".tar.gz")
    defer discard catch File.delete(damaged)
    packed[packed.count - 8] ^= 1
    expect File.writeAllBytes(damaged, packed.toSlice())
    var failure: Swag.Error
    discard catch Archive.Zip.load(damaged) into failure
    Swag.require(failure.value() is Errors.InvalidFormatError)
    let detail         = Errors.message(failure.value())
    let expectedDetail = Format.toString(Archive.texts().err_GzipMember, 2, "gzip CRC-32 does not match the trailer")
    Swag.require(detail == expectedDetail.toString())
}
