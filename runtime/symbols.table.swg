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

private func decodeDebugLz4(source: [..] const u8, target: [..] u8)->bool
{
    func readLength(source: [..] const u8, cursor: *u64, length: *u64)->bool
    {
        if deref length != 15
        {
            return true
        }

        while deref cursor < source.count
        {
            let extra = source[deref cursor]
            deref cursor += 1
            if extra > Swag.U64.Max - deref length
            {
                return false
            }

            deref length += extra
            if extra != 255
            {
                return true
            }
        }

        return false
    }

    let sourceSize = source.count
    let targetSize = target.count
    var input, output: u64
    while input < sourceSize
    {
        let token = source[input]
        input += 1_u64
        var literals = cast(u64, token >> 4)
        if not readLength(source, ref input, ref literals) or
           literals > sourceSize - input or
           literals > targetSize - output
        {
            return false
        }

        let into = target[output until output + literals]
        for byte, index in source[input until input + literals]
        {
            into[index] = byte
        }

        input  += literals
        output += literals
        if input == sourceSize
        {
            return output == targetSize
        }

        if sourceSize - input < 2_u64
        {
            return false
        }

        let distance = cast(u64, source[input]) | (cast(u64, source[input + 1]) << 8)
        input += 2_u64
        var match = cast(u64, token & 15)
        let room = targetSize - output
        if not distance or
           distance > output or
           not readLength(source, ref input, ref match) or
           room < 4_u64 or match > room - 4_u64
        {
            return false
        }

        match += 4_u64

        // A match can repeat bytes produced by the same sequence.
        let first = output - distance
        let from = target[first until first + match]
        let matchPlaces = target[output until output + match]
        for ref place, index in matchPlaces
        {
            deref place = from[index]
        }

        output += match
    }

    return false
}

// Stores a little-endian word in an already bounded debug header or entry.
private func writeDebugWord(bytes: [..] u8, offset: u64, value: u32)
{
    for index in 4_u64
    {
        bytes[offset + index] = cast(u8, (value >> (index * 8)) & 0xFF)
    }
}

internal impl SwagDebugTableBlock
{
    mtd const decodePayload(payload: [..] const u8, target: [..] u8)->bool
    {
        func readVarUInt(input: [..] const u8, cursor: *u64, value: *u32)->bool
        {
            deref value = 0
            for index in 5
            {
                if deref cursor >= input.count
                {
                    return false
                }

                let byte = input[deref cursor]
                deref cursor += 1
                if index == 4 and byte > 15
                {
                    return false
                }

                deref value |= cast(u32, byte & 127) << (index * 7)
                if byte < 128
                {
                    return true
                }
            }

            return false
        }

        if .format == 4
        {
            return decodeDebugLz4(payload, target)
        }

        if .format != 5 or
           target.count < SwagDebugHeaderSize or target.count > Swag.U32.Max or
           .entryCount > (target.count - SwagDebugHeaderSize) / SwagDebugEntrySize or
           .compactSize > target.count
        {
            return false
        }

        // The compact stream ends at the same address as the final table.
        // Expanding its rows forward leaves the string blob in its final position.
        var cursor = target.count - .compactSize
        if not decodeDebugLz4(payload, target[cursor until])
        {
            return false
        }

        let stringsOffset = SwagDebugHeaderSize + .entryCount * SwagDebugEntrySize
        let entries = target[until stringsOffset]
        var fields: [5] u32
        for entry in .entryCount
        {
            for column in fields.count
            {
                var encoded: u32
                if not readVarUInt(entries, ref cursor, ref encoded)
                {
                    return false
                }

                if column == 1
                {
                    fields[column] = encoded
                }
                else
                {
                    let delta = (encoded >> 1) ^ ((encoded & 1) * Swag.U32.Max)
                    fields[column] = cast(u32, (cast(u64, fields[column]) + cast(u64, delta)) & cast(u64, Swag.U32.Max))
                }
            }

            let offset = SwagDebugHeaderSize + entry * SwagDebugEntrySize
            if offset + SwagDebugEntrySize > cursor
            {
                return false
            }

            for field, column in fields
            {
                writeDebugWord(target, offset + column * 4, field)
            }
        }

        if cursor != stringsOffset
        {
            return false
        }

        let header: [4] u32 = [SwagDebugMagic, 1, cast(u32, .entryCount), cast(u32, stringsOffset)]
        for word, index in header
        {
            writeDebugWord(target, index * 4, word)
        }

        return true
    }
}

// Borrows the bytes of a string terminated in the table. Offset zero gives empty text.
internal func readDebugStringBytes(section: [..] const u8, stringsOffset, offset: u32, value: *string)->bool
    where value keeps section
{
    if not offset
    {
        deref value = ""
        return true
    }

    let start = cast(u64, offset)
    let size  = section.count
    if start < stringsOffset or start >= size
    {
        return false
    }

    var length = 0_u64
    while start + length < size and section[start + length]
    {
        length += 1
    }

    if start + length == size
    {
        return false
    }

    deref value = cast(string, section[start until start + length])
    return true
}

// Looks up an address in a validated table. The returned names borrow the table.
internal func findDebugSymbol(section: [..] const u8, count, rva: u32)->__SwagSym
    where result from section
{
    var result: __SwagSym
    if section.count < SwagDebugHeaderSize or
       count > (section.count - SwagDebugHeaderSize) / SwagDebugEntrySize
    {
        return result
    }

    let stringsOffset = readDebugWord(section, 12)
    for i in count
    {
        let entry = SwagDebugHeaderSize + cast(u64, i) * SwagDebugEntrySize
        let start = readDebugWord(section, entry)
        let size  = readDebugWord(section, entry + 4)
        if cast(u64, rva) >= start and cast(u64, rva) < cast(u64, start) + size
        {
            if not readDebugStringBytes(section, stringsOffset, readDebugWord(section, entry + 8), ref result.name)
            {
                return __SwagSym{}
            }

            let fileOffset = readDebugWord(section, entry + 12)
            if fileOffset and not readDebugStringBytes(section, stringsOffset, fileOffset, ref result.file)
            {
                return __SwagSym{}
            }

            result.found = true
            if fileOffset != 0
            {
                result.hasLine = true
                result.line    = readDebugWord(section, entry + 16)
            }

            return result
        }
    }

    return result
}
