using Swag, Core

const TAG_GDEF = tableTag("GDEF")

// Names the role a face's `GDEF` table assigns to a glyph.
public enum GlyphClass
{
    None          // The face assigns no class to the glyph.
    Base          // A single character that marks can attach to.
    Ligature      // Several characters drawn as one glyph.
    Mark          // A combining mark positioned on another glyph.
    Component     // Part of another character.
}

// Describes one glyph a composite `glyf` outline draws.
//
// The linear terms are the unscaled values of the record: a component without a scale carries
// the identity. Offsets are in font design units.
public struct GlyphComponent
{
    public readonly
    {
        glyphIndex:     u32      // Glyph drawn as this component.
        hasOffset:      bool     // False when the record aligns two outline points instead of giving an offset.
        xOffset:        s32      // Horizontal displacement, or zero without `hasOffset`.
        yOffset:        s32      // Vertical displacement, or zero without `hasOffset`.
        parentPoint:    u16      // Point of the composite to align with, when `hasOffset` is false.
        childPoint:     u16      // Point of the component to align, when `hasOffset` is false.
        xx, xy, yx, yy: f64      // Linear terms applied before the displacement.
    }
}

// Holds what a face's tables record about one glyph, before any scaling.
//
// [[TrueType.Face.glyphRecord]] reads it without loading the outline or changing the reusable slot.
// The value owns its components and retains no font bytes.
public struct GlyphRecord
{
    public readonly
    {
        tableTag:           u32            // Big-endian tag of the table holding the outline, or zero for a bare PostScript program.
        offset:             u64            // First byte of the outline record from the start of that table; zero for a bare program.
        length:             u64            // Bytes of the outline record; zero for a glyph without one.
        instructionBytes:   u32            // Bytes of TrueType instructions; always zero for a PostScript outline.
        glyphClass:         GlyphClass     // Role `GDEF` assigns, or `None`.
        hasLeftSideBearing: bool           // Whether `hmtx` states a left side bearing.
        leftSideBearing:    s16            // Left side bearing `hmtx` states, in design units.
        components:         Array!{GlyphComponent}     // Glyphs drawn by a composite `glyf` outline, in drawing order.
    }
}

// Describes one encoding record of a face's `cmap` table.
public struct CharMapRecord
{
    public readonly
    {
        platformID: u16      // Platform identifier.
        encodingID: u16      // Encoding identifier, whose meaning depends on the platform.
        format:     u16      // Format of the subtable the record points to.
        offset:     u32      // Offset of that subtable from the start of the `cmap` table.
        selected:   bool     // Whether this record supplies the map [[TrueType.Face.glyphIndex]] reads.
    }
}

