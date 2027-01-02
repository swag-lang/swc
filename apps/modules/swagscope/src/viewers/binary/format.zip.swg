#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Binary

using Core

private
{
    // Signatures the three records a reader needs are found by.
    const ZipEndSignature          = 0x06054B50_u32
    const ZipZip64LocatorSignature = 0x07064B50_u32

    // How far back the trailing record is looked for. It sits at the very end unless the archive
    // carries a comment, and a comment is bounded by the sixteen bits that measure it.
    const ZipEndSearch = 0xFFFF + 22_u64
}

// Returns whether the file is a ZIP archive, whatever the container built on top of it is called.
//
// A jar, an apk, an epub, a wheel and every current office document are ZIP archives with an
// agreed-upon set of members, so the same reader takes all of them apart.
func isZipArchive(image: *BinaryImage)->bool
{
    image.bigEndian = false
    if image.matches(0, "PK\x03\x04") or
       image.matches(0, "PK\x05\x06") or
       image.matches(0, "PK\x07\x08")
    {
        return true
    }

    return zipEndAt(image) != Swag.U64.Max
}

// Returns the compression a method number names.
func zipMethodName(value: u16)->string
{
    switch value
    {
    case 0:  return "store"
    case 1:  return "shrink"
    case 6:  return "implode"
    case 8:  return "deflate"
    case 9:  return "deflate64"
    case 12: return "bzip2"
    case 14: return "lzma"
    case 20: return "zstd"
    case 93: return "zstd"
    case 95: return "xz"
    case 96: return "jpeg"
    case 97: return "wavpack"
    case 98: return "ppmd"
    case 99: return "aes"
    }

    return "?"
}

// Adds the index a ZIP archive keeps of itself, and every entry that index names.
//
// Nothing is decompressed: the central directory is the whole of what an archive says it holds, and
// reading it is what tells a reader whether opening the archive is worth it at all.
func reportZipArchive(image: *BinaryImage, report: *Report)
    where ends report.rows
    where ends report.formatName
    where ends report.summary
{
    image.bigEndian = false

    let texts = texts()
    var endAt = zipEndAt(image)
    if endAt == Swag.U64.Max
    {
        report.note(texts.zip_NoDirectory)
        report.formatName = "ZIP"
        report.summary    = texts.zip_NoDirectory
        return
    }

    var directory: Compress.Zip.Directory
    let located = zipDirectory(image, ref directory)
    if located
    {
        endAt = directory.commentOffset - 22
    }
    else
    {
        directory.count  = cast(u64, image.u16At(endAt + 10))
        directory.size   = cast(u64, image.u32At(endAt + 12))
        directory.offset = cast(u64, image.u32At(endAt + 16))
        directory.end    = endAt
    }

    let commentLen = cast(u64, image.u16At(endAt + 20))
    report.beginGroup(texts.zip_End, "PK\x05\x06", "", offset: endAt, length: 22 + commentLen, open: true)
    report.numField(endAt + 4, 2, "DiskNumber", cast(u64, image.u16At(endAt + 4)))

    // When the archive outgrew the fields of this record, they are placeholders: the values are
    // those of the ZIP64 record it was located with.
    let wide = directory.end < endAt
    if wide
    {
        report.numField(directory.end + 32, 8, "TotalEntries", directory.count)
        report.sizeField(directory.end + 40, 8, "DirectorySize", directory.size)
        report.hexField(directory.end + 48, 8, "DirectoryOffset", directory.offset - directory.prefix)
    }
    else
    {
        report.numField(endAt + 10, 2, "TotalEntries", directory.count)
        report.sizeField(endAt + 12, 4, "DirectorySize", directory.size)
        report.hexField(endAt + 16, 4, "DirectoryOffset", directory.offset - directory.prefix)
    }

    if commentLen
    {
        let comment = image.fixedTextAt(endAt + 22, Math.min(commentLen, 512_u64))
        report.field(endAt + 22, commentLen, texts.zip_Comment, comment)
    }

    // A Zip64 locator sits immediately in front of the record.
    if endAt >= 20 and image.u32At(endAt - 20) == ZipZip64LocatorSignature
    {
        report.hexField(endAt - 20 + 8, 8, texts.zip_Zip64, image.u64At(endAt - 20 + 8))
    }

    if not located
    {
        report.note(texts.zip_BadEnd)
    }

    report.endGroup()

    reportZipEntries(image, report, ref directory)
}

