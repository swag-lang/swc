#global namespace Pdf

using Core, Core.Math, Pixel

// Describes how a font descriptor stores the embedded font program.
//
// The kind decides how a PDF character code reaches a glyph: a TrueType program is addressed
// by glyph index, and the two PostScript ones by glyph name.
enum FontProgramKind
{
    None         // The font embeds no program and is drawn with a substitute face.
    TrueType     // A `FontFile2` program, or a `FontFile3` OpenType wrapper around one.
    Type1        // A `FontFile` program, in its PFB, PFA, or bare form.
    Cff          // A `FontFile3` bare CFF program, keyed by name or by character identifier.
}

struct CidFontDescriptor
{
    bounds: [4] f32
    flags:  u32
    ascent, descent, capHeight, italicAngle, stemV: f32
}

// Embedded program bytes are immutable after decoding, so the cache and every page can own
// their own reference.
struct FontProgram
{
    bytes: SharedBytes
    flate: SharedBytes
    key:   String
}

enum FontWritingMode
{
    Horizontal
    VerticalIdentity
    VerticalGbAscii
}

struct VerticalMetric
{
    advance: f32
    originX: f32
    originY: f32
}

// A font a decoded page refers to, with everything needed to lay its text out again.
struct FontResource
{
    objectId:    u32
    name:        String
    baseName:    String
    program:     FontProgramKind
    programData: FontProgram

    // The reader completes the embedded program when a full page needs its outlines.
    pendingProgramDescriptor: u32 = InvalidNode

    // Code to text, from a `/ToUnicode` CMap, and code to character from the font's simple
    // encoding. The CMap wins when both describe a code.
    unicode:  HashTable!{u32, String}
    encoding: HashTable!{u32, rune}

    // Code to glyph name, from `/Differences`. A PostScript program is keyed by these names,
    // so this is the only address that reaches the glyph the writer meant.
    glyphNames: HashTable!{u32, String}

    // A Type3 glyph is a content stream, with its own coordinate system.
    type3CharProcs: u32        = InvalidNode
    type3Matrix:    Transform2 = Transform2.Identity

    // Advance widths in fractions of the text size, as `/Widths` or `/W` declares them.
    widths: HashTable!{u32, f32}

    // A CIDFontType2 either addresses the embedded TrueType glyphs directly or provides the
    // explicit CID-to-GID table used to do so.
    glyphIndices:       Array!{u32}
    identityGlyphs:     bool
    identityHorizontal: bool
    hasCidDescriptor:   bool
    cidDescriptor:      CidFontDescriptor

    // A composite font whose descendant is a CIDFontType0 addresses a CID-keyed CFF through
    // its charset rather than through a glyph index.
    cidKeyed: bool
    cidMap:   FontCidMap

    defaultWidth: f32          = 0.5
    codeBytes:    u32          = 1
    standard:     StandardFont = StandardFont.Helvetica
    hasStandard:  bool
    baseEncoding: BaseEncoding = BaseEncoding.WinAnsi

    // Traits the font descriptor declares, used to pick a substitute face that matches the
    // shape of the one the document asked for.
    serif:      bool
    fixedPitch: bool
    symbolic:   bool
    italic:     bool
    bold:       bool

    writingMode:     FontWritingMode
    verticalMetrics: HashTable!{u32, VerticalMetric}
    verticalAdvance: f32 = -1
    verticalOriginY: f32 = 0.88
}

impl FontResource
{
    mtd const programBytes()->[..] const u8 => .programData.bytes.toSlice()
    mtd const programKey()->string => .programData.key.toString()

    // Text runs use character mappings and widths. Leave the embedded outline data in the reader.
    mtd const copyForText(name: string)->FontResource
    {
        return FontResource{objectId: .objectId,
                            name: name,
                            unicode: .unicode,
                            encoding: .encoding,
                            widths: .widths,
                            writingMode: .writingMode,
                            verticalMetrics: .verticalMetrics,
                            verticalAdvance: .verticalAdvance,
                            verticalOriginY: .verticalOriginY,
                            cidMap: .cidMap,
                            defaultWidth: .defaultWidth,
                            codeBytes: .codeBytes,
                            standard: .standard,
                            hasStandard: .hasStandard,
                            baseEncoding: .baseEncoding}
    }

    // Source CID glyphs can be written with the retained single-face quadratic font.
    mtd const hasWritableCidProgram()->bool
    {
        let bytes = .programBytes()
        if not .hasCidDescriptor or
           .baseName.isEmpty() or
           .cidKeyed or
           bytes.count < 4 or
           (not .identityGlyphs and .glyphIndices.isEmpty())
        {
            return false
        }

        return isSingleTrueTypeProgram(bytes)
    }

