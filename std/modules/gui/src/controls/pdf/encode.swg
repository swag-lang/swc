#global namespace Pdf

using Core, Core.Errors, Core.Math, Pixel, Swag

private const CatalogObject = 1_u32
private const PagesObject   = 2_u32
private const InfoObject    = 3_u32

internal const MinBorrowedStreamSize = 65536

private struct ImageObject
{
    number:      u32
    firstUse:    bool
    stencilTint: u32
    aliasIndex:  u32
}

private struct ImageSource
{
    number:  u32
    #[Swag.View]
    image:   *const Image
    #[Swag.View]
    encoded: *const EncodedImageStream
}

private struct ImageSources
{
    byChecksum:    HashTable!{u32, ImageSource}
    byImage:       HashTable!{u64, u32}
    byLength:      HashTable!{u64, ImageSource}
    #[Swag.View]
    pendingImage:  maybe *const Image
    #[Swag.View]
    pendingStream: maybe *const EncodedImageStream
    pendingNumber: u32
    encodedBytes:  u64
    borrowStreams: bool
}

internal struct PageObjects
{
    page:    u32
    content: u32
    images:  Array!{ImageObject}
}

// One image reduced to gray, RGB, or indexed samples and any coverage.
private struct EncodedImage
{
    samples:          Array!{u8}
    alpha:            Array!{u8}
    palette:          Array!{u8}
    bitsPerComponent: u8 = 8
    alphaBits:        u8 = 8
    isGray:           bool
}

private struct PaintStates
{
    values: Array!{u32}
    slots:  HashTable!{u32, u32}
}

private struct PendingStream
{
    bufferOffset: u64
    bytes:        [..] const u8 = []
    owned:        Array!{u8}
}

internal struct CidFontUse
{
    #[Swag.View]
    resource: *const FontResource
    object:   u32
}

private struct WrittenFontProgram
{
    object:   u32
    #[Swag.View]
    resource: *const FontResource
}

internal struct Writer
{
    fontPrograms:       HashTable!{String, WrittenFontProgram}
    shareFontPrograms:  bool
    shareStandardFonts: bool
    standardFontObject: u32
    bytes:              Array!{u8}
    offsets:            Array!{u64}
    streams:            Array!{PendingStream}
    streamBytes:        u64
    flushed:            u64
    zlib:               Compress.ZLib
    borrowStreams:      bool
    mediaSize:          Math.Point
    mediaBox:           String
}

#[Swag.Inline]
private func writePdfUnsigned(end: [*] u8, value: u64)->[*] u8
{
    var start  = end
    var number = value
    for
    {
        start       -= 1
        deref start = '0'_u8 + cast(u8, number % 10)
        number      /= 10
        if not number
        {
            return start
        }
    }
}

private impl Writer
{
    mtd append(text: string)
    {
        .bytes.add(cast([..] const u8, text))
    }

    mtd appendUnsigned(number: u64)
    {
        var digits: [20] u8
        let end   = cast([*] u8, ref digits[0]) + digits.count
        let start = writePdfUnsigned(end, number)
        .append(Swag.makeString(start, cast(u64, end - start)))
    }

    mtd appendReference(number: u32)
    {
        .appendUnsigned(number)
        .append(" 0 R")
    }

    mtd const position()->u64 => .flushed + .bytes.count + .streamBytes

    mtd flush(file: *File.FileStream) fail
    {
        let buffered = .bytes.toSlice()
        var offset: u64
        for ref stream in .streams
        {
            if offset < stream.bufferOffset
            {
                try file.writeAll(buffered[offset until stream.bufferOffset])
            }

            try file.writeAll(stream.bytes)
            offset = stream.bufferOffset
        }

        try file.writeAll(buffered[offset until buffered.count])
        .flushed     += buffered.count + .streamBytes
        .streamBytes = 0
        .bytes.clear()
        .streams.clear()
    }

    mtd beginObject(number: u32)
    {
        if number >= .offsets.count
        {
            .offsets.resize(cast(u64, number) + 1)
        }

        .offsets[number] = .position()
        .appendUnsigned(number)
        .append(" 0 obj\n")
    }

    mtd endObject()
    {
        .append("endobj\n")
    }

    mtd beginStream(number: u32, count: u64, dictionary: string)
    {
        .beginObject(number)
        .append("<< ")
        if dictionary.count
        {
            .append(dictionary)
            .append(" ")
        }

        .append("/Length ")
        .appendUnsigned(count)
        .append(" >>\nstream\n")
    }

    mtd appendStreamPart(data: [..] const u8, borrow: bool)
    {
        if borrow
        {
            .streams.add({bufferOffset: .bytes.count, bytes: data})
            .streamBytes += data.count
        }
        else
        {
            .bytes.add(data)
        }
    }

    mtd endStream()
    {
        .append("\nendstream\n")
        .endObject()
    }

    mtd streamObject(number: u32, data: [..] const u8, dictionary: string, borrow = false)
    {
        .beginStream(number, data.count, dictionary)
        .appendStreamPart(data, borrow)
        .endStream()
    }

    mtd streamObject(number: u32, chunks: *Compress.ZLibChunks, dictionary: string)
    {
        let count = chunks.byteCount()
        .beginStream(number, count, dictionary)
        if not .borrowStreams and chunks.count() > 1
        {
            // The contiguous result can reserve space for all the chunks at once.
            .bytes.grow(.bytes.count + count + 32)
        }

        for index in chunks.count()
        {
            var bytes       = #move chunks.movePart(index)
            let deferStream = .borrowStreams and bytes.count >= MinBorrowedStreamSize
            .appendStreamPart(bytes.toSlice(), deferStream)
            if deferStream
            {
                .streams[.streams.count - 1].owned = #move bytes
            }
        }

        .endStream()
    }
}

internal func appendPdfNumber(result: *String, value: f32)
{
    let magnitude = Math.abs(value)
    if not (magnitude < 1e9)
    {
        var text = Format.toString("%{f4}", value)
        while text.endsWith("0")
        {
            text.removeBack(1)
        }

        if text.endsWith(".")
        {
            text.removeBack(1)
        }

        result.append(text.toString())
        return
    }

    // Scaling a 24-bit significand by 10,000 is exact in f64. Round ties to even.
    let scaled    = cast(f64, magnitude) * 10000.0
    let truncated = cast(s64, scaled)
    var units     = cast(u64, truncated)
    let remainder = scaled - cast(f64, truncated)
    if remainder > 0.5 or (remainder == 0.5 and units & 1 != 0)
    {
        units += 1
    }

    var digits: [16] u8
    var start      = cast(u64, digits.count)
    var end        = start
    let fractional = units % 10000
    if fractional
    {
        const Pairs = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899"
        let first = fractional / 100 * 2
        let last  = fractional % 100 * 2
        start             -= 5
        digits[start]     = '.'_u8
        digits[start + 1] = Pairs[first]
        digits[start + 2] = Pairs[first + 1]
        digits[start + 3] = Pairs[last]
        digits[start + 4] = Pairs[last + 1]
        while digits[end - 1] == '0'
        {
            end -= 1
        }
    }

    var whole = units / 10000
    for
    {
        start         -= 1
        digits[start] = '0'_u8 + cast(u8, whole % 10)
        whole         /= 10
        if not whole
        {
            break
        }
    }

    if value < 0
    {
        start         -= 1
        digits[start] = '-'_u8
    }

    result.append(Swag.makeString(ref digits[start], end - start))
}

internal func pdfNumber(value: f32)->String
{
    var result: #returntype
    appendPdfNumber(ref result, value)
    return result
}

internal func appendPdfPoint(result: *String, point: Vector2, suffix: string)
{
    appendPdfNumber(result, point.x)
    deref result += ' '
    appendPdfNumber(result, point.y)
    deref result += suffix
}

private func appendPdfMatrix(result: *String, transform: Transform2)
{
    appendPdfPoint(result, {transform.m11, -transform.m12}, " ")
    appendPdfPoint(result, {-transform.m21, transform.m22}, " ")
}

internal func windows1252Byte(c: rune)->s32
{
    if c <= 0x7F or (c >= 0xA0 and c <= 0xFF)
    {
        return cast(s32, c)
    }

    for value in 0x80_u32 to 0x9F where Text.windows1252Rune(cast(u8, value)) == c
    {
        return cast(s32, value)
    }

    return -1
}

// URI dictionary strings carry the original bytes instead of PDF text-string encoding.
private func appendPdfByteString(result: *String, bytes: string)
{
    deref result += '<'
    for i in bytes.count
    {
        appendHexByte(result, bytes[i])
    }

    deref result += '>'
}

private func appendPdfString(result: *String, text: string) fail
{
    deref result += '('
    var first, offset: u64
    while offset < text.count
    {
        let byte = text[offset]
        if byte < 0x80 and
           byte != '(' and
           byte != ')' and
           byte != '\\' and
           byte != '\n' and
           byte != '\r' and
           byte != '\t'
        {
            offset += 1
            continue
        }

        deref result += text[first until offset]
        switch byte
        {
        case '(', ')', '\\':
            deref result += '\\'
            deref result += byte
            offset       += 1

        case '\n':
            deref result += "\\n"
            offset       += 1

        case '\r':
            deref result += "\\r"
            offset       += 1

        case '\t':
            deref result += "\\t"
            offset       += 1

        default:
            let {c, eat} = Utf8.decodeRune(text[offset until text.count])
            let encoded  = windows1252Byte(c)
            if encoded < 0
            {
                fail UnsupportedFormatError{"PDF text output cannot encode this Unicode character"}
            }

            deref result += cast(u8, encoded)
            offset       += eat
        }

        first = offset
    }

    deref result += text[first until text.count]
    deref result += ')'
}

private struct PdfColorToken
{
    bytes:  [6] u8
    length: u8
}

private func buildPdfColorTokens()->[256] PdfColorToken
{
    var result: #returntype
    for sample in result.count
    {
        let text  = pdfNumber(cast(f32, sample) / 255.0)
        let token = ref result[sample]
        Swag.require(text.count <= token.bytes.count)
        token.length = cast(u8, text.count)
        Memory.copy(token.bytes.buffer, text.toString().buffer, text.count)
    }

    return result
}

private const PdfColorTokens = #run buildPdfColorTokens()

private func appendColor(result: *String, color: Color, stroke: bool)
{
    var command: [24] u8
    var size:    u64
    for sample in [color.r, color.g, color.b]
    {
        let token = ref PdfColorTokens[sample]
        Memory.copy(command.buffer + size, token.bytes.buffer, token.bytes.count)
        size += cast(u64, token.length)
        command[size] = ' '
        size += 1
    }

    command[size]     = stroke ? 'R'_u8 : 'r'_u8
    command[size + 1] = stroke ? 'G'_u8 : 'g'_u8
    command[size + 2] = '\n'
    deref result      += Swag.makeString(command.buffer, size + 3)
}

private func appendStrokeStyle(result: *String, item: *const Item)
{
    var cap: u32
    switch item.strokeStyle.cap
    {
    case .Butt:   cap = 0
    case .Round:  cap = 1
    case .Square: cap = 2
    }

    var join: u32
    switch item.strokeStyle.join
    {
    case .Miter: join = 0
    case .Round: join = 1
    case .Bevel: join = 2
    }

    let commands: [8] u8 = ['0'_u8 + cast(u8, cap), ' '_u8, 'J'_u8, '\n'_u8,
                            '0'_u8 + cast(u8, join), ' '_u8, 'j'_u8, '\n'_u8]
    deref result += Swag.makeString(commands.buffer, commands.count)
    appendPdfNumber(result, item.strokeStyle.miterLimit)
    deref result += " M\n["
    for length, index in item.strokeStyle.dashPattern
    {
        if index
        {
            deref result += ' '
        }

        appendPdfNumber(result, length)
    }

    deref result += "] "
    appendPdfNumber(result, item.strokeStyle.dashPhase)
    deref result += " d\n"
}

private func encodedPoint(page: *const Page, transform: Transform2, point: Vector2)->Vector2
{
    let transformed = transform.transformPoint(point)
    return Math.Vector2{transformed.x, page.height - transformed.y}
}

private func sameStrokeStyle(first, second: *const PathStrokeStyle)->bool
{
    return first.cap == second.cap and
           first.join == second.join and
           first.miterLimit == second.miterLimit and
           first.dashPhase == second.dashPhase and
           Slice.equals(first.dashPattern.toSlice(), second.dashPattern.toSlice())
}

