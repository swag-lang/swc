#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// Encryption constants Type 1 uses for both its private section and its charstrings.
private const EexecC1 = 52845_u32
private const EexecC2 = 22719_u32

// Key the private section is encrypted with, and the one every charstring uses.
private const EexecPrivateKey    = 55665_u16
private const EexecCharstringKey = 4330_u16

// Bytes of random padding the private section prefixes its plaintext with.
private const EexecPrivateSkip = 4_u64

struct Type1Code
{
    offset, length: u64
}

// A parsed Type 1 font program.
//
// Type 1 stores its outlines as encrypted charstrings in a PostScript dictionary keyed by
// glyph name, so a glyph is addressed by name first and by index only as a consequence of
// the order the dictionary was read in.
struct Type1Font
{
    charstrings: Array!{Type1Code}
    subrs:       Array!{Type1Code}
    codeBytes:   Array!{u8}

    // The names of the glyphs are in this immutable decrypted dictionary.
    privateSection: Array!{u8}
    glyphNames:     Array!{FontRange}     // Place of the name of each glyph in the private section.
    nameToGid:      NameIndex
    codeToGid:      HashTable!{u32, u32}
    using header:   ProgramHeader
}

impl Type1Font
{
    mtd const nameCount()->u32 => cast(u32, .glyphNames.count)

    // Returns the name of a glyph, or null when it has none. The first one is always `.notdef`.
    mtd const nameOf(gid: u32)->maybe string
        where result from me
    {
        if not gid or gid >= .nameCount()
        {
            return gid ? null : NotDefName
        }

        return cast(maybe string, .glyphNames[gid].of(.privateSection.toSlice()))
    }

    // Returns the first glyph that has a name, or [[NameIndex.None]].
    mtd const findName(name: string)->u32 => .nameToGid.find(name, func|me|(gid: u32)->maybe string => me.nameOf(gid))

    mtd const glyphIndexByName(name: string)->u32
    {
        let glyph = .findName(name)
        return glyph == NameIndex.None ? 0 : glyph
    }

    #[Swag.Inline]
    mtd const codeOf(code: Type1Code)->[..] const u8
    {
        if not code.length
        {
            return ""
        }

        return .codeBytes.toSlice()[code.offset until code.offset + code.length]
    }

    mtd storeCode(data: [..] const u8, lenIV: s32)->Type1Code
        where ends .codeBytes
    {
        let skip = lenIV >= 0 ? cast(u64, lenIV) : 0
        if data.count <= skip
        {
            return {}
        }

        let length = data.count - skip
        let offset = .codeBytes.count
        if lenIV < 0
        {
            .codeBytes.add(data)
        }
        else
        {
            eexecDecryptInto(.codeBytes.emplaceInitSlice(length), data, EexecCharstringKey, skip)
        }

        return {offset, length}
    }
}

// Reverses the stream cipher that protects a Type 1 private section or charstring.
func eexecDecrypt(data: [..] const u8, key: u16, skip: u64)->Array!{u8}
{
    var result: #returntype
    if data.count <= skip
    {
        return result
    }

    let size = data.count - skip
    eexecDecryptInto(result.emplaceInitSlice(size), data, key, skip)
    return result
}

// Generate the eight successive powers of the multiplier modulo 2^16.
private const EexecPowers: [8] u16 = #run
{
    var powers: [8] u16
    var power = 1_u32
    for index in powers.count
    {
        power         = (power * EexecC1) & 0xFFFF
        powers[index] = cast(u16, power)
    }

    return powers
}