    // Returns the advance width of one character code, in fractions of the text size.
    mtd const codeWidth(code: u32)->f32
    {
        let entry = .widths.tryFind(code)
        if entry
        {
            return entry.value
        }

        if .hasStandard and .codeBytes == 1
        {
            let value = .runeOf(code)
            if value
            {
                return .standard.glyphWidth(value)
            }
        }

        return .defaultWidth
    }

    mtd const usesVerticalText()->bool => .writingMode != .Horizontal

    // UniGB-UTF16-V inherits the printable ASCII range of UniGB-UTF16-H.
    private mtd const verticalCid(code: u32)->u32
    {
        if .writingMode == .VerticalGbAscii
        {
            return code >= 0x20 and code <= 0x7E ? code - 31 : InvalidNode
        }

        return code
    }

    private mtd const verticalMetric(code: u32)->VerticalMetric
    {
        let cid = .verticalCid(code)
        if let found = .verticalMetrics.tryFind(cid)
        {
            return found.value
        }

        return {.verticalAdvance, .codeWidth(cid) * 0.5, .verticalOriginY}
    }

    // Returns the embedded TrueType glyph index for a PDF character code.
    mtd const glyphIndex(code: u32)->struct {index: u32, found: bool}
    {
        if .identityGlyphs
        {
            return {index: code, found: true}
        }

        if code < .glyphIndices.count
        {
            return {index: .glyphIndices[code], found: true}
        }

        return {index: 0, found: false}
    }

    // Resolves one PDF character code to a glyph of the embedded font program.
    //
    // A PDF addresses an embedded program the way that program is keyed, and the order here
    // is what the specification prescribes: a composite font by character identifier, and a
    // simple font by the glyph name its encoding gives the code. Only when neither answers
    // is the code resolved through a character map, which is how a symbolic TrueType subset
    // with no usable names is reached.
    mtd const glyphFor(font: *Font, code: u32)->struct {index: u32, found: bool}
        where ends any TrueType.Face
    {
        if .codeBytes > 1
        {
            if .writingMode == .VerticalGbAscii
            {
                let cid = .verticalCid(code)
                return cid == InvalidNode ? {index: 0, found: false} : .glyphIndex(cid)
            }

            if not .cidKeyed
            {
                return .glyphIndex(.cidMap.isActive() ? .cidMap.cid(code) : code)
            }

            let mapped = font.glyphIndexByCid(code)
            return mapped ? {index: mapped, found: true} : .glyphIndex(code)
        }

        let named = .glyphNames.tryFind(code)
        if named
        {
            let mapped = font.glyphIndexByName(named.value.toString())
            if mapped
            {
                return {index: mapped, found: true}
            }
        }

        let value = .runeOf(code)
        if value
        {
            let name = TrueType.runeGlyphName(value)
            if name.count
            {
                let mapped = font.glyphIndexByName(name)
                if mapped
                {
                    return {index: mapped, found: true}
                }
            }
        }

        let builtIn = font.glyphIndexByCode(code)
        if builtIn
        {
            return {index: builtIn, found: true}
        }

        if value
        {
            let mapped = font.glyphIndex(value)
            if mapped
            {
                return {index: mapped, found: true}
            }
        }

        // A symbolic TrueType subset maps its codes into the private use area rather than
        // declaring them as characters, which is the one place a raw code is an address.
        let symbol = font.glyphIndex(cast(rune, (0xF000 + code)))
        if symbol
        {
            return {index: symbol, found: true}
        }

        return {index: 0, found: false}
    }

    // Returns the text one character code stands for, for drawing with a substitute face.
    mtd const codeText(code: u32)->String
    {
        let mapped = .unicode.tryFind(code)
        if mapped
        {
            return mapped.value
        }

        var result: #returntype
        let value = .runeOf(code)
        if value
        {
            result.append(value)
        }

        return result
    }

    // Returns the character a code stands for, or zero when nothing maps it.
    mtd const runeOf(code: u32)->rune
    {
        let mapped = .encoding.tryFind(code)
        if mapped
        {
            return mapped.value
        }

        if .codeBytes == 1
        {
            return encodingRune(.baseEncoding, cast(u8, code))
        }

        if .writingMode == .VerticalGbAscii and .verticalCid(code) != InvalidNode
        {
            return cast(rune, code)
        }

        return 0
    }

    // A composite CMap supplies the code width and the CID separately from its Unicode map.
    private mtd const decodeMappedRun(bytes: string, fontSize, charSpacing, wordSpacing: f32, item: *Item)->f32
    {
        var advance:  f32
        var position: u64
        item.textCodes.reserve(bytes.count)
        item.textAdvances.reserve(bytes.count)
        while position < bytes.count
        {
            let first = bytes[position]
            let size  = .cidMap.codeBytes(first)
            if not size or size > bytes.count - position
            {
                break
            }

            let code = size == 1 ? cast(u32, first) : (cast(u32, first) << 8) | bytes[position + 1]
            position += size
            if let text = .unicode.tryFind(code)
            {
                item.text += text.value
            }

            var width = .codeWidth(.cidMap.cid(code)) * fontSize + charSpacing
            advance += width
            if size == 1 and code == 32
            {
                width   += wordSpacing
                advance += wordSpacing
            }

            item.textCodes.add(code)
            item.textAdvances.add(width)
        }

        return advance
    }

