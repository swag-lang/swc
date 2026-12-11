#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

const EndSector = 0xFFFF_FFFE_u64
const NoEntry   = 0xFFFF_FFFF_u64

func cfbWrite(bytes: [..] u8, offset, size, value: u64)
{
    for index in size
    {
        bytes[offset + index] = cast(u8, (value >> (8 * index)) & 0xFF)
    }
}

func cfbEntry(bytes: [..] u8, offset: u64, name: string, kind: u8, child, right, size: u64)
{
    let units = Utf16.fromUtf8(cast([..] const u8, name))
    for unit, index in units
    {
        cfbWrite(bytes, offset + index * 2, 2, unit)
    }

    cfbWrite(bytes, offset + units.count * 2, 2, 0)
    cfbWrite(bytes, offset + 64, 2, (units.count + 1) * 2)
    bytes[offset + 66] = kind
    bytes[offset + 67] = 1
    cfbWrite(bytes, offset + 68, 4, NoEntry)
    cfbWrite(bytes, offset + 72, 4, right)
    cfbWrite(bytes, offset + 76, 4, child)
    cfbWrite(bytes, offset + 120, 8, size)
}

func cfbFixture(version: u16)->Array!{u8}
{
    let shift = version == 3 ? 9_u64 : 12
    let size  = 1_u64 << shift
    var image: #returntype
    image.resize(size * 5)
    image.fill(0)
    let bytes = image.toSlice()
    cfbWrite(bytes, 0, 8, 0xE11A_B1A1_E011_CFD0)
    cfbWrite(bytes, 26, 2, version)
    cfbWrite(bytes, 28, 2, 0xFFFE)
    cfbWrite(bytes, 30, 2, shift)
    cfbWrite(bytes, 32, 2, 6)
    cfbWrite(bytes, 40, 4, version == 4 ? 2_u64 : 0)
    cfbWrite(bytes, 44, 4, 1)
    cfbWrite(bytes, 48, 4, 3)
    cfbWrite(bytes, 56, 4, 4096)
    cfbWrite(bytes, 60, 4, EndSector)
    cfbWrite(bytes, 68, 4, EndSector)

    // The directory starts at sector 3 and goes backwards to sector 1.
    cfbWrite(bytes, size, 4, 0xFFFF_FFFD)
    cfbWrite(bytes, size + 4, 4, EndSector)
    cfbWrite(bytes, size + 8, 4, NoEntry)
    cfbWrite(bytes, size + 12, 4, 1)
    cfbEntry(bytes, size * 4, "Root Entry", 5, 1, NoEntry, 0)
    cfbEntry(bytes, size * 4 + 128, "Storage", 1, 2, size / 128, 0)
    cfbEntry(bytes, size * 4 + 256, "\u0005SummaryInformation", 2, NoEntry, NoEntry, 37)
    cfbEntry(bytes, size * 2, "Workbook", 2, NoEntry, NoEntry, 5000)
    return image
}

// Normal routing lists both regular and mini-stream metadata with directory-record offsets.
#test
{
    let file = Testing.tempFilePath("scope-cfb-directory-", ".msi")
    defer discard catch File.delete(file)
    let bytes = cfbFixture(3)
    discard expect File.writeAllBytes(file, bytes.toSlice())

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    defer host.shutdown()
    Swag.require(window.currentView is Binary.Panel)
    let panel = assume cast(*Binary.Panel, window.currentView)
    let doc   = ref panel.doc
    Swag.require(doc.kind == .Cfb and not doc.image.truncated and doc.previews.isEmpty())
    let rows       = ref doc.report.rows
    let workbook   = ref rows[doc.report.rowAt(1024)]
    let properties = ref rows[doc.report.rowAt(2304)]
    Swag.require(workbook.label == "Workbook" and workbook.value == "5000" and workbook.length == 128)
    Swag.require(workbook.offset == 1024 and workbook.detail == Binary.texts().cfb_Stream)
    Swag.require(properties.label == "\\u0005SummaryInformation" and properties.value == "37")
    Swag.require(properties.offset == 2304 and properties.detail == Binary.texts().cfb_MiniStream)
    Swag.require(properties.level == workbook.level + 1 and rows[doc.report.rowAt(2176)].label == "Storage")
}

