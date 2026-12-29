#global internal
#global namespace Metafile

using Core

const GlyphSize             = 256_u32
private const TextLimit     = 8192_u64
private const SymbolCharset = 2_u8

// The code pages that a text decoder receives for the bytes of the Symbol and of the Wingdings fonts.
private const SymbolPage    = 42_u32
private const WingdingsPage = 43_u32

// The bits of `SetTextAlign` and of the options of a text record.
namespace TextFlag
{
    const UpdatePosition = 1_u32
    const Horizontal     = 6_u32
    const Right          = 2_u32
    const Center         = 6_u32
    const Vertical       = 24_u32
    const Bottom         = 8_u32
    const Baseline       = 24_u32

    const OpaqueBox  = 0x0002_u32
    const ClippedBox = 0x0004_u32
    const Glyphs     = 0x0010_u32
    const TwoAxes    = 0x2000_u32
}

// The characters of one text record. `advances` is empty when the record leaves the spacing to the font.
struct TextRun
{
    codes:    Array!{u32}
    advances: Array!{f64}     // The distance from each character to the next, in logical units.
    glyphs:   bool            // The codes are glyph numbers of the font.
}

impl TextRun
{
    // Reads single-byte or double-byte text in the character set of the font.
    func fromBytes(device: *Device, bytes: [..] const u8, advances: [..] const f64)->TextRun
    {
        var result: #returntype
        let page  = codePageOf(device.state.font.charset)
        let count = Math.min(bytes.count, TextLimit)
        var index = 0_u64
        while index < count
        {
            // A pair of bytes gives one character, which takes the advances of both.
            let size    = isLeadByte(bytes[index], page) and index + 1 < count ? 2_u64 : 1_u64
            var advance = 0.0_f64
            for at in index until Math.min(index + size, advances.count)
            {
                advance += advances[at]
            }

            result.codes.add(device.decode(bytes[index until index + size], page))
            if advances.count
            {
                result.advances.add(advance)
            }

            index += size
        }

        return result
    }

    // Reads UTF-16 text, or glyph numbers.
    func fromUnits(units: [..] const u16, advances: [..] const f64, glyphs: bool)->TextRun
    {
        var result = TextRun{glyphs: glyphs}
        var index  = 0_u64
        while index < Math.min(units.count, TextLimit)
        {
            var code = cast(u32, units[index])
            var used = 1_u64
            if not glyphs
            {
                let {c, eat} = Utf16.decodeRune(units[index until units.count])
                code = cast(u32, c)
                used = Math.max(cast(u64, eat), 1)
            }

            result.codes.add(code)
            if advances.count
            {
                var advance = 0.0_f64
                for unit in index until Math.min(index + used, advances.count)
                {
                    advance += advances[unit]
                }

                result.advances.add(advance)
            }

            index += used
        }

        return result
    }
}

// The Windows code page of the character set of a font.
private func codePageOf(charset: u8)->u32
{
    switch charset
    {
    case 77:       return 10000
    case 128:      return 932
    case 129:      return 949
    case 130:      return 1361
    case 134:      return 936
    case 136:      return 950
    case 161:      return 1253
    case 162:      return 1254
    case 163:      return 1258
    case 177:      return 1255
    case 178:      return 1256
    case 186:      return 1257
    case 204:      return 1251
    case 222:      return 874
    case 238:      return 1250
    case 254, 255: return 437
    default:       return 1252
    }
}

private func isLeadByte(value: u8, page: u32)->bool
{
    switch page
    {
    case 932: return (value >= 0x81 and value <= 0x9F) or (value >= 0xE0 and value <= 0xFC)
    case 936, 949, 950: return value >= 0x81 and value <= 0xFE
    default:  return false
    }
}

// The family that stands in for a common one that is not installed.
private func substituteFamily(name: string)->string
{
    switch name
    {
    case "arial", "helvetica", "helv", "system", "ms sans serif", "ms shell dlg", "ms shell dlg 2": return "Liberation Sans"
    case "times new roman", "times", "tms rmn", "ms serif": return "Liberation Serif"
    case "courier new", "courier", "terminal", "fixedsys":  return "Liberation Mono"
    case "calibri", "calibri light":                        return "Carlito"
    case "cambria":                                         return "Caladea"
    default:                                                return ""
    }
}