// Locates the directory through the end records, ZIP64 ones included, and returns false when they
// do not agree with the loaded bytes.
private func zipDirectory(image: *BinaryImage, directory: *Compress.Zip.Directory)->bool
{
    let count = image.bytes.count
    let tail  = image.bytes[count - Math.min(count, Compress.Zip.EndSearch) until count]
    let read  = Compress.Zip.memoryReadAt(image.bytes)
    deref directory = catch Compress.Zip.findDirectory(tail, count, read)
    {
        return false
    }

    return true
}

// Reports the central directory entries and summarizes the archive with its overall compression
// ratio. Stops at the first record that cannot be read, so a damaged directory shows its valid
// prefix.
private func reportZipEntries(image: *BinaryImage, report: *Report, directory: *const Compress.Zip.Directory)
{
    let texts  = texts()
    let at     = directory.offset
    let total  = countText(directory.count, texts.word_Entry, texts.word_Entries)
    let loaded = at < image.bytes.count ? Math.min(directory.size, image.bytes.count - at) : 0

    report.beginGroup(texts.zip_Directory, total, texts.zip_DirectoryDesc, offset: at, length: loaded, open: true)

    var scan     = 0_u64
    var shown    = 0_u64
    var packed   = 0_u64
    var unpacked = 0_u64

    while scan < loaded and shown < ListLimit and shown < directory.count
    {
        var entry: ZipRecord
        if not zipEntry(image, scan, loaded, directory, ref entry)
        {
            break
        }

        reportZipEntry(image, report, at + scan, ref entry, directory.prefix)
        packed   = zipSum(packed, entry.compressedSize)
        unpacked = zipSum(unpacked, entry.uncompressedSize)
        shown += 1
        scan  += entry.length
    }

    report.listCut(shown, directory.count)
    report.endGroup()

    report.formatName = "ZIP"
    if unpacked
    {
        let ratio = Format.toString(texts.zip_Ratio, zipPercent(packed, unpacked))
        report.summary = Format.toString("ZIP · % · %", total, ratio)
        return
    }

    report.summary = Format.toString("ZIP · %", total)
}

// What the report needs of one directory record, without the views Core lends into the archive.
private struct ZipRecord
{
    length:             u64      // Bytes of the record.
    nameLength:         u64
    folder:             bool     // The name ends in a separator.
    compressedSize:     u64
    uncompressedSize:   u64
    localOffset:        u64
    crc32:              u32
    externalAttributes: u32
    flags:              u16
    method:             u16
    dosTime:            u16
    dosDate:            u16
}

// Reads the record at `scan` of the `loaded` bytes of the directory, and returns false when it is
// damaged.
private func zipEntry(image: *BinaryImage, scan, loaded: u64, directory: *const Compress.Zip.Directory, result: *ZipRecord)->bool
{
    let data   = image.bytes[directory.offset until directory.offset + loaded]
    let record = catch Compress.Zip.readEntry(data, scan, directory.offset, directory.prefix)
    {
        return false
    }

    let name = record.entry.name
    result.length             = record.length
    result.nameLength         = name.count
    result.folder             = name.count and (name[name.count - 1] == '/'_u8 or name[name.count - 1] == '\\'_u8)
    result.compressedSize     = record.entry.compressedSize
    result.uncompressedSize   = record.entry.uncompressedSize
    result.localOffset        = record.entry.localOffset
    result.crc32              = record.entry.crc32
    result.externalAttributes = record.entry.externalAttributes
    result.flags              = record.entry.flags
    result.method             = record.entry.method
    result.dosTime            = record.entry.dosTime
    result.dosDate            = record.entry.dosDate
    return true
}

