#global namespace Swag

// Symbol information decoded from the target-neutral `.swagdbg` section emitted by the linker.
struct __SwagSym
{
    found:   bool   = false
    hasLine: bool   = false
    name:    string = ""
    file:    string = ""
    line:    u32    = 0
}

// The symbol table: a header of four words (magic, version, entry count, string offset), then one entry of
// five words per function (address, size, name, file, line), then the strings.
const SwagDebugMagic      = 0x4244_5753_u32
const SwagDebugHeaderSize = 16_u64
const SwagDebugEntrySize  = 20_u64

// Symbol sections stay mapped for the process lifetime because returned name and file views borrow them.
struct SwagDebugImage
{
    next:    maybe *SwagDebugImage
    base:    *void
    section: maybe [*] u8
    size:    u64
    count:   u32
    valid:   bool
}

private var __dbgImages: maybe *SwagDebugImage
private var __dbgMutex:  MutexRW

func __dbgU32(p: [*] u8, off: u64)->u32 => deref cast(*const u32, (ref p[off]))

func __dbgDecodeLz4(source: [*] const u8, sourceSize: u64, target: [*] u8, targetSize: u64)->bool
{
    func readLength(source: [*] const u8, size: u64, cursor: *u64, length: *u64)->bool
    {
        if deref length != 15
        {
            return true
        }

        while deref cursor < size
        {
            let extra = source[deref cursor]
            deref cursor += 1
            deref length += extra
            if extra != 255
            {
                return true
            }
        }

        return false
    }

    var input, output: u64
    while input < sourceSize
    {
        let token = source[input]
        input += 1_u64
        var literals = cast(u64, token >> 4)
        if not readLength(source, sourceSize, ref input, ref literals) or
           literals > sourceSize - input or
           literals > targetSize - output
        {
            return false
        }

        if literals
        {
            Swag.memcpy(ref target[output], ref source[input], literals)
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
        if not distance or
           distance > output or
           not readLength(source, sourceSize, ref input, ref match) or
           match + 4_u64 > targetSize - output
        {
            return false
        }

        match += 4_u64

        // A match can repeat bytes produced by the same sequence.
        if distance >= match
        {
            Swag.memcpy(ref target[output], ref target[output - distance], match)
        }
        else
        {
            for index in match
            {
                target[output + index] = target[output - distance + index]
            }
        }

        output += match
    }

    return false
}

struct SwagDebugTableBlock
{
    format:        u32
    payloadOffset: u64
    payloadSize:   u64
    decodedSize:   u64
    compactSize:   u64 = 0
    entryCount:    u64 = 0
}

impl SwagDebugTableBlock
{
    mtd decode(section: [*] u8, target: [*] u8)->bool
    {
        func readVarUInt(input: [*] const u8, limit: u64, cursor: *u64, value: *u32)->bool
        {
            deref value = 0
            for index in 5
            {
                if deref cursor == limit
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

        let payload = ref section[.payloadOffset]
        if .format == 4
        {
            return __dbgDecodeLz4(payload, .payloadSize, target, .decodedSize)
        }

        if .format != 5
        {
            return false
        }

        // The compact stream ends at the same address as the final table.
        // Expanding its rows forward leaves the string blob in its final position.
        var cursor = .decodedSize - .compactSize
        if not __dbgDecodeLz4(payload, .payloadSize, ref target[cursor], .compactSize)
        {
            return false
        }

        let stringsOffset = SwagDebugHeaderSize + .entryCount * SwagDebugEntrySize
        var fields: [5] u32
        for entry in .entryCount
        {
            for column in fields.count
            {
                var encoded: u32
                if not readVarUInt(target, stringsOffset, ref cursor, ref encoded)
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

            Swag.memcpy(ref target[offset], ref fields[0], SwagDebugEntrySize)
        }

        if cursor != stringsOffset
        {
            return false
        }

        let header: [4] u32 = [SwagDebugMagic, 1, cast(u32, .entryCount), cast(u32, stringsOffset)]
        Swag.memcpy(target, ref header[0], SwagDebugHeaderSize)
        return true
    }
}

// A validated header has a nonzero decoded size.
func readCompressedDebugTable(section: [*] u8, sectionSize: u64)->SwagDebugTableBlock
{
    if sectionSize < SwagDebugHeaderSize or
       sectionSize > Swag.U32.Max or
       __dbgU32(section, 0) != SwagDebugMagic
    {
        return {}
    }

    let format = __dbgU32(section, 4)
    if format != 2 and format != 4 and format != 5
    {
        return {}
    }

    let headerSize = format == 5 ? 24_u64 : 16_u64
    if sectionSize < headerSize
    {
        return {}
    }

    let decodedSize = cast(u64, __dbgU32(section, 8))
    var payloadSize = cast(u64, __dbgU32(section, 12))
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

    let compactSize = cast(u64, __dbgU32(section, 16))
    let entryCount  = cast(u64, __dbgU32(section, 20))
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

func readDebugString(section: [*] u8, size: u64, stringsOffset, offset: u32, value: *string)->bool
{
    if not offset
    {
        deref value = ""
        return true
    }

    var start = cast(u64, offset)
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

    deref value = Swag.makeString(ref section[start], length)
    return true
}

func validateDebugSection(section: [*] u8, size: u64)->bool
{
    if size < SwagDebugHeaderSize or
       __dbgU32(section, 0) != SwagDebugMagic or
       __dbgU32(section, 4) != 1
    {
        return false
    }

    let count         = cast(u64, __dbgU32(section, 8))
    let stringsOffset = __dbgU32(section, 12)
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
        let start  = cast(u64, __dbgU32(section, entry))
        let length = cast(u64, __dbgU32(section, entry + 4_u64))
        if start + length > 0x1_0000_0000
        {
            return false
        }

        let nameOffset = __dbgU32(section, entry + 8_u64)
        let fileOffset = __dbgU32(section, entry + 12_u64)
        if (nameOffset and (nameOffset < stringsOffset or cast(u64, nameOffset) >= size)) or
           (fileOffset and (fileOffset < stringsOffset or cast(u64, fileOffset) >= size))
        {
            return false
        }
    }

    return true
}

private func __dbgImage(base: *void)->maybe *SwagDebugImage
{
    __dbgMutex.lock()
    defer __dbgMutex.unlock()
    var scan = __dbgImages
    while scan
    {
        if scan.base == base
        {
            return scan
        }

        scan = scan.next
    }

    let image = __hostAllocateDebugImage()
    if not image
    {
        return null
    }

    deref image = SwagDebugImage{next: __dbgImages, base: base}
    __dbgImages = image

    var encodedSize: u64
    let encoded = __hostDebugSection(base, ref encodedSize)
    if not encoded
    {
        return image
    }

    var decodedSize: u64
    let section = __hostDecodeDebugSection(encoded, encodedSize, ref decodedSize)
    if not section
    {
        return image
    }

    if not validateDebugSection(section, decodedSize)
    {
        __hostReleaseDecodedDebugSection(section == encoded ? null : section)
        return image
    }

    image.section = section
    image.size    = decodedSize
    image.count   = __dbgU32(section, 8)
    image.valid   = true
    return image
}

func symbolizeStackAddress(addr: *void)->__SwagSym
{
    var result: __SwagSym

    let imageBase = __hostImageBaseForAddress(addr)
    if not imageBase
    {
        return result
    }

    let image = __dbgImage(imageBase)
    if not image or not image.valid
    {
        return result
    }

    let relativeAddress = cast(u64, addr) - cast(u64, imageBase)
    if relativeAddress > Swag.U32.Max
    {
        return result
    }

    let rva = cast(u32, relativeAddress)
    let sec = unwrap image.section
    for i in image.count
    {
        let entry = SwagDebugHeaderSize + cast(u64, i) * SwagDebugEntrySize
        let start = __dbgU32(sec, entry)
        let size  = __dbgU32(sec, entry + 4)
        if cast(u64, rva) >= start and cast(u64, rva) < cast(u64, start) + size
        {
            let stringsOffset = __dbgU32(sec, 12)
            if not readDebugString(sec, image.size, stringsOffset, __dbgU32(sec, entry + 8), ref result.name)
            {
                return __SwagSym{}
            }

            let fileOffset = __dbgU32(sec, entry + 12)
            if fileOffset and not readDebugString(sec, image.size, stringsOffset, fileOffset, ref result.file)
            {
                return __SwagSym{}
            }

            result.found = true
            if fileOffset != 0
            {
                result.hasLine = true
                result.line    = __dbgU32(sec, entry + 16)
            }

            return result
        }
    }

    return result
}

// Reports whether at least one captured address belongs to a Swag symbol table.
//
// Native release artifacts may deliberately carry no such table. In that case an empty heading
// says only that symbolization was unavailable, so the panic report leaves the whole section out.
func __hasStackTraceSymbols(wh: [..] const maybe *void)->bool
{
    for address in wh where address and symbolizeStackAddress(address).found
    {
        return true
    }

    return false
}

// Compares two source paths, treating both separators alike.
private func __sameSourcePath(left, right: maybe string)->bool
{
    if not left or not right or left.count != right.count
    {
        return false
    }

    for i in left.count
    {
        let leftByte  = left[i] == '\\' ? '/' : left[i]
        let rightByte = right[i] == '\\' ? '/' : right[i]
        if leftByte != rightByte
        {
            return false
        }
    }

    return true
}

// Prints the named frames of a stack, one line each.
//
// With `startAfter`, frames are skipped up to and including the one at that location.
func __logStackTrace(wh: [..] const maybe *void, startAfter: maybe *Swag.SourceCodeLocation = null, printNoLine = true)
{
    var hasStarted = false

    for address in wh where address
    {
        let info = symbolizeStackAddress(address)
        if not info.found or (not info.hasLine and not printNoLine)
        {
            continue
        }

        if not hasStarted and startAfter
        {
            hasStarted = info.hasLine and
                         info.line == startAfter.lineStart and
                         __sameSourcePath(info.file, startAfter.fileName)
            continue
        }

        hasStarted = true
        Swag.print(info.name)
        if info.hasLine
        {
            Swag.print(" --> ")
            Swag.print(info.file, ":", info.line)
        }

        Swag.print("\n")
    }
}