// Looks for a face among the installed ones.
private func installedFace(request: *const FaceRequest)->maybe *const TypeFace
{
    let style = request.bold ? (request.italic ? FontFamilyStyle.BoldItalic : .Bold) : (request.italic ? FontFamilyStyle.Italic : .Regular)
    if request.character
    {
        const Families: [?] string = ["DejaVu Sans", "Segoe UI", "Segoe UI Symbol", "Arial Unicode MS", "Noto Sans", "Noto Sans Symbols2", "Noto Sans CJK SC"]
        for i in request.attempt until Families.count
        {
            if let face = catch FontFamily.createTypeFace(Families[i], style) orelse null
            {
                return face
            }
        }

        return null
    }

    let lowered = String.from(request.family).toLower()
    let generic = request.fixedPitch ? ["Courier New", "Liberation Mono", "DejaVu Sans Mono"] : ["Arial", "Liberation Sans", "DejaVu Sans"]
    for family in [request.family, substituteFamily(lowered.toString()), generic[0], generic[1], generic[2]] where family.count
    {
        if let face = catch FontFamily.createTypeFace(family, style) orelse null
        {
            return face
        }
    }

    return null
}

impl Device
{
    // The character that some bytes stand for in a code page, or U+FFFD when nothing here knows it.
    private mtd decode(bytes: [..] const u8, page: u32)->u32
    {
        if page < 100 or bytes.count > 1 or bytes[0] >= 128
        {
            if let decoder = .decodeText
            {
                let text = decoder(bytes, page)
                if not text.isEmpty()
                {
                    return cast(u32, Utf8.decodeRune(text.toSlice()).c)
                }
            }
            else if page == 1252
            {
                return cast(u32, Text.windows1252Rune(bytes[0]))
            }

            return 0xFFFD
        }

        return bytes[0]
    }

    // The character that a code of a record stands for. The symbol fonts give their own meaning to the first codes,
    // with or without the private-use offset 0xF000.
    private mtd characterOf(code: u32)->u32
    {
        let font      = ref .state.font
        let wingdings = Utf8.compare(font.face, "Wingdings", .Latin1NoCase) == 0
        if not wingdings and Utf8.compare(font.face, "Symbol", .Latin1NoCase) != 0
        {
            return code
        }

        let position = code >= 0xF000 and code <= 0xF0FF ? code - 0xF000 : code
        if position > 255 or not .decodeText
        {
            return code
        }

        let symbol = .decode([cast(u8, position)], wingdings ? WingdingsPage : SymbolPage)
        return symbol == 0xFFFD ? code : symbol
    }

    // The face of a family, or of the one that stands in for it.
    mtd resolveFace(family: string, bold, italic, fixedPitch: bool)->maybe *const TypeFace
    {
        let request  = FaceRequest{family, bold, italic, fixedPitch}
        let resolver = .typeFace orelse ref installedFace
        return resolver(ref request)
    }

    // The measures of a face, at `GlyphSize` pixels.
    mtd measures(face: *const TypeFace)->*Font
        where ends .fonts => .fonts.createFont(face, GlyphSize, .Bitmap)

    // The font itself, or another face that holds a character missing from it.
    mtd faceFor(code: u32, face: *const TypeFace)->maybe *const TypeFace
        where result from me or face
        where ends .fonts
        where ends .fallbacks
    {
        let character = cast(rune, code)
        if .measures(face).glyphIndex(character)
        {
            return face
        }

        if let known = .fallbacks.tryFind(code)
        {
            return known.value.face
        }

        const MaxAttempts = 16_u32
        let resolver = .typeFace orelse ref installedFace
        var found: maybe *const TypeFace
        for attempt in MaxAttempts
        {
            let request   = FaceRequest{"", false, false, false, character, attempt}
            let candidate = resolver(ref request)
            if not candidate
            {
                break
            }

            if .measures(candidate).glyphIndex(character)
            {
                found = candidate
                break
            }
        }

        .fallbacks.add(code, FallbackFace{found})
        return found
    }
}