    // A vertical origin locates the glyph's horizontal baseline relative to the text position.
    private mtd const decodeVerticalRun(bytes: string, fontSize, charSpacing: f32, item: *Item)->f32
    {
        var cursor:   u64
        var position: f32
        let count = bytes.count / 2
        item.textCodes.reserve(count)
        item.textAdvances.reserve(count)
        var offsets: Array!{Math.Point}
        offsets.reserve(count)
        while cursor + 1 < bytes.count
        {
            var code = (cast(u32, bytes[cursor]) << 8) | bytes[cursor + 1]
            cursor += 2
            if .writingMode == .VerticalGbAscii and
               code >= 0xD800 and
               code <= 0xDBFF and
               cursor + 1 < bytes.count
            {
                let low = (cast(u32, bytes[cursor]) << 8) | bytes[cursor + 1]
                if low >= 0xDC00 and low <= 0xDFFF
                {
                    code   = (code << 16) | low
                    cursor += 2
                }
            }

            let metric  = .verticalMetric(code)
            let advance = metric.advance * fontSize + charSpacing
            item.text += .codeText(code)
            item.textCodes.add(code)
            item.textAdvances.add(-advance)
            offsets.add({-metric.originX * fontSize, metric.originY * fontSize - position})
            position += advance
        }

        if offsets.count
        {
            item.verticalOffsets = #move VerticalOffsets.create(#move offsets)
        }

        return position
    }

    // Decodes one shown string, retaining the font addresses and advances used to draw it.
    // Accumulate the text matrix advance in the same order as the individual PDF operations.
    mtd const decodeRun(bytes: string, fontSize, charSpacing, wordSpacing: f32, item: *Item)->f32
        where ends item.textAdvances
        where ends item.textCodes
    {
        if .usesVerticalText()
        {
            return .decodeVerticalRun(bytes, fontSize, charSpacing, item)
        }

        if .cidMap.isActive()
        {
            return .decodeMappedRun(bytes, fontSize, charSpacing, wordSpacing, item)
        }

        let size       = Math.max(.codeBytes, 1)
        let count      = bytes.count / size
        var runAdvance = 0.0_f32
        var pos        = 0_u64
        item.textCodes.reserve(count)
        item.textAdvances.reserve(count)
        for _ in count
        {
            var code = 0_u32
            for i in size
            {
                code = code << 8 | bytes[pos + i]
            }

            pos += size

            let mapped = .unicode.tryFind(code)
            if mapped
            {
                item.text += mapped.value
            }
            else
            {
                let value = .runeOf(code)
                if value
                {
                    item.text.append(value)
                }
            }

            var advance = .codeWidth(code) * fontSize + charSpacing
            runAdvance += advance

            // Word spacing applies to single-byte code 32, regardless of its Unicode mapping.
            if size == 1 and code == 32
            {
                advance    += wordSpacing
                runAdvance += wordSpacing
            }

            item.textCodes.add(code)
            item.textAdvances.add(advance)
        }

        return runAdvance
    }
}

