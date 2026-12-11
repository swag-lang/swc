#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func sqliteHeader(length: u64)->Array!{u8}
{
    var result: #returntype
    result.resize(length)
    result.fill(0)
    let magic = "SQLite format 3"
    for byte, index in cast([..] const u8, magic)
    {
        result[index] = byte
    }

    // The smallest fixtures carry a complete signature and either a header or its short prefix.
    result[16] = 0x10
    result[18] = 1
    result[19] = 1
    return result
}

// A SQLite file offered by signature uses the Binary report and locates the original fields.
#test
{
    let path = Testing.tempFilePath("scope-sqlite-header-", "")
    defer discard catch File.delete(path)
    var bytes = sqliteHeader(2 * 4096)
    bytes[27] = 38
    bytes[31] = 2
    bytes[43] = 102
    bytes[47] = 4
    bytes[59] = 1
    bytes[63] = 7
    bytes[68] = 0x47
    bytes[69] = 0x50
    bytes[70] = 0x4B
    bytes[71] = 0x47
    bytes[95] = 38
    bytes[97] = 0x2E
    bytes[98] = 0x7A
    bytes[99] = 0x71
    discard expect File.writeAllBytes(path, bytes.toSlice())

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    defer host.shutdown()
    Swag.require(window.currentView is Binary.Panel and window.choices[window.activeChoiceIndex].source == .Content)
    let view = assume cast(*Binary.Panel, window.currentView)
    let doc  = ref view.doc
    Swag.require(doc.kind == .Sqlite and doc.image.bigEndian and not doc.image.truncated)
    let pageSize = ref doc.report.rows[doc.report.rowAt(16)]
    Swag.require(pageSize.value == "4096" and pageSize.offset == 16 and pageSize.length == 2)
    let declared = ref doc.report.rows[doc.report.rowAt(28)]
    Swag.require(declared.value == "2" and declared.detail.isEmpty())
    let encoding = ref doc.report.rows[doc.report.rowAt(56)]
    Swag.require(encoding.value == "UTF-8" and encoding.length == 4)
    let application = ref doc.report.rows[doc.report.rowAt(68)]
    Swag.require(application.value == "0x47504B47" and application.length == 4)
    let writer = ref doc.report.rows[doc.report.rowAt(96)]
    Swag.require(writer.value == "3046001" and writer.detail == "3.46.1")
    var foundPages = false
    for row in doc.report.rows where row.label == Binary.texts().sqlite_PhysicalPages
    {
        Swag.require(row.value == "2" and row.offset == Swag.U64.Max)
        foundPages = true
    }

    Swag.require(foundPages)
}

// A 64 KiB encoding, stale counters and a partial final page keep physical and declared counts apart.
#test
{
    let path = Testing.tempFilePath("scope-sqlite-wal-", ".db")
    defer discard catch File.delete(path)
    var bytes = sqliteHeader(65_537)
    bytes[16] = 0
    bytes[17] = 1
    bytes[18] = 2
    bytes[19] = 2
    bytes[27] = 10
    bytes[31] = 3
    bytes[59] = 3
    bytes[95] = 9
    discard expect File.writeAllBytes(path, bytes.toSlice())

    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.kind == .Sqlite and not doc.image.truncated)
    let strings = Binary.texts()
    Swag.require(doc.report.rows[doc.report.rowAt(16)].value == "65536")
    let declared = ref doc.report.rows[doc.report.rowAt(28)]
    Swag.require(declared.value == "3" and declared.detail == strings.sqlite_CountStale)
    Swag.require(doc.report.rows[doc.report.rowAt(56)].value == "UTF-16BE")
    let report = doc.report.toText()
    Swag.require(Utf8.contains(report, strings.sqlite_WalScope) and Utf8.contains(report, strings.sqlite_PartialPage))

    bytes[95] = 10
    let missingPath = Testing.tempFilePath("scope-sqlite-missing-pages-", ".db")
    defer discard catch File.delete(missingPath)
    discard expect File.writeAllBytes(missingPath, bytes.toSlice())
    Swag.require(doc.open(missingPath))
    Swag.require(doc.report.rows[doc.report.rowAt(28)].detail == strings.sqlite_MissingPages)
}

// A partial header remains recognizable, but a wrong terminator cannot claim the SQLite reader.
#test
{
    let path = Testing.tempFilePath("scope-sqlite-short-", ".sqlite")
    defer discard catch File.delete(path)
    var bytes = sqliteHeader(20)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.kind == .Sqlite and doc.image.truncated)
    let report = doc.report.toText()
    Swag.require(Utf8.contains(report, Binary.texts().rep_Truncated))
    Swag.require(not Utf8.contains(report, Binary.texts().sqlite_PageSize))

    bytes[15] = 1
    Swag.require(not Binary.isSqliteDatabase(bytes.toSlice()))
}