struct FallbackFace
{
    #[Swag.View]
    face: maybe *const TypeFace
}

// One character ready to paint.
private struct PlacedGlyph
{
    #[Swag.View]
    face: maybe *const TypeFace
    #[Swag.View]
    font:    maybe *Font     // The same face, for its measures.
    glyph:   u32
    offset:  f64
    advance: f64
}

impl Device
{
    // Draws text at a reference point, with the alignment, the font and the colors of the state. `box` and `options`
    // are those of an extended text record.
    mtd drawText(run: *const TextRun, reference: Spot, box: Box, options: u32)
        where ends .canvas
        where ends .fonts
        where ends .path.points
        where ends .fallbacks
        where ends .path.verbs
    {
        let state = ref .state
        let clip  = state.clip
        let drawn = not .inPath
        defer .state.clip = clip
        if drawn and options & TextFlag.OpaqueBox
        {
            .fillBox(box, state.paperColor)
        }

        if drawn and options & TextFlag.ClippedBox
        {
            .clipBox(box, .And)
        }

        let font = ref state.font
        let face = .resolveFace(font.face.toString(), font.bold, font.italic, font.fixedPitch)
        if not face
        {
            .leaveOut(.Font)
            return
        }

        if run.codes.isEmpty() or .canvas.isExhausted()
        {
            return
        }

        if run.glyphs and Utf8.compare(face.familyName(), font.face, .Latin1NoCase) != 0
        {
            // Glyph numbers mean nothing in a font that stands in for the named one.
            .leaveOut(.Font)
            return
        }

        // A positive height is that of the line, a negative one that of the letters.
        let measures = .measures(face)
        let ascent   = Math.abs(cast(f64, measures.ascent)) / GlyphSize
        let descent  = Math.abs(cast(f64, measures.descent)) / GlyphSize
        let em       = font.height < 0 ? -font.height : font.height > 0 ? font.height / Math.max(ascent + descent, 0.5) : 12.0
        var stretch  = 1.0_f64
        if font.width
        {
            let digit = cast(f64, catch measures.referenceGlyphAdvance(measures.glyphIndex('0'_rune)) orelse 0) / GlyphSize
            stretch = digit > 0 ? Math.clamp(Math.abs(font.width) / (digit * em), 0.1, 10.0) : 1.0
        }

        var glyphs: Array!{PlacedGlyph}
        var width = 0.0_f64
        for code, index in run.codes
        {
            var glyph = PlacedGlyph{face: face, font: measures, glyph: code, offset: width}
            if not run.glyphs
            {
                let character = .characterOf(code)
                glyph.face = .faceFor(character, face)
                if let owner = glyph.face
                {
                    glyph.font  = .measures(owner)
                    glyph.glyph = glyph.font.glyphIndex(cast(rune, character))
                }
                else if code > 0x20
                {
                    .leaveOut(.Character)
                }
            }

            if index < run.advances.count
            {
                glyph.advance = run.advances[index]
            }
            else if glyph.face
            {
                let size = catch glyph.font!.referenceGlyphAdvance(glyph.glyph) orelse 0
                glyph.advance = cast(f64, size) / GlyphSize * em * stretch + state.extraSpacing
                if code == 0x20
                {
                    glyph.advance += state.breakSpacing
                }
            }

            width += glyph.advance
            glyphs.add(glyph)
        }

        let updates = (state.textAlign & TextFlag.UpdatePosition) != 0
        let anchor  = updates ? state.position : reference
        var left    = 0.0_f64
        switch state.textAlign & TextFlag.Horizontal
        {
        case TextFlag.Right:  left = -width
        case TextFlag.Center: left = -width / 2
        }

        var baseline = ascent * em
        switch state.textAlign & TextFlag.Vertical
        {
        case TextFlag.Baseline: baseline = 0
        case TextFlag.Bottom:   baseline = -descent * em
        }

        let place = .textTransform(anchor)
        if drawn and state.opaque and not (options & TextFlag.OpaqueBox)
        {
            .fillTextBox({left, baseline - ascent * em, left + width, baseline + descent * em}, place, state.paperColor)
        }

        var ink: Outline
        for ref glyph in glyphs where glyph.face != null
        {
            let size = Matrix{m11: em / GlyphSize * stretch, m22: em / GlyphSize, dx: left + glyph.offset, dy: baseline}
            appendGlyphCurves(ref ink, glyph.face, glyph.glyph, size.followedBy(place))
        }

        if not drawn
        {
            .path.append(ref ink, {})
            .figureOpen = false
        }
        else
        {
            .canvas.fill(ref ink, false, Paint{color: state.textColor}, ref state.clip)
        }

        let thickness = em * 0.06
        if drawn and font.underline
        {
            .fillTextBox({left, baseline + em * 0.1, left + width, baseline + em * 0.1 + thickness}, place, state.textColor)
        }

        if drawn and font.struck
        {
            .fillTextBox({left, baseline - em * 0.28, left + width, baseline - em * 0.28 + thickness}, place, state.textColor)
        }

        if updates
        {
            let turn = -font.escapement * 0.0017453292519943296
            .state.position = {anchor.x + width * Math.cos(turn), anchor.y + width * Math.sin(turn)}
        }
    }