// Adds one entry of the directory, whose record starts at `at`.
private func reportZipEntry(image: *BinaryImage, report: *Report, at: u64, entry: *const ZipRecord, prefix: u64)
{
    let texts   = texts()
    let nameLen = entry.nameLength
    let name    = image.fixedTextAt(at + 46, Math.min(nameLen, 512_u64))
    let stamp   = zipTimeText(entry.dosDate, entry.dosTime)
    let stored  = displaySize(entry.compressedSize)
    let method  = entry.method
    let localAt = entry.localOffset

    // A name that ends in a separator is a folder the archive recorded rather than a payload,
    // and it has no bytes anywhere to point at.
    let folder      = entry.folder
    let inside      = not folder and localAt < image.fileSize
    let groupValue  = folder ? texts.zip_Folder : stored
    let groupOffset = inside ? localAt : Swag.U64.Max
    let groupLength = inside ? Math.min(entry.compressedSize, image.fileSize) + 30 + nameLen : 0
    report.beginGroup(name, groupValue, zipMethodName(method), offset: groupOffset, length: groupLength)

    report.field(at + 12, 4, texts.fld_Modified, stamp)
    report.numField(at + 10, 2, texts.zip_Method, cast(u64, method), zipMethodName(method))
    report.hexField(at + 16, 4, "CRC-32", cast(u64, entry.crc32))

    // A saturated field is read from the ZIP64 extra data, which lists the saturated ones in order.
    var wideAt       = zipWideAt(image, at + 46 + nameLen, cast(u64, image.u16At(at + 30)))
    let widePlain    = image.u32At(at + 24) == Swag.U32.Max
    let widePacked   = image.u32At(at + 20) == Swag.U32.Max
    let wideLocal    = image.u32At(at + 42) == Swag.U32.Max
    var plainAt      = at + 24
    var packedAt     = at + 20
    var localFieldAt = at + 42
    if widePlain
    {
        plainAt = wideAt
        wideAt += 8
    }

    if widePacked
    {
        packedAt = wideAt
        wideAt += 8
    }

    if wideLocal
    {
        localFieldAt = wideAt
    }

    report.sizeField(packedAt, widePacked ? 8 : 4, "CompressedSize", entry.compressedSize)
    report.sizeField(plainAt, widePlain ? 8 : 4, "UncompressedSize", entry.uncompressedSize)
    report.hexField(localFieldAt, wideLocal ? 8 : 4, "LocalHeaderOffset", localAt - prefix)
    report.hexField(at + 8, 2, "Flags", cast(u64, entry.flags), entry.flags & 1 ? texts.zip_Encrypted : "")
    report.hexField(at + 38, 4, "ExternalAttributes", cast(u64, entry.externalAttributes))

    if entry.uncompressedSize and not folder
    {
        let ratio = Format.toString(texts.zip_Ratio, zipPercent(entry.compressedSize, entry.uncompressedSize))
        report.derived(texts.zip_Ratio, ratio)
    }

    report.endGroup()
}

// Returns where the values of the ZIP64 extra field start, inside the `length` bytes of extra data
// at `at`.
private func zipWideAt(image: *BinaryImage, at, length: u64)->u64
{
    var scan = at
    while scan + 4 <= at + length
    {
        if image.u16At(scan) == 1
        {
            return scan + 4
        }

        scan += 4 + cast(u64, image.u16At(scan + 2))
    }

    return Swag.U64.Max - 24
}

// The sizes come from the archive, so the totals saturate rather than wrap.
private func zipSum(left, right: u64)->u64 => right > Swag.U64.Max - left ? Swag.U64.Max : left + right

// Returns `part` as a percentage of `whole`, which is not zero, without overflowing.
private func zipPercent(part, whole: u64)->u64 =>
    part <= Swag.U64.Max / 100 ? part * 100 / whole : part / Math.max(whole / 100, 1_u64)

// Returns where the trailing record starts, searching backwards from the end of what was loaded.
private func zipEndAt(image: *BinaryImage)->u64
{
    if image.bytes.count < 22
    {
        return Swag.U64.Max
    }

    let last  = image.bytes.count - 22
    let limit = last > ZipEndSearch ? last - ZipEndSearch : 0
    for scan in rangeTo(limit, last).reversed() where image.u32At(scan) == ZipEndSignature
    {
        return scan
    }

    return Swag.U64.Max
}

// Returns the calendar time the two packed DOS words name, unless they name none.
private func zipTimeText(date, time: u16)->String
{
    if not date
    {
        return NoValue
    }

    let stamp = Compress.Zip.dosDateTime(time, date)
    if not stamp.isValid()
    {
        return texts().ui_NotDate
    }

    return Format.toString("%-%{02}-%{02} %{02}:%{02}:%{02}", stamp.year, stamp.month, stamp.day, stamp.hour, stamp.minute, stamp.second)
}
