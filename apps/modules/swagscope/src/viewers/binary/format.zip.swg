#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Binary

using Core

private
{
    // Signatures the three records a reader needs are found by.
    const ZipEndSignature          = 0x06054B50_u32
    const ZipEntrySignature        = 0x02014B50_u32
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
    let endAt = zipEndAt(image)
    if endAt == Swag.U64.Max
    {
        report.note(texts.zip_NoDirectory)
        report.formatName = "ZIP"
        report.summary    = texts.zip_NoDirectory
        return
    }

    let declared   = cast(u64, image.u16At(endAt + 10))
    let size       = cast(u64, image.u32At(endAt + 12))
    let at         = cast(u64, image.u32At(endAt + 16))
    let commentLen = cast(u64, image.u16At(endAt + 20))

    report.beginGroup(texts.zip_End, "PK\x05\x06", "", offset: endAt, length: 22 + commentLen, open: true)
    report.numField(endAt + 4, 2, "DiskNumber", cast(u64, image.u16At(endAt + 4)))
    report.numField(endAt + 10, 2, "TotalEntries", declared)
    report.sizeField(endAt + 12, 4, "DirectorySize", size)
    report.hexField(endAt + 16, 4, "DirectoryOffset", at)

    if commentLen
    {
        let comment = image.fixedTextAt(endAt + 22, Math.min(commentLen, 512_u64))
        report.field(endAt + 22, commentLen, texts.zip_Comment, comment)
    }

    // A Zip64 locator sits immediately in front of the record when the archive outgrew the fields
    // above, so the numbers they carry are placeholders rather than the truth.
    if endAt >= 20 and image.u32At(endAt - 20) == ZipZip64LocatorSignature
    {
        report.hexField(endAt - 20 + 8, 8, texts.zip_Zip64, image.u64At(endAt - 20 + 8))
    }

    report.endGroup()

    reportZipEntries(image, report, at, size, declared)
}

// Reports the central directory entries and summarizes the archive with its overall compression
// ratio. Stops at the first record without the entry signature, so a damaged directory shows its
// valid prefix.
private func reportZipEntries(image: *BinaryImage, report: *Report, at, size, declared: u64)
{
    let texts = texts()
    let end   = at + size
    let total = countText(declared, texts.word_Entry, texts.word_Entries)

    report.beginGroup(texts.zip_Directory, total, texts.zip_DirectoryDesc, offset: at, length: size, open: true)

    var scan     = at
    var shown    = 0_u64
    var packed   = 0_u64
    var unpacked = 0_u64

    while scan + 46 <= end and shown < ListLimit
    {
        if image.u32At(scan) != ZipEntrySignature
        {
            break
        }

        let flags      = image.u16At(scan + 8)
        let method     = image.u16At(scan + 10)
        let crc        = image.u32At(scan + 16)
        let compressed = cast(u64, image.u32At(scan + 20))
        let plain      = cast(u64, image.u32At(scan + 24))
        let nameLen    = cast(u64, image.u16At(scan + 28))
        let extraLen   = cast(u64, image.u16At(scan + 30))
        let commentLen = cast(u64, image.u16At(scan + 32))
        let localAt    = cast(u64, image.u32At(scan + 42))
        let name       = image.fixedTextAt(scan + 46, Math.min(nameLen, 512_u64))
        let stamp      = zipTimeText(image.u16At(scan + 14), image.u16At(scan + 12))
        let stored     = displaySize(compressed)

        packed   += compressed
        unpacked += plain

        // A name that ends in a separator is a folder the archive recorded rather than a payload,
        // and it has no bytes anywhere to point at.
        let folder      = nameLen and (name.toString()[nameLen - 1] == '/'_u8 or name.toString()[nameLen - 1] == '\\'_u8)
        let groupValue  = folder ? texts.zip_Folder : stored
        let groupOffset = folder ? Swag.U64.Max : localAt
        let groupLength = folder ? 0 : compressed + 30 + nameLen
        report.beginGroup(name, groupValue, zipMethodName(method), offset: groupOffset, length: groupLength)

        report.field(scan + 12, 4, texts.fld_Modified, stamp)
        report.numField(scan + 10, 2, texts.zip_Method, cast(u64, method), zipMethodName(method))
        report.hexField(scan + 16, 4, "CRC-32", cast(u64, crc))
        report.sizeField(scan + 20, 4, "CompressedSize", compressed)
        report.sizeField(scan + 24, 4, "UncompressedSize", plain)
        report.hexField(scan + 42, 4, "LocalHeaderOffset", localAt)
        report.hexField(scan + 8, 2, "Flags", cast(u64, flags), flags & 1 ? texts.zip_Encrypted : "")
        report.hexField(scan + 38, 4, "ExternalAttributes", cast(u64, image.u32At(scan + 38)))

        if plain and not folder
        {
            let ratio = Format.toString(texts.zip_Ratio, compressed * 100 / plain)
            report.derived(texts.zip_Ratio, ratio)
        }

        report.endGroup()
        shown += 1
        scan  += 46 + nameLen + extraLen + commentLen
    }

    report.listCut(shown, declared)
    report.endGroup()

    report.formatName = "ZIP"
    if unpacked
    {
        let ratio = Format.toString(texts.zip_Ratio, packed * 100 / unpacked)
        report.summary = Format.toString("ZIP · % · %", total, ratio)
        return
    }

    report.summary = Format.toString("ZIP · %", total)
}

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

// Returns the calendar time the two packed DOS words name.
private func zipTimeText(date, time: u16)->String
{
    if not date
    {
        return NoValue
    }

    return Format.toString("%-%{02}-%{02} %{02}:%{02}:%{02}", 1980 + (date >> 9), (date >> 5) & 0xF, date & 0x1F, time >> 11, (time >> 5) & 0x3F, (time & 0x1F) * 2)
}