private impl GlyphRecord
{
    mtd readComponents(glyph: [..] const u8) fail
    {
        var offset = 10_u64
        var flags  = CMP_MORE_COMPONENTS
        var hasInstructions = false
        while flags & CMP_MORE_COMPONENTS
        {
            flags = try readU16(glyph, offset)
            var component: GlyphComponent
            component.glyphIndex = try readU16(glyph, offset + 2)
            component.hasOffset  = (flags & CMP_ARGS_ARE_XY_VALUES) != 0
            hasInstructions      = hasInstructions or (flags & CMP_WE_HAVE_INSTRUCTIONS) != 0
            offset += 4

            let words  = (flags & CMP_ARG_1_AND_2_ARE_WORDS) != 0
            let packed = words ? try readU32(glyph, offset) : cast(u32, try readU16(glyph, offset))
            let first  = words ? cast(u16, packed >> 16) : cast(u16, packed >> 8)
            let second = words ? cast(u16, packed & 0xFFFF) : cast(u16, packed & 0xFF)
            offset += words ? 4 : 2
            if component.hasOffset
            {
                component.xOffset = words ? cast(s32, cast #bit(s16, first)) : cast(s32, cast #bit(s8, cast(u8, first)))
                component.yOffset = words ? cast(s32, cast #bit(s16, second)) : cast(s32, cast #bit(s8, cast(u8, second)))
            }
            else
            {
                component.parentPoint = first
                component.childPoint  = second
            }

            component.xx = 1
            component.yy = 1
            if flags & CMP_WE_HAVE_A_SCALE
            {
                component.xx = try readF2Dot14(glyph, offset)
                component.yy = component.xx
                offset       += 2
            }
            else if flags & CMP_WE_HAVE_AN_XY_SCALE
            {
                component.xx = try readF2Dot14(glyph, offset)
                component.yy = try readF2Dot14(glyph, offset + 2)
                offset       += 4
            }
            else if flags & CMP_WE_HAVE_A_2X2
            {
                component.xx = try readF2Dot14(glyph, offset)
                component.yx = try readF2Dot14(glyph, offset + 2)
                component.xy = try readF2Dot14(glyph, offset + 4)
                component.yy = try readF2Dot14(glyph, offset + 6)
                offset       += 8
            }

            .components.add(component)
        }

        if hasInstructions
        {
            .instructionBytes = try readU16(glyph, offset)
        }
    }

    internal mtd readOutline(glyph: [..] const u8) fail
        where ends .components
    {
        let contourCount = try readS16(glyph, 0)
        if contourCount < 0
        {
            try .readComponents(glyph)
        }
        else
        {
            .instructionBytes = try readU16(glyph, 10 + cast(u64, contourCount) * 2)
        }
    }
}

public impl Face
{
    // Reads what the face's tables record about a glyph.
    //
    // The result gives the outline's source range, the glyphs a composite draws, its instruction
    // size, the `GDEF` class and the left side bearing `hmtx` states. The slot, the outline and the
    // selected pixel size stay as they are. An index outside [[TrueType.Face.glyphCount]] and a
    // truncated `glyf` record fail.
    //
    // ```swag
    // let record = try face.glyphRecord(face.glyphIndex('é'))
    // for component in record.components
    // {
    //     Swag.print(face.glyphName(component.glyphIndex) orelse "?", "\n")
    // }
    // ```
    mtd const glyphRecord(glyphIndex: u32)->GlyphRecord fail
    {
        if glyphIndex >= .glyphCount
        {
            try fault(.GlyphIndex)
        }

        let faceData = cast(*const FaceImpl, cast(*const void, me))
        var result: #returntype
        switch #complete faceData.outlineSource
        {
        case .Glyf:
            let range = faceData.glyphByteRange(glyphIndex)
            result.tableTag = TAG_GLYF
            result.offset   = range.start
            if range.stop > range.start
            {
                result.length = range.stop - range.start
                try result.readOutline(Swag.makeSlice(faceData.glyphOutlines.buffer + range.start, result.length))
            }

        case .Cff:
            let charstring = faceData.cffFont().charStrings.item(glyphIndex)
            var record     = findTable(faceData, TAG_CFF)
            if not record.tag
            {
                record = findTable(faceData, TAG_CFF2)
            }

            result.length = charstring.count
            if record.tag and charstring.count
            {
                let table = faceData.fontBytes().buffer + record.offset
                result.tableTag = record.tag
                result.offset   = cast(u64, charstring.buffer - table)
            }

        case .Type1:
            break
        }

        // Entries past the long metrics keep only their bearing.
        if faceData.numLongMetrics
        {
            let long  = cast(u64, faceData.numLongMetrics)
            let entry = glyphIndex < long ? cast(u64, glyphIndex) * 4 + 2 : long * 4 + (glyphIndex - long) * 2
            result.hasLeftSideBearing = true
            result.leftSideBearing    = try readS16(faceData.horizontalMetrics, entry)
        }

        let gdef = findTable(faceData, TAG_GDEF)
        if gdef.tag and glyphIndex <= Swag.U16.Max
        {
            let table  = try getSlice(faceData.fontBytes(), gdef.offset, gdef.length)
            let offset = peekU16(table, 4)
            let class  = offset ? glyphClass(table, offset, cast(u16, glyphIndex)) : 0_u16
            switch class
            {
            case 1:  result.glyphClass = .Base
            case 2:  result.glyphClass = .Ligature
            case 3:  result.glyphClass = .Mark
            case 4:  result.glyphClass = .Component
            default: break
            }
        }

        return result
    }

    // Lists the encoding records of the `cmap` table in source order.
    //
    // Records whose subtable this module cannot read are listed too. The result is empty for a face
    // without a `cmap` table, whose map is derived from the names of its glyphs. A truncated table
    // fails.
    mtd const charMapRecords()->Array!{CharMapRecord} fail
    {
        let faceData = cast(*const FaceImpl, cast(*const void, me))
        let record   = findTable(faceData, TAG_CMAP)
        var result: #returntype
        if not record.tag
        {
            return result
        }

        let table = try getSlice(faceData.fontBytes(), record.offset, record.length)
        let count = try readU16(table, 2)
        for index in count
        {
            let entry = 4 + cast(u64, index) * 8
            var item: CharMapRecord
            item.platformID = try readU16(table, entry)
            item.encodingID = try readU16(table, entry + 2)
            item.offset     = try readU32(table, entry + 4)
            item.format     = try readU16(table, item.offset)
            item.selected   = faceData.hasCMap and
                              item.format == faceData.cmapFormat and
                              item.platformID == .charMap.platformID and
                              item.encodingID == .charMap.encodingID
            result.add(item)
        }

        return result
    }

    // Visits every variation sequence of the `cmap` format-14 subtable.
    //
    // The visitor receives the character, its variation selector and the glyph the sequence draws,
    // or zero when the face declares that it draws the character's ordinary glyph. Sequences come by
    // ascending selector, the ordinary ones first. Returning false stops the visit. A face without
    // sequences makes no call. Keep the face alive for the duration of the visit.
    mtd const visitVariationSequences(visitor: func||(rune, rune, u32)->bool)
    {
        let faceData = cast(*const FaceImpl, cast(*const void, me))
        if let cmap = faceData.variationCMap
        {
            visitVariations(cmap, visitor)
        }
    }
}

// The counts come from the font, so each list is bounded by the bytes that can hold it.
private func visitVariations(cmap: [..] const u8, visitor: func||(rune, rune, u32)->bool)
{
    func listCount(cmap: [..] const u8, offset, entryBytes: u64)->u64
    {
        if offset > cmap.count or cmap.count - offset < 4
        {
            return 0
        }

        return Math.min(cast(u64, peekU32(cmap, offset)), (cmap.count - offset - 4) / entryBytes)
    }

    for index in listCount(cmap, 6, 11)
    {
        let record   = 10 + index * 11
        let selector = cast(rune, peekU24(cmap, record))
        let defaults = cast(u64, peekU32(cmap, record + 3))
        for rangeIndex in defaults ? listCount(cmap, defaults, 4) : 0
        {
            let entry = defaults + 4 + rangeIndex * 4
            let first = peekU24(cmap, entry)
            for extra in cast(u32, peekU8(cmap, entry + 3)) + 1
            {
                let character = cast(rune, first + extra)
                if Utf8.isValidRune(character) and not visitor(character, selector, 0)
                {
                    return
                }
            }
        }

        let mappings = cast(u64, peekU32(cmap, record + 7))
        for mappingIndex in mappings ? listCount(cmap, mappings, 5) : 0
        {
            let entry     = mappings + 4 + mappingIndex * 5
            let character = cast(rune, peekU24(cmap, entry))
            if Utf8.isValidRune(character) and not visitor(character, selector, peekU16(cmap, entry + 3))
            {
                return
            }
        }
    }
}