// Advances the cipher past one byte. Only bits 8 to 15 feed the output, and higher bits never
// feed back into them.
#[Swag.Inline]
private func nextEexecState(state: u32, cipher: u8)->u32 =>
    (cast(u32, cipher) + #wrap state) * #wrap EexecC1 + #wrap EexecC2

#[Swag.Inline]
private func decryptEexecLanes(cipher: Math.Simd.U16x8, state: *u32)->Math.Simd.S16x8
{
    const Powers = cast(Math.Simd.U16x8, EexecPowers)
    let zero = Math.Simd.splat(0_u16)

    // Each byte contributes an affine state update. Combine updates one, two,
    // and four lanes apart to obtain the cumulative state at every position.
    let terms   = cipher * cast(u16, EexecC1) + cast(u16, EexecC2)
    let pairs   = terms + Math.Simd.align(zero, terms, 14) * EexecPowers[0]
    let quads   = pairs + Math.Simd.align(zero, pairs, 12) * EexecPowers[1]
    let octet   = quads + Math.Simd.align(zero, quads, 8) * EexecPowers[3]
    let initial = cast #wrap(u16, deref state)
    let next    = octet + Powers * initial
    let prior   = Math.Simd.align(Math.Simd.splat(initial), next, 14)
    deref state = next[7]
    return cast #bit(Math.Simd.S16x8, cipher ^ (prior >> 8))
}

private func eexecDecryptInto(output: [..] u8, data: [..] const u8, key: u16, skip: u64)
{
    var state = cast(u32, key)
    for byte in data[until skip]
    {
        state = nextEexecState(state, byte)
    }

    let input  = data[skip to]
    let length = input.count
    var done   = 0_u64
    while length - done >= 16
    {
        let packed = Slice.loadAt!{Math.Simd.U8x16}(input, done)
        let lo     = decryptEexecLanes(Math.Simd.widenLow(packed), ref state)
        let hi     = decryptEexecLanes(Math.Simd.widenHigh(packed), ref state)
        Slice.storeAt(output, done, Math.Simd.packUnsigned(lo, hi))
        done += 16
    }

    for index in done until length
    {
        let cipher = input[index]
        output[index] = cipher ^ cast #wrap(u8, state >> 8)
        state         = nextEexecState(state, cipher)
    }
}

func findBytes(data: [..] const u8, from: u64, needle: string)->u64
{
    if from >= data.count or not needle.count
    {
        return data.count
    }

    let relative = Slice.findSubslice(data[from to], needle)
    return relative == Swag.U64.Max ? data.count : from + relative
}

// Returns the position just after the first occurrence of a dictionary key, or the end of the
// data when it is absent.
private func afterKey(data: [..] const u8, key: string)->u64 => Math.min(findBytes(data, 0, key) + key.count, data.count)

private func isPostScriptSpace(c: u8)->bool => c == ' ' or c == '\t' or c == '\r' or c == '\n' or c == '\f' or c == 0

private func isPostScriptDelimiter(c: u8)->bool
{
    switch c
    {
    case '/', '[', ']', '{', '}', '(', ')': return true
    default: return isPostScriptSpace(c)
    }
}

private func skipPostScriptSpaces(data: [..] const u8, from: u64)->u64
{
    var pos = from
    while pos < data.count and isPostScriptSpace(data[pos])
    {
        pos += 1
    }

    return pos
}

// Reads the next whitespace-delimited token, without its leading delimiter.
private func readPostScriptToken(data: [..] const u8, from: u64)->struct { text: string, next: u64 }
{
    var pos   = skipPostScriptSpaces(data, from)
    let start = pos
    while pos < data.count and not isPostScriptDelimiter(data[pos])
    {
        pos += 1
    }

    return {text: cast(string, data[start until pos]), next: pos}
}

private func readPostScriptNumber(data: [..] const u8, from: u64)->struct { value: f64, next: u64 }
{
    var pos = skipPostScriptSpaces(data, from)

    var negative = false
    if pos < data.count and (data[pos] == '-' or data[pos] == '+')
    {
        negative = data[pos] == '-'
        pos      += 1
    }

    var value = 0.0_f64
    while pos < data.count and Latin1.isDigit(data[pos])
    {
        value = value * 10.0 + cast(f64, data[pos] - '0')
        pos   += 1
    }

    if pos < data.count and data[pos] == '.'
    {
        pos += 1
        var scale = 0.1_f64
        while pos < data.count and Latin1.isDigit(data[pos])
        {
            value += cast(f64, data[pos] - '0') * scale
            scale *= 0.1
            pos   += 1
        }
    }

    return {value: negative ? -value : value, next: pos}
}

// Concatenates the segments of a PFB container, or returns the bytes unchanged.
//
// A PFB file interleaves ASCII and binary segments behind six-byte headers; the font
// program itself is their concatenation.
func unwrapPfb(bytes: [..] const u8)->Array!{u8} fail
{
    var result: #returntype
    if not bytes.count or bytes[0] != 0x80
    {
        result.add(bytes)
        return result
    }

    result.reserve(bytes.count)
    var pos = 0_u64
    while pos < bytes.count
    {
        if pos + 2 > bytes.count or bytes[pos] != 0x80
        {
            try fault(.BrokenFile)
        }

        let kind = bytes[pos + 1]
        pos += 2
        if kind == 3
        {
            if pos != bytes.count
            {
                try fault(.BrokenFile)
            }

            return result
        }

        if (kind != 1 and kind != 2) or pos + 4 > bytes.count
        {
            try fault(.BrokenFile)
        }

        let size = Math.readLittleEndian!{u32}(bytes, pos)
        pos += 4
        if size > bytes.count - pos
        {
            try fault(.BrokenFile)
        }

        result.add(bytes[pos until pos + size])
        pos += size
    }

    try fault(.BrokenFile)
    return result
}

// The common PFA line contains adjacent hexadecimal digits. Whitespace and
// unusual tails fall through to the scalar decoder.
#[Swag.Inline]
private func scanHexPairs(input: [..] const u8, index: u64, output: *Math.Simd.U16x8)->bool
{
    let ascii = Slice.loadAt!{Math.Simd.U8x16}(input, index)
    let lower = ascii | 0x20_u8
    let digit = (ascii >= Math.Simd.splat(0x30_u8)) & (ascii <= Math.Simd.splat(0x39_u8))
    let alpha = (lower >= Math.Simd.splat(0x61_u8)) & (lower <= Math.Simd.splat(0x66_u8))
    if Swag.vecMask(digit | alpha) != 0xFFFF
    {
        return false
    }

    const Weights = cast(Math.Simd.S8x16, [16_s8, 1, 16, 1, 16, 1, 16, 1, 16, 1, 16, 1, 16, 1, 16, 1])
    let nibbles = (ascii & 0x0F_u8) + (alpha & 9_u8)
    let pairs   = Math.Simd.mulAddPairs(nibbles, Weights)
    deref output = cast #bit(Math.Simd.U16x8, pairs)
    return true
}

// Recognizes and decrypts the hexadecimal form in one pass over its digits.
private func decryptHexPrivateSection(data: [..] const u8)->struct {hex: bool, bytes: Array!{u8}}
{
    var result: #returntype
    var prefixEnd = 0_u64
    var digits    = 0_u32
    while prefixEnd < data.count and digits < 4
    {
        let c = data[prefixEnd]
        prefixEnd += 1
        if isPostScriptSpace(c)
        {
            continue
        }

        if Latin1.hexValue(c) == 0xFF
        {
            return result
        }

        digits += 1
    }

    if digits < 4
    {
        return result
    }

    let trailer = findBytes(data, 0, "cleartomark")
    if trailer < prefixEnd
    {
        return result
    }

    let output = result.bytes.emplaceInitSlice(data.count / 2)
    var high   = 0_u8
    var have   = false
    var state  = cast(u32, EexecPrivateKey)
    var skip   = EexecPrivateSkip
    var count  = 0_u64
    var source = 0_u64
    var block: Math.Simd.U16x8
    while source < data.count
    {
        if not have and
           not skip and
           data.count - source >= 16 and
           scanHexPairs(data, source, ref block)
        {
            let plain = decryptEexecLanes(block, ref state)
            Slice.storeAt(output, count, cast #bit(Math.Simd.U64x2, Math.Simd.packUnsigned(plain, plain))[0])

            source += 16
            count  += 8
            continue
        }

        let index = source
        let c     = data[source]
        source += 1
        let value = Latin1.hexValue(c)
        if value == 0xFF
        {
            if index < trailer and not isPostScriptSpace(c)
            {
                return result
            }

            continue
        }

        if not have
        {
            high = value
            have = true
            continue
        }

        let cipher = high << 4 | value
        have = false
        if skip
        {
            skip -= 1
        }
        else
        {
            output[count] = cipher ^ cast #wrap(u8, state >> 8)
            count         += 1
        }

        state = nextEexecState(state, cipher)
    }

    result.hex = true
    result.bytes.truncate(count)
    return result
}

// Reads one `<length> RD <bytes>` block, whatever spelling the font gives the operator.
func readCharstringData(data: [..] const u8, from: u64)->struct { bytes: [..] const u8, next: u64 } fail
{
    var result: #returntype = {bytes: "", next: data.count}
    let length = readPostScriptNumber(data, from)
    let size   = cast(u64, length.value)
    let token  = readPostScriptToken(data, length.next)
    if not token.text.count
    {
        return result
    }

    // CRLF is one PostScript line separator; preserve any following binary whitespace.
    var start = token.next + 1
    if token.next < data.count and
       data[token.next] == '\r' and
       token.next + 1 < data.count and
       data[token.next + 1] == '\n'
    {
        start += 1
    }

    if start > data.count or size > data.count - start
    {
        return result
    }

    result.bytes = try getSlice(data, start, size)
    result.next  = start + size
    return result
}

private func parseType1Subrs(font: *Type1Font, data: [..] const u8, lenIV: s32) fail
{
    let count = readPostScriptNumber(data, afterKey(data, "/Subrs"))
    let total = cast(u64, count.value)
    if not total or total > 65_536
    {
        return
    }

    font.subrs.resize(total)
    var pos = count.next
    for _ in total
    {
        let dup = findBytes(data, pos, "dup ")
        if dup >= data.count
        {
            return
        }

        let index = readPostScriptNumber(data, dup + 3)
        let entry = try readCharstringData(data, index.next)
        let slot  = cast(u64, index.value)
        if slot < font.subrs.count
        {
            font.subrs[slot] = font.storeCode(entry.bytes, lenIV)
        }

        pos = entry.next
    }
}

// The name every font reserves for the glyph drawn in place of one it does not have.
private const NotDefName = ".notdef"

private func parseType1CharStrings(font: *Type1Font, data: [..] const u8, lenIV: s32) fail
{
    var pos = afterKey(data, "/CharStrings")
    let declaredCount = readPostScriptNumber(data, pos).value

    // An entry needs at least a name, a length and an operator.
    if declaredCount > 0 and declaredCount <= Math.min(data.count / 6, 65535_u64)
    {
        let capacity = cast(u64, declaredCount)
        font.charstrings.reserve(capacity)
        font.glyphNames.reserve(capacity)
    }

    // A Type 1 dictionary is unordered, so the first glyph it happens to spell out would
    // otherwise take index zero — the index every caller reads as "no such glyph". Holding
    // that index for `.notdef` is what makes an index answer mean what it says.
    font.glyphNames.add({})
    font.charstrings.add(Type1Code{})

    // The dictionary body is a run of `/name <length> RD <bytes> ND` entries; `end` closes
    // it. Names are read in file order, which is the order glyph indices follow.
    while pos < data.count
    {
        pos = skipPostScriptSpaces(data, pos)
        if pos >= data.count
        {
            break
        }

        if data[pos] != '/'
        {
            let token = readPostScriptToken(data, pos)
            if not token.text.count
            {
                pos += 1
                continue
            }

            if token.text == "end"
            {
                break
            }

            pos = token.next
            continue
        }

        let name = readPostScriptToken(data, pos + 1)
        if not name.text.count
        {
            pos += 1
            continue
        }

        let entry = try readCharstringData(data, name.next)
        let code  = font.storeCode(entry.bytes, lenIV)
        if not code.length and entry.next >= data.count
        {
            break
        }

        if name.text == NotDefName
        {
            font.charstrings[0] = code
            pos = entry.next
            continue
        }

        font.glyphNames.add({name.next - name.text.count, name.text.count})
        font.charstrings.add(code)
        pos = entry.next
    }

    if font.charstrings.count < 2
    {
        try fault(.CorruptGlyphs)
    }

    let source: *const Type1Font = font
    font.nameToGid = NameIndex.build(font.nameCount(), func|source|(gid: u32)->maybe string => source.nameOf(gid))
}

private func parseType1Encoding(font: *Type1Font, clear: [..] const u8) fail
{
    let token = readPostScriptToken(clear, afterKey(clear, "/Encoding"))
    if token.text == "StandardEncoding"
    {
        for code in 256_u32
        {
            let name = standardEncodingName(cast(u8, code))
            if not name.count
            {
                continue
            }

            let found = font.findName(name)
            if found != NameIndex.None
            {
                font.codeToGid[code] = found
            }
        }

        return
    }

    // A custom encoding is a run of `dup <code> /<name> put` entries closed by `readonly`
    // or by `def`, whichever the writer emitted.
    var pos = token.next
    while pos < clear.count
    {
        let dup = findBytes(clear, pos, "dup ")
        if dup >= clear.count
        {
            return
        }

        let stop = findBytes(clear, pos, " def")
        if stop < dup
        {
            return
        }

        let code    = readPostScriptNumber(clear, dup + 3)
        var namePos = skipPostScriptSpaces(clear, code.next)
        if namePos >= clear.count or clear[namePos] != '/'
        {
            pos = dup + 4
            continue
        }

        let name  = readPostScriptToken(clear, namePos + 1)
        let found = font.findName(name.text)
        if found != NameIndex.None
        {
            font.codeToGid[cast(u32, code.value)] = found
        }

        pos = name.next
    }
}

private func readType1Bounds(font: *Type1Font, clear: [..] const u8, from: u64)
{
    func skipHeaderSpace(data: [..] const u8, start: u64)->u64
    {
        var position = skipPostScriptSpaces(data, start)
        while position < data.count and data[position] == '%'
        {
            while position < data.count and data[position] != '\n' and data[position] != '\r'
            {
                position += 1
            }

            position = skipPostScriptSpaces(data, position)
        }

        return position
    }

    var position = skipHeaderSpace(clear, from)
    if position >= clear.count or (clear[position] != '[' and clear[position] != '{')
    {
        return
    }

    let close = clear[position] == '[' ? ']' : '}'
    position += 1
    var values: [4] f64
    for index in values.count
    {
        position = skipHeaderSpace(clear, position)
        let start = position
        while position < clear.count and
              not isPostScriptDelimiter(clear[position]) and
              clear[position] != '%'
        {
            position += 1
        }

        if start == position
        {
            return
        }

        let token  = cast(string, clear[start until position])
        let number = catch StrConv.parseF64Invariant(token)
        {
            return
        }

        if number.ovf or number.eat != token.count or not Math.isFinite(number.value)
        {
            return
        }

        values[index] = number.value
    }

    position = skipHeaderSpace(clear, position)
    if position >= clear.count or
       clear[position] != close or
       values[0] > values[2] or
       values[1] >= values[3]
    {
        return
    }

    let yMin = clampToS16(values[1])
    let yMax = clampToS16(values[3])
    if cast(s32, yMax) - yMin > Swag.S16.Max
    {
        return
    }

    font.xMin = clampToS16(values[0])
    font.yMin = yMin
    font.xMax = clampToS16(values[2])
    font.yMax = yMax
}

private func parseType1Header(font: *Type1Font, clear: [..] const u8)
{
    let matrix = afterKey(clear, "/FontMatrix")
    font.setMatrixScale(readPostScriptNumber(clear, findBytes(clear, matrix, "[") + 1).value)

    font.setDefaultBounds()
    readType1Bounds(font, clear, afterKey(clear, "/FontBBox"))

    let name = skipPostScriptSpaces(clear, afterKey(clear, "/FontName"))
    if name < clear.count and clear[name] == '/'
    {
        font.fontName = String.from(readPostScriptToken(clear, name + 1).text)
    }

    let fixedPitch = readPostScriptToken(clear, afterKey(clear, "/isFixedPitch"))
    font.isFixedPitch = fixedPitch.text == "true"
    font.setItalicAngle(readPostScriptNumber(clear, afterKey(clear, "/ItalicAngle")).value)

    let place = afterKey(clear, "/UnderlinePosition")
    let width = afterKey(clear, "/UnderlineThickness")
    font.setUnderline(place < clear.count ? readPostScriptNumber(clear, place).value : font.defaultUnderlinePlace(),
                      width < clear.count ? readPostScriptNumber(clear, width).value : font.defaultUnderlineWidth())

    let weight = skipPostScriptSpaces(clear, afterKey(clear, "/Weight"))
    if weight < clear.count and (clear[weight] == '(' or clear[weight] == '/')
    {
        font.bold = isBoldWeightName(readPostScriptToken(clear, weight + 1).text)
    }
}

// Reads a complete Type 1 font program, in its PFB, PFA, or bare form.
func parseType1Font(bytes: [..] const u8)->Type1Font fail
{
    var result: #returntype

    // Only a PFB container needs a copy.
    var program: Array!{u8}
    var flat = bytes
    if bytes.count and bytes[0] == 0x80
    {
        program = try unwrapPfb(bytes)
        flat    = program.toSlice()
    }

    let marker = findBytes(flat, 0, "eexec")
    if marker >= flat.count
    {
        try fault(.UnknownFormat)
    }

    let clear   = flat[until marker]
    let encoded = flat[skipPostScriptSpaces(flat, marker + 5) to]
    var decoded = decryptHexPrivateSection(encoded)
    if decoded.hex
    {
        result.privateSection = #move decoded.bytes
    }
    else
    {
        result.privateSection = eexecDecrypt(encoded, EexecPrivateKey, EexecPrivateSkip)
    }

    let decrypted = result.privateSection.toSlice()
    result.codeBytes.reserve(decrypted.count)

    // Charstrings carry random padding of their own; the private section states how much.
    var lenIV  = 4_s32
    let lenPos = afterKey(decrypted, "/lenIV")
    if lenPos < decrypted.count
    {
        let value = readPostScriptNumber(decrypted, lenPos).value
        if value == -1 or (value >= 0 and value <= 255)
        {
            lenIV = cast(s32, value)
        }
    }

    try parseType1Subrs(ref result, decrypted, lenIV)
    try parseType1CharStrings(ref result, decrypted, lenIV)
    try parseType1Encoding(ref result, clear)
    parseType1Header(ref result, clear)
    return result
}
