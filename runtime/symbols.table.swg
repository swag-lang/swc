#global #[Swag.StrictSafety, Swag.NeverLocks]
#global namespace Swag

// Reads a little-endian word after the caller has checked its enclosing header or entry.
private func readDebugWord(bytes: [..] const u8, offset: u64)->u32
{
    return cast(u32, bytes[offset]) |
           cast(u32, bytes[offset + 1]) << 8 |
           cast(u32, bytes[offset + 2]) << 16 |
           cast(u32, bytes[offset + 3]) << 24
}

// A validated header has a nonzero decoded size.
internal func readCompressedDebugBytes(section: [..] const u8)->SwagDebugTableBlock
{
    let sectionSize = section.count
    if sectionSize < SwagDebugHeaderSize or
       sectionSize > Swag.U32.Max or
       readDebugWord(section, 0) != SwagDebugMagic
    {
        return {}
    }

    let format = readDebugWord(section, 4)
    if format != 2 and format != 4 and format != 5
    {
        return {}
    }

    let headerSize = format == 5 ? 24_u64 : 16_u64
    if sectionSize < headerSize
    {
        return {}
    }

    let decodedSize = cast(u64, readDebugWord(section, 8))
    var payloadSize = cast(u64, readDebugWord(section, 12))
    if format == 4 and not payloadSize
    {
        payloadSize = sectionSize - headerSize
    }

    if decodedSize < SwagDebugHeaderSize or not payloadSize or payloadSize > sectionSize - headerSize
    {
        return {}
    }

    if format == 2
    {
        return SwagDebugTableBlock{format, headerSize, payloadSize, decodedSize}
    }

    if format == 4
    {
        if decodedSize > payloadSize * 255_u64
        {
            return {}
        }

        return SwagDebugTableBlock{format, headerSize, payloadSize, decodedSize}
    }

    let compactSize = cast(u64, readDebugWord(section, 16))
    let entryCount  = cast(u64, readDebugWord(section, 20))
    if not entryCount or
       entryCount > (decodedSize - SwagDebugHeaderSize) / SwagDebugEntrySize or
       compactSize > decodedSize or
       compactSize > payloadSize * 255_u64
    {
        return {}
    }

    let stringsSize = decodedSize - SwagDebugHeaderSize - entryCount * SwagDebugEntrySize
    if compactSize < stringsSize + entryCount * 5_u64
    {
        return {}
    }

    return SwagDebugTableBlock{format, headerSize, payloadSize, decodedSize, compactSize, entryCount}
}

internal func validateDebugBytes(section: [..] const u8)->bool
{
    let size = section.count
    if size < SwagDebugHeaderSize or
       readDebugWord(section, 0) != SwagDebugMagic or
       readDebugWord(section, 4) != 1
    {
        return false
    }

    let count         = cast(u64, readDebugWord(section, 8))
    let stringsOffset = readDebugWord(section, 12)
    let entriesStart  = SwagDebugHeaderSize
    let entriesSize   = count * SwagDebugEntrySize
    if entriesSize > size - entriesStart or
       cast(u64, stringsOffset) < entriesStart + entriesSize or
       cast(u64, stringsOffset) > size
    {
        return false
    }

    for index in count
    {
        let entry  = entriesStart + index * SwagDebugEntrySize
        let start  = cast(u64, readDebugWord(section, entry))
        let length = cast(u64, readDebugWord(section, entry + 4_u64))
        if start + length > 0x1_0000_0000
        {
            return false
        }

        let nameOffset = readDebugWord(section, entry + 8_u64)
        let fileOffset = readDebugWord(section, entry + 12_u64)
        if (nameOffset and (nameOffset < stringsOffset or cast(u64, nameOffset) >= size)) or
           (fileOffset and (fileOffset < stringsOffset or cast(u64, fileOffset) >= size))
        {
            return false
        }
    }

    return true
}
