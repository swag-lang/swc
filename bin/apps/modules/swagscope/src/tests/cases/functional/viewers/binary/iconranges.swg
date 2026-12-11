#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Viewers

struct IconFixtureEntry
{
    size:   u32
    offset: u32
}

func iconDirectory(kind, count: u16, entries: [..] const IconFixtureEntry)->Array!{u8}
{
    var bytes: #returntype
    var writer = ByteStream.openWrite(ref bytes)
    writer.writeLittleEndian(0_u16)
    writer.writeLittleEndian(kind)
    writer.writeLittleEndian(count)
    for entry in entries
    {
        writer.writeBytes([4_u8, 4, 0, 0])
        writer.writeLittleEndian(kind == 1 ? 1_u16 : 0_u16)
        writer.writeLittleEndian(kind == 1 ? 32_u16 : 0_u16)
        writer.writeLittleEndian(entry.size)
        writer.writeLittleEndian(entry.offset)
    }

    return bytes
}

func iconRow(report: *const Binary.Report, label: string)->maybe *const Binary.Row
{
    for row in report.rows where row.label == label
    {
        return row
    }

    return null
}

// ICO and CUR report the two original payload ranges and a derived size for each rebuilt preview.
#test
{
    var image = Image.create(4, 4, .BGRA8)
    image.fill(Color.fromRgb(48, 80, 144))
    var encoded = expect image.encode("icon-source.png")
    encoded.makeLinear()
    let png = unwrap encoded.toSlice()
    const FirstPayload = 51_u32
    let size = cast(u32, png.count)

    for kind in [1_u16, 2]
    {
        let entries = [IconFixtureEntry{size, FirstPayload}, IconFixtureEntry{size, FirstPayload + size}]
        var bytes   = iconDirectory(kind, 2, entries)
        bytes.resize(FirstPayload)
        bytes.add(png)
        bytes.add(png)
        let fileName = writeFixture("icon_source_ranges", bytes.toSlice())
        defer discard catch File.delete(fileName)

        var doc: Binary.Document
        Swag.require(doc.open(fileName))
        Swag.require(doc.kind == .Icon and doc.previews.count == 2)
        for entry, index in entries
        {
            let at  = doc.report.rowAt(entry.offset)
            let row = ref doc.report.rows[at]
            Swag.require(row.label == Format.toString(Binary.texts().rep_ImageNumber, index + 1))
            Swag.require(row.offset == entry.offset and row.length == entry.size)
            Swag.require(doc.previews[index].image.width == 4 and doc.previews[index].image.height == 4)
        }

        var reported = 0_u64
        for row in doc.report.rows where row.label == Binary.texts().ui_Preview
        {
            Swag.require(row.offset == Swag.U64.Max and row.length == 0)
            Swag.require(row.value == Binary.hexAndDecimalText(png.count + 22, 8))
            reported += 1
        }

        Swag.require(reported == 2)
    }
}

// An incomplete directory reports its available header before interpreting asset offsets.
#test
{
    let bytes    = iconDirectory(1, 2, [IconFixtureEntry{4, 22}])
    let fileName = writeFixture("icon_short_directory", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    Swag.require(doc.open(fileName))
    Swag.require(doc.kind == .Icon and doc.image.truncated and doc.previews.isEmpty())
    let directory = unwrap iconRow(ref doc.report, "ICONDIR")
    Swag.require(directory.offset == 0 and directory.length == 6)
    Swag.require(iconRow(ref doc.report, Format.toString(Binary.texts().rep_ImageNumber, 1)) == null)
}

// Offsets into the directory, past the captured source, and empty entries retain only directory metadata.
#test
{
    const DirectorySize = 54_u32
    let entries = [IconFixtureEntry{4, 6}, IconFixtureEntry{4, DirectorySize + 2}, IconFixtureEntry{0, DirectorySize}]
    var bytes   = iconDirectory(2, 3, entries)
    bytes.resize(DirectorySize + 4)
    let fileName = writeFixture("cursor_invalid_ranges", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    Swag.require(doc.open(fileName))
    Swag.require(doc.kind == .Icon and doc.previews.isEmpty())
    for index in entries.count
    {
        let row = unwrap iconRow(ref doc.report, Format.toString(Binary.texts().rep_ImageNumber, index + 1))
        Swag.require(row.offset == Swag.U64.Max and row.length == 0)
    }

    let locator = unwrap iconRow(ref doc.report, "Offset")
    Swag.require(locator.offset == 18 and locator.length == 4)
    Swag.require(iconRow(ref doc.report, Binary.texts().ui_Preview) == null)
}
