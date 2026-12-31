#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Archive

using Core, Gui, Swagscope.Viewers.Binary

// A compressed TAR stores one stream; the listed lengths are decoded TAR member bytes.
func memberHasPackedSize(member: *const ZipEntry)->bool => not member.isCompressedTar() and
                                                           member.container != .SevenZip and
                                                           member.container != .Cab and
                                                           member.container != .Document

func memberCompression(member: *const ZipEntry, compact = false)->String
{
    if member.isGzip
    {
        return String.from(member.isTar and not compact ? texts().ui_GzipContainer : "GZIP")
    }

    if member.isZstdTar
    {
        if member.codec == 1
        {
            return String.from(compact ? "BZIP2" : texts().ui_Bzip2Container)
        }

        if member.codec == 2
        {
            return String.from(compact ? "XZ" : texts().ui_XzContainer)
        }

        return String.from(compact ? "ZSTD" : texts().ui_ZstdContainer)
    }

    if member.container == .Document
    {
        return {}
    }

    if member.container != .None
    {
        return foreignCompression(member, compact)
    }

    let strings = appStrings()
    switch member.method
    {
    case 0:  return String.from(compact ? texts().ui_StoredShort : strings.explore_Stored)
    case 8:  return String.from(strings.explore_Deflated)
    default: return Format.toString(texts().ui_ZipMethod, member.method)
    }
}

// Orders two members by one of the columns only an archive has. What a member does not record,
// and a folder the archive does not record, come before every known value.
func compareMembers(a, b: maybe *const ZipEntry, column: ExplorerColumn)->s32
{
    if not a or not b
    {
        return a ? 1 : (b ? -1 : 0)
    }

    switch column
    {
    case .Packed:
        let known      = not a.isDirectory and memberHasPackedSize(a)
        let otherKnown = not b.isDirectory and memberHasPackedSize(b)
        if not known or not otherKnown
        {
            return known ? 1 : (otherKnown ? -1 : 0)
        }

        return a.compressedSize == b.compressedSize ? 0 : (a.compressedSize < b.compressedSize ? -1 : 1)

    case .Method:

        // Most members share one method. Only different ones need their names.
        if a.method == b.method and
           a.codec == b.codec and
           a.container == b.container and
           a.isGzip == b.isGzip and
           a.isZstdTar == b.isZstdTar
        {
            return 0
        }

        return Text.compareNames(memberCompression(a, compact: true), memberCompression(b, compact: true))

    case .Permissions:
        if not a.unixModeKnown or not b.unixModeKnown
        {
            return a.unixModeKnown ? 1 : (b.unixModeKnown ? -1 : 0)
        }

        return a.unixMode == b.unixMode ? 0 : (a.unixMode < b.unixMode ? -1 : 1)

    default:
        return 0
    }
}

// Formats exactly the recorded mode. A missing mode has no permission string.
func memberPermissions(member: *const ZipEntry)->String
{
    var result: #returntype
    if not member.unixModeKnown
    {
        return result
    }

    let mode = member.unixMode
    switch member.linkKind
    {
    case .Symbolic:
        result += 'l'

    case .Hard:
        result += 'h'

    default:
        switch mode & 0xF000_u16
        {
        case 0x1000: result += 'p'
        case 0x2000: result += 'c'
        case 0x6000: result += 'b'
        case 0xC000: result += 's'
        default:     result += member.isDirectory ? 'd' : '-'
        }
    }

    const Rights = "rwxrwxrwx"
    for index in Rights.count
    {
        let allowed = (mode & (0x0100_u16 >> index)) != 0
        var letter  = allowed ? Rights[index] : '-'_u8
        switch index
        {
        case 2 where mode & 0x0800_u16: letter = allowed ? 's'_u8 : 'S'_u8
        case 5 where mode & 0x0400_u16: letter = allowed ? 's'_u8 : 'S'_u8
        case 8 where mode & 0x0200_u16: letter = allowed ? 't'_u8 : 'T'_u8
        }

        result += letter
    }

    return result
}

private func memberByteCount(bytes: u64)->String
{
    let strings = texts()
    return bytes == 1 ? String.from(strings.ui_OneByte) : Format.toString(strings.ui_ByteCount, bytes)
}

func linkKindText(kind: LinkKind)->string => kind == .Hard ? texts().ui_HardLink : texts().ui_SymbolicLink

// Gives the recorded name to plain text controls for display.
func linkTargetText(target: string)->String
{
    return target.count ? safeMediaText(target) : String.from(texts().ui_EmptyLinkTarget)
}

// Shows the recorded attributes and the byte range proved by successful extraction.
func describeMember(sheet: *InfoSheet, member: *const ZipEntry, range: MemberRange, linkTarget: string = "", debianVersion: string = "")
    where ends sheet
{
    let strings        = appStrings()
    let archiveStrings = texts()
    sheet.addSection(strings.explore_Archive)
    if member.isLink()
    {
        sheet.addReading(strings.explore_Type, linkKindText(member.linkKind), mono: false)
        if member.isTar or range.known
        {
            let target = member.isTar ? member.tarLinkTarget.toString() : linkTarget
            sheet.addReading(archiveStrings.ui_LinkTarget, linkTargetText(target))
        }

        sheet.addNote(archiveStrings.ui_LinkCapabilities)
    }

    if member.container == .Document
    {
        // A file or a scene records no packing and no permissions for what it holds.
        sheet.addReading(strings.explore_Size, member.converted ? String.from(archiveStrings.ui_NotRecorded) : memberByteCount(member.uncompressedSize))
        if member.converted
        {
            sheet.addNote(archiveStrings.ui_ConvertedObject)
        }
    }
    else
    {
        sheet.addReading(strings.explore_Compression, memberCompression(member))
        let packed = memberHasPackedSize(member) ? memberByteCount(member.compressedSize) : String.from(archiveStrings.ui_NotRecorded)
        sheet.addReading(strings.explore_Compressed, packed)
        sheet.addReading(archiveStrings.ui_Unpacked, memberByteCount(member.uncompressedSize))
        let permissions = memberPermissions(member)
        sheet.addReading(archiveStrings.ui_Permissions, permissions.count ? permissions.toString() : archiveStrings.ui_NotRecorded, mono: permissions.count != 0)
    }

    if member.isDebian
    {
        let end = member.dataOffset + member.uncompressedSize
        sheet.addReading(archiveStrings.ui_DebianVersion, debianVersion)
        sheet.addReading(archiveStrings.ui_SourceRange, Format.toString("[%, %)", member.dataOffset, end), mono: true)
        sheet.addNote(archiveStrings.ui_DebianReadOnly)
        if member.path != "debian-binary"
        {
            sheet.addNote(Utf8.endsWith(member.path, ".tar.xz") ? archiveStrings.ui_DebianXz : archiveStrings.ui_DebianNested)
        }
    }
    else if range.known
    {
        sheet.addReading(archiveStrings.ui_SourceRange, Format.toString("[%, %)", range.offset, range.offset + range.length), mono: true)
    }

    if not member.isTar and not member.isDebian and member.container != .Document
    {
        if member.gzipMembers > 1
        {
            sheet.addReading("CRC-32", archiveStrings.ui_NotRecorded)
        }
        else
        {
            let crc = Format.toString("%{X08}", member.crc32)
            sheet.addReading("CRC-32", Format.toString("% %", crc.toString()[0 until 4], crc.toString()[4 to]), mono: true)
        }
    }
}