// Version 4 uses a 4 KiB header sector and keeps 64-bit declared stream sizes.
#test
{
    let file = Testing.tempFilePath("scope-cfb-v4-", ".doc")
    defer discard catch File.delete(file)
    var bytes = cfbFixture(4)
    cfbWrite(bytes.toSlice(), 8192 + 120, 8, 0x1_0000_0000)
    discard expect File.writeAllBytes(file, bytes.toSlice())
    var doc: Binary.Document
    Swag.require(doc.open(file) and doc.kind == .Cfb and not doc.image.truncated)
    let row = ref doc.report.rows[doc.report.rowAt(8192)]
    Swag.require(row.label == "Workbook" and row.value == "4294967296" and row.offset == 8192)
}

// An incomplete or cyclic directory does not publish an apparently complete listing.
#test
{
    let file = Testing.tempFilePath("scope-cfb-invalid-", ".msi")
    defer discard catch File.delete(file)
    let strings = Binary.texts()
    let offsets = [512_u64 + 12, 2176 + 72, 72, 48]
    let values  = [3_u64, 2, 1, 1000]
    let details = [strings.cfb_InvalidAllocation, strings.cfb_InvalidDirectory, strings.cfb_ExtendedFat, strings.cfb_InvalidAllocation]
    for offset, index in offsets
    {
        var bytes = cfbFixture(3)
        cfbWrite(bytes.toSlice(), offset, 4, values[index])
        discard expect File.writeAllBytes(file, bytes.toSlice())
        var doc: Binary.Document
        Swag.require(doc.open(file) and doc.kind == .Cfb)
        var warned = false
        for row in doc.report.rows
        {
            Swag.require(row.label != strings.cfb_Directory)
            warned = warned or row.label == details[index]
        }

        Swag.require(warned)
    }
}

// The MSI root class makes packed stream names readable and keeps their exact source spelling.
#test
{
    const Cabinet = "\u4573\u41F2\u41B8\u47B7\u4126\u4825"
    const Table   = "\u4840\u3F3F\u4577\u446C\u3B6A\u45E4\u4824"
    let file = Testing.tempFilePath("scope-cfb-msi-names-", ".msi")
    defer discard catch File.delete(file)
    var bytes = cfbFixture(3)
    cfbEntry(bytes.toSlice(), 1024, Cabinet, 2, NoEntry, NoEntry, 5000)
    cfbWrite(bytes.toSlice(), 1024 + 68, 4, 3)
    cfbEntry(bytes.toSlice(), 2432, Table, 2, NoEntry, NoEntry, 42)
    cfbEntry(bytes.toSlice(), 2304, Cabinet, 2, NoEntry, NoEntry, 37)
    discard expect File.writeAllBytes(file, bytes.toSlice())

    scope
    {
        var plain: Binary.Document
        Swag.require(plain.open(file) and plain.kind == .Cfb)
        Swag.require(plain.report.rows[plain.report.rowAt(1024)].label == Cabinet)
        Swag.require(plain.report.rows[plain.report.rowAt(2432)].label == Table)
    }

    cfbWrite(bytes.toSlice(), 2048 + 80, 4, 0x000C1084)
    bytes[2048 + 88] = 0xC0
    bytes[2048 + 95] = 0x46
    discard expect File.writeAllBytes(file, bytes.toSlice())
    var doc: Binary.Document
    Swag.require(doc.open(file) and doc.kind == .Cfb)
    let cabinet  = ref doc.report.rows[doc.report.rowAt(1024)]
    let table    = ref doc.report.rows[doc.report.rowAt(2432)]
    let embedded = ref doc.report.rows[doc.report.rowAt(2304)]
    Swag.require(cabinet.label == "product.cab" and cabinet.storedName == Cabinet and cabinet.value == "5000")
    Swag.require(table.label == "_StringData" and table.storedName == Table)
    Swag.require(Utf8.startsWith(table.detail, Binary.texts().cfb_MsiTable))
    Swag.require(embedded.label == Cabinet and embedded.storedName.isEmpty())
    let copied = doc.report.toText()
    Swag.require(Utf8.contains(copied, Cabinet) and Utf8.contains(copied, Table))
}