// Reads one font dictionary into the resource a decoded page keeps.
internal func decodeFontResource(parser: *PdfParser, fontId: u32, name: string, decode: PageDecode)->FontResource fail
{
    var result: #returntype
    result.objectId = fontId
    result.name     = name
    result.baseName = parser.name(parser.dict(fontId, "BaseFont"))

    let match = StandardFont.fromBaseName(result.baseName.toString())
    result.standard    = match.font
    result.hasStandard = match.found

    // A composite font keeps its metrics and its descriptor one level down, in the single
    // descendant CIDFont, and addresses glyphs with two-byte codes.
    var metrics = fontId
    let subtype = parser.name(parser.dict(fontId, "Subtype"))
    if subtype == "Type3"
    {
        readType3Font(parser, ref result, fontId)
    }
    else if subtype == "Type0"
    {
        result.codeBytes    = 2
        result.defaultWidth = 1
        let encodingName = parser.name(parser.dict(fontId, "Encoding"))
        result.identityHorizontal = encodingName == "Identity-H"
        if encodingName == "Identity-V"
        {
            result.writingMode = .VerticalIdentity
        }

        let descendants = parser.dict(fontId, "DescendantFonts")
        if descendants != InvalidNode and
           parser.nodes[descendants].kind == .Array and
           parser.nodes[descendants].values.count
        {
            let cid = parser.resolve(parser.nodes[descendants].values[0])
            if cid != InvalidNode
            {
                metrics = cid
                result.defaultWidth = cast(f32, parser.number(parser.dict(cid, "DW"), 1000.0)) / 1000.0
                readCidWidths(parser, ref result, parser.dict(cid, "W"))

                if parser.name(parser.dict(cid, "Subtype")) == "CIDFontType2"
                {
                    let collection = parser.dict(cid, "CIDSystemInfo")
                    if encodingName == "UniGB-UTF16-V" and
                       parser.stringValue(parser.dict(collection, "Registry")) == "Adobe" and
                       parser.stringValue(parser.dict(collection, "Ordering")) == "GB1"
                    {
                        result.writingMode = .VerticalGbAscii
                    }

                    let encoding = parser.dict(fontId, "Encoding")
                    if encoding != InvalidNode and
                       parser.nodes[encoding].kind == .Dictionary and
                       isIdentityCidCollection(parser, parser.dict(cid, "CIDSystemInfo")) and
                       parser.dictRaw(parser.dict(fontId, "ToUnicode"), "UseCMap") == InvalidNode
                    {
                        catch { result.cidMap = #move try readFontCidMap(parser, encoding) }
                    }

                    let mapping = parser.dict(cid, "CIDToGIDMap")
                    if mapping == InvalidNode or (parser.nodes[mapping].kind == .Name and parser.nodes[mapping].text == "Identity")
                    {
                        result.identityGlyphs = true
                    }
                    else if parser.nodes[mapping].kind != .Name
                    {
                        let bytes = #move try parser.decodeStream(mapping)
                        result.glyphIndices.reserve(bytes.count / 2)
                        for i in bytes.count / 2
                        {
                            result.glyphIndices.add(cast(u32, bytes[i * 2]) << 8 | bytes[i * 2 + 1])
                        }
                    }
                }
                else
                {
                    // A CIDFontType0 descendant wraps a CID-keyed CFF, whose charset maps
                    // identifiers to glyphs; the identity of the two is never assumed.
                    result.cidKeyed = true
                }

                if result.usesVerticalText()
                {
                    readCidVerticalMetrics(parser, ref result, cid)
                }
            }
        }
    }

    readEncoding(parser, ref result, parser.dictRaw(fontId, "Encoding"))
    readSimpleWidths(parser, ref result, metrics)

    let descriptor = parser.dict(metrics, "FontDescriptor")
    readDescriptorTraits(parser, ref result, descriptor)
    if descriptor != InvalidNode
    {
        let missing = parser.dict(descriptor, "MissingWidth")
        if missing != InvalidNode
        {
            result.defaultWidth = cast(f32, parser.number(missing)) / 1000.0
        }

        result.pendingProgramDescriptor = descriptor
        if decode == .Complete
        {
            try loadFontProgram(parser, ref result)
        }
    }

    applySymbolEncoding(parser, ref result, subtype, descriptor)

    let toUnicode = parser.dict(fontId, "ToUnicode")
    if toUnicode != InvalidNode
    {
        var cmap = #move try parser.decodeStream(toUnicode)
        readToUnicode(ref result, cmap.toSlice())
        if result.cidMap.isActive()
        {
            result.cidMap.setUnicode(#move cmap)
        }
    }

    return result
}

// Bits of the `/Flags` entry of a font descriptor this module reads.
private const FlagFixedPitch = 1_u32 << 0
private const FlagSerif      = 1_u32 << 1
private const FlagSymbolic   = 1_u32 << 2
private const FlagItalic     = 1_u32 << 6
private const FlagForceBold  = 1_u32 << 18

// Reads the traits that decide which substitute face stands in for a font.
//
// A document that embeds no program still says what the font looked like, and honouring
// that is the difference between a serif page rendered as a serif page and one silently
// reset to the renderer's default face.
private func readDescriptorTraits(parser: *PdfParser, font: *FontResource, descriptor: u32)
{
    let flags = cast(u32, parser.integer(parser.dict(descriptor, "Flags"), 0))
    font.fixedPitch = (flags & FlagFixedPitch) != 0
    font.serif      = (flags & FlagSerif) != 0
    font.symbolic   = (flags & FlagSymbolic) != 0
    font.italic     = (flags & FlagItalic) != 0 or parser.number(parser.dict(descriptor, "ItalicAngle"), 0) != 0
    font.bold       = (flags & FlagForceBold) != 0 or parser.number(parser.dict(descriptor, "StemV"), 0) >= 120

    // The base name is the writer's own description of the face and outranks the flags,
    // which many producers leave at their defaults.
    let baseName = font.baseName
    if baseName.contains(cast(string, "Bold"))
    {
        font.bold = true
    }

    if baseName.contains(cast(string, "Italic")) or baseName.contains(cast(string, "Oblique"))
    {
        font.italic = true
    }

    if baseName.contains(cast(string, "Times")) or
       baseName.contains(cast(string, "Roman")) or
       baseName.contains(cast(string, "Georgia")) or
       baseName.contains(cast(string, "Serif"))
    {
        font.serif = true
    }

    if baseName.contains(cast(string, "Courier")) or baseName.contains(cast(string, "Mono"))
    {
        font.fixedPitch = true
    }
}

private func readCidDescriptor(parser: *PdfParser, descriptor: u32, result: *CidFontDescriptor)->bool
{
    let box = parser.dict(descriptor, "FontBBox")
    if box == InvalidNode or parser.nodes[box].kind != .Array or parser.nodes[box].values.count != 4
    {
        return false
    }

    for index in 4
    {
        let value = parser.nodes[box].values[index]
        result.bounds[index] = cast(f32, parser.number(value))
    }

    result.flags       = cast(u32, parser.integer(parser.dict(descriptor, "Flags"), 0))
    result.ascent      = cast(f32, parser.number(parser.dict(descriptor, "Ascent")))
    result.descent     = cast(f32, parser.number(parser.dict(descriptor, "Descent")))
    result.capHeight   = cast(f32, parser.number(parser.dict(descriptor, "CapHeight"), result.ascent))
    result.italicAngle = cast(f32, parser.number(parser.dict(descriptor, "ItalicAngle")))
    result.stemV       = cast(f32, parser.number(parser.dict(descriptor, "StemV")))
    return true
}

// Completes a font whose metrics were read before the page needed its outlines.
internal func loadFontProgram(parser: *PdfParser, font: *FontResource) fail
    where ends parser
{
    let descriptor = font.pendingProgramDescriptor
    if descriptor == InvalidNode
    {
        return
    }

    try readFontProgram(parser, font, descriptor)
    if (font.identityHorizontal or font.cidMap.isActive()) and font.program == .TrueType
    {
        font.hasCidDescriptor = readCidDescriptor(parser, descriptor, ref font.cidDescriptor)
    }

    font.pendingProgramDescriptor = InvalidNode
}

// Reads the embedded font program, whichever of the three forms a descriptor stores it in.
private func readFontProgram(parser: *PdfParser, font: *FontResource, descriptor: u32) fail
{
    let file2 = parser.dict(descriptor, "FontFile2")
    if file2 != InvalidNode
    {
        font.programData = #move try decodeEmbeddedProgram(parser, file2)
        font.program     = .TrueType
        return
    }

    let file3 = parser.dict(descriptor, "FontFile3")
    if file3 != InvalidNode
    {
        let isOpenType = parser.name(parser.dict(file3, "Subtype")) == "OpenType"
        font.programData = #move try decodeEmbeddedProgram(parser, file3)

        // An OpenType wrapper may carry either outline flavour; the loader tells them
        // apart from the file itself, so the distinction that matters here is only
        // whether glyphs are addressed by name.
        font.program = isOpenType ? .TrueType : .Cff
        return
    }

    let file1 = parser.dict(descriptor, "FontFile")
    if file1 != InvalidNode
    {
        font.programData = #move try decodeEmbeddedProgram(parser, file1)
        font.program     = .Type1
    }
}

// More than one font dictionary can name the same program stream.
private func decodeEmbeddedProgram(parser: *PdfParser, streamId: u32)->FontProgram fail
{
    if let cached = parser.fontPrograms.tryFind(streamId)
    {
        return cached.value
    }

    var bytes = #move try parser.decodeStream(streamId)
    var result: #returntype
    if bytes.count
    {
        result.key = Format.toString("pdf-font-%{X08}", Hash.Crc32.compute(bytes.toSlice()))
        if parser.retainEncodedStreams and
           bytes.count >= 4 and
           isSingleTrueTypeProgram(bytes.toSlice()) and
           parser.dict(streamId, "DecodeParms") == InvalidNode
        {
            let filter = parser.name(parser.dict(streamId, "Filter"))
            if filter == "FlateDecode" or filter == "Fl"
            {
                let raw = parser.nodes[streamId].stream
                if raw.count and raw.count < bytes.count
                {
                    var flate: Array!{u8} = raw
                    result.flate = #move SharedBytes.create(#move flate)
                }
            }
        }

        result.bytes = #move SharedBytes.create(#move bytes)
    }

    parser.fontPrograms[streamId] = result
    return #move result
}

private func readType3Font(parser: *PdfParser, font: *FontResource, fontId: u32)
{
    let procs  = parser.dict(fontId, "CharProcs")
    let matrix = parser.dict(fontId, "FontMatrix")
    if procs == InvalidNode or
       parser.nodes[procs].kind != .Dictionary or
       matrix == InvalidNode or
       parser.nodes[matrix].kind != .Array or
       parser.nodes[matrix].values.count != 6
    {
        return
    }

    var values: [6] f32
    for value, index in parser.nodes[matrix].values
    {
        let id = parser.resolve(value)
        if id == InvalidNode or (parser.nodes[id].kind != .Integer and parser.nodes[id].kind != .Real)
        {
            return
        }

        values[index] = cast(f32, parser.nodes[id].real)
        if not Math.isFinite(values[index])
        {
            return
        }
    }

    // Keep the glyph-space advance horizontal. The text matrix and page CTM can still rotate it.
    if values[0] <= 0 or values[1] != 0 or values[2] != 0 or values[3] <= 0
    {
        return
    }

    font.type3CharProcs = procs
    font.type3Matrix    = Transform2{values[0], 0, 0, values[3], values[4], values[5]}
}

private func readSimpleWidths(parser: *PdfParser, font: *FontResource, metricsId: u32)
{
    let firstChar = parser.integer(parser.dict(metricsId, "FirstChar"), -1)
    let widthsId  = parser.dict(metricsId, "Widths")
    if firstChar < 0 or widthsId == InvalidNode or parser.nodes[widthsId].kind != .Array
    {
        return
    }

    for value, index in parser.nodes[widthsId].values
    {
        let width = cast(f32, parser.number(value))
        let scale = font.type3Matrix.m11
        font.widths[cast(u32, firstChar) + cast(u32, index)] = font.type3CharProcs != InvalidNode and scale != 0.001 ? width * scale : width / 1000.0
    }
}

// Reads the `/W` array of a CIDFont, which alternates between a list form and a range form.
private func readCidWidths(parser: *PdfParser, font: *FontResource, widthsId: u32)
{
    if widthsId == InvalidNode or parser.nodes[widthsId].kind != .Array
    {
        return
    }

    let values = parser.nodes[widthsId].values
    var index  = 0_u64
    while index < values.count
    {
        let first = parser.integer(values[index])
        index += 1
        if index >= values.count or first < 0
        {
            return
        }

        let listId = parser.resolve(values[index])
        if listId != InvalidNode and parser.nodes[listId].kind == .Array
        {
            for value, offset in parser.nodes[listId].values
            {
                font.widths[cast(u32, first) + cast(u32, offset)] = cast(f32, parser.number(value)) / 1000.0
            }

            index += 1
            continue
        }

        let last = parser.integer(values[index])
        index += 1
        if index >= values.count or last < first or last - first > 65_535
        {
            return
        }

        let width = cast(f32, parser.number(values[index])) / 1000.0
        index += 1
        for code in cast(u32, first) to cast(u32, last)
        {
            font.widths[code] = width
        }
    }
}

private func verticalNumber(parser: *PdfParser, node: u32, fallback: f32)->f32
{
    let number = parser.number(node, Swag.F64.Max)
    return Math.abs(number) <= 1_000_000 ? cast(f32, number) / 1000 : fallback
}

private func readVerticalMetric(parser: *PdfParser, values: [..] const u32, fallback: VerticalMetric)->VerticalMetric
{
    return {verticalNumber(parser, values[0], fallback.advance),
            verticalNumber(parser, values[1], fallback.originX),
            verticalNumber(parser, values[2], fallback.originY)}
}

// Both list and range forms store the vertical advance followed by the two origin components.
private func readCidVerticalMetrics(parser: *PdfParser, font: *FontResource, metricsId: u32)
{
    let defaults = parser.dict(metricsId, "DW2")
    if defaults != InvalidNode and
       parser.nodes[defaults].kind == .Array and
       parser.nodes[defaults].values.count == 2
    {
        let values = parser.nodes[defaults].values
        font.verticalOriginY = verticalNumber(parser, values[0], font.verticalOriginY)
        font.verticalAdvance = verticalNumber(parser, values[1], font.verticalAdvance)
    }

    let widths = parser.dict(metricsId, "W2")
    if widths == InvalidNode or parser.nodes[widths].kind != .Array
    {
        return
    }

    let values    = parser.nodes[widths].values
    var index: u64
    var remaining = 65_536_u64
    while index + 1 < values.count
    {
        let first = parser.integer(values[index], -1)
        let next  = parser.resolve(values[index + 1])
        if first < 0 or first > 65_535
        {
            return
        }

        if next != InvalidNode and parser.nodes[next].kind == .Array
        {
            let list  = parser.nodes[next].values
            let count = list.count / 3
            if list.count % 3 or count > remaining or count > cast(u64, 65_536 - first)
            {
                return
            }

            for offset in count
            {
                let cid      = cast(u32, first) + cast(u32, offset)
                let fallback = VerticalMetric{font.verticalAdvance, font.codeWidth(cid) * 0.5, font.verticalOriginY}
                font.verticalMetrics[cid] = readVerticalMetric(parser, list[offset * 3 to], fallback)
            }

            remaining -= count
            index     += 2
            continue
        }

        let last = parser.integer(next, -1)
        if values.count - index < 5 or
           last < first or
           last > 65_535 or
           cast(u64, last - first + 1) > remaining
        {
            return
        }

        let fallback = VerticalMetric{font.verticalAdvance, font.codeWidth(cast(u32, first)) * 0.5, font.verticalOriginY}
        let metric   = readVerticalMetric(parser, values[index + 2 to], fallback)
        for cid in cast(u32, first) to cast(u32, last)
        {
            font.verticalMetrics[cid] = metric
        }

        remaining -= cast(u64, last - first + 1)
        index     += 5
    }
}

private func readEncoding(parser: *PdfParser, font: *FontResource, encodingRaw: u32)
{
    let encodingId = parser.resolve(encodingRaw)
    if encodingId == InvalidNode
    {
        return
    }

    if parser.nodes[encodingId].kind == .Name
    {
        applyBaseEncoding(font, parser.nodes[encodingId].text.toString())
        return
    }

    if parser.nodes[encodingId].kind != .Dictionary
    {
        return
    }

    let baseName = parser.name(parser.dict(encodingId, "BaseEncoding"))
    if baseName.count
    {
        applyBaseEncoding(font, baseName)
    }

    // `/Differences` alternates a starting code with the glyph names that follow it.
    let differencesId = parser.dict(encodingId, "Differences")
    if differencesId == InvalidNode or parser.nodes[differencesId].kind != .Array
    {
        return
    }

    var code = 0_u32
    for value in parser.nodes[differencesId].values
    {
        let id = parser.resolve(value)
        if id == InvalidNode
        {
            continue
        }

        if parser.nodes[id].kind == .Integer
        {
            let start = parser.nodes[id].integer
            if start >= 0 and start <= Swag.U16.Max
            {
                code = cast(u32, start)
            }

            continue
        }

        if parser.nodes[id].kind != .Name
        {
            continue
        }

        // The name is what addresses a PostScript program; the character it stands for is
        // only what the text extracts as, and may well be unknown.
        let name      = parser.nodes[id].text.toString()
        let glyph     = TrueType.glyphNameRune(name)
        var glyphName = #move String.from(name)
        font.glyphNames[code] = #move glyphName
        if glyph
        {
            font.encoding[code] = glyph
        }

        code += 1
    }
}

// A Symbol or ZapfDingbats font without a program spells its codes with the encoding built
// into that standard face, whatever Latin encoding it names. `/Differences` still wins.
// With a program, or as a composite or Type3 font, the name says nothing about the codes.
private func applySymbolEncoding(parser: *PdfParser, font: *FontResource, subtype: string, descriptor: u32)
{
    if not font.hasStandard or not font.standard.isSymbolic()
    {
        return
    }

    let embedded = descriptor != InvalidNode and
                   (parser.dictRaw(descriptor, "FontFile") != InvalidNode or
                    parser.dictRaw(descriptor, "FontFile2") != InvalidNode or
                    parser.dictRaw(descriptor, "FontFile3") != InvalidNode)
    if embedded or subtype == "Type0" or subtype == "Type3"
    {
        font.standard    = .Helvetica
        font.hasStandard = false
        return
    }

    font.baseEncoding = font.standard == .Symbol ? BaseEncoding.Symbol : .ZapfDingbats
}

private func applyBaseEncoding(font: *FontResource, name: string)
{
    switch name
    {
    case "WinAnsiEncoding":          font.baseEncoding = .WinAnsi
    case "MacRomanEncoding":         font.baseEncoding = .MacRoman
    case "StandardEncoding", "PDFDocEncoding", "MacExpertEncoding": font.baseEncoding = .Standard
    case "Identity-H", "Identity-V": font.codeBytes = 2
    }
}

// Sections of a `/ToUnicode` CMap this reader understands.
private enum CMapSection
{
    None
    CodeSpace
    Char
    Range
}

// Reads a `/ToUnicode` CMap.
//
// Only the sections that describe a code-to-text mapping are interpreted; the PostScript
// scaffolding around them is skipped as unknown words.
//
// Nothing here decides how wide a character code is. That is a property of the font — one byte
// for a simple font, whatever its encoding CMap declares for a composite one — and it is already
// settled before this map is read. The map itself is only a table for extracting text, and the
// writers that produce most documents give a simple font's map the two-byte codespace of an
// identity encoding while writing its codes one byte wide. Reading a width from it turns every
// single-byte show string into no text at all, which is a page that silently loses its words.
private func readToUnicode(font: *FontResource, bytes: [..] const u8)
{
    var scanner = PdfParser{bytes: bytes}
    var pending: Array!{u32}
    var section = CMapSection.None
    while scanner.pos < bytes.count
    {
        scanner.skip()
        if scanner.pos >= bytes.count
        {
            break
        }

        // The PostScript scaffolding around the mapping sections carries dictionaries and
        // strings of its own, so anything that does not parse is stepped over rather than
        // ending the scan.
        if scanner.startsWith("<<") or scanner.startsWith(">>")
        {
            scanner.pos += 2
            continue
        }

        let mark = scanner.pos
        let c    = bytes[mark]
        if c == '<'
        {
            var hexErrorOutcome: Swag.Error
            var id: #decltype(expect scanner.parseHexString())
            catch { id = try scanner.parseHexString() } into hexErrorOutcome
            let hexError = hexErrorOutcome.value()
            if hexError != null
            {
                scanner.pos = mark + 1
            }
            else
            {
                pending.add(id)
            }

            continue
        }

        if c == '['
        {
            var arrayErrorOutcome: Swag.Error
            var id: #decltype(expect scanner.parseArray())
            catch { id = try scanner.parseArray() } into arrayErrorOutcome
            let arrayError = arrayErrorOutcome.value()
            if arrayError != null
            {
                scanner.pos = mark + 1
            }
            else
            {
                pending.add(id)
            }

            continue
        }

        if isDelimiter(c)
        {
            scanner.pos += 1
            continue
        }

        let start = scanner.pos
        while scanner.pos < bytes.count and not isDelimiter(bytes[scanner.pos])
        {
            scanner.pos += 1
        }

        let word = cast(string, Swag.makeSlice(bytes.buffer + start, scanner.pos - start))
        switch word
        {
        case "begincodespacerange":
            pending.clear()
            section = .CodeSpace

        case "beginbfchar":
            pending.clear()
            section = .Char

        case "beginbfrange":
            pending.clear()
            section = .Range

        case "endcodespacerange":
            pending.clear()
            section = .None

        case "endbfchar":
            if section == .Char
            {
                applyCMapChars(font, ref scanner, pending.toSlice())
            }

            pending.clear()
            section = .None

        case "endbfrange":
            if section == .Range
            {
                applyCMapRanges(font, ref scanner, pending.toSlice())
            }

            pending.clear()
            section = .None
        }
    }
}

private func applyCMapChars(font: *FontResource, scanner: *PdfParser, pending: [..] const u32)
{
    for i in pending.count / 2
    {
        let source = ref scanner.nodes[pending[i * 2]]
        let target = ref scanner.nodes[pending[i * 2 + 1]]
        if source.kind != .String or target.kind != .String
        {
            continue
        }

        var decoded = #move Text.decode(cast([..] const u8, target.text.toString()), .Utf16Be)
        font.unicode[cmapCode(source.text.toString())] = #move decoded
    }
}

private func applyCMapRanges(font: *FontResource, scanner: *PdfParser, pending: [..] const u32)
{
    for i in pending.count / 3
    {
        let low  = ref scanner.nodes[pending[i * 3]]
        let high = ref scanner.nodes[pending[i * 3 + 1]]
        let dest = ref scanner.nodes[pending[i * 3 + 2]]
        if low.kind != .String or high.kind != .String
        {
            continue
        }

        let first = cmapCode(low.text.toString())
        let last  = cmapCode(high.text.toString())
        if first > last or last - first > 65_535
        {
            continue
        }

        // The list form gives one destination per code; the scalar form gives the first
        // destination and increments its last UTF-16 unit across the range.
        if dest.kind == .Array
        {
            for value, offset in dest.values where offset <= cast(u64, (last - first))
            {
                let entry = ref scanner.nodes[value]
                if entry.kind == .String
                {
                    var decoded = #move Text.decode(cast([..] const u8, entry.text.toString()), .Utf16Be)
                    font.unicode[first + cast(u32, offset)] = #move decoded
                }
            }

            continue
        }

        if dest.kind != .String or dest.text.length < 2
        {
            continue
        }

        if dest.text.length > 2
        {
            var decoded = #move Text.decode(cast([..] const u8, dest.text.toString()), .Utf16Be)
            font.unicode[first] = #move decoded
            continue
        }

        let base = cmapCode(dest.text.toString())
        for code in first to last
        {
            var builder: StrConv.StringBuilder
            builder.appendRune(cast(rune, (base + code - first)))
            var decoded = #move builder.toString()
            font.unicode[code] = #move decoded
        }
    }
}

private func cmapCode(bytes: string)->u32
{
    var result = 0_u32
    for value in cast([..] const u8, bytes)
    {
        result = result << 8 | value
    }

    return result
}
