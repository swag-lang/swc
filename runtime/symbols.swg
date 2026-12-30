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
    // Native callers supply the validated section and a separate allocation for the decoded bytes.
    mtd decode(section: [*] u8, target: [*] u8)->bool
    {
        let payload = ref section[.payloadOffset]
        return .decodePayload(payload[until .payloadSize], target[until .decodedSize])
    }
}

// A validated header has a nonzero decoded size.
func readCompressedDebugTable(section: [*] u8, sectionSize: u64)->SwagDebugTableBlock
{
    return readCompressedDebugBytes(section[until sectionSize])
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
    return validateDebugBytes(section[until size])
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
