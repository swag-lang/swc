#global namespace Fbx

using Core, Core.Math

// Reads the arrays of numbers a document leaves encoded: the values of a binary array, and the text
// of an ASCII one.

// Numbers from which the arrays of a mesh are decoded together, and corners or vertices one piece
// of work must have to itself.
const NumbersPerPiece = 32 * 1024_u64

// Pieces one step of a mesh is cut in.
const MaxWorkPieces = 32_u64

// Characters one job reads. A shorter text stays on the calling thread.
private const BytesPerRun = 128 * 1024_u64

// An array of numbers to decode, on another thread when it is large.
#[Swag.NoCopy]
struct NumbersRead!{T}
{
    document: maybe *const Document
    element:  u32
    limit:    u64
    isShared: bool
    result:   Array!{T}
    group:    Swag.TaskGroup     // Passes on the cancellation of the import, unlike a task alone.
}

impl NumbersRead
{
    // Prepares to read `element`, and starts at once when `isShared`.
    mtd start(document: *const Document, element: u32, limit: u64, isShared: bool)
    {
        .document = document
        .element  = element
        .limit    = limit
        .isShared = isShared and document.numberCount(element) >= NumbersPerPiece
        if .isShared
        {
            let read = me
            .group.spawn(func|read, document|() fail { read.result = try document.numbers!{T}(read.element, read.limit) })
        }
    }

    // Returns the numbers. Fails like `Document.numbers`, whichever thread met the error.
    mtd take()->Array!{T} fail
    {
        if not .isShared
        {
            return try .document!.numbers!{T}(.element, .limit)
        }

        try .group.join()
        return #move .result
    }
}

// Returns in how many pieces to cut the work on `count` corners or vertices: several per thread, as
// some threads can be busy elsewhere, and one when the work is small.
func pieceCount(count: u64)->u64
{
    let workers = cast(u64, Swag.workerCount())
    return workers < 2 ? 1 : Math.clamp(count / NumbersPerPiece, 1, Math.min(workers * 4, MaxWorkPieces))
}

// Runs `body` for every piece, the first one on the calling thread.
func runPieces(pieces: u64, body: func||(u64))
{
    var group: Swag.TaskGroup
    for piece in 1 until pieces
    {
        group.spawn(func|ref body, piece|() { body(piece) })
    }

    body(0)
    group.wait()
}

