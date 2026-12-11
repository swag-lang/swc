#global internal
#global namespace Viewers.Archive

using Core, Gui

private func memberCompression(member: *const ZipEntry)->String
{
    if member.isGzip
    {
        return String.from(member.isTar ? texts().ui_GzipContainer : "GZIP")
    }

    let strings = appStrings()
    switch member.method
    {
    case 0:  return String.from(strings.explore_Stored)
    case 8:  return String.from(strings.explore_Deflated)
    default: return Format.toString(texts().ui_ZipMethod, member.method)
    }
}

private func memberByteCount(bytes: u64)->String
{
    let strings = texts()
    return bytes == 1 ? String.from(strings.ui_OneByte) : Format.toString(strings.ui_ByteCount, bytes)
}

// Gives the recorded name to plain text controls for display.
func linkTargetText(target: string)->String
{
    return target.count ? safeMediaText(target) : String.from(texts().ui_EmptyLinkTarget)
}

// Shows the recorded attributes and the byte range proved by successful extraction.
func describeMember(sheet: *InfoSheet, member: *const ZipEntry, range: MemberRange, linkTarget: string = "")
{
    let strings        = appStrings()
    let archiveStrings = texts()
    sheet.addSection(strings.explore_Archive)
    if member.isSymbolicLink
    {
        sheet.addReading(strings.explore_Type, archiveStrings.ui_SymbolicLink, mono: false)
        if range.known
        {
            sheet.addReading(archiveStrings.ui_LinkTarget, linkTargetText(linkTarget))
        }

        sheet.addNote(archiveStrings.ui_LinkCapabilities)
    }

    sheet.addReading(strings.explore_Compression, memberCompression(member), mono: false)

    if not (member.isTar and member.isGzip)
    {
        sheet.addReading(strings.explore_Compressed, memberByteCount(member.compressedSize))
    }

    sheet.addReading(archiveStrings.ui_Unpacked, memberByteCount(member.uncompressedSize))
    if range.known
    {
        sheet.addReading(archiveStrings.ui_SourceRange, Format.toString("[%, %)", range.offset, range.offset + range.length))
    }

    if not member.isTar
    {
        let crc = Format.toString("%{X08}", member.crc32)
        sheet.addReading("CRC-32", Format.toString("% %", crc.toString()[0 until 4], crc.toString()[4 to]))
    }
}
