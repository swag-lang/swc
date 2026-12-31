#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Binary

using Core

const SqliteHeaderSize = 100_u64

func isSqliteDatabase(bytes: [..] const u8)->bool
{
    return bytes.count >= 16 and bytes[15] == 0 and cast(string, bytes[until 15]) == "SQLite format 3"
}

private func sqliteJournalFormat(version: u8)->string
{
    switch version
    {
    case 1:  return texts().sqlite_Rollback
    case 2:  return texts().sqlite_Wal
    default: return texts().sqlite_UnknownCode
    }
}

private func sqliteEncoding(encoding: u32)->string
{
    switch encoding
    {
    case 0:  return texts().ui_NotSet
    case 1:  return "UTF-8"
    case 2:  return "UTF-16LE"
    case 3:  return "UTF-16BE"
    default: return texts().sqlite_UnknownCode
    }
}

// Describes the fixed, big-endian header and catalog of the main database file.
func reportSqlite(image: *BinaryImage, report: *Report)
    where ends report.rows
    where ends report.summary
    where ends report.formatName
    where ends any Report.rows
{
    let strings = texts()
    image.bigEndian   = true
    report.formatName = strings.sig_Sqlite
    report.summary    = strings.sig_Sqlite
    report.beginGroup(strings.sqlite_Header, "", "", offset: 0, length: Math.min(SqliteHeaderSize, image.bytes.count), open: true)

    report.field(0, 16, strings.fld_Signature, image.fixedTextAt(0, 16))
    if not image.has(0, SqliteHeaderSize)
    {
        image.truncated = true
        report.endGroup()
        return
    }

    let pageSizeCode = image.u16At(16)
    let pageSize     = pageSizeCode == 1 ? 65_536_u64 : cast(u64, pageSizeCode)
    let validSize    = pageSize >= 512 and (pageSize & (pageSize - 1)) == 0
    let writeVersion = image.u8At(18)
    let readVersion  = image.u8At(19)
    let change       = image.u32At(24)
    let declared     = cast(u64, image.u32At(28))
    let validFor     = image.u32At(92)
    let writer       = cast(u64, image.u32At(96))
    let encoding     = image.u32At(56)

    report.numField(16, 2, strings.sqlite_PageSize, pageSize, validSize ? "" : strings.sqlite_PageSizeInvalid)
    report.numField(18, 1, strings.sqlite_WriteVersion, writeVersion, sqliteJournalFormat(writeVersion))
    report.numField(19, 1, strings.sqlite_ReadVersion, readVersion, sqliteJournalFormat(readVersion))
    let reserved = cast(u64, image.u8At(20))
    report.numField(20, 1, strings.sqlite_ReservedBytes, reserved)
    report.numField(24, 4, strings.sqlite_ChangeCounter, change)

    // SQLite considers the saved count only when it is nonzero and the two counters match.
    var countDetail: string = ""
    if not declared or change != validFor
    {
        countDetail = strings.sqlite_CountStale
    }
    else if validSize and declared > image.fileSize / pageSize
    {
        countDetail = strings.sqlite_MissingPages
    }

    report.numField(28, 4, strings.sqlite_DeclaredPages, declared, countDetail)
    if validSize
    {
        let detail = image.fileSize % pageSize ? strings.sqlite_PartialPage : ""
        report.derived(strings.sqlite_PhysicalPages, Format.toString("%", image.fileSize / pageSize), detail)
    }

    report.numField(32, 4, strings.sqlite_FreelistHead, image.u32At(32))
    report.numField(36, 4, strings.sqlite_FreelistPages, image.u32At(36))
    report.numField(40, 4, strings.sqlite_SchemaVersion, image.u32At(40))
    report.numField(44, 4, strings.sqlite_SchemaFormat, image.u32At(44))
    report.field(56, 4, strings.sqlite_Encoding, sqliteEncoding(encoding))
    report.numField(60, 4, strings.sqlite_UserVersion, image.u32At(60))
    report.hexField(68, 4, strings.sqlite_ApplicationId, image.u32At(68))
    report.numField(92, 4, strings.sqlite_ValidFor, validFor)
    let versionText = Format.toString("%.%.%", writer / 1_000_000, (writer / 1_000) % 1000, writer % 1000)
    report.numField(96, 4, strings.sqlite_LibraryVersion, writer, writer ? versionText.toString() : strings.ui_NotSet)
    if writeVersion == 2 or readVersion == 2
    {
        report.note(strings.sqlite_WalScope)
    }

    report.endGroup()
    if validSize and reserved <= pageSize - 480
    {
        let physical = image.fileSize / pageSize
        let pages    = declared and change == validFor ? Math.min(declared, physical) : physical
        reportSqliteCatalog(image, report, pageSize, pageSize - reserved, pages, encoding)
    }
}
