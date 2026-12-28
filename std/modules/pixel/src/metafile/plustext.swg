#global internal
#global namespace Metafile

using Core

private const CharacterLimit = 8192_u64

private namespace PlusStyle
{
    const Bold      = 1_u32
    const Italic    = 2_u32
    const Underline = 4_u32
    const Struck    = 8_u32
}

private namespace PlusFormatFlag
{
    const Vertical = 0x0002_u32
    const NoWrap   = 0x1000_u32
    const NoClip   = 0x4000_u32
}

// A font of GDI+ with its measures, in the coordinates of a record.
private struct PlusFace
{
    #[Swag.View]
    late face:       *const TypeFace
    em:              f64
    ascent, descent: f64
    underline:       bool
    struck:          bool
}

private struct PlusLetter
{
    #[Swag.View]
    face:     maybe *const TypeFace
    glyph:    u32
    advance:  f64
    isSpace:  bool
    isMarked: bool     // The letter of the keyboard shortcut.
}

// Draws the text of GDI+.
impl PlusPlayer
{
    // Finds the face of a font object. Returns false when nothing can stand in for it.
    private mtd openFace(device: *Device, index: u32, result: *PlusFace)->bool
    {
        let object = .find(index, .Font)
        if not object
        {
            device.leaveOut(.Damage)
            return false
        }

        let font   = ref object.font
        let bold   = (font.style & PlusStyle.Bold) != 0
        let italic = (font.style & PlusStyle.Italic) != 0
        let face   = device.resolveFace(font.family.toString(), bold, italic, false)
        if not face
        {
            device.leaveOut(.Font)
            return false
        }

        // The size of a font in the unit of the world or of the page follows the transform. Any other is a length.
        let measures = device.measures(face)
        let size     = font.unit > 2 ? font.size * .unitSize(font.unit) / Math.max(.state.unit, 1e-9) : font.size
        if not Math.isFinite(size) or size <= 0
        {
            device.leaveOut(.Damage)
            return false
        }

        result.face      = face
        result.em        = size
        result.ascent    = Math.abs(cast(f64, measures.ascent)) / GlyphSize * size
        result.descent   = Math.abs(cast(f64, measures.descent)) / GlyphSize * size
        result.underline = (font.style & PlusStyle.Underline) != 0
        result.struck    = (font.style & PlusStyle.Struck) != 0
        return true
    }

    private mtd letterOf(device: *Device, code: u32, face: *const PlusFace)->PlusLetter
    {
        var result = PlusLetter{isSpace: code == 0x20 or code == 0x09}
        result.face = device.faceFor(code, face.face)
        if let owner = result.face
        {
            let font = device.measures(owner)
            result.glyph   = font.glyphIndex(cast(rune, code))
            result.advance = cast(f64, catch font.referenceGlyphAdvance(result.glyph) orelse 0) / GlyphSize * face.em
        }
        else if code > 0x20
        {
            device.leaveOut(.Character)
        }

        return result
    }

    // Fills a box of the coordinates of a record.
    private mtd fillBar(device: *Device, box: Box, brush: *PlusBrush)
    {
        var shape:   Outline
        var outline: Outline
        shape.addClosed(box.corners())
        outline.append(ref shape, .transform())
        .fill(device, ref outline, false, brush)
    }

    // Lays text out in a box, as GDI+ does with a string format.
    mtd playString(device: *Device, flags: u32, data: *RecordReader)
        where ends device.canvas
        where ends device.fonts
        where ends device.fallbacks
    {
        var solid: PlusBrush
        let brush = .brushOf(device, flags, data.readU32(), ref solid)
        if not brush
        {
            return
        }

        let number = data.readU32()
        let count  = Math.min(cast(u64, data.readU32()), data.remaining() / 2)
        let box    = data.readPlusBox(false)
        var format = PlusFormat{}
        if let object = .find(number, .Format)
        {
            format = object.format
        }

        var face: PlusFace
        if data.short or not .openFace(device, flags, ref face)
        {
            return
        }

        if format.flags & PlusFormatFlag.Vertical
        {
            device.leaveOut(.Effect)
        }

        // The units, the end of each paragraph being a line feed.
        var units: Array!{u16}
        for _ in Math.min(count, CharacterLimit)
        {
            units.add(data.readU16())
        }

        var lines: Array!{PlusLine}
        lines.add(PlusLine{})
        var index    = 0_u64
        var isMarked = false
        while index < units.count
        {
            let {c, eat} = Utf16.decodeRune(units[index until units.count])
            let code     = cast(u32, c)
            index += Math.max(cast(u64, eat), 1)
            if code == '&'_rune and format.hotkey and not isMarked
            {
                isMarked = true
                continue
            }

            if code == '\n'_rune
            {
                lines.add(PlusLine{})
            }
            else if code >= 0x20 or code == '\t'_rune
            {
                var letter = .letterOf(device, code, ref face)
                letter.isMarked = isMarked and format.hotkey == 1
                letter.advance  *= format.tracking
                lines.backPtr().letters.add(letter)
            }

            isMarked = false
        }

        let lead  = face.em * format.lead
        let trail = face.em * format.trail
        if box.width() > 0 and not (format.flags & PlusFormatFlag.NoWrap)
        {
            lines = wrapped(lines.toSlice(), Math.max(box.width() - lead - trail, 0))
        }

        // The lines that start below the box are not drawn.
        let step   = face.ascent + face.descent
        let height = step * cast(f64, lines.count)
        var top    = box.top
        switch format.lineAlign
        {
        case 1: top += (box.height() - height) / 2
        case 2: top += box.height() - height
        }

        var ink: Outline
        for ref line, row in lines
        {
            let start = top + cast(f64, row) * step
            if box.height() > 0 and not (format.flags & PlusFormatFlag.NoClip) and start >= box.bottom
            {
                break
            }

            let width = line.width()
            var left  = box.left + lead
            switch format.align
            {
            case 1: left = box.left + (box.width() - width) / 2
            case 2: left = box.right - trail - width
            }

            let baseline = start + face.ascent
            var at       = left
            for ref letter in line.letters
            {
                .addLetter(ref ink, letter, ref face, at, baseline, .transform())
                if letter.isMarked
                {
                    .fillBar(device, underlineOf(at, letter.advance, baseline, face.em), brush)
                }

                at += letter.advance
            }

            .drawBars(device, ref face, left, width, baseline, brush)
        }

        if not ink.isEmpty()
        {
            .fill(device, ref ink, false, brush)
        }
    }