    private mtd fillTextBox(box: Box, place: Matrix, color: u32)
    {
        var shape:   Outline
        var outline: Outline
        shape.addClosed(box.corners())
        outline.append(ref shape, place)
        .canvas.fill(ref outline, false, Paint{color: color}, ref .state.clip)
    }

    // From the baseline of a text, in logical units with rows going down, to the canvas. The mapping scales letters
    // but does not mirror them; only a world transform turns them.
    private mtd const textTransform(anchor: Spot)->Matrix
    {
        let turn   = -.state.font.escapement * 0.0017453292519943296
        let rotate = Matrix{Math.cos(turn), Math.sin(turn), -Math.sin(turn), Math.cos(turn), 0, 0}
        var result = .transform
        result.dx = 0
        result.dy = 0
        let size = result.scale()
        if Math.abs(result.m12) < size * 0.0001 and Math.abs(result.m21) < size * 0.0001
        {
            let turned = result.m11 < 0 and result.m22 < 0 and .state.world.m11 < 0 and .state.world.m22 < 0
            result.m11 = turned ? result.m11 : Math.abs(result.m11)
            result.m22 = turned ? result.m22 : Math.abs(result.m22)
            result     = result.followedBy(rotate)
        }
        else
        {
            if result.determinant() < 0
            {
                result.m21 = -result.m21
                result.m22 = -result.m22
            }

            result = rotate.followedBy(result)
        }

        let origin = .transform.apply(anchor)
        result.dx = origin.x
        result.dy = origin.y
        return result
    }
}

// Adds the curves of a glyph, measured at `GlyphSize` pixels.
func appendGlyphCurves(ink: *Outline, face: *const TypeFace, glyph: u32, place: Matrix)
    where ends ink.points
    where ends ink.verbs
{
    func at(place: *const Matrix, point: Math.Vector2)->Spot => place.apply({cast(f64, point.x), cast(f64, point.y)})

    var built = catch face.buildGlyphOutline(glyph, GlyphSize) { return
    }
    for ref owner in built.outline.paths
    {
        let path = owner.get()
        var last = path.startPoint
        ink.move(at(ref place, last))
        for element in path.elements
        {
            let end = element.position
            switch element.type
            {
            case .Bezier1:

                // The same curve with two control points.
                let first  = last + (element.p1 - last) * (2.0 / 3.0)
                let second = end + (element.p1 - end) * (2.0 / 3.0)
                ink.curve(at(ref place, first), at(ref place, second), at(ref place, end))

            case .Bezier2:
                ink.curve(at(ref place, element.p1), at(ref place, element.p2), at(ref place, end))

            case .Line, .Arc, .Curve:
                ink.line(at(ref place, end))
            }

            last = end
        }

        ink.close()
    }
}