// Fills `output` with the numbers of type `letter` in `bytes`, which holds exactly as many.
func convertNumbers!{T}(output: [..] T, bytes: [..] const u8, letter: u8, swapped: bool, name: string) fail
{
    #[Swag.Inline]
    func convert!{Source, Bits}(output: [..] T, bytes: [..] const u8, swapped: bool, name: string) fail
    {
        let source = cast([*] const Bits, bytes.buffer)
        for ref value, index in output
        {
            let bits = Math.littleEndianToNative(source[index])
            deref value = try numberOf!{T}(cast #bit(Source, swapped ? Swag.byteSwap(bits) : bits), name)
        }
    }

    switch letter
    {
    case 'f':
        try convert!{f32, u32}(output, bytes, swapped, name)

    case 'd':
        try convert!{f64, u64}(output, bytes, swapped, name)

    case 'l':
        try convert!{s64, u64}(output, bytes, swapped, name)

    case 'i':
        try convert!{s32, u32}(output, bytes, swapped, name)

    default:
        for ref value, index in output
        {
            deref value = cast(T, cast #bit(s8, bytes[index]))
        }
    }
}

// Decompresses `value`, converting its numbers as they come out so that no copy of the bytes is
// kept. Returns false for a small array, and for any stream that is not plain and correct, which
// must then be decompressed as a whole.
func streamNumbers!{T}(output: [..] T, value: *const Value, swapped: bool, name: string)->bool
{
    const HeaderBytes  = 2_u64
    const TrailerBytes = 4_u64
    const MinBytes     = 256 * 1024_u64
    let packed = value.data
    let size   = elementSize(value.element)
    if output.count * size < MinBytes or packed.count < HeaderBytes + TrailerBytes
    {
        return false
    }

    // A window of 32 KB, and no dictionary.
    if packed[0] != 0x78 or ((cast(u32, packed[0]) << 8) | packed[1]) % 31 or packed[1] & 0x20
    {
        return false
    }

    var sink = NumberSink!{T}{output: output, size: size, letter: value.element, swapped: swapped, name: name}
    var rest = packed[HeaderBytes to]
    let read: Compress.InflateRead = func|ref rest|(bytes)
    {
        let count = Math.min(bytes.count, rest.count)
        Memory.copy(bytes.buffer, rest.buffer, count)
        rest = rest[count to]
        return count
    }

    let write: Compress.InflateWrite = func|ref sink|(bytes) fail
    {
        try sink.write(bytes)
    }

    let used = catch Compress.Inflate.decompressStream(read, write, output.count * size) orelse Swag.U64.Max
    if used == Swag.U64.Max or
       sink.count != output.count or
       packed.count - HeaderBytes - used < TrailerBytes
    {
        return false
    }

    var checksum: u32
    for byte in packed[HeaderBytes + used until HeaderBytes + used + TrailerBytes]
    {
        checksum = (checksum << 8) | byte
    }

    return checksum == sink.checksum.value()
}

// Receives the bytes of an array in chunks, which can cut a number in two.
private struct NumberSink!{T}
{
    output:   [..] T
    count:    u64     // Numbers in `output`.
    size:     u64     // Bytes per number.
    letter:   u8
    swapped:  bool
    name:     string
    checksum: Hash.Adler32
    pending:  [8] u8     // Start of the next number.
    held:     u64        // Bytes in `pending`.
}

private impl NumberSink
{
    mtd write(bytes: [..] const u8) fail
    {
        try checkImportCancellation("FBX")
        .checksum.update(bytes)
        var rest = bytes
        if .held
        {
            let count = Math.min(.size - .held, rest.count)
            Memory.copy(ref .pending[.held], rest.buffer, count)
            .held += count
            rest  = rest[count to]
            if .held < .size
            {
                return
            }

            .held = 0
            try .convert(.pending[0 until .size])
        }

        let whole = rest.count - rest.count % .size
        try .convert(rest[0 until whole])
        .held = rest.count - whole
        Memory.copy(ref .pending[0], rest.buffer + whole, .held)
    }

    mtd convert(bytes: [..] const u8) fail
    {
        let count = bytes.count / .size
        try convertNumbers!{T}(.output[.count until .count + count], bytes, .letter, .swapped, .name)
        .count += count
    }
}

// Reports whether the numbers of type `letter` are stored as a `T` is in memory.
func isStoredAs!{T}(letter: u8, swapped: bool)->bool
{
    const Letter = T == f64 ? 'd'_u8 : T == f32 ? 'f'_u8 : 'l'_u8
    return letter == Letter and not swapped and Math.littleEndianToNative(1_u16) == 1
}

// Returns `value`, a number of the array `name`, as a `T`.
#[Swag.Inline]
func numberOf!{T, Source}(value: Source, name: string)->T fail
{
    #static if T == s64 and (Source == f32 or Source == f64)
    {
        if not (Math.abs(value) < 9.0e18)
        {
            fail invalidError("FBX % holds a number that is not an integer", name)
        }
    }
    else
    {
        discard name
    }

    // A single is the closest one to the double that every number of a file is.
    #static if T == f32
    {
        return cast(f32, cast(f64, value))
    }
    else
    {
        return cast(T, value)
    }
}

#[Swag.Inline]
private func isSeparator(c: u8)->bool => c == ',' or Latin1.isSpace(c)

// Returns one bit per character of the 32 at `text` that separates two numbers.
#[Swag.Inline]
private func separatorMask(text: [*] const u8)->u32
{
    let block  = Simd.loadWide(text)
    let spaces = (block >= Simd.splatWide(9_u8)) & (block <= Simd.splatWide(13_u8))
    return Simd.bitmask(spaces |
                        (block == Simd.splatWide(' '_u8)) |
                        (block == Simd.splatWide(','_u8)) |
                        (block == Simd.splatWide(0x85_u8)) |
                        (block == Simd.splatWide(0xA0_u8)))
}

// Counts the numbers in `text`, which starts between two of them.
private func countNumbers(text: [..] const u8)->u64
{
    const BlockBytes = 32_u64
    var result: u64
    var offset: u64
    var before = 1_u32     // Whether the character before the block is a separator.
    while text.count - offset >= BlockBytes
    {
        let separators = separatorMask(text.buffer + offset)
        result += Math.countOnes(~separators & ((separators << 1) | before))
        before = separators >> 31
        offset += BlockBytes
    }

    for c in text[offset to]
    {
        let separator: u32 = isSeparator(c) ? 1 : 0
        result += before & ~separator
        before = separator
    }

    return result
}

// Reads the number at `start` when its digits and its power of ten are both exact as an `f64`: one
// operation on them then rounds correctly. Returns where the number ends, or zero for any other
// token and for a negative zero.
#[Swag.Inline]
private func plainNumber(text: [..] const u8, start: u64)->{value: f64, end: u64}
{
    const Pow10: [?] f64 = [
        1e0_f64, 1e1_f64, 1e2_f64, 1e3_f64, 1e4_f64, 1e5_f64, 1e6_f64, 1e7_f64, 1e8_f64, 1e9_f64, 1e10_f64, 1e11_f64,
        1e12_f64, 1e13_f64, 1e14_f64, 1e15_f64, 1e16_f64, 1e17_f64, 1e18_f64, 1e19_f64, 1e20_f64, 1e21_f64, 1e22_f64]
    const MaxPower    = cast(s64, Pow10.count - 1)
    const MaxDigits   = 19_u64     // Any number so long fits a `u64`.
    const MaxMantissa = 1_u64 << 53
    let isSigned = text[start] == '-'
    var position = isSigned ? start + 1 : start
    let first    = position
    var mantissa = 0_u64
    var point    = Swag.U64.Max
    while position < text.count and position - first < MaxDigits
    {
        let c = text[position]
        if Latin1.isDigit(c)
        {
            mantissa = mantissa * 10 + (c - '0')
        }
        else if c == '.' and point == Swag.U64.Max
        {
            point = position
        }
        else
        {
            break
        }

        position += 1
    }

    let hasPoint = point != Swag.U64.Max
    if position - first == (hasPoint ? 1_u64 : 0) or mantissa > MaxMantissa
    {
        return {0, 0}
    }

    var power = hasPoint ? cast(s64, point + 1) - cast(s64, position) : 0
    if position < text.count and text[position] | 0x20 == 'e'
    {
        position += 1
        let isNegative = position < text.count and text[position] == '-'
        if isNegative or (position < text.count and text[position] == '+')
        {
            position += 1
        }

        let digits   = position
        var exponent = 0_s64
        while position < text.count and Latin1.isDigit(text[position]) and position - digits < 3
        {
            exponent = exponent * 10 + (text[position] - '0')
            position += 1
        }

        if position == digits
        {
            return {0, 0}
        }

        power += isNegative ? -exponent : exponent
    }

    if (position < text.count and not isSeparator(text[position])) or
       power < -MaxPower or
       power > MaxPower or
       (isSigned and mantissa == 0)
    {
        return {0, 0}
    }

    let digits = cast(f64, cast(s64, mantissa))
    let value  = power < 0 ? digits / Pow10[cast(u64, -power)] : digits * Pow10[cast(u64, power)]
    return {isSigned ? -value : value, position}
}

// Fills `output` with the numbers in `text`, which holds as many. Fails on a number to refuse with
// an error that does not name the first of them.
private func readNumbers!{T}(output: [..] T, text: [..] const u8, name: string) fail
{
    var format: Globalization.NumberFormatInfo
    var offset: u64
    for ref value in output
    {
        while isSeparator(text[offset])
        {
            offset += 1
        }

        // The digits of a common number end at a separator. Another token is read on its own.
        let start    = offset
        let isSigned = text[start] == '-'
        var position = isSigned ? start + 1 : start
        #static if T == s64
        {
            const MaxDigits = 18_u64     // Any such number fits.
            let first     = position
            var magnitude = 0_s64
            while position < text.count and
                  Latin1.isDigit(text[position]) and
                  position - first < MaxDigits
            {
                magnitude = magnitude * 10 + (text[position] - '0')
                position  += 1
            }

            if position > first and (position == text.count or isSeparator(text[position]))
            {
                deref value = isSigned ? -magnitude : magnitude
                offset      = position
                continue
            }
        }
        else
        {
            let plain = plainNumber(text, start)
            if plain.end
            {
                deref value = cast(T, plain.value)
                offset      = plain.end
                continue
            }

            if position < text.count and Latin1.isDigit(text[position])
            {
                let number = catch StrConv.Atod.parse(text[start to], format) orelse {value: 0, eat: 0, ovf: false}

                position = start + number.eat
                if number.eat and
                   (position == text.count or isSeparator(text[position])) and
                   (number.value != 0 or not isSigned)
                {
                    deref value = cast(T, number.value)
                    offset      = position
                    continue
                }
            }
        }

        while offset < text.count and not isSeparator(text[offset])
        {
            offset += 1
        }

        deref value = try numberIn!{T}(cast(string, text[start until offset]), name)
    }
}

// Reads the comma-separated numbers of the ASCII array `value`.
func parseNumbers!{T}(value: *const Value, name: string)->Array!{T} fail
{
    // Cut the text between two numbers, and count those of each piece to know where they go.
    let text = value.data
    let runs = (text.count + BytesPerRun - 1) / BytesPerRun
    var cuts:   Array!{u64}
    var firsts: Array!{u64}
    cuts.resize(runs + 1)
    firsts.resize(runs + 1)
    for index in 1 until runs
    {
        var cut = Math.max(index * BytesPerRun, cuts[index - 1])
        while cut < text.count and not isSeparator(text[cut])
        {
            cut += 1
        }

        cuts[index] = cut
    }

    cuts[runs] = text.count
    parallel for |text, ref cuts, ref firsts| run in runs
    {
        firsts[run + 1] = countNumbers(text[cuts[run] until cuts[run + 1]])
    }

    for index in runs
    {
        firsts[index + 1] += firsts[index]
    }

    var result: #returntype
    if firsts[runs] == value.count
    {
        result.reserve(value.count)
        result.count = value.count
        let output  = result.toSlice()
        var isValid = true
        catch
        {
            try parallel for |text, ref cuts, ref firsts, output, name| run in runs
            {
                try checkImportCancellation("FBX")
                try readNumbers!{T}(output[firsts[run] until firsts[run + 1]], text[cuts[run] until cuts[run + 1]], name)
            }
        }
        {
            isValid = false
        }

        if isValid
        {
            return result
        }

        result.count = 0
    }

    try checkImportCancellation("FBX")

    // State what is wrong with the first number refused, whichever job met one.
    try refuseNumbers!{T}(value, name)
    return result
}

// Reads the numbers of `value` in order and fails like the first one to refuse, or because there
// are not as many as declared.
private func refuseNumbers!{T}(value: *const Value, name: string) fail
{
    let text = value.data
    var count:  u64
    var offset: u64
    while count <= value.count
    {
        while offset < text.count and isSeparator(text[offset])
        {
            offset += 1
        }

        if offset == text.count
        {
            break
        }

        let start = offset
        while offset < text.count and not isSeparator(text[offset])
        {
            offset += 1
        }

        discard try numberIn!{T}(cast(string, text[start until offset]), name)
        count += 1
    }

    fail invalidError("FBX % does not hold the % numbers it declares", name, value.count)
}

// Returns the number `token` spells, as a `T`.
private func numberIn!{T}(token, name: string)->T fail
{
    let number = try parseNumber(token)
    #static if T == s64
    {
        return number.kind == .Integer ? number.integer : try numberOf!{T}(number.real, name)
    }
    else
    {
        discard name
        return cast(T, number.real)
    }
}