private func appendPathGeometry(result: *String, page: *const Page, outline: *const LinePathList, transform: Transform2, omitClosingLine = false)
{
    for index in outline.count()
    {
        let path         = outline.at(index)
        var needsFlatten = false
        for element in path.elements where element.type == .Arc or element.type == .Curve
        {
            needsFlatten = true
            break
        }

        if needsFlatten
        {
            var copy = deref path
            copy.flatten(.High)
            let polygon = copy.flattenedPolygon()
            for point, index in polygon.points
            {
                let encoded = encodedPoint(page, transform, point)
                appendPdfPoint(result, encoded, index == 0 ? " m\n" : " l\n")
            }

            if path.isClosed
            {
                deref result += "h\n"
            }

            continue
        }

        let start        = path.startPoint
        let encodedStart = encodedPoint(page, transform, start)
        appendPdfPoint(result, encodedStart, " m\n")
        var elements = path.elements.toSlice()
        if omitClosingLine and path.isClosed and elements.count > 1
        {
            // The PDF close operator already draws the final line to the start.
            let last = ref elements[elements.count - 1]
            if last.type == .Line and last.position == start
            {
                elements = elements[0 until elements.count - 1]
            }
        }

        var current = start
        for element in elements
        {
            switch element.type
            {
            case .Line:
                let p = encodedPoint(page, transform, element.position)
                appendPdfPoint(result, p, " l\n")

            case .Bezier1:
                let c1x = current.x + 2.0 / 3.0 * (element.p1.x - current.x)
                let c1y = current.y + 2.0 / 3.0 * (element.p1.y - current.y)
                let c2x = element.position.x + 2.0 / 3.0 * (element.p1.x - element.position.x)
                let c2y = element.position.y + 2.0 / 3.0 * (element.p1.y - element.position.y)
                let c1  = encodedPoint(page, transform, Math.Vector2{c1x, c1y})
                let c2  = encodedPoint(page, transform, Math.Vector2{c2x, c2y})
                let p   = encodedPoint(page, transform, element.position)
                appendPdfPoint(result, c1, " ")
                appendPdfPoint(result, c2, " ")
                appendPdfPoint(result, p, " c\n")

            case .Bezier2:
                let c1 = encodedPoint(page, transform, element.p1)
                let c2 = encodedPoint(page, transform, element.p2)
                let p  = encodedPoint(page, transform, element.position)
                appendPdfPoint(result, c1, " ")
                appendPdfPoint(result, c2, " ")
                appendPdfPoint(result, p, " c\n")

            default:
                break
            }

            current = element.position
        }

        if path.isClosed
        {
            deref result += "h\n"
        }
    }
}

private func appendPath(result: *String, page: *const Page, item: *const Item, previous: maybe *const Item)
{
    let fill = item.hasFill and not item.hasAxialShading
    appendPathGeometry(result, page, unwrap item.pathValue(), item.itemTransform(), omitClosingLine: fill and not item.hasStroke)
    if fill
    {
        appendColor(result, item.fillColor, false)
    }

    if item.hasStroke
    {
        const Rgb = 0x00FF_FFFF_u32
        if not previous or (previous.strokeColor.argb & Rgb) != (item.strokeColor.argb & Rgb)
        {
            appendColor(result, item.strokeColor, true)
        }

        if not previous or previous.strokeWidth != item.strokeWidth
        {
            appendPdfNumber(result, item.strokeWidth)
            deref result += " w\n"
        }

        if not previous or not sameStrokeStyle(ref previous.strokeStyle, ref item.strokeStyle)
        {
            appendStrokeStyle(result, item)
        }
    }

    if fill and item.hasStroke
    {
        deref result += item.evenOddFill ? "B*\n" : "B\n"
    }
    else if fill
    {
        deref result += item.evenOddFill ? "f*\n" : "f\n"
    }
    else
    {
        deref result += "S\n"
    }
}

// Returns the index each standard face occupies in the shared font resource dictionary.
private func documentFonts(document: *const Document)->Array!{StandardFont} fail
{
    var result: #returntype
    for page in document.pages
    {
        for item in page.items where item.kind == .Text
        {
            if item.verticalOffsets.hasValues()
            {
                fail UnsupportedFormatError{"PDF writing needs support for vertically placed text"}
            }

            var found = false
            for font in result where font == item.standardFont
            {
                found = true
                break
            }

            if not found
            {
                result.add(item.standardFont)
            }
        }
    }

    return result
}

private func fontSlot(fonts: [..] const StandardFont, font: StandardFont)->u64
{
    for candidate, index in fonts where candidate == font
    {
        return index
    }

    return 0
}

private func appendTextFontSelection(result: *String, slot: u64, cid: bool)
{
    if slot < 10
    {
        let prefix: [7] u8 = ['B'_u8, 'T'_u8, '\n'_u8, '/'_u8, cid ? 'C'_u8 : 'F'_u8, '0'_u8 + cast(u8, slot), ' '_u8]
        deref result += Swag.makeString(prefix.buffer, prefix.count)
    }
    else if cid
    {
        result.appendFormat("BT\n/C% ", slot)
    }
    else
    {
        result.appendFormat("BT\n/F% ", slot)
    }
}

private func appendWriteClip(result: *String, page: *const Page, item: *const Item, ancestors: *Array!{u32})
{
    if item.hasClip
    {
        let rect = item.clip
        appendPdfPoint(result, {rect.x, page.height - rect.bottom()}, " ")
        appendPdfPoint(result, {rect.width, rect.height}, " re W n\n")
    }

    if item.clipPath == InvalidClipPath
    {
        return
    }

    if item.kind == .Image and item.imageClipReady
    {
        // A moved image keeps the effective shape in its own coordinates.
        let leaf = unwrap page.clipPaths[item.clipPath]
        appendPathGeometry(result, page, ref item.imageClip, item.transform)
        deref result += leaf.parent == InvalidClipPath and leaf.evenOdd ? "W* n\n" : "W n\n"
        return
    }

    ancestors.clear()
    var index = item.clipPath
    while index != InvalidClipPath
    {
        ancestors.add(index)
        index = (unwrap page.clipPaths[index]).parent
    }

    for n in reversed(ancestors.count)
    {
        let clip = unwrap page.clipPaths[ancestors[n]]
        appendPathGeometry(result, page, ref clip.path, Transform2.Identity)
        deref result += clip.evenOdd ? "W* n\n" : "W n\n"
    }
}

private func sameWriteClip(first, second: maybe *const Item)->bool
{
    if not first or not second
    {
        return first == second
    }

    return first.clipPath == second.clipPath and
           first.hasClip == second.hasClip and
           (not first.hasClip or first.clip == second.clip) and
           not (first.kind == .Image and first.imageClipReady) and
           not (second.kind == .Image and second.imageClipReady)
}

private var g_UnencodedImageSource: EncodedImageStream

private func imageWriteSource(item: *const Item)->*const EncodedImageStream
{
    let encoded = item.image.encoded()

    // A rasterized graphics mask must stay in the image samples.
    if encoded.stencilTint and item.hasMask
    {
        return ref g_UnencodedImageSource
    }

    return encoded
}

private func appendImageOperator(result: *String, number: u32, stencil: bool)
{
    const Suffix = " Do\nQ\n"
    var command: [19] u8
    let end    = command.buffer + 13
    let digits = writePdfUnsigned(end, number)
    let start  = digits - (stencil ? 2 : 3)
    start[0] = '/'
    start[1] = stencil ? 'S'_u8 : 'I'_u8
    if not stencil
    {
        start[2] = 'm'
    }

    Memory.copy(end, Suffix.buffer, Suffix.count)
    result.append(Swag.makeString(start, cast(u64, end - start) + Suffix.count))
}

private const DefaultPaint = 0xFFFF_u32 | (cast(u32, BlendingMode.Alpha) << 16)

#[Swag.Inline]
private func itemPaint(item: *const Item)->u32
{
    let fill   = item.kind == .Path and not item.hasFill ? 255_u32 : cast(u32, item.fillColor.a)
    let stroke = item.hasStroke ? cast(u32, item.strokeColor.a) : 255_u32
    return fill | (stroke << 8) | (cast(u32, item.blend) << 16)
}

private func appendPaintState(content: *String, paints: *PaintStates, paint: u32)
{
    let slot = paints.slots.findOrAdd(paint)
    if not slot.value
    {
        paints.values.add(paint)
        slot.value = cast(u32, paints.values.count)
    }

    const Suffix = " gs\n"
    var command: [17] u8
    let end    = command.buffer + 13
    let digits = writePdfUnsigned(end, slot.value - 1)
    let start  = digits - 3
    start[0] = '/'
    start[1] = 'G'
    start[2] = 'S'
    Memory.copy(end, Suffix.buffer, Suffix.count)
    content.append(Swag.makeString(start, cast(u64, end - start) + Suffix.count))
}

private func pdfBlendName(blend: u32)->string
{
    switch blend
    {
    case cast(u32, BlendingMode.Multiply):   return "Multiply"
    case cast(u32, BlendingMode.Screen):     return "Screen"
    case cast(u32, BlendingMode.Overlay):    return "Overlay"
    case cast(u32, BlendingMode.Darken):     return "Darken"
    case cast(u32, BlendingMode.Lighten):    return "Lighten"
    case cast(u32, BlendingMode.ColorDodge): return "ColorDodge"
    case cast(u32, BlendingMode.ColorBurn):  return "ColorBurn"
    case cast(u32, BlendingMode.HardLight):  return "HardLight"
    case cast(u32, BlendingMode.SoftLight):  return "SoftLight"
    case cast(u32, BlendingMode.Difference): return "Difference"
    case cast(u32, BlendingMode.Exclusion):  return "Exclusion"
    case cast(u32, BlendingMode.Hue):        return "Hue"
    case cast(u32, BlendingMode.Saturation): return "Saturation"
    case cast(u32, BlendingMode.Color):      return "Color"
    case cast(u32, BlendingMode.Luminosity): return "Luminosity"
    }

    return "Normal"
}

private func appendShadingNumbers(result: *ConcatBuffer, values: [..] const f64)
{
    for value, index in values
    {
        if index
        {
            result.addBytes(" ")
        }

        // The PDF parser handles whole numbers outside the signed range as real tokens.
        let precision = Math.abs(value) >= 9223372036854775808.0 ? 1_s32 : -1
        StrConv.Dtoa.appendInvariant(result, value, 'f'_u8, precision, false)
    }
}

private func appendLinearShadingFunction(definition: *ConcatBuffer, source: *const LinearShadingFunction)
{
    definition.addBytes(" << /FunctionType 2 /N 1 /Domain [")
    appendShadingNumbers(definition, source.domain)
    definition.addBytes("] /C0 [")
    appendShadingNumbers(definition, source.start[until source.channels])
    definition.addBytes("] /C1 [")
    appendShadingNumbers(definition, source.last[until source.channels])
    if source.hasRange
    {
        definition.addBytes("] /Range [")
        appendShadingNumbers(definition, source.range[until source.channels * 2])
    }

    definition.addBytes("] >>")
}

private func appendAxialMark(result: *String, page: *const Page, item: *const Item) fail
{
    if item.hasMask
    {
        fail UnsupportedFormatError{"PDF writing needs support for axial shading under a soft mask"}
    }

    let shading = ref page.axialShadings[item.paintResourceIndex]
    let changed = not item.transform.isIdentity() or shading.pageSize != Point{page.width, page.height}
    var ctm     = shading.ctm
    if changed
    {
        // Item edits are in the page's top-left coordinates. Compose them between the two
        // changes of vertical direction, using the retained height for the original placement.
        ctm = {ctm.m11, -ctm.m12, ctm.m21, -ctm.m22, ctm.tx, shading.pageSize.y - ctm.ty}
        ctm.multiply(item.transform)
        ctm = {ctm.m11, -ctm.m12, ctm.m21, -ctm.m22, ctm.tx, page.height - ctm.ty}
    }

    let matrix: [6] f64 = [cast(f64, ctm.m11), cast(f64, ctm.m12), cast(f64, ctm.m21), cast(f64, ctm.m22),
                           cast(f64, ctm.tx), cast(f64, ctm.ty)]
    for value in matrix where not Math.isFinite(value)
    {
        fail UnsupportedFormatError{"PDF shading transform is not finite"}
    }

    if matrix[0] * matrix[3] == matrix[1] * matrix[2]
    {
        return
    }

    deref result += "q\n"
    if changed
    {
        // Moving the mark also moves the support already cut from the original page.
        appendPathGeometry(result, page, ref item.path, item.transform)
        deref result += "W n\n"
    }

    if not ctm.isIdentity()
    {
        var numbers: ConcatBuffer
        appendShadingNumbers(ref numbers, matrix)
        deref result += numbers.toString()
        deref result += " cm\n"
    }

    result.appendFormat("/Sh% sh\nQ\n", item.paintResourceIndex)
}

// A symbol face writes the codes of its own encoding, each on the advance the run declares.
private func appendSymbolText(result: *String, item: *const Item) fail
{
    let characters = item.text.toRuneArray()
    let positioned = characters.count == item.textAdvances.count and item.fontSize > 0
    deref result += "[<"
    for value, index in characters
    {
        let code = item.standardFont.symbolCode(value)
        if code < 0
        {
            fail UnsupportedFormatError{"PDF text output cannot encode this character with the symbol font"}
        }

        appendHexByte(result, cast(u8, code))
        if not positioned or index == characters.count - 1
        {
            continue
        }

        let nominal    = item.standardFont.glyphWidth(value) * item.fontSize
        let adjustment = (nominal - item.textAdvances[index]) * 1000 / item.fontSize
        if Math.isFinite(adjustment) and Math.abs(adjustment) >= 0.0001
        {
            deref result += "> "
            appendPdfNumber(result, adjustment)
            deref result += " <"
        }
    }

    deref result += ">] TJ\n"
}

