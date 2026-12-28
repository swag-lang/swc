#global internal
#global namespace Viewers.Shortcut

using Core

// The parts of a Windows shell link this reader follows, as MS-SHLLINK lays them out: a fixed
// header, the list of shell items leading to the target, where the target was last found, five
// counted strings, and a chain of extra blocks.
private const LinkHeaderSize = 0x4C_u64

private const PathUnits      = 32 * 1024_u64
private const ShellItemLimit = 256_u64
private const BlockLimit     = 64_u64

// The longest text of an environment block, as ANSI bytes and as UTF-16 code units.
private const EnvironmentLength = 260_u64

private enum LinkFlags: u32
{
    TargetIdList  = 0x00000001     // A list of shell items follows the header.
    LinkInfo      = 0x00000002     // The volume or share the target was found on is recorded.
    Name          = 0x00000004     // The string table holds a description.
    RelativePath  = 0x00000008     // The string table holds a path relative to the shortcut.
    WorkingFolder = 0x00000010     // The string table holds the folder the target starts in.
    Arguments     = 0x00000020     // The string table holds arguments.
    IconLocation  = 0x00000040     // The string table holds the file of the icon.
    Unicode       = 0x00000080     // The string table is written in UTF-16.
    ForceNoInfo   = 0x00000100     // The recorded location is to be ignored.
    RunAsUser     = 0x00002000     // The target asks for administrator rights.
}

private enum BlockSignature: u32
{
    Environment     = 0xA0000001     // The target, spelled with environment variables.
    Tracker         = 0xA0000003     // The computer the target was last seen on.
    IconEnvironment = 0xA0000007     // The icon file, spelled with environment variables.
}

// Reports whether a file begins with the header and the class identifier every shell link has.
func isShellLink(head: [..] const u8)->bool
{
    const Signature: [20] u8 = [0x4C, 0, 0, 0, 0x01, 0x14, 0x02, 0, 0, 0, 0, 0, 0xC0, 0, 0, 0, 0, 0, 0, 0x46]
    return head.count >= Signature.count and Slice.equals(head[until Signature.count], Signature)
}

private struct ShellLinkReader
{
    image:    *Binary.BinaryImage
    document: *Document
    offset:   u64
    flags:    u32
}

private impl ShellLinkReader
{
    mtd const has(flag: LinkFlags)->bool => (.flags & cast(u32, flag)) != 0

    // Returns the ANSI text at `offset`, up to its terminator or `limit` bytes. A link does not say
    // which code page it was written in, so Western European is assumed.
    mtd ansiAt(offset, limit: u64)->String
    {
        let bytes = .image.bytes
        if offset >= bytes.count
        {
            .image.truncated = true
            return {}
        }

        let last = offset + Math.min(limit, bytes.count - offset)
        var end  = offset
        while end < last and bytes[end]
        {
            end += 1
        }

        return Text.decode(bytes[offset until end], .Windows1252)
    }

    mtd readHeader()
    {
        .flags = .image.u32At(0x14)
        with .document
        {
            .hasTargetRecord = true
            .attributes      = me.image.u32At(0x18)
            .created         = me.image.u64At(0x1C)
            .accessed        = me.image.u64At(0x24)
            .modified        = me.image.u64At(0x2C)
            .targetSize      = me.image.u32At(0x34)
            .iconIndex       = cast #bit(s32, me.image.u32At(0x38))
            .showCommand     = me.image.u32At(0x3C)
            .hotKey          = me.image.u16At(0x40)
            .administrator   = me.has(.RunAsUser)
        }

        .offset = LinkHeaderSize
    }

    // Rebuilds a file path from the shell items, or keeps the root the target hangs from when it is
    // not a file: a settings page, the recycle bin, or a packaged application.
    mtd readTargetIdList()
    {
        let end = .offset + 2 + .image.u16At(.offset)
        var at  = .offset + 2
        .offset = end
        for _ in ShellItemLimit
        {
            let size = cast(u64, .image.u16At(at))
            if size < 3 or at + size > end or not .image.has(at, size)
            {
                return
            }

            let kind = .image.u8At(at + 2)
            if kind == 0x1F and size >= 20
            {
                .document.root = .image.guidTextAt(at + 4)
            }
            else if (kind & 0x70) == 0x20 and kind != 0x2E
            {
                .document.itemPath = .ansiAt(at + 3, size - 3)
            }
            else if (kind & 0x70) == 0x30
            {
                let name = .fileItemName(at, size)
                if not .document.itemPath.isEmpty() and not Utf8.endsWith(.document.itemPath, "\\")
                {
                    .document.itemPath += '\\'_u8
                }

                .document.itemPath += name
            }

            at += size
        }
    }

    // Returns the name of a file item: the long one of its extension block when it has one, and the
    // 8.3 name of the item itself otherwise.
    mtd fileItemName(at, size: u64)->String
    {
        const ExtensionSignature = 0xBEEF0004_u32

        let block = cast(u64, .image.u16At(at + size - 2))
        if block >= 14 and block + 20 <= size and .image.u32At(at + block + 4) == ExtensionSignature
        {
            let version = .image.u16At(at + block + 2)
            var name    = block + 20
            if version >= 7
            {
                name += 18
            }

            if version >= 8
            {
                name += 4
            }

            if version >= 9
            {
                name += 4
            }

            if version >= 3 and name < size
            {
                let long = .image.wideTextAt(at + name, (size - name) / 2)
                if not long.isEmpty()
                {
                    return long
                }
            }
        }

        if size <= 14
        {
            return {}
        }

        let wide = (.image.u8At(at + 2) & 4) != 0
        return wide ? .image.wideTextAt(at + 14, (size - 14) / 2) : .ansiAt(at + 14, size - 14)
    }

