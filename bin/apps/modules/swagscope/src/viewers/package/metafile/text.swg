#global internal
#global namespace Viewers.Package.Metafile

using Core, Pixel

private const GlyphSize     = 256_u32
private const TextLimit     = 8192_u64
private const SymbolCharset = 2_u8
private const FallbackFamilies: [?] string = ["DejaVu Sans", "Liberation Sans", "Segoe UI", "Segoe UI Symbol",
                                              "Cambria Math", "OpenSymbol", "Noto Sans", "Noto Sans Math"]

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
    func fromBytes(bytes: [..] const u8, advances: [..] const f64, charset: u8)->TextRun
    {
        var result:  #returntype
        var decoder: Rtf.Decoder
        let named   = Rtf.charsetCodePage(charset)
        let page    = charset == SymbolCharset or not named ? 1252_u32 : named
        var pending = 0.0_f64
        for index in Math.min(bytes.count, TextLimit)
        {
            if index < advances.count
            {
                pending += advances[index]
            }

            // The first byte of a pair gives no character yet, so its advance goes to the character that ends the pair.
            var text: String
            decoder.append(ref text, bytes[index until index + 1], page)
            Utf8.visitRunes(text.toString())
            {
                result.codes.add(cast(u32, c))
                if advances.count
                {
                    result.advances.add(pending)
                }

                pending = 0
            }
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

// The faces of a family, or of the one that stands in for it, and the embedded ones where neither is installed.
private func resolveFace(font: *const TextFont)->*TypeFace fail
{
    let style = font.bold ? (font.italic ? FontFamilyStyle.BoldItalic : .Bold) : (font.italic ? FontFamilyStyle.Italic : .Regular)
    let name  = font.face.toLower()
    var names: [3] string = [font.face.toString(), "", ""]
    var fixed = font.fixedPitch
    switch name.toString()
    {
    case "arial", "helvetica", "system", "ms sans serif", "ms shell dlg":
        names = [font.face.toString(), "Arial", "Liberation Sans"]
        fixed = false

    case "times new roman", "times", "tms rmn", "ms serif":
        names = [font.face.toString(), "Times New Roman", "Liberation Serif"]

    case "courier new", "courier", "terminal", "fixedsys":
        names = [font.face.toString(), "Courier New", "Liberation Mono"]
        fixed = true

    case "calibri", "calibri light":
        names = [font.face.toString(), "Calibri", "Carlito"]

    case "cambria":
        names = ["Cambria", "Caladea", ""]
    }

    let faces = MarkdownText.systemFaces(names)
    return faces[cast(u64, style)] orelse try Gui.embeddedTypeFace(fixed, style)
}

impl Device
{
    // The measures of a face, at `GlyphSize` pixels.
    private mtd measures(face: *TypeFace)->*Font => .fonts.createFont(face, GlyphSize, .Bitmap)

    // The font itself, or another face that holds a character missing from it.
    private mtd faceFor(code: rune, face: *TypeFace)->maybe *TypeFace
    {
        if .measures(face).glyphIndex(code)
        {
            return face
        }

        for family in FallbackFamilies
        {
            let faces = MarkdownText.systemFaces([family])
            if let candidate = faces[0] where .measures(candidate).glyphIndex(code) != 0
            {
                return candidate
            }
        }

        let embedded = catch Gui.embeddedTypeFace(false, .Regular) orelse face
        return .measures(embedded).glyphIndex(code) ? embedded : null
    }
}

// One character ready to paint.
private struct PlacedGlyph
{
    face:    maybe *TypeFace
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
    {
        let state = ref .state
        let clip  = state.clip
        defer .state.clip = clip
        if options & TextFlag.OpaqueBox
        {
            .fillBox(box, state.paperColor)
        }

        if options & TextFlag.ClippedBox
        {
            .clipBox(box, .And)
        }

        let font = ref state.font
        let face = catch resolveFace(font) { .leaveOut(); return; }
        if run.codes.isEmpty() or .surface.isExhausted()
        {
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
                let character = font.character(code)
                glyph.face = .faceFor(character, face)
                if let owner = glyph.face
                {
                    glyph.font  = .measures(owner)
                    glyph.glyph = glyph.font.glyphIndex(character)
                }

                .approximate = .approximate or (not glyph.face and code > 0x20)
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
        if state.opaque and not (options & TextFlag.OpaqueBox)
        {
            .fillTextBox({left, baseline - ascent * em, left + width, baseline + descent * em}, place, state.paperColor)
        }

        var ink: Outline
        for ref glyph in glyphs where glyph.face != null
        {
            let size = Matrix{m11: em / GlyphSize * stretch, m22: em / GlyphSize, dx: left + glyph.offset, dy: baseline}
            appendGlyph(ref ink, glyph, size.followedBy(place))
        }

        .surface.spend(ink.points.count * 4)
        .surface.fill(ref ink, false, Paint{color: state.textColor}, state.clip)

        let thickness = em * 0.06
        if font.underline
        {
            .fillTextBox({left, baseline + em * 0.1, left + width, baseline + em * 0.1 + thickness}, place, state.textColor)
        }

        if font.struck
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
        var outline: Outline
        outline.start()
        for corner in box.corners()
        {
            outline.add(place.apply(deref corner))
        }

        outline.close()
        .surface.fill(ref outline, false, Paint{color: color}, .state.clip)
    }

    // From the baseline of a text, in logical units with rows going down, to the surface. The mapping scales letters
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

impl TextFont
{
    // The character that a code of a record stands for. The symbol fonts give their own meaning to the first codes,
    // with or without the private-use offset 0xF000.
    mtd const character(code: u32)->rune
    {
        let wingdings = Utf8.compare(.face, "Wingdings", .Latin1NoCase) == 0
        if wingdings or Utf8.compare(.face, "Symbol", .Latin1NoCase) == 0
        {
            let position = code >= 0xF000 and code <= 0xF0FF ? code - 0xF000 : code
            if let symbol = Rtf.symbolRune(position, wingdings) where symbol != 0
            {
                return symbol
            }
        }

        return cast(rune, code)
    }
}

private func appendGlyph(ink: *Outline, glyph: *const PlacedGlyph, place: Matrix)
{
    var built = catch glyph.face!.buildGlyphOutline(glyph.glyph, GlyphSize) { return; }
    for path in built.outline.toSlice()
    {
        ink.start()
        for point in path.flattenedPolygon().points
        {
            ink.add(place.apply({cast(f64, point.x), cast(f64, point.y)}))
        }

        ink.close()
    }
}