#[Swag.Inline]
private func standardTextSpacing(item: *const Item, byte: u8, index: u64)->f32
{
    let nominal = item.standardFont.glyphWidth(cast(rune, byte)) * item.fontSize
    return item.textAdvances[index] - nominal
}

// Uniform character and word spacing keep the complete run in a single string.
private func appendStandardSpacing(result: *String, text: string, character, word: f32) fail
{
    if character
    {
        appendPdfNumber(result, character)
        deref result += " Tc\n"
    }

    if word
    {
        appendPdfNumber(result, word)
        deref result += " Tw\n"
    }

    try appendPdfString(result, text)
    deref result += " Tj\n"
    if character
    {
        deref result += "0 Tc\n"
    }

    if word
    {
        deref result += "0 Tw\n"
    }
}

// Retains advances when both the source and output use a standard simple face.
private func appendPositionedStandardText(result: *String, font: *const FontResource, item: *const Item)->bool fail
{
    let count = item.textCodes.count
    let text  = item.text.toString()
    if count != item.textAdvances.count or
       item.fontSize <= 0 or
       not Math.isFinite(item.fontSize) or
       font.codeBytes != 1 or
       not font.unicode.isEmpty() or
       font.cidMap.isActive() or
       text.count != count
    {
        return false
    }

    let scale = 1000 / item.fontSize
    if not Math.isFinite(scale)
    {
        return false
    }

    // Smaller adjustments round down to zero in the PDF number writer.
    const MinAdjustment    = 0.0001_f32
    const UniformTolerance = 0.00002_f32
    let last    = count - 1
    var first   = last
    var spacing: [2] f32
    var seen:    [2] bool
    var uniform = true
    for i in count
    {
        let byte = text[i]
        if byte < 32 or byte > 126
        {
            return false
        }

        let extra      = standardTextSpacing(item, byte, i)
        let adjustment = -extra * scale
        if not Math.isFinite(adjustment)
        {
            return false
        }

        if i < first and Math.abs(adjustment) >= MinAdjustment
        {
            first = i
        }

        if uniform
        {
            let kind = cast(u64, byte == ' ')
            if seen[kind]
            {
                uniform = Math.abs(extra - spacing[kind]) <= UniformTolerance
            }
            else
            {
                spacing[kind] = extra
                seen[kind]    = true
            }
        }
    }

    if first == last
    {
        return false
    }

    if uniform
    {
        let character = Math.round((seen[0] ? spacing[0] : spacing[1]) * 10000) / 10000
        let word      = seen[0] and seen[1] ? Math.round((spacing[1] - spacing[0]) * 10000) / 10000 : 0
        if Math.isFinite(character) and Math.isFinite(word)
        {
            try appendStandardSpacing(result, text, character, word)
            return true
        }
    }

    deref result += '['
    var start: u64
    for i in first until last
    {
        let adjustment = -standardTextSpacing(item, text[i], i) * scale
        if Math.abs(adjustment) >= MinAdjustment
        {
            try appendPdfString(result, text[start until i + 1])
            deref result += ' '
            appendPdfNumber(result, adjustment)
            deref result += ' '
            start        = i + 1
        }
    }

    try appendPdfString(result, text[start until])
    deref result += "] TJ\n"
    return true
}

private func pageContent(page: *const Page, images: [..] const ImageObject, fonts: [..] const StandardFont, cidFonts: *Array!{CidFontUse}, paints: *PaintStates)->String fail
{
    var result:          #returntype
    var imageIndex = 0_u32
    var textOpen:        bool
    var lastRenderMode:  u8
    var lastTextRgb:     u32
    var lastStrokeRgb:   u32
    var lastStrokeWidth: f32
    var lastStrokeStyle: maybe *const Item
    var lastFontSlot:    u64
    var lastFontSize:    f32
    var lastComposite:   bool

    // Text writes fill paint, and image transforms restore their graphics state.
    var previousStroke: maybe *const Item
    var previousPaint = DefaultPaint
    var outerPaint    = DefaultPaint
    var ancestors:      Array!{u32}
    var activeClip, outerStroke: maybe *const Item
    for item, index in page.items
    {
        let clip: maybe *const Item = item.hasClip or item.clipPath != InvalidClipPath ? item : null
        if not sameWriteClip(activeClip, clip)
        {
            if textOpen
            {
                result   += lastRenderMode ? "0 Tr\nET\n" : "ET\n"
                textOpen = false
            }

            if activeClip
            {
                result         += "Q\n"
                previousStroke = outerStroke
                previousPaint  = outerPaint
            }

            if clip
            {
                result += "q\n"
                appendWriteClip(ref result, page, clip, ref ancestors)
                outerStroke = previousStroke
                outerPaint  = previousPaint
            }

            activeClip = clip
        }

        let paint = item.invisibleText ? previousPaint : itemPaint(item)
        if textOpen and (item.kind != .Text or paint != previousPaint)
        {
            result   += lastRenderMode ? "0 Tr\nET\n" : "ET\n"
            textOpen = false
        }

        if paint != previousPaint
        {
            appendPaintState(ref result, paints, paint)
            previousPaint = paint
        }

        switch item.kind
        {
        case .Text:

            // A text clip is not written as such: the marks it cut carry the resolved clip path
            // themselves. The clipping modes 4 to 6 keep their fill and stroke as modes 0 to 2, and
            // mode 7 is invisible text.
            let renderMode = item.invisibleText ? 3_u8 : item.textRenderMode <= 3 ? item.textRenderMode : item.textRenderMode <= 6 ? item.textRenderMode - 4 : 0_u8
            let fillRgb    = item.fillColor.argb & 0x00FF_FFFF_u32
            let strokeRgb  = item.strokeColor.argb & 0x00FF_FFFF_u32
            let baseline   = item.transform.transformPoint(Math.Vector2{0, item.fontSize})
            let cidFont    = cidFontSlot(page, item, cidFonts)
            let composite  = cidFont != InvalidCidFont
            let slot       = composite ? cidFont : fontSlot(fonts, item.standardFont)
            if not textOpen or
               renderMode != lastRenderMode or
               fillRgb != lastTextRgb or
               strokeRgb != lastStrokeRgb or
               (renderMode == 1 or renderMode == 2) and
               (item.strokeWidth != lastStrokeWidth or
                not lastStrokeStyle or
                not sameStrokeStyle(ref lastStrokeStyle.strokeStyle, ref item.strokeStyle)) or
               slot != lastFontSlot or
               composite != lastComposite or
               item.fontSize != lastFontSize
            {
                if textOpen
                {
                    result += lastRenderMode ? "0 Tr\nET\n" : "ET\n"
                }

                if renderMode == 0 or renderMode == 2
                {
                    appendColor(ref result, item.fillColor, false)
                }

                if renderMode == 1 or renderMode == 2
                {
                    appendColor(ref result, item.strokeColor, true)
                    appendPdfNumber(ref result, item.strokeWidth)
                    result += " w\n"
                    appendStrokeStyle(ref result, item)
                }

                appendTextFontSelection(ref result, slot, composite)
                appendPdfNumber(ref result, item.fontSize)
                result += " Tf\n"
                if renderMode
                {
                    appendPdfNumber(ref result, cast(f32, renderMode))
                    result += " Tr\n"
                }

                textOpen        = true
                lastRenderMode  = renderMode
                lastTextRgb     = fillRgb
                lastStrokeRgb   = strokeRgb
                lastStrokeWidth = item.strokeWidth
                lastStrokeStyle = page.items.storage() + index
                lastFontSlot    = slot
                lastFontSize    = item.fontSize
                lastComposite   = composite
            }

            // Each run supplies its own absolute text matrix, even in a shared text object.
            appendPdfMatrix(ref result, item.transform)
            appendPdfPoint(ref result, {baseline.x, page.height - baseline.y}, " Tm\n")
            if composite
            {
                appendCidRun(ref result, item, cidFonts[cidFont].resource)
            }
            else
            {
                let font = item.fontIndex < page.fonts.count ? ref page.fonts[item.fontIndex] : null
                if item.standardFont.isSymbolic()
                {
                    try appendSymbolText(ref result, item)
                }
                else if item.textCodes.count < 2 or
                   not font or
                   not font.hasStandard or
                   not try appendPositionedStandardText(ref result, font, item)
                {
                    try appendPdfString(ref result, item.text.toString())
                    result += " Tj\n"
                }
            }

        case .Path:
            if item.hasAxialShading
            {
                try appendAxialMark(ref result, page, item)
                if not item.hasStroke
                {
                    break
                }
            }

            appendPath(ref result, page, item, previousStroke)
            if item.hasStroke
            {
                previousStroke = page.items.storage() + index
            }

        case .Image:
            let tr    = item.transform
            let image = images[imageIndex]
            let tint  = image.stencilTint
            result += "q\n"
            if tint
            {
                appendColor(ref result, Color.fromArgb(tint), false)
            }

            appendPdfMatrix(ref result, tr)
            appendPdfPoint(ref result, {tr.tx + tr.m21, page.height - tr.ty - tr.m22}, " cm\n")
            appendImageOperator(ref result, tint ? image.number : image.aliasIndex, tint != 0)

            imageIndex += 1
        }
    }

    if textOpen
    {
        result += lastRenderMode ? "0 Tr\nET\n" : "ET\n"
    }

    if activeClip
    {
        result += "Q\n"
    }

    return result
}