    private mtd addLetter(ink: *Outline, letter: *const PlusLetter, face: *const PlusFace, x, baseline: f64, transform: Matrix)
    {
        if let owner = letter.face
        {
            let scale = face.em / GlyphSize
            appendGlyphCurves(ink, owner, letter.glyph, Matrix{m11: scale, m22: scale, dx: x, dy: baseline}.followedBy(transform))
        }
    }

    private mtd drawBars(device: *Device, face: *const PlusFace, left, width, baseline: f64, brush: *PlusBrush)
    {
        if face.underline
        {
            .fillBar(device, underlineOf(left, width, baseline, face.em), brush)
        }

        if face.struck
        {
            .fillBar(device, {left, baseline - face.em * 0.28, left + width, baseline - face.em * 0.22}, brush)
        }
    }

    // Draws characters or glyphs at stated positions.
    mtd playDriverString(device: *Device, flags: u32, data: *RecordReader)
        where ends device.canvas
        where ends device.fonts
        where ends device.fallbacks
    {
        const Characters   = 1_u32
        const VerticalText = 2_u32
        const FirstOnly    = 4_u32

        var solid: PlusBrush
        let brush = .brushOf(device, flags, data.readU32(), ref solid)
        if not brush
        {
            return
        }

        let options   = data.readU32()
        let hasMatrix = data.readU32() != 0
        let count     = cast(u64, data.readU32())
        var face: PlusFace
        if data.short or count > CharacterLimit or count * 10 > data.remaining()
        {
            device.leaveOut(.Damage)
            return
        }

        if not .openFace(device, flags, ref face)
        {
            return
        }

        if options & VerticalText
        {
            device.leaveOut(.Effect)
        }

        let wanted = .find(flags, .Font)!.font.family
        if not (options & Characters) and Utf8.compare(face.face.familyName(), wanted, .Latin1NoCase) != 0
        {
            // Glyph numbers mean nothing in a font that stands in for the named one.
            device.leaveOut(.Font)
            return
        }

        var codes: Array!{u32}
        for _ in count
        {
            codes.add(data.readU16())
        }

        // An odd number of glyphs is padded.
        if count & 1 and data.remaining() >= count * 8 + 2 + (hasMatrix ? 24_u64 : 0_u64)
        {
            data.skip(2)
        }

        var places: Array!{Spot}
        for _ in count
        {
            places.add(data.readRealPoint())
        }

        // The matrix turns and scales the letters around their position.
        let turn = hasMatrix ? data.readPlusMatrix() : Matrix{}
        if data.short
        {
            return
        }

        var ink: Outline
        var at:  Spot
        for code, index in codes
        {
            var letter: PlusLetter
            if options & Characters
            {
                letter = .letterOf(device, code, ref face)
            }
            else
            {
                letter.face    = face.face
                letter.glyph   = code
                letter.advance = cast(f64, catch device.measures(face.face).referenceGlyphAdvance(code) orelse 0) / GlyphSize * face.em
            }

            if index == 0 or not (options & FirstOnly)
            {
                at = places[index]
            }

            var place = turn
            place.dx += at.x
            place.dy += at.y
            .addLetter(ref ink, ref letter, ref face, 0, 0, place.followedBy(.transform()))
            at.x += letter.advance
        }

        if not ink.isEmpty()
        {
            .fill(device, ref ink, false, brush)
        }

        if (face.underline or face.struck) and places.count
        {
            .drawBars(device, ref face, places[0].x, at.x - places[0].x, places[0].y, brush)
        }
    }
}

private func underlineOf(left, width, baseline, em: f64)->Box => {left, baseline + em * 0.1, left + width, baseline + em * 0.16}

private struct PlusLine
{
    letters: Array!{PlusLetter}
}

private impl PlusLine
{
    // The width, without the spaces that end the line.
    mtd const width()->f64
    {
        var result = 0.0_f64
        var at     = 0.0_f64
        for ref letter in .letters
        {
            at += letter.advance
            if not letter.isSpace
            {
                result = at
            }
        }

        return result
    }
}

// Breaks lines after spaces, and within a word that is longer than a line.
private func wrapped(lines: [..] const PlusLine, width: f64)->Array!{PlusLine}
{
    var result: #returntype
    for ref line in lines
    {
        var start = 0_u64
        var space = 0_u64     // Where the last word starts.
        var at    = 0.0_f64
        var index = 0_u64
        while index < line.letters.count
        {
            let letter = ref line.letters[index]
            at += letter.advance
            if letter.isSpace
            {
                index += 1
                space = index
                continue
            }

            if at > width and index > start
            {
                let end = space > start ? space : index
                var part: PlusLine
                part.letters.add(line.letters[start until end])
                result.add(#move part)
                start = end
                space = end
                index = end
                at    = 0
                continue
            }

            index += 1
        }

        var part: PlusLine
        part.letters.add(line.letters[start until line.letters.count])
        result.add(#move part)
    }

    return result
}
