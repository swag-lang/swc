#global #[Swag.Proven(.BoundCheck)]
#global namespace Pdf

using Core

private struct CMapSpace
{
    first, last: u32
    bytes:       u8
}

private struct CidRange
{
    first, last: u32
    firstCid:    u32
}

struct FontCidMapSource
{
    name:           String
    encoding:       SharedBytes
    unicode:        SharedBytes
    unicodePresent: bool
}

// An embedded horizontal CMap splits the source codes before resolving glyph addresses.
struct FontCidMap
{
    private prefixWidths: Array!{u8}
    private ranges:       Array!{CidRange}
    private streams:      Array!{FontCidMapSource}
}

impl FontCidMap
{
    mtd const isActive()->bool => .prefixWidths.count != 0

    mtd const codeBytes(first: u8)->u8 => .prefixWidths[first]

    mtd const source()->maybe *const FontCidMapSource => .streams.count ? .streams.storage() : null

    mtd setUnicode(bytes: #move Array!{u8})
    {
        if .streams.count
        {
            .streams[0].unicodePresent = true
            .streams[0].unicode        = #move SharedBytes.create(#move bytes)
        }
    }

    mtd const cid(code: u32)->u32
    {
        var begin = 0_u64
        var end   = .ranges.count
        while begin < end
        {
            let middle = (begin + end) / 2
            let range  = ref .ranges[middle]
            if code < range.first
            {
                end = middle
            }
            else if code > range.last
            {
                begin = middle + 1
            }
            else
            {
                return range.firstCid + code - range.first
            }
        }

        return 0
    }
}

// Read the next PostScript word and skip the literal metadata around the CMap.
private func cidMapWord(scanner: *PdfParser)->string fail
{
    scanner.skip()
    if scanner.pos >= scanner.bytes.count
    {
        return ""
    }

    let start = scanner.pos
    let c     = scanner.bytes[start]
    if c == '('
    {
        discard try scanner.parseLiteralString()
        return ""
    }

    if c == '<' and not scanner.startsWith("<<")
    {
        discard try scanner.parseHexString()
        return ""
    }

    if scanner.startsWith("<<") or scanner.startsWith(">>")
    {
        scanner.pos += 2
        return ""
    }

    if c == '/' or isDelimiter(c)
    {
        scanner.pos += 1
    }

    while scanner.pos < scanner.bytes.count and not isDelimiter(scanner.bytes[scanner.pos])
    {
        scanner.pos += 1
    }

    return Swag.makeString(scanner.bytes.buffer + start, scanner.pos - start)
}

private func cidMapCode(scanner: *PdfParser)->{value: u32, bytes: u8} fail
{
    scanner.skip()
    if not scanner.startsWith("<") or scanner.startsWith("<<")
    {
        return {value: 0, bytes: 0}
    }

    let id  = try scanner.parseHexString()
    let raw = scanner.nodes[id].text.toString()
    if raw.count == 1
    {
        return {value: raw[0], bytes: 1}
    }

    if raw.count == 2 and raw[0]
    {
        return {value: cast(u32, raw[0]) << 8 | raw[1], bytes: 2}
    }

    return {value: 0, bytes: 0}
}

func isIdentityCidCollection(parser: *PdfParser, node: u32)->bool
{
    return parser.stringValue(parser.dict(node, "Registry")) == "Adobe" and
           parser.stringValue(parser.dict(node, "Ordering")) == "Identity" and
           parser.integer(parser.dict(node, "Supplement"), -1) == 0
}

// Load self-contained one- or two-byte CMaps with horizontal CID ranges.
func readFontCidMap(parser: *PdfParser, encodingId: u32)->FontCidMap fail
{
    const MaxBytes  = 131072_u64
    const MaxRanges = 512_u32
    if encodingId == InvalidNode or
       parser.nodes[encodingId].kind != .Dictionary or
       not parser.nodes[encodingId].stream.count or
       parser.nodes[encodingId].stream.count > MaxBytes or
       parser.dictRaw(encodingId, "UseCMap") != InvalidNode or
       parser.integer(parser.dict(encodingId, "WMode"))
    {
        return {}
    }

    let collection = parser.dict(encodingId, "CIDSystemInfo")
    if collection != InvalidNode and not isIdentityCidCollection(parser, collection)
    {
        return {}
    }

    var bytes = #move try parser.decodeStream(encodingId)
    if bytes.count > MaxBytes
    {
        return {}
    }

    var scanner = PdfParser{bytes: bytes.toSlice()}
    var spaces: Array!{CMapSpace}
    var ranges: Array!{CidRange}
    var count:  u32
    while scanner.pos < scanner.bytes.count
    {
        let word = try cidMapWord(ref scanner)
        switch word
        {
        case "usecmap", "beginnotdefchar", "beginnotdefrange":
            return {}

        case "/WMode":
            if scanner.integer(try scanner.parseNumber(), -1) != 0
            {
                return {}
            }

        case "begincodespacerange", "begincidchar", "begincidrange":
            let codespace  = word == "begincodespacerange"
            let singleCode = word == "begincidchar"
            if not count or spaces.count + ranges.count + count > MaxRanges
            {
                return {}
            }

            for count
            {
                let first = try cidMapCode(ref scanner)
                let last  = singleCode ? first : (try cidMapCode(ref scanner))
                if not first.bytes or first.bytes != last.bytes or first.value > last.value
                {
                    return {}
                }

                if codespace
                {
                    spaces.add({first.value, last.value, first.bytes})
                }
                else
                {
                    let cid = scanner.integer(try scanner.parseNumber(), -1)
                    if cid < 0 or
                       cid > Swag.U16.Max or
                       cast(u32, cid) + last.value - first.value > Swag.U16.Max
                    {
                        return {}
                    }

                    ranges.add({first.value, last.value, cast(u32, cid)})
                }

                scanner.nodes.clear()
            }

            let closing  = try cidMapWord(ref scanner)
            let expected = codespace ? "endcodespacerange" : (singleCode ? "endcidchar" : "endcidrange")
            if closing != expected
            {
                return {}
            }

            count = 0

        default:
            count = 0
            if word.count and isDigit(word[0])
            {
                count = try StrConv.toU32(word)
            }
        }

        scanner.nodes.clear()
    }

    if not spaces.count or not ranges.count
    {
        return {}
    }

    var result: #returntype
    result.prefixWidths.resize(256)
    for space in spaces
    {
        let shift = space.bytes == 1 ? 0_u32 : 8_u32
        for prefix in (space.first >> shift) until (space.last >> shift) + 1
        {
            let known = result.prefixWidths[prefix]
            if known and known != space.bytes
            {
                return {}
            }

            result.prefixWidths[prefix] = space.bytes
        }
    }

    ranges.sort(func(a, b: CidRange)->s32 => a.first < b.first ? -1 : (a.first > b.first ? 1 : 0))
    for range, i in ranges
    {
        var enclosed = false
        for space in spaces where space.first <= range.first and space.last >= range.last
        {
            enclosed = true
            break
        }

        if not enclosed or (i and ranges[i - 1].last >= range.first)
        {
            return {}
        }
    }

    result.ranges = #move ranges
    var retained: FontCidMapSource
    retained.name     = parser.name(parser.dict(encodingId, "CMapName"))
    retained.encoding = #move SharedBytes.create(#move bytes)
    result.streams.add(#move retained)
    return result
}