// Packs complete groups of indices with the first sample in the high bits.
private func packIndexedRows!{Bits: u8}(result: *Array!{u8}, indices: [*] const u8, width, height: u64)
{
    const SamplesPerByte = 8 / Bits
    let fullBytes = width / SamplesPerByte
    let tail      = width % SamplesPerByte
    let rowBytes  = fullBytes + cast(u64, tail != 0)
    result.resizeUninitialized(rowBytes * height)
    var target = result.storage()
    for y in height
    {
        var row = indices + y * width
        for _ in fullBytes
        {
            // Each multiplication places one sample from each little-endian byte in a different output bit group.
            #static if Bits == 1
            {
                let word = deref cast(*const u64, row)
                target[0] = cast(u8, (word * #wrap 0x8040201008040201_u64) >> 56)
            }
            else if Bits == 2
            {
                let word = deref cast(*const u32, row)
                target[0] = cast(u8, (word * #wrap 0x40100401_u32) >> 24)
            }
            else
            {
                target[0] = (row[0] << 4) | row[1]
            }

            row    += SamplesPerByte
            target += 1
        }

        if tail
        {
            var packed: u8
            for x in tail
            {
                packed |= row[x] << (8 - Bits * cast(u8, x + 1))
            }

            target[0] = packed
            target    += 1
        }
    }
}

// Detects an exact RGB palette and writes indices in PDF row order.
private func encodeIndexedPixels!{PixelBytes: u8}(image: *const Image, swapRedBlue: bool)->EncodedImage
{
    const PaletteSlots = 512_u32

    #[Swag.Inline]
    func rgbKey(source: [*] const u8)->u32
    {
        #static if PixelBytes == 4
        {
            return deref cast(*const u32, source) & 0x00FFFFFF
        }
        else
        {
            return cast(u32, deref cast(*const u16, source)) | (cast(u32, source[2]) << 16)
        }
    }

    #[Swag.Inline]
    func paletteIndex(map: *[PaletteSlots] u64, palette: *Array!{u8}, key: u32, source: [*] const u8, swapRedBlue: bool)->s32
    {
        // The low nine bits store a one-based index. The remaining bits store the full key.
        var slot  = (key * #wrap 0x9E3779B9_u32) >> 23
        var entry = (deref map)[slot]
        while entry and (entry >> 9) != key
        {
            slot  = (slot + 1) & (PaletteSlots - 1)
            entry = (deref map)[slot]
        }

        if entry
        {
            return cast(s32, (entry & 0x1FF) - 1)
        }

        let count = palette.count / 3
        if count == 256
        {
            return -1
        }

        palette.add([source[swapRedBlue ? 2 : 0], source[1], source[swapRedBlue ? 0 : 2]])
        (deref map)[slot] = (cast(u64, key) << 9) | (count + 1)
        return cast(s32, count)
    }

    let width  = cast(u64, image.width)
    let height = cast(u64, image.height)
    let pixels = width * height
    if pixels < 128
    {
        return {}
    }

    let source = image.pixels.storage()
    var map:    [PaletteSlots] u64
    var result: #returntype

    // Reject a photograph before allocating an index plane, even if its first rows are flat.
    let probes = Math.min(pixels, 1024_u64)
    for i in probes
    {
        let pixel = source + (i * pixels / probes) * PixelBytes
        if paletteIndex(ref map, ref result.palette, rgbKey(pixel), pixel, swapRedBlue) < 0
        {
            return {}
        }
    }

    // Keep a smooth, high-color gradient eligible for the existing RGB Sub predictor.
    if result.palette.count > 16 * 3 and hasSmallPredictorResiduals!{false}(image.pixels.toSlice(), width * PixelBytes, 3, PixelBytes)
    {
        return {}
    }

    var indices: Array!{u8}
    indices.resizeUninitialized(pixels)
    var target   = indices.storage()
    var previous = Swag.U32.Max
    var index: u8
    for y in height
    {
        var pixel = source + (height - y - 1) * width * PixelBytes
        for _ in width
        {
            let key = rgbKey(pixel)
            if key != previous
            {
                let next = paletteIndex(ref map, ref result.palette, key, pixel, swapRedBlue)
                if next < 0
                {
                    return {}
                }

                index    = cast(u8, next)
                previous = key
            }

            target[0] = index
            target    += 1
            pixel     += PixelBytes
        }
    }

    let count    = result.palette.count / 3
    let bits     = count <= 2 ? 1_u8 : (count <= 4 ? 2_u8 : (count <= 16 ? 4_u8 : 8_u8))
    let rowBytes = (width * bits + 7) / 8
    if rowBytes * height + result.palette.count * 2 + 32 >= pixels * 3
    {
        return {}
    }

    result.bitsPerComponent = bits
    switch bits
    {
    case 1:  packIndexedRows!{1}(ref result.samples, indices.storage(), width, height)
    case 2:  packIndexedRows!{2}(ref result.samples, indices.storage(), width, height)
    case 4:  packIndexedRows!{4}(ref result.samples, indices.storage(), width, height)
    default: result.samples = #move indices
    }

    return result
}

private func indexedImageDictionary(width, height: s32, bits: u8, filter, base: string, palette: [..] const u8, baseChannels: u8)->String
{
    let hival  = palette.count / baseChannels - 1
    var result = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /BitsPerComponent % /Filter /% /ColorSpace [/Indexed /Device% % <", width, height, bits, filter, base, hival)
    for byte in palette
    {
        appendHexByte(ref result, byte)
    }

    result += ">]"
    return result
}

private func hasNonOpaqueAlpha32(source: [*] const u8, pixelCount: u64)->bool
{
    using Math.Simd
    const Alpha = cast(U8x16, [0_u8, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255])
    var index: u64
    while pixelCount - index >= 16
    {
        let pixels = source + index * 4
        let common = load(pixels) & load(pixels + 16) & load(pixels + 32) & load(pixels + 48)
        if anyTrue((common & Alpha) != Alpha)
        {
            return true
        }

        index += 16
    }

    for pixel in index until pixelCount where source[pixel * 4 + 3] != 255
    {
        return true
    }

    return false
}

// Writes four colors and optionally their alpha plane from each packed load.
private func writeRgbaPdfRow!{WriteAlpha: bool}(source: [*] const u8, rgb: [*] u8, alpha: maybe [*] u8, width: u64, swapRedBlue: bool)
{
    using Math.Simd
    const RgbaColors = cast(U8x16, [0_u8, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14, 128, 128, 128, 128])
    const BgraColors = cast(U8x16, [2_u8, 1, 0, 6, 5, 4, 10, 9, 8, 14, 13, 12, 128, 128, 128, 128])
    const Alpha      = cast(U8x16, [3_u8, 7, 11, 15, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])
    let colors   = swapRedBlue ? BgraColors : RgbaColors
    let coverage = WriteAlpha ? (unwrap alpha) : rgb
    let red      = swapRedBlue ? 2 : 0
    let blue     = 2 - red
    var x: u64
    while width - x >= 4
    {
        let packed = load(source + x * 4)
        let color  = shuffle(packed, colors)
        let dst    = rgb + x * 3
        storeLow8(dst, color)
        cast([*] u32, dst + 8)[0] = cast #bit(U32x4, color)[2]
        #static if WriteAlpha
        {
            storeLow4(coverage + x, shuffle(packed, Alpha))
        }

        x += 4
    }

    for pixel in x until width
    {
        let input  = source + pixel * 4
        let output = rgb + pixel * 3
        output[0] = input[red]
        output[1] = input[1]
        output[2] = input[blue]
        #static if WriteAlpha
        {
            coverage[pixel] = input[3]
        }
    }
}

private func isBilevelGray8(source: [*] const u8, count: u64)->bool
{
    using Math.Simd
    let black = splat(0_u8)
    let white = splat(255_u8)
    var x: u64
    while count - x >= 16
    {
        let values = load(source + x)
        if anyTrue((values != black) & (values != white))
        {
            return false
        }

        x += 16
    }

    for pixel in x until count where source[pixel] != 0 and source[pixel] != 255
    {
        return false
    }

    return true
}

// A byte mask takes the samples from low bits to high. Reverse each output byte for PDF.
private func packGray8PdfRow(source: [*] const u8, target: [*] u8, width: u64)
{
    using Math.Simd
    var x: u64
    while width - x >= 16
    {
        let mask = bitmask(load(source + x))
        target[x >> 3]       = Math.reverse(cast #wrap(u8, mask))
        target[(x >> 3) + 1] = Math.reverse(cast(u8, mask >> 8))
        x += 16
    }

    while x < width
    {
        let samples = Math.min(8_u64, width - x)
        var byte: u8
        for i in samples
        {
            byte |= (source[x + i] >> 7) << (7 - cast(u8, i))
        }

        target[x >> 3] = byte
        x += samples
    }
}

private func classifyGrayAlpha8(source: [*] const u8, count: u64)->struct {packed: bool, transparent: bool}
{
    using Math.Simd
    const Gray  = cast(U8x16, [255_u8, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0])
    const Alpha = cast(U8x16, [0_u8, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255])
    let black  = splat(0_u8)
    var result = {packed: true, transparent: false}
    var x: u64
    while count - x >= 8
    {
        let values = load(source + x * 2)
        if result.packed
        {
            let gray = values & Gray
            result.packed = not anyTrue((gray != black) & (gray != Gray))
        }

        if not result.transparent
        {
            result.transparent = anyTrue((values & Alpha) != Alpha)
        }

        if not result.packed and result.transparent
        {
            return result
        }

        x += 8
    }

    for pixel in x until count
    {
        let gray = source[pixel * 2]
        if gray != 0 and gray != 255
        {
            result.packed = false
        }

        if source[pixel * 2 + 1] != 255
        {
            result.transparent = true
        }
    }

    return result
}

private func writeGrayAlpha8PdfRow(source: [*] const u8, target: [*] u8, coverage: maybe [*] u8, width: u64, packed: bool)
{
    using Math.Simd
    const Gray  = cast(U8x16, [0_u8, 2, 4, 6, 8, 10, 12, 14, 128, 128, 128, 128, 128, 128, 128, 128])
    const Alpha = cast(U8x16, [1_u8, 3, 5, 7, 9, 11, 13, 15, 128, 128, 128, 128, 128, 128, 128, 128])
    var x: u64
    while width - x >= 8
    {
        let values = load(source + x * 2)
        let gray   = shuffle(values, Gray)
        if packed
        {
            target[x >> 3] = Math.reverse(cast(u8, bitmask(gray)))
        }
        else
        {
            storeLow8(target + x, gray)
        }

        if coverage
        {
            storeLow8(coverage + x, shuffle(values, Alpha))
        }

        x += 8
    }

    var bits: u8
    for pixel in x until width
    {
        let gray = source[pixel * 2]
        if packed
        {
            bits |= (gray >> 7) << (7 - cast(u8, pixel - x))
        }
        else
        {
            target[pixel] = gray
        }

        if coverage
        {
            coverage[pixel] = source[pixel * 2 + 1]
        }
    }

    if packed and x < width
    {
        target[x >> 3] = bits
    }
}

private const MinSubPredictorSize = 256 * 1024_u64
private const MinUpPredictorSize  = 2 * 1024 * 1024_u64

private func reservePdfSamples(buffer: *Array!{u8}, count, width, height: u64, bits = 8_u8)
{
    // Byte-aligned planes may need one predictor byte per row later.
    let minimum = bits == 16 ? MinUpPredictorSize : MinSubPredictorSize
    let tags    = (bits == 8 or bits == 16) and count >= minimum and width >= 16 ? height : 0_u64
    buffer.reserve(count + tags)
}

private func encodeGrayImageSamples8(image: *const Image)->EncodedImage
{
    var result: #returntype
    let width    = cast(u64, image.width)
    let height   = cast(u64, image.height)
    let source   = image.pixels.storage()
    let hasAlpha = image.pixelFormat == .GrayAlpha8
    let pixels   = width * height
    let format   = hasAlpha ? classifyGrayAlpha8(source, pixels) : {packed: isBilevelGray8(source, pixels), transparent: false}
    let stride   = format.packed ? (width + 7) / 8 : width
    let count    = stride * height
    let inputRow = hasAlpha ? width * 2 : width
    result.isGray = true
    result.bitsPerComponent = format.packed ? 1 : 8
    reservePdfSamples(ref result.samples, count, width, height, result.bitsPerComponent)
    if format.transparent
    {
        reservePdfSamples(ref result.alpha, pixels, width, height)
    }

    for y in height
    {
        let input  = source + (height - y - 1) * inputRow
        let output = result.samples.storage() + y * stride
        if hasAlpha
        {
            let coverage = format.transparent ? result.alpha.storage() + y * width : null
            writeGrayAlpha8PdfRow(input, output, coverage, width, format.packed)
        }
        else if format.packed
        {
            packGray8PdfRow(input, output, width)
        }
        else
        {
            Memory.copy(output, input, width)
        }
    }

    result.samples.resizeUninitialized(count)
    result.alpha.resizeUninitialized(format.transparent ? pixels : 0_u64)
    return result
}

// Writes samples in PDF row order and keeps any non-opaque coverage.
private func encodeImageSamples8(image: *const Image)->EncodedImage
{
    var result: #returntype
    let width       = cast(u64, image.width)
    let height      = cast(u64, image.height)
    let sourceStep  = cast(u64, image.bytesPerPixel)
    let source      = image.pixels.storage()
    let nativeGray  = image.pixelFormat == .Gray8 or image.pixelFormat == .GrayAlpha8
    let grayChannel = nativeGray ? 0_u64 : 1_u64
    let swapRedBlue = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8
    let hasAlpha    = image.pixelFormat == .BGRA8 or image.pixelFormat == .RGBA8 or image.pixelFormat == .GrayAlpha8

    let pixelCount = width * height
    result.isGray = true
    var bilevel     = true
    var transparent = false
    var pixel       = source
    for index in pixelCount
    {
        let gray = pixel[grayChannel]
        if not nativeGray and (pixel[0] != gray or pixel[2] != gray)
        {
            result.isGray = false
        }

        if gray != 0 and gray != 255
        {
            bilevel = false
        }

        if hasAlpha and pixel[sourceStep - 1] != 255
        {
            transparent = true
        }

        if not result.isGray
        {
            if not hasAlpha or transparent
            {
                break
            }

            // Once a color pixel is found, the remaining samples only determine coverage.
            if sourceStep == 4
            {
                transparent = hasNonOpaqueAlpha32(pixel + sourceStep, pixelCount - index - 1)
                break
            }
        }

        pixel += sourceStep
    }

    if not result.isGray and
       not transparent and
       (image.pixelFormat == .RGB8 or image.pixelFormat == .RGBA8 or swapRedBlue)
    {
        var indexed = #move (sourceStep == 4 ? encodeIndexedPixels!{4}(image, swapRedBlue) :
                             encodeIndexedPixels!{3}(image, swapRedBlue))
        if indexed.palette.count
        {
            return #move indexed
        }
    }

    let packBits   = result.isGray and bilevel
    let components = result.isGray ? 1_u64 : 3_u64
    let rowBytes   = packBits ? (width + 7) / 8 : width * components
    result.bitsPerComponent = packBits ? 1 : 8
    let sampleCount = rowBytes * height
    let alphaCount  = transparent ? pixelCount : 0_u64
    let packedColor = not result.isGray and (image.pixelFormat == .RGBA8 or image.pixelFormat == .BGRA8)
    reservePdfSamples(ref result.samples, sampleCount, width, height, result.bitsPerComponent)
    if packBits
    {
        Memory.clear(result.samples.storage(), sampleCount)
    }

    if alphaCount
    {
        reservePdfSamples(ref result.alpha, alphaCount, width, height)
    }

    for y in height
    {
        let row = source + (height - y - 1) * width * sourceStep
        let out = result.samples.storage() + y * rowBytes
        if packedColor
        {
            if transparent
            {
                writeRgbaPdfRow!{true}(row, out, result.alpha.storage() + y * width, width, swapRedBlue)
            }
            else
            {
                writeRgbaPdfRow!{false}(row, out, null, width, swapRedBlue)
            }

            continue
        }

        if packBits
        {
            for x in width
            {
                let bit = row[x * sourceStep + grayChannel] >> 7
                out[x >> 3] |= bit << (7 - cast(u8, x & 7))
            }
        }
        else if result.isGray
        {
            if sourceStep == 1
            {
                Memory.copy(out, row, rowBytes)
            }
            else
            {
                for x in width
                {
                    out[x] = row[x * sourceStep + grayChannel]
                }
            }
        }
        else if image.pixelFormat == .RGB8
        {
            Memory.copy(out, row, rowBytes)
        }
        else if image.pixelFormat == .BGR8
        {
            let input  = Swag.makeSlice(row, rowBytes)
            let output = Swag.makeSlice(out, rowBytes)
            Swag.require(Pixel.PackedPixel.swapRedBlue24Row(input, output))
        }
        else
        {
            for x in width
            {
                let src = row + x * sourceStep
                let dst = out + x * 3
                dst[0] = src[swapRedBlue ? 2 : 0]
                dst[1] = src[1]
                dst[2] = src[swapRedBlue ? 0 : 2]
            }
        }

        if transparent
        {
            let coverage = result.alpha.storage() + y * width
            for x in width
            {
                coverage[x] = row[x * sourceStep + sourceStep - 1]
            }
        }
    }

    result.samples.resizeUninitialized(sampleCount)
    result.alpha.resizeUninitialized(alphaCount)
    return result
}

// Converts one row of consecutive native words to the PDF sample byte order.
private func writePdfWords(source: [*] const u16, target: [*] u16, count: u64)
{
    using Math.Simd
    var x: u64
    while count - x >= 8
    {
        store(target + x, Math.nativeToBigEndian(load(source + x)))
        x += 8
    }

    for word in x until count
    {
        target[word] = Math.nativeToBigEndian(source[word])
    }
}

// Native integer images keep every sample. PDF stores the alpha plane separately from colors.
private func encodeImageSamples16(image: *const Image)->EncodedImage
{
    var result: #returntype
    let width      = cast(u64, image.width)
    let height     = cast(u64, image.height)
    let sourceStep = cast(u64, image.pixelFormat.channels())
    let source     = cast([*] const u16, image.pixels.storage())
    let hasAlpha   = image.pixelFormat.hasAlpha()
    let pixelCount = width * height
    result.isGray           = sourceStep <= 2
    result.bitsPerComponent = 16
    result.alphaBits        = 16

    let colors      = result.isGray ? 1_u64 : 3_u64
    let rowWords    = width * colors
    let sampleCount = pixelCount * colors * 2
    var transparent = false
    if hasAlpha
    {
        for pixel in pixelCount where source[pixel * sourceStep + colors] != Swag.U16.Max
        {
            transparent = true
            break
        }
    }

    reservePdfSamples(ref result.samples, sampleCount, width, height, 16)
    let alphaCount = transparent ? pixelCount * 2 : 0_u64
    if transparent
    {
        reservePdfSamples(ref result.alpha, alphaCount, width, height, 16)
    }

    let samples = cast([*] u16, result.samples.storage())
    for y in height
    {
        let input  = source + (height - y - 1) * width * sourceStep
        let output = samples + y * rowWords
        if not hasAlpha
        {
            writePdfWords(input, output, rowWords)
            continue
        }

        let coverage = transparent ? cast([*] u16, result.alpha.storage()) + y * width : null
        for x in width
        {
            let pixel  = input + x * sourceStep
            let target = output + x * colors
            for channel in colors
            {
                target[channel] = Math.nativeToBigEndian(pixel[channel])
            }

            if coverage
            {
                coverage[x] = Math.nativeToBigEndian(pixel[colors])
            }
        }
    }

    result.samples.resizeUninitialized(sampleCount)
    result.alpha.resizeUninitialized(alphaCount)
    return result
}

private func encodeImagePixels(image: *const Image)->EncodedImage
{
    var format = image.pixelFormat
    switch format
    {
    case .Gray8, .GrayAlpha8: return encodeGrayImageSamples8(image)
    case .Gray16, .GrayAlpha16, .RGB16, .RGBA16: break
    case .GrayF16, .GrayF32:  format = .Gray16
    case .GrayAlphaF16, .GrayAlphaF32: format = .GrayAlpha16
    case .RGBF16, .RGBF32:    format = .RGB16
    case .RGBAF16, .RGBAF32:  format = .RGBA16
    default: return encodeImageSamples8(image)
    }

    // Convert association before quantizing floating-point colors at low alpha.
    if image.alphaMode == .Premultiplied
    {
        var straight = #move image.convertedAlphaTo(.Straight)
        straight.convertTo(format)
        return encodeImageSamples16(ref straight)
    }

    if format == image.pixelFormat
    {
        return encodeImageSamples16(image)
    }

    let converted = #move image.convertedTo(format)
    return encodeImageSamples16(ref converted)
}

// Samples adjacent pixels at several positions. Smooth channels become a narrow residual
// distribution, which gives Deflate more matches and cheaper literals.
private func hasSmallPredictorResiduals!{Vertical: bool}(samples: [..] const u8, rowBytes, components: u64, pixelStride = 0_u64)->bool
{
    let stride = pixelStride ? pixelStride : components
    if samples.count < MinSubPredictorSize or rowBytes < stride * 16
    {
        return false
    }

    func distance(value: s32)->s32
    {
        let magnitude = Math.abs(value)
        return Math.min(magnitude, 256 - magnitude)
    }

    let rows = samples.count / rowBytes
    if Vertical and rows < 2
    {
        return false
    }

    var sourceTotal, residualTotal: s32
    for y in 8_u32
    {
        let rowIndex = Vertical ? 1 + y * (rows - 1) / 8 : y * rows / 8
        let row      = samples.buffer + rowIndex * rowBytes
        for x in 8_u32
        {
            let pixel    = row + (1 + x * (rowBytes / stride - 1) / 8) * stride
            let previous = pixel - (Vertical ? rowBytes : stride)
            for c in components
            {
                let value = cast(s32, pixel[c])
                sourceTotal   += distance(value)
                residualTotal += distance(value - cast(s32, previous[c]))
            }
        }
    }

    return sourceTotal and residualTotal * 4 < sourceTotal
}

private const SecondDeflateLevel = cast(Compress.Deflate.CompressionLevel, 2)

private enum UpPredictor
{
    Disabled
    Standard
    Fast
    LevelTwo
}

// A small set of rectangles preserves consecutive pixels and their vertical neighbors.
// Compare the compressed samples because small residuals alone miss repeated sequences.
private func selectUpPredictor(zlib: *Compress.ZLib, samples: [..] const u8, width, pixelBytes: u64, sub, wide: bool)->UpPredictor fail
{
    const PatchCount  = 4_u64
    const PatchBudget = 24 * 1024_u64
    if samples.count < MinUpPredictorSize or width < 16
    {
        return .Disabled
    }

    let rowBytes = width * pixelBytes
    if not hasSmallPredictorResiduals!{true}(samples, rowBytes, pixelBytes)
    {
        return .Disabled
    }

    let rows       = samples.count / rowBytes
    let patchWidth = Math.min(width, 4096 / pixelBytes)
    let patchBytes = patchWidth * pixelBytes
    let patchRows  = Math.min(32_u64, PatchBudget / patchBytes)
    if rows <= patchRows
    {
        return .Disabled
    }

    let tagged = patchBytes + 1
    var sourcePatch, subPatch, upPatch: Array!{u8}
    sourcePatch.resize((patchRows + 1) * patchBytes)
    if sub
    {
        subPatch.resize(patchRows * tagged)
    }

    upPatch.resize((patchRows + 1) * tagged)
    var current, vertical: Array!{u8}
    current.reserve(PatchCount * patchRows * tagged)
    vertical.reserve(PatchCount * patchRows * tagged)
    for i in PatchCount
    {
        let y      = i * (rows - patchRows - 1) / (PatchCount - 1)
        let x      = ((i * 3) % PatchCount) * (width - patchWidth) / (PatchCount - 1)
        let corner = samples.buffer + y * rowBytes + x * pixelBytes
        for row in patchRows + 1
        {
            Memory.copy(sourcePatch.storage() + row * patchBytes, corner + row * rowBytes, patchBytes)
        }

        // The extra first row supplies the predictor for the sampled Up rows.
        Swag.require(Pixel.Png.filterUpPredictorRows(sourcePatch.toSlice(), upPatch.toSlice(), patchBytes))
        vertical.add(upPatch[tagged until upPatch.count])
        let pixels = sourcePatch[patchBytes until sourcePatch.count]
        if sub
        {
            Swag.require(Pixel.Png.filterSubPredictorRows(pixels, subPatch.toSlice(), patchBytes, pixelBytes))
            current.add(subPatch.toSlice())
        }
        else
        {
            current.add(pixels)
        }
    }

    let baseline  = #move try zlib.compress(current.toSlice(), sub ? SecondDeflateLevel : .Default)
    let predicted = #move try zlib.compress(vertical.toSlice(), .BestSpeed)
    if predicted.count * 32 >= baseline.count * 31
    {
        return .Disabled
    }

    // Reuse the predictor bands to compare the two match searches before encoding the image.
    if samples.count > 4 * 1024 * 1024
    {
        let fast = #move try zlib.compress(vertical.toSlice(), .BestSpeed, .FastMatches)
        if fast.count * 100 <= predicted.count * 102
        {
            return .Fast
        }
    }

    // A longer match search can reduce the encoded work of inflating wide rows.
    if wide
    {
        let levelTwo = #move try zlib.compress(vertical.toSlice(), SecondDeflateLevel)
        if levelTwo.count <= predicted.count
        {
            return .LevelTwo
        }
    }

    return .Standard
}

// Insert row tags and compute residuals backwards, keeping lower input bytes available.
private func filterPdfRowsInPlace!{Sub: bool}(samples: *Array!{u8}, rowBytes, pixelBytes: u64)
{
    using Math.Simd
    const Tag = Sub ? 1_u8 : 2_u8
    let rows = samples.count / rowBytes
    let step = rowBytes + 1
    let size = rows * step
    samples.reserve(size)
    let bytes = samples.storage()
    let front = Sub ? pixelBytes : 0_u64
    let delta = Sub ? pixelBytes : rowBytes
    var row   = rows
    while row
    {
        row -= 1
        let input  = bytes + row * rowBytes
        let target = bytes + row * step
        #static if not Sub
        {
            if not row
            {
                Memory.copyOverlapping(target + 1, input, rowBytes)
                target[0] = Tag
                continue
            }
        }

        var left = rowBytes
        while left - front >= 16
        {
            left -= 16
            let source = input + left
            store(target + left + 1, load(source) - load(source - delta))
        }

        while left > front
        {
            left -= 1
            let source = input + left
            target[left + 1] = source[0] - #wrap (source - delta)[0]
        }

        #static if Sub
        {
            Memory.copyOverlapping(target + 1, input, front)
        }

        target[0] = Tag
    }

    samples.resizeUninitialized(size)
}

private func compressImageSamples(zlib: *Compress.ZLib, samples: *Array!{u8}, width, components: u64, bits = 8_u8, allowUp = true)->struct {bytes: Compress.ZLibChunks, predicted: bool} fail
{
    var result: #returntype
    let pixelBytes = bits == 16 ? components * 2 : components
    let rowBytes   = width * pixelBytes
    let source     = samples.toSlice()
    let sub        = bits == 8 and hasSmallPredictorResiduals!{false}(source, rowBytes, pixelBytes)
    let up         = (bits == 8 or bits == 16) and allowUp ? (try selectUpPredictor(zlib, source, width, pixelBytes, sub, bits == 16)) : UpPredictor.Disabled
    if up != .Disabled
    {
        filterPdfRowsInPlace!{false}(samples, rowBytes, pixelBytes)
    }
    else if sub
    {
        filterPdfRowsInPlace!{true}(samples, rowBytes, pixelBytes)
    }

    result.predicted = sub or up != .Disabled

    // Prediction lowers entropy enough for a short greedy match search to save space.
    let levelTwo = up == .LevelTwo or (up == .Disabled and sub)
    let level:    Compress.Deflate.CompressionLevel    = levelTwo ? SecondDeflateLevel : (up == .Disabled ? .Default : .BestSpeed)
    let strategy: Compress.Deflate.CompressionStrategy = up == .Fast ? .FastMatches : .Default
    result.bytes = #move try zlib.compressParallelChunks(samples.toSlice(), level, strategy)
    return result
}

private func appendImagePredictor(dictionary: *String, width, components: u64, bits: u8)
{
    if bits == 16
    {
        dictionary.appendFormat(" /DecodeParms << /Predictor 15 /Colors % /Columns % /BitsPerComponent 16 >>", components, width)
    }
    else
    {
        dictionary.appendFormat(" /DecodeParms << /Predictor 15 /Colors % /Columns % >>", components, width)
    }
}

private func infoDictionary(metadata: *const Metadata)->String fail
{
    var result: #returntype = "<<"
    let fields: [6] struct { name: string, value: string } = [
        {name: "Title",    value: metadata.title.toString()},
        {name: "Author",   value: metadata.author.toString()},
        {name: "Subject",  value: metadata.subject.toString()},
        {name: "Keywords", value: metadata.keywords.toString()},
        {name: "Creator",  value: metadata.creator.toString()},
        {name: "Producer", value: metadata.producer.toString()}]
    for field in fields where field.value.count
    {
        result.appendFormat(" /% ", field.name)
        try appendPdfString(ref result, field.value)
    }

    let dates: [2] struct {name: string, value: string} = [
        {name: "CreationDate", value: metadata.creationDate.toString()},
        {name: "ModDate",      value: metadata.modificationDate.toString()}]
    for date in dates where date.value.count
    {
        result.appendFormat(" /% ", date.name)
        appendPdfByteString(ref result, date.value)
    }

    result += " >>\n"
    return result
}

// One document keeps its source pages alive until every image reference has been written.
private func sameImageSource(first, second: *const Image)->bool
{
    return first.pixelFormat == second.pixelFormat and
           first.alphaMode == second.alphaMode and
           first.width == second.width and
           first.height == second.height and
           first.pixels.count == second.pixels.count and
           not Memory.compare(first.pixels.storage(), second.pixels.storage(), first.pixels.count)
}

private func encodedImageFilterName(filter: EncodedImageFilter)->string
{
    switch filter
    {
    case .Dct:   return "DCTDecode"
    case .Ccitt: return "CCITTFaxDecode"
    case .Jpx:   return "JPXDecode"
    case .Jbig2: return "JBIG2Decode"
    default:     return "FlateDecode"
    }
}

private func sameFaxParameters(first, second: *const EncodedFaxParameters)->bool
{
    return first.k == second.k and
           first.rows == second.rows and
           first.damagedRows == second.damagedRows and
           first.blackIs1 == second.blackIs1 and
           first.byteAlign == second.byteAlign and
           first.endOfLine == second.endOfLine and
           first.endOfBlock == second.endOfBlock
}

private func sameEncodedSoftMask(first, second: maybe *const EncodedSoftMask)->bool
{
    if not first or not second
    {
        return first == second
    }

    return first.width == second.width and
           first.height == second.height and
           first.filter == second.filter and
           first.predictor == second.predictor and
           first.bits == second.bits and
           first.matte.channels == second.matte.channels and
           Slice.equals(first.matte.values, second.matte.values) and
           first.inverted == second.inverted and
           first.decodePresent == second.decodePresent and
           first.interpolate == second.interpolate and
           first.interpolatePresent == second.interpolatePresent and
           first.intent == second.intent and
           first.imageIntent == second.imageIntent and
           Slice.equals(first.bytes.toSlice(), second.bytes.toSlice())
}

private func sameEncodedImage(first, second: *const EncodedImageStream, image, prior: *const Image)->bool
{
    return first.filter == second.filter and
           (first.stencilTint != 0) == (second.stencilTint != 0) and
           first.channels == second.channels and
           first.bits == second.bits and
           first.predictor == second.predictor and
           first.invertedSamples == second.invertedSamples and
           first.interpolate == second.interpolate and
           first.jpegColorTransform == second.jpegColorTransform and
           first.decodePresent == second.decodePresent and
           first.interpolatePresent == second.interpolatePresent and
           sameEncodedSoftMask(first.softMask(), second.softMask()) and
           image.width == prior.width and
           image.height == prior.height and
           (first.filter != .Ccitt or sameFaxParameters(ref first.fax, ref second.fax)) and
           first.paletteChannels == second.paletteChannels and
           Slice.equals(first.palette.toSlice(), second.palette.toSlice()) and
           Slice.equals(first.colorKey.toSlice(), second.colorKey.toSlice()) and
           Slice.equals(first.decodeBounds.toSlice(), second.decodeBounds.toSlice()) and
           Slice.equals(first.bytes.toSlice(), second.bytes.toSlice())
}

private func imageSourceChecksum(image: *const Image, encoded: *const EncodedImageStream)->u32
{
    let mask = encoded.softMask()
    var key  = Hash.Crc32.compute(encoded.bytes.count ? encoded.bytes.toSlice() : image.pixels.toSlice())
    if encoded.colorKey.count or
       encoded.jpegColorTransform >= 0 or
       encoded.decodePresent or
       encoded.invertedSamples or
       encoded.stencilTint or
       encoded.interpolate or
       encoded.interpolatePresent or
       mask
    {
        // Resource dictionaries can give equal streams different sample interpretations.
        var checksum: Hash.Crc32
        checksum.reset(key)
        if encoded.colorKey.count
        {
            let bounds = cast([*] const u8, encoded.colorKey.storage())
            checksum.update(Swag.makeSlice(bounds, encoded.colorKey.count * #sizeof(s64)))
        }

        if encoded.decodeBounds.count
        {
            let bounds = cast([*] const u8, encoded.decodeBounds.storage())
            checksum.update(Swag.makeSlice(bounds, encoded.decodeBounds.count * #sizeof(f64)))
        }

        let transform = cast(u8, encoded.jpegColorTransform + 1)
        let flags     = (encoded.interpolate ? 1_u8 : 0_u8) |
                        (encoded.decodePresent ? 2_u8 : 0_u8) |
                        (encoded.interpolatePresent ? 4_u8 : 0_u8) |
                        (encoded.stencilTint ? 8_u8 : 0_u8)
        checksum.update([encoded.invertedSamples, transform, flags])
        if mask
        {
            checksum.update(mask.bytes.toSlice())
            checksum.update(cast([..] const u8, mask.imageIntent.toString()))
            checksum.update(cast([..] const u8, mask.intent.toString()))
            let maskFlags = (mask.inverted ? 1_u8 : 0_u8) |
                            (mask.decodePresent ? 2_u8 : 0_u8) |
                            (mask.interpolate ? 4_u8 : 0_u8) |
                            (mask.interpolatePresent ? 8_u8 : 0_u8)
            checksum.update([maskFlags, cast(u8, mask.filter), mask.bits, mask.predictor])
            if mask.matte.channels
            {
                let values = cast([*] const u8, mask.matte.values.buffer)
                checksum.update(Swag.makeSlice(values, cast(u64, mask.matte.channels) * #sizeof(f64)))
            }
        }

        key = checksum.value()
    }

    return key
}

private func imagePayloadSize(source: *const ImageSource)->u64
{
    return source.encoded.bytes.count ? source.encoded.bytes.count : source.image.pixels.count
}

private func imageSourcesEqual(first, second: *const ImageSource)->bool
{
    return (first.encoded.bytes.count or second.encoded.bytes.count) ?
           sameEncodedImage(first.encoded, second.encoded, first.image, second.image) :
           (first.encoded.interpolatePresent == second.encoded.interpolatePresent and
            first.encoded.interpolate == second.encoded.interpolate and
            sameImageSource(first.image, second.image))
}

private func matchingImageSource(sources: *ImageSources, current: *const ImageSource)->u32
{
    let size  = imagePayloadSize(current)
    let group = sources.byLength.tryFind(size)
    if not group
    {
        // Equal streams and equal pixel arrays necessarily have the same size.
        sources.byLength.add(size, deref current)
        return 0
    }

    let first = ref group.value
    if first.number
    {
        if imageSourcesEqual(current, first)
        {
            return first.number
        }

        // The size has more than one representative. Promote the first source
        // and use the existing full checksum with a byte comparison on hits.
        sources.byChecksum.add(imageSourceChecksum(first.image, first.encoded), deref first, updateValue: false)
        first.number = 0
    }

    let key = imageSourceChecksum(current.image, current.encoded)
    if let hit = sources.byChecksum.tryFind(key)
    {
        if imageSourcesEqual(current, ref hit.value)
        {
            return hit.value.number
        }

        return 0
    }

    sources.byChecksum.add(key, deref current)
    return 0
}

private func allocateImageObject(item: *const Item, nextObject: *u32, sources: maybe *ImageSources)->ImageObject
{
    if not sources
    {
        let result = ImageObject{deref nextObject, true}
        deref nextObject += 1
        return result
    }

    let image   = unwrap item.imageValue()
    let encoded = imageWriteSource(item)

    // Attenuated paints can share the same pixels as a retained stencil, but need a raster object.
    #assert(#alignof(Image) >= 2)
    let identity = cast(u64, cast(*const void, image)) | cast(u64, encoded != item.image.encoded())
    if let known = sources.byImage.tryFind(identity)
    {
        return {number: known.value, firstUse: false}
    }

    let mask    = encoded.softMask()
    let current = ImageSource{deref nextObject, image, encoded}
    if not sources.byImage.count
    {
        // A single owner never needs a content checksum, even if several pages refer to it.
        sources.pendingImage  = current.image
        sources.pendingStream = current.encoded
        sources.pendingNumber = current.number
    }
    else
    {
        if let pending = sources.pendingImage
        {
            let first = ImageSource{sources.pendingNumber, pending, unwrap sources.pendingStream}
            sources.byLength.add(imagePayloadSize(ref first), first)
            sources.pendingImage = null
        }

        let number = matchingImageSource(sources, ref current)
        if number
        {
            sources.byImage.add(identity, number)
            return {number: number, firstUse: false}
        }
    }

    let result = ImageObject{deref nextObject, true}
    if not sources.borrowStreams or encoded.bytes.count < MinBorrowedStreamSize
    {
        sources.encodedBytes += encoded.bytes.count
    }

    if mask and (not sources.borrowStreams or mask.bytes.count < MinBorrowedStreamSize)
    {
        sources.encodedBytes += mask.bytes.count
    }

    sources.byImage.add(identity, result.number)
    deref nextObject += 1
    return result
}

private func allocatePageObjects(page: *const Page, nextObject: *u32, sources: maybe *ImageSources = null)->PageObjects fail
{
    if page.width <= 0 or
       page.height <= 0 or
       not Math.isFinite(page.width) or
       not Math.isFinite(page.height)
    {
        fail BadParameterError{}
    }

    var objects: #returntype
    objects.page     = deref nextObject
    deref nextObject += 1
    if page.items.isEmpty()
    {
        return objects
    }

    objects.content  = deref nextObject
    deref nextObject += 1
    var mayRepeat: bool
    for item in page.items where item.kind == .Image
    {
        var image = allocateImageObject(item, nextObject, sources)
        image.stencilTint = imageWriteSource(item).stencilTint
        image.aliasIndex  = cast(u32, objects.images.count)
        mayRepeat         = mayRepeat or not image.firstUse
        objects.images.add(image)
    }

    if mayRepeat and objects.images.count > 1
    {
        var aliases: HashTable!{u32, u32}
        for ref image in objects.images
        {
            image.aliasIndex = aliases.add(image.number, image.aliasIndex, updateValue: false).value
        }
    }

    return objects
}

internal func appendPdfUnicodeString(result: *String, text: string) fail
{
    let bytes = #move try Text.encode(text, .Utf16Be, includeBom: true)
    deref result += '<'
    for byte in bytes
    {
        appendHexByte(result, byte)
    }

    deref result += '>'
}

// Consecutive labels with the same prefix and numbering are stored as one range.
private func pageLabelDictionary(document: *const Document)->String fail
{
    var result:         #returntype    = " /PageLabels << /Nums ["
    var previousStyle:  PageLabelStyle = .Automatic
    var previousPrefix = ""
    var previousNumber: u64
    for ref page, index in document.pages
    {
        let label     = ref page.label
        let automatic = label.style == .Automatic
        let style     = automatic ? PageLabelStyle.Decimal : label.style
        let prefix    = automatic ? "" : label.prefix.toString()
        let number    = automatic ? index + 1 : label.number
        let styleName = pageLabelStyleName(style)
        let sameRange = index and
                        style == previousStyle and
                        prefix == previousPrefix and
                        (not styleName.count or number == previousNumber + 1)
        if not sameRange
        {
            result.appendFormat(" % <<", index)
            if styleName.count
            {
                if not number or number > cast(u64, Swag.S64.Max)
                {
                    fail BadParameterError{"invalid PDF page label number"}
                }

                result.appendFormat(" /S /%", styleName)
                if number != 1
                {
                    result.appendFormat(" /St %", number)
                }
            }

            if prefix.count or style == .PrefixOnly
            {
                result += " /P "
                try appendPdfUnicodeString(ref result, prefix)
            }

            result += " >>"
        }

        previousStyle  = style
        previousPrefix = prefix
        previousNumber = number
    }

    result += " ] >>"
    return result
}

private impl Writer
{
    mtd writeHeader(uriBase: string = "", pageLabels: string = "", outlineObject = 0_u32, xmpObject = 0_u32)
    {
        .append("%PDF-1.7\n")
        .bytes.add([0x25_u8, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A])
        .beginObject(CatalogObject)
        .append("<< /Type /Catalog /Pages 2 0 R")
        if uriBase.count
        {
            var entry: String = " /URI << /Base "
            appendPdfByteString(ref entry, uriBase)
            entry += " >>"
            .append(entry.toString())
        }

        .append(pageLabels)
        if outlineObject
        {
            .append(" /Outlines ")
            .appendReference(outlineObject)
        }

        if xmpObject
        {
            .append(" /Metadata ")
            .appendReference(xmpObject)
        }

        .append(" >>\n")
        .endObject()
    }

    mtd writeTrailer(nextObject: u32)
    {
        let xref = .position()
        .append(Format.toString("xref\n0 %\n", nextObject).toString())
        .append("0000000000 65535 f \n")

        // Classic in-use entries occupy 20 bytes, including the final line feed.
        var entry: [20] u8
        const InUse = " 00000 n \n"
        Memory.copy(ref entry[10], InUse.buffer, InUse.count)
        for number in 1_u32 until nextObject
        {
            var offset = .offsets[number]
            if offset >= 10_000_000_000_u64
            {
                .append(Format.toString("%{D010} 00000 n \n", offset).toString())
                continue
            }

            for digit in 10
            {
                entry[9 - digit] = '0'_u8 + cast(u8, offset % 10)
                offset /= 10
            }

            .bytes.add(cast([..] const u8, entry))
        }

        .append(Format.toString("trailer\n<< /Size % /Root % 0 R /Info % 0 R >>\nstartxref\n%\n", nextObject, CatalogObject, InfoObject, xref).toString())
        .append("%%EOF\n")
    }

    mtd writeXrefStream(nextObject: u32)
    {
        let xref = .position()

        // The stream also indexes its own indirect object.
        let count      = cast(u64, nextObject) + 1
        let offsetBits = 64 - Math.leadingZeros(xref)
        let width      = (offsetBits + 7) / 8
        let entryBytes = 1 + width + 2
        let dataBytes  = count * entryBytes
        let dictionary = Format.toString("/Type /XRef /Size % /Root % 0 R /Info % 0 R /W [1 % 2]", count, CatalogObject, InfoObject, width)
        .beginStream(nextObject, dataBytes, dictionary.toString())

        let bufferOffset = .bytes.count
        .bytes.resize(bufferOffset + dataBytes)
        let data = .bytes.storage() + bufferOffset

        // Object zero starts the free list and has the reserved generation.
        data[entryBytes - 2] = 255
        data[entryBytes - 1] = 255

        var row = data + entryBytes
        for number in 1_u64 until count
        {
            let offset = .offsets[number]
            row[0] = 1
            for byte in width
            {
                row[width - byte] = Math.byteAt(offset, byte)
            }

            row += entryBytes
        }

        .endStream()
        .append("startxref\n")
        .appendUnsigned(xref)
        .append("\n%%EOF\n")
    }

    mtd writePageLinks(page: *const Page, document: *const Document, layout: [..] const PageObjects, nextObject: *u32)->Array!{u32} fail
    {
        var result: #returntype
        for ref link in page.links where link.kind != .Unsupported
        {
            let rect = link.bounds
            if not validLinkBounds(rect) or
               not Math.isFinite(page.height - rect.y) or
               not Math.isFinite(page.height - rect.bottom())
            {
                fail BadParameterError{"invalid PDF link rectangle"}
            }

            var annotation: String = "<< /Type /Annot /Subtype /Link /Border [0 0 0] /Rect ["
            appendPdfPoint(ref annotation, {rect.x, page.height - rect.bottom()}, " ")
            appendPdfPoint(ref annotation, {rect.right(), page.height - rect.y}, "]")
            if link.flags
            {
                annotation.appendFormat(" /F %", link.flags)
            }

            if link.kind == .Uri
            {
                annotation += " /A << /S /URI /URI "
                appendPdfByteString(ref annotation, link.uri.toString())
                annotation += " >>"
            }
            else
            {
                if link.pageIndex >= layout.count
                {
                    fail BadParameterError{"PDF link destination exceeds the document page count"}
                }

                let y = document.pages[link.pageIndex].height - link.position.y
                if not Math.isFinite(link.position.x) or not Math.isFinite(y)
                {
                    fail BadParameterError{"invalid PDF link destination position"}
                }

                annotation.appendFormat(" /Dest [% 0 R /XYZ ", layout[link.pageIndex].page)
                appendPdfPoint(ref annotation, {link.position.x, y}, " null]")
            }

            annotation += " >>\n"
            let object = deref nextObject
            deref nextObject += 1
            .beginObject(object)
            .append(annotation.toString())
            .endObject()
            result.add(object)
        }

        return result
    }

    #[Swag.Inline]
    mtd appendPageAnnotations(annotations: [..] const u32)
    {
        if annotations.count
        {
            .append(" /Annots [")
            for object in annotations
            {
                .append(" ")
                .appendReference(object)
            }

            .append(" ]")
        }
    }

    mtd appendMediaBox(page: *const Page)
    {
        let size = Math.Point{page.width, page.height}
        if .mediaSize != size
        {
            .mediaBox.clear()
            appendPdfPoint(ref .mediaBox, cast(Vector2, size), "]")
            .mediaSize = size
        }

        .append(.mediaBox.toString())
    }

    mtd writeEmptyPage(page: *const Page, pageObject: u32, annotations: [..] const u32 = [])
    {
        .beginObject(pageObject)
        .append("<< /Type /Page /Parent ")
        .appendReference(PagesObject)
        .append(" /MediaBox [0 0 ")
        .appendMediaBox(page)
        .append(" /Resources << >>")
        .appendPageAnnotations(annotations)
        .append(" >>\n")
        .endObject()
    }

    mtd appendPaintStates(paints: [..] const u32)
    {
        .append(" /ExtGState <<")
        for paint, index in paints
        {
            let fill   = ref PdfColorTokens[paint & 255]
            let stroke = ref PdfColorTokens[(paint >> 8) & 255]
            let blend  = paint >> 16
            .append(" /GS")
            .appendUnsigned(index)
            .append(" << /Type /ExtGState /ca ")
            .append(Swag.makeString(fill.bytes.buffer, fill.length))
            .append(" /CA ")
            .append(Swag.makeString(stroke.bytes.buffer, stroke.length))
            .append(" /BM /")
            .append(pdfBlendName(blend))
            .append(" >>")
        }

        .append(" >>")
    }

    mtd appendAxialShadings(page: *const Page)
    {
        var began:      bool
        var definition: ConcatBuffer
        for ref item in page.items where item.hasAxialShading
        {
            if not began
            {
                .append(" /Shading <<")
                began = true
            }

            let shading = ref page.axialShadings[item.paintResourceIndex]
            let source  = ref shading.source
            .append(" /Sh")
            .appendUnsigned(item.paintResourceIndex)
            definition.clear()
            definition.addBytes(shading.isRadial ? " << /ShadingType 3 /ColorSpace " : " << /ShadingType 2 /ColorSpace ")
            switch source.channels
            {
            case 1:  definition.addBytes("/DeviceGray /Coords [")
            case 4:  definition.addBytes("/DeviceCMYK /Coords [")
            default: definition.addBytes("/DeviceRGB /Coords [")
            }

            if shading.isRadial
            {
                let coords = shading.coords
                let circles: [6] f64 = [coords[0], coords[1], coords[2], coords[0], coords[1], coords[3]]
                appendShadingNumbers(ref definition, circles)
            }
            else
            {
                appendShadingNumbers(ref definition, shading.coords)
            }

            definition.addBytes("] /Domain [")
            appendShadingNumbers(ref definition, shading.domain)
            definition.addBytes("] /Extend [")
            definition.addBytes(shading.extend[0] ? "true " : "false ")
            definition.addBytes(shading.extend[1] ? "true]" : "false]")
            if shading.hasBBox
            {
                definition.addBytes(" /BBox [")
                appendShadingNumbers(ref definition, shading.bbox)
                definition.addBytes("]")
            }

            if shading.antialias
            {
                definition.addBytes(" /AntiAlias true")
            }

            definition.addBytes(" /Function")
            if shading.stitch.pieces.count
            {
                definition.addBytes(" << /FunctionType 3 /Domain [")
                appendShadingNumbers(ref definition, shading.stitch.domain)
                definition.addBytes("] /Functions [")
                for piece in shading.stitch.pieces
                {
                    appendLinearShadingFunction(ref definition, piece)
                }

                definition.addBytes("] /Bounds [")
                appendShadingNumbers(ref definition, shading.stitch.bounds.toSlice())
                definition.addBytes("] /Encode [")
                appendShadingNumbers(ref definition, shading.stitch.encode.toSlice())
                definition.addBytes("] >>")
            }
            else
            {
                appendLinearShadingFunction(ref definition, source)
            }

            definition.addBytes(" >>")
            .append(definition.toString())
        }

        if began
        {
            .append(" >>")
        }
    }

    mtd appendStandardFontReferences(fontObjects: [..] const u32)
    {
        for object, index in fontObjects
        {
            .append(" /F")
            .appendUnsigned(index)
            .append(" ")
            .appendReference(object)
        }
    }

    mtd standardFontReference(fontObjects: [..] const u32, nextObject: *u32)->u32
    {
        if not .standardFontObject
        {
            .standardFontObject = deref nextObject
            deref nextObject    += 1
            .beginObject(.standardFontObject)
            .append("<<")
            .appendStandardFontReferences(fontObjects)
            .append(" >>\n")
            .endObject()
        }

        return .standardFontObject
    }

    mtd writePage(page: *const Page, objects: *const PageObjects, fonts: [..] const StandardFont, fontObjects: [..] const u32, nextObject: *u32, annotations: [..] const u32 = []) fail
    {
        var cidFonts: Array!{CidFontUse}
        var paints:   PaintStates
        let content = #move try pageContent(page, objects.images.toSlice(), fonts, ref cidFonts, ref paints)
        for ref font in cidFonts
        {
            font.object = try .writeCidFont(font.resource, nextObject)
        }

        let fontReference = .shareStandardFonts and fontObjects.count and cidFonts.isEmpty() ? .standardFontReference(fontObjects, nextObject) : 0_u32
        .beginObject(objects.page)
        .append("<< /Type /Page /Parent ")
        .appendReference(PagesObject)
        .append(" /MediaBox [0 0 ")
        .appendMediaBox(page)
        .append(" /Resources <<")
        if fontReference
        {
            .append(" /Font ")
            .appendReference(fontReference)
        }
        else if fontObjects.count or cidFonts.count
        {
            .append(" /Font <<")
            .appendStandardFontReferences(fontObjects)
            for font, fontIndex in cidFonts
            {
                .append(" /C")
                .appendUnsigned(fontIndex)
                .append(" ")
                .appendReference(font.object)
            }

            .append(" >>")
        }

        if objects.images.count
        {
            .append(" /XObject <<")
            for imageObject, imageIndex in objects.images where imageObject.aliasIndex == imageIndex
            {
                if imageObject.stencilTint
                {
                    .append(" /S")
                    .appendUnsigned(imageObject.number)
                }
                else
                {
                    .append(" /Im")
                    .appendUnsigned(imageObject.aliasIndex)
                }

                .append(" ")
                .appendReference(imageObject.number)
            }

            .append(" >>")
        }

        if paints.values.count
        {
            .appendPaintStates(paints.values.toSlice())
        }

        if page.axialShadings.count
        {
            .appendAxialShadings(page)
        }

        .append(" >> /Contents ")
        .appendReference(objects.content)
        .appendPageAnnotations(annotations)
        .append(" >>\n")
        .endObject()

        // Dense vector pages have little repeated structure after path serialization. A shorter
        // match search helps their large streams; mixed pages keep the more compact level 4.
        var vectorOnly = page.items.count != 0
        for item in page.items where item.kind != .Path or item.hasAxialShading
        {
            vectorOnly = false
            break
        }

        var level = Compress.Deflate.CompressionLevel.Default
        if content.count >= 512 * 1024
        {
            level = cast(Compress.Deflate.CompressionLevel, vectorOnly and content.count < 1_048_576 ? 2 : (vectorOnly ? 3 : 4))
        }
        else if content.count >= 16 * 1024
        {
            level = cast(Compress.Deflate.CompressionLevel, 5)
        }

        let compressed = #move try .zlib.compress(cast([..] const u8, content), level)
        .streamObject(objects.content, compressed.toSlice(), "/Filter /FlateDecode")

        var imageIndex = 0_u64
        for item in page.items where item.kind == .Image
        {
            let imageObject = objects.images[imageIndex]
            imageIndex += 1
            if not imageObject.firstUse
            {
                continue
            }

            let image  = unwrap item.imageValue()
            let source = imageWriteSource(item)
            if source.bytes.count
            {
                let filter = encodedImageFilterName(source.filter)
                var dictionary: String
                if source.stencilTint
                {
                    dictionary = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ImageMask true /BitsPerComponent 1 /Filter /%", image.width, image.height, filter)
                }
                else if source.paletteChannels
                {
                    let base = source.paletteChannels == 1 ? "Gray" : (source.paletteChannels == 4 ? "CMYK" : "RGB")
                    dictionary = indexedImageDictionary(image.width, image.height, source.bits, filter, base, source.palette.toSlice(), source.paletteChannels)
                }
                else
                {
                    let space = source.channels == 1 ? "Gray" : (source.channels == 4 ? "CMYK" : "RGB")
                    dictionary = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /Device% /BitsPerComponent % /Filter /%", image.width, image.height, space, source.bits, filter)
                }

                if source.decodeBounds.count
                {
                    var values: ConcatBuffer
                    for bound in source.decodeBounds
                    {
                        values.addBytes(" ")
                        StrConv.Dtoa.appendInvariant(ref values, bound, 'f'_u8, -1, false)

                        // Values outside the PDF integer parser's range must stay real tokens.
                        if Math.abs(bound) >= 9223372036854775808.0
                        {
                            values.addBytes(".0")
                        }
                    }

                    dictionary.appendFormat(" /Decode [% ]", values.toString())
                }
                else if source.invertedSamples or source.decodePresent
                {
                    dictionary += " /Decode ["
                    for component in source.channels
                    {
                        dictionary += (source.invertedSamples & (1_u8 << component)) ? "1 0 " : "0 1 "
                    }

                    dictionary += ']'
                }

                if source.colorKey.count
                {
                    dictionary += " /Mask ["
                    for bound in source.colorKey
                    {
                        dictionary.appendFormat("% ", bound)
                    }

                    dictionary += ']'
                }

                if source.filter == .Dct and source.jpegColorTransform >= 0
                {
                    dictionary.appendFormat(" /DecodeParms << /ColorTransform % >>", source.jpegColorTransform)
                }
                else if source.filter == .Ccitt
                {
                    let fax = ref source.fax
                    dictionary.appendFormat(" /DecodeParms << /K % /Columns %", fax.k, image.width)
                    if fax.rows >= 0
                    {
                        dictionary.appendFormat(" /Rows %", fax.rows)
                    }

                    if fax.blackIs1
                    {
                        dictionary += " /BlackIs1 true"
                    }

                    if fax.byteAlign
                    {
                        dictionary += " /EncodedByteAlign true"
                    }

                    if fax.endOfLine
                    {
                        dictionary += " /EndOfLine true"
                    }

                    if not fax.endOfBlock
                    {
                        dictionary += " /EndOfBlock false"
                    }

                    if fax.damagedRows
                    {
                        dictionary.appendFormat(" /DamagedRowsBeforeError %", fax.damagedRows)
                    }

                    dictionary += " >>"
                }
                else if source.predictor > 1
                {
                    dictionary.appendFormat(" /DecodeParms << /Predictor % /Colors % /Columns % /BitsPerComponent % >>", source.predictor, source.channels, image.width, source.bits)
                }

                if source.interpolate or source.interpolatePresent
                {
                    dictionary += source.interpolate ? " /Interpolate true" : " /Interpolate false"
                }

                let mask = source.softMask()
                var maskObject: u32
                if mask
                {
                    if mask.imageIntent.count
                    {
                        dictionary.appendFormat(" /Intent /%", mask.imageIntent.toString())
                    }

                    maskObject       = deref nextObject
                    deref nextObject += 1
                    dictionary.appendFormat(" /SMask % 0 R", maskObject)
                }

                // The editable document owns these immutable bytes through the final write.
                let borrow = .borrowStreams and source.bytes.count >= MinBorrowedStreamSize
                .streamObject(imageObject.number, source.bytes.toSlice(), dictionary.toString(), borrow)
                if mask
                {
                    let maskFilter = encodedImageFilterName(mask.filter)
                    var maskDict   = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /DeviceGray /BitsPerComponent % /Filter /%", mask.width, mask.height, mask.bits, maskFilter)
                    if mask.predictor > 1
                    {
                        maskDict.appendFormat(" /DecodeParms << /Predictor % /Colors 1 /Columns % /BitsPerComponent % >>", mask.predictor, mask.width, mask.bits)
                    }

                    if mask.matte.channels
                    {
                        var values: ConcatBuffer
                        for i in mask.matte.channels
                        {
                            values.addBytes(" ")
                            StrConv.Dtoa.appendInvariant(ref values, mask.matte.values[i], 'f'_u8, -1, false)
                        }

                        maskDict.appendFormat(" /Matte [% ]", values.toString())
                    }

                    if mask.decodePresent
                    {
                        maskDict += mask.inverted ? " /Decode [1 0]" : " /Decode [0 1]"
                    }

                    if mask.interpolatePresent
                    {
                        maskDict += mask.interpolate ? " /Interpolate true" : " /Interpolate false"
                    }

                    if mask.intent.count
                    {
                        maskDict.appendFormat(" /Intent /%", mask.intent.toString())
                    }

                    let borrowMask = .borrowStreams and mask.bytes.count >= MinBorrowedStreamSize
                    .streamObject(maskObject, mask.bytes.toSlice(), maskDict.toString(), borrowMask)
                }

                continue
            }

            var encoded    = #move encodeImagePixels(image)
            let width      = cast(u64, image.width)
            let components = encoded.isGray or encoded.palette.count ? 1_u64 : 3_u64
            var samples    = #move try compressImageSamples(ref .zlib, ref encoded.samples, width, components, encoded.bitsPerComponent, not encoded.palette.count)
            var maskObject: u32
            if encoded.alpha.count
            {
                maskObject       = deref nextObject
                deref nextObject += 1
            }

            var dictionary: String
            if encoded.palette.count
            {
                dictionary = indexedImageDictionary(image.width, image.height, encoded.bitsPerComponent, "FlateDecode", "RGB", encoded.palette.toSlice(), 3)
            }
            else
            {
                dictionary = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /Device% /BitsPerComponent % /Filter /FlateDecode", image.width, image.height, encoded.isGray ? "Gray" : "RGB", encoded.bitsPerComponent)
            }

            if source.interpolate or source.interpolatePresent
            {
                dictionary += source.interpolate ? " /Interpolate true" : " /Interpolate false"
            }

            if maskObject
            {
                dictionary.appendFormat(" /SMask % 0 R", maskObject)
            }

            if samples.predicted
            {
                appendImagePredictor(ref dictionary, width, components, encoded.bitsPerComponent)
            }

            .streamObject(imageObject.number, ref samples.bytes, dictionary.toString())

            if maskObject
            {
                var maskData = #move try compressImageSamples(ref .zlib, ref encoded.alpha, width, 1, encoded.alphaBits)
                var maskDict = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /DeviceGray /BitsPerComponent % /Filter /FlateDecode", image.width, image.height, encoded.alphaBits)
                if maskData.predicted
                {
                    appendImagePredictor(ref maskDict, width, 1, encoded.alphaBits)
                }

                .streamObject(maskObject, ref maskData.bytes, maskDict.toString())
            }
        }
    }
}

// Streams generated pages through the same object encoder. Only the current page, its encoded
// bytes, and the cross-reference and page-tree indexes need to be retained.
internal func writeGeneratedDocument(file: *File.FileStream, count: u64, source: func||(u64)->Page fail) fail
{
    if not count or count > cast(u64, Swag.U32.Max - 4) / 4
    {
        fail BadParameterError{}
    }

    var writer: Writer
    writer.writeHeader()
    writer.beginObject(InfoObject)
    writer.append("<< >>\n")
    writer.endObject()

    var nextObject = 4_u32
    var pages:         Array!{u32}
    let noFonts:       Array!{StandardFont}
    let noFontObjects: Array!{u32}
    for i in count
    {
        let page    = #move try source(i)
        let objects = #move try allocatePageObjects(ref page, ref nextObject)
        if objects.content
        {
            try writer.writePage(ref page, ref objects, noFonts.toSlice(), noFontObjects.toSlice(), ref nextObject)
        }
        else
        {
            writer.writeEmptyPage(ref page, objects.page)
        }

        try writer.flush(file)
        pages.add(objects.page)
    }

    writer.beginObject(PagesObject)
    writer.append("<< /Type /Pages /Count ")
    writer.appendUnsigned(count)
    writer.append(" /Kids [")
    for number in pages
    {
        writer.append(" ")
        writer.appendReference(number)
    }

    writer.append(" ] >>\n")
    writer.endObject()
    writer.writeTrailer(nextObject)
    try writer.flush(file)
}

private func prepareDocumentWriter(document: *const Document, borrowStreams: bool, format: CrossReferenceFormat)->Writer fail
{
    if not document.pages.count
    {
        fail BadParameterError{}
    }

    var nextObject = 4_u32
    var xmpObject: u32
    if document.xmpPacket.count
    {
        xmpObject  = nextObject
        nextObject += 1
    }

    let fonts = try documentFonts(document)
    var fontObjects: Array!{u32}
    for _ in fonts
    {
        fontObjects.add(nextObject)
        nextObject += 1
    }

    var layout:       Array!{PageObjects}
    var contentPages: u32
    var hasLabels    = false
    var imageSources = ImageSources{borrowStreams: borrowStreams}
    for page in document.pages
    {
        let objects = #move try allocatePageObjects(page, ref nextObject, ref imageSources)
        contentPages += cast(u32, objects.content != 0)
        layout.add(#move objects)
        hasLabels = hasLabels or page.label.style != .Automatic
    }

    var writer = Writer{borrowStreams: borrowStreams, shareFontPrograms: true, shareStandardFonts: contentPages > 1}

    // Reserve the copied streams plus room for their dictionaries and the page tree.
    if imageSources.encodedBytes >= 65536
    {
        let overhead = Math.min(65536_u64, cast(u64, nextObject) * 512)
        writer.bytes.reserve(imageSources.encodedBytes + overhead)
    }

    var outlineObject: u32
    if document.outline.count
    {
        if document.outline.count >= cast(u64, Swag.U32.Max - nextObject)
        {
            fail BadParameterError{"too many PDF bookmarks"}
        }

        outlineObject = nextObject
        nextObject    += cast(u32, document.outline.count) + 1
    }

    writer.offsets.resize(nextObject)
    var labels: String
    if hasLabels
    {
        labels = #move try pageLabelDictionary(document)
    }

    writer.writeHeader(document.uriBase.toString(), labels.toString(), outlineObject, xmpObject)
    if xmpObject
    {
        let packet = document.xmpPacket.toSlice()
        writer.streamObject(xmpObject, packet, "/Type /Metadata /Subtype /XML", borrowStreams and packet.count >= MinBorrowedStreamSize)
    }

    if outlineObject
    {
        try writer.writeOutline(document, layout.toSlice(), outlineObject)
    }

    writer.beginObject(PagesObject)
    writer.append("<< /Type /Pages /Count ")
    writer.appendUnsigned(document.pages.count)
    writer.append(" /Kids [")
    for objects in layout
    {
        writer.append(" ")
        writer.appendReference(objects.page)
    }

    writer.append(" ] >>\n")
    writer.endObject()

    writer.beginObject(InfoObject)
    writer.append(try infoDictionary(ref document.metadata))
    writer.endObject()

    for font, index in fonts
    {
        writer.beginObject(fontObjects[index])
        // A symbol face keeps its own encoding.
        let latin = font.isSymbolic() ? "" : " /Encoding /WinAnsiEncoding"
        writer.append(Format.toString("<< /Type /Font /Subtype /Type1 /BaseFont /%", font.baseFontName()).toString())
        writer.append(latin)
        writer.append(" >>\n")
        writer.endObject()
    }

    for page, pageIndex in document.pages
    {
        let objects = ref layout[pageIndex]
        var annotations: Array!{u32}
        if page.links.count
        {
            annotations = #move try writer.writePageLinks(page, document, layout.toSlice(), ref nextObject)
        }

        if objects.content
        {
            try writer.writePage(page, objects, fonts.toSlice(), fontObjects.toSlice(), ref nextObject, annotations.toSlice())
        }
        else
        {
            writer.writeEmptyPage(page, objects.page, annotations.toSlice())
        }
    }

    if format == .Stream
    {
        writer.writeXrefStream(nextObject)
    }
    else
    {
        writer.writeTrailer(nextObject)
    }

    return #move writer
}

func encodeDocument(document: *const Document, format: CrossReferenceFormat)->Array!{u8} fail
{
    let writer = #move try prepareDocumentWriter(document, borrowStreams: false, format: format)
    return #move writer.bytes
}

internal func saveDocument(document: *const Document, fileName: string, format: CrossReferenceFormat) fail
{
    // Finish encoding all fallible content before writing, and publish only a whole document.
    var writer = #move try prepareDocumentWriter(document, borrowStreams: true, format: format)
    if writer.streams.isEmpty()
    {
        try File.writeAllBytesAtomic(fileName, writer.bytes.toSlice())
        return
    }

    var staged = File.stage(fileName)
    var file   = try File.openWrite(staged.path.toString())
    try writer.flush(ref file)
    file.close()
    try staged.commit()
}