    mtd readLinkInfo()
    {
        const VolumeAndPath = 1_u32
        const NetworkShare  = 2_u32

        let start = .offset
        let size  = cast(u64, .image.u32At(start))
        .offset += size
        if size < 0x1C or not .image.has(start, size)
        {
            .image.truncated = true
            return
        }

        // A header long enough to name them also holds UTF-16 spellings of the two path parts.
        let wide  = .image.u32At(start + 4) >= 0x24
        let kinds = .image.u32At(start + 8)
        var path: String
        if kinds & VolumeAndPath
        {
            .readVolume(start, size, .image.u32At(start + 0x0C))
            path = .infoText(start, size, .image.u32At(start + 0x10), wide ? .image.u32At(start + 0x1C) : 0)
        }
        else if kinds & NetworkShare
        {
            path = .readShare(start, size, .image.u32At(start + 0x14))
            .document.shareName = path
        }

        let suffix = .infoText(start, size, .image.u32At(start + 0x18), wide ? .image.u32At(start + 0x20) : 0)
        if not suffix.isEmpty()
        {
            if not path.isEmpty() and not Utf8.endsWith(path, "\\")
            {
                path += '\\'_u8
            }

            path += suffix
        }

        if not .has(.ForceNoInfo)
        {
            .document.target = path
        }
    }

    // Returns the text at `ansi` inside a structure, or its UTF-16 spelling at `wide` when there is one.
    mtd infoText(start, size: u64, ansi, wide: u32)->String
    {
        if wide and wide < size
        {
            return .image.wideTextAt(start + wide, (size - wide) / 2)
        }

        return ansi and ansi < size ? .ansiAt(start + ansi, size - ansi) : String{}
    }

    mtd readVolume(start, size: u64, relative: u32)
    {
        if not relative or relative + 0x10 > size
        {
            return
        }

        let volume = start + relative
        let length = Math.min(cast(u64, .image.u32At(volume)), size - relative)
        let label  = .image.u32At(volume + 0x0C)
        .document.driveType    = .image.u32At(volume + 4)
        .document.volumeSerial = .image.u32At(volume + 8)
        .document.volumeLabel  = .infoText(volume, length, label, label == 0x14 ? .image.u32At(volume + 0x10) : 0)
    }

    mtd readShare(start, size: u64, relative: u32)->String
    {
        if not relative or relative + 0x14 > size
        {
            return {}
        }

        let share  = start + relative
        let length = Math.min(cast(u64, .image.u32At(share)), size - relative)
        let name   = .image.u32At(share + 8)
        return .infoText(share, length, name, name > 0x14 ? .image.u32At(share + 0x14) : 0)
    }

    // Reads one counted string when the header announced it.
    mtd readString(flag: LinkFlags)->String
    {
        if not .has(flag)
        {
            return {}
        }

        let units = cast(u64, .image.u16At(.offset))
        let wide  = .has(.Unicode)
        let start = .offset + 2
        let bytes = wide ? units * 2 : units
        .offset = start + bytes
        if not .image.has(start, bytes)
        {
            .image.truncated = true
        }

        return wide ? .image.wideTextAt(start, units) : .ansiAt(start, units)
    }

    mtd readBlocks()
    {
        for _ in BlockLimit
        {
            let start = .offset
            let size  = cast(u64, .image.u32At(start))
            if size < 8
            {
                .offset += 4
                return
            }

            if not .image.has(start, size)
            {
                .image.truncated = true
                .offset = .image.bytes.count
                return
            }

            .offset += size
            switch .image.u32At(start + 4)
            {
            case cast(u32, BlockSignature.Environment):
                .document.environmentTarget = .environmentText(start, size)

            case cast(u32, BlockSignature.IconEnvironment):
                let icon = .environmentText(start, size)
                if not icon.isEmpty()
                {
                    .document.icon = icon
                }

            case cast(u32, BlockSignature.Tracker):
                if size >= 0x20
                {
                    .document.machine = .ansiAt(start + 0x10, 16)
                }

            default:
                break
            }
        }
    }

    // Returns the text of an environment block, preferring its UTF-16 spelling.
    mtd environmentText(start, size: u64)->String
    {
        if size < 8 + EnvironmentLength * 3
        {
            return {}
        }

        let wide = .image.wideTextAt(start + 8 + EnvironmentLength, EnvironmentLength)
        return wide.isEmpty() ? .ansiAt(start + 8, EnvironmentLength) : wide
    }
}

impl Document
{
    // Reads what a Windows shell link records. Nothing it names is opened or looked for.
    mtd readShellLink(image: *Binary.BinaryImage) fail
    {
        if not isShellLink(image.bytes) or image.bytes.count < LinkHeaderSize
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        var reader = ShellLinkReader{image: image, document: me}
        reader.readHeader()
        if reader.has(.TargetIdList)
        {
            reader.readTargetIdList()
        }

        if reader.has(.LinkInfo)
        {
            reader.readLinkInfo()
        }

        .description   = reader.readString(.Name)
        .relativePath  = reader.readString(.RelativePath)
        .workingFolder = reader.readString(.WorkingFolder)
        .arguments     = reader.readString(.Arguments)
        .icon          = reader.readString(.IconLocation)
        reader.readBlocks()

        // The location last found wins, then the spelling with variables, then the shell items.
        if .target.isEmpty()
        {
            .target = .environmentTarget.isEmpty() ? .itemPath : .environmentTarget
        }

        .damaged       = image.truncated
        .trailingBytes = image.fileSize > reader.offset ? image.fileSize - reader.offset : 0
    }
}
