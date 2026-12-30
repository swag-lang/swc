#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

#[ConstExpr]
func tableTag(name: string)->u32 => Math.make32(name[0], name[1], name[2], name[3])

const TAG_CMAP = tableTag("cmap")
const TAG_GLYF = tableTag("glyf")
const TAG_GPOS = tableTag("GPOS")
const TAG_HEAD = tableTag("head")
const TAG_HHEA = tableTag("hhea")
const TAG_HMTX = tableTag("hmtx")
const TAG_VHEA = tableTag("vhea")
const TAG_VMTX = tableTag("vmtx")
const TAG_LOCA = tableTag("loca")
const TAG_MAXP = tableTag("maxp")
const TAG_NAME = tableTag("name")
const TAG_POST = tableTag("post")
const TAG_KERN = tableTag("kern")
const TAG_COLR = tableTag("COLR")
const TAG_CPAL = tableTag("CPAL")
const TAG_OS2  = tableTag("OS/2")
const TAG_CFF  = tableTag("CFF ")
const TAG_CFF2 = tableTag("CFF2")

// Container signatures found at offset zero of a font file. The sfnt wrappers
// carry TrueType or CFF outlines, and ttcf selects a collection member. WOFF1 is
// rebuilt as sfnt; WOFF2 is recognized so the parser can report it unsupported.
const TAG_SFNT = 0x0001_0000_u32
const TAG_TRUE = tableTag("true")
const TAG_TTCF = tableTag("ttcf")
const TAG_OTTO = tableTag("OTTO")
const TAG_WOFF = tableTag("wOFF")
const TAG_WOF2 = tableTag("wOF2")

// One ordered glyph layer from a version-0 `COLR` color glyph.
public struct ColorGlyphLayer
{
    public readonly
    {
        glyphIndex:   u16      // Glyph index to draw for this layer.
        paletteIndex: u16      // Entry in the selected `CPAL` palette; 0xFFFF means foreground.
        hasColor:     bool     // False when paletteIndex is the special foreground entry.
        argb:         u32      // Resolved color as 0xAARRGGBB; zero when hasColor is false.
    }
}

public impl ColorGlyphLayer
{
    internal mtd init(glyphIndex: u16, paletteIndex: u16, hasColor: bool, argb: u32)
    {
        .glyphIndex   = glyphIndex
        .paletteIndex = paletteIndex
        .hasColor     = hasColor
        .argb         = argb
    }
}

struct TableRecord
{
    tag:    u32
    offset: u32
    length: u32
}

// Where a face's glyph outlines come from.
//
// The three forms differ only in how a glyph index becomes a set of points; everything
// downstream — scaling, hinting, rasterization, distance fields — sees the same outline.
enum OutlineSource
{
    Glyf      // TrueType quadratic outlines in a `glyf` table.
    Cff       // Type 2 charstrings, from an OpenType `CFF ` table or a bare CFF program.
    Type1     // Type 1 charstrings, from a PFB, PFA, or bare font program.
}

struct GposPairLookup
{
    firstSubtable: u64
    subtableCount: u32
}

// Identity and metrics a bare PostScript program states itself, because it ships without the sfnt
// tables an OpenType file would state them in.
struct ProgramHeader
{
    fontName:           String
    unitsPerEm:         u16 = 1000
    xMin:               s16
    yMin:               s16
    xMax:               s16
    yMax:               s16
    italicAngle:        s32      // Signed 16.16 degrees.
    bold:               bool
    isFixedPitch:       bool
    underlinePosition:  s16      // Top of the underline, as a `post` table states it.
    underlineThickness: s16
}

impl ProgramHeader
{
    // The font matrix scales charstring units to the em square; its reciprocal is the
    // units-per-em the rest of the module measures a design in.
    mtd setMatrixScale(scale: f64)
    {
        if scale <= 0
        {
            return
        }

        let unitsPerEm = Math.round(1.0 / scale)
        if unitsPerEm >= 16 and unitsPerEm <= 16_384
        {
            .unitsPerEm = cast(u16, unitsPerEm)
        }
    }

    // Gives the em square to a program that states no box, or an empty one: its height is the height of a line.
    mtd setDefaultBounds()
    {
        .xMin = 0
        .yMin = 0
        .xMax = cast(s16, .unitsPerEm)
        .yMax = cast(s16, .unitsPerEm)
    }

    mtd setItalicAngle(degrees: f64)
    {
        .italicAngle = cast(s32, Math.round(Math.clamp(degrees, -360.0, 360.0) * 65536.0))
    }

    // Underline that PostScript gives to a program that states none.
    mtd const defaultUnderlinePlace()->f64 => -(cast(f64, .unitsPerEm) / 10)
    mtd const defaultUnderlineWidth()->f64 => cast(f64, .unitsPerEm) / 20

    // A PostScript program places the center of the line, and a `post` table its top.
    mtd setUnderline(center, thickness: f64)
    {
        .underlinePosition  = clampToS16(center + thickness / 2)
        .underlineThickness = clampToS16(thickness)
    }
}

// Names that a `post` table gives to the glyphs.
struct GlyphNames
{
    glyphCount: u32
    standard:   Array!{u16}     // Place in the Macintosh order of each glyph, for a table that only has these names.

    // Format 2 maps glyphs to the standard names or to Pascal strings in the font.
    // Only the custom strings need an index because their records have variable length.
    table:   FontTable
    indices: FontRange
    offsets: Array!{u32}

    #[Swag.Level("FontPart")]
    index: Swag.Once!{NameIndex}
}

impl GlyphNames
{
    mtd const count()->u32 => .indices.isEmpty() ? cast(u32, .standard.count) : cast(u32, .indices.count / 2)

    mtd const nameOf(glyphIndex: u32)->maybe string
        where result from me
    {
        if glyphIndex >= .count()
        {
            return null
        }

        return .indices.isEmpty() ? standardPostGlyphName(.standard[glyphIndex]) : packedPostGlyphName(me, glyphIndex)
    }

    mtd glyphIndex(name: string)->u32
        where locks FontPart
    {
        let index = .index.get(func|me|()->NameIndex => NameIndex.build(me.count(), func|me|(glyph: u32)->maybe string => me.nameOf(glyph)))
        let glyph = index.find(name, func|me|(glyph: u32)->maybe string => me.nameOf(glyph))
        return glyph == NameIndex.None ? 0 : glyph
    }
}

struct ProgramTables
{
    advances: Array!{u16}
    cmap:     HashTable!{u32, u32}
}

public impl Face
{
    // Returns all the bytes of the font, which the ranges of the tables are in.
    #[Swag.Inline]
    internal mtd const fontBytes()->[..] const u8
        where result from .fontData => .fontData.toSlice()

    // Gives the face its own copy of the bytes of a font.
    internal mtd setFontBytes(bytes: #move Array!{u8})
        where locks FontSource
        where ends .fontData
        where ends .fontSource
    {
        .fontSource = FontSource.takeBytes(#move bytes, unwrap Swag.getContext().allocator)
        .fontData   = .fontSource.faceBytes()
    }

    #[Swag.Inline]
    internal mtd cffFont()->*CffFont
        where result from .cff => unwrap .cff.getMutable()

    #[Swag.Inline]
    internal mtd const cffFont()->*const CffFont
        where result from .cff => unwrap .cff.get()

    #[Swag.Inline]
    internal mtd const type1Font()->*const Type1Font
        where result from .type1 => unwrap .type1.get()

    #[Swag.Inline]
    internal mtd const charstringTables()->*const ProgramTables
        where result from me => unwrap .programTables.get()

    // The validated hmtx table stores the first advances explicitly. All short metrics reuse
    // the last long advance. Bare PostScript faces supply their own charstring advances.
    internal mtd const glyphAdvance(glyphIndex: u32)->u16
    {
        if not .numLongMetrics
        {
            return .charstringTables().advances[glyphIndex]
        }

        let index = Math.min(glyphIndex, cast(u32, .numLongMetrics - 1))
        return Math.readBigEndian!{u16}(.horizontalMetrics.of(.fontBytes()), cast(u64, index) * 4)
    }

    // Reads the bearing `hmtx` states. Entries past the long metrics hold nothing else.
    internal mtd const glyphLeftSideBearing(glyphIndex: u32)->s16
    {
        let long  = cast(u64, .numLongMetrics)
        let entry = glyphIndex < long ? cast(u64, glyphIndex) * 4 + 2 : long * 4 + (glyphIndex - long) * 2
        return Math.readBigEndian!{s16}(.horizontalMetrics.of(.fontBytes()), entry)
    }

    // Reads a validated pair of offsets for a glyph whose index the caller has checked.
    #[Swag.Inline]
    internal mtd const glyphByteRange(glyphIndex: u32)->struct { start: u32, stop: u32 }
    {
        if .glyphLocations.isEmpty()
        {
            return {0, 0}
        }

        let locations = .glyphLocations.of(.fontBytes())
        if .indexToLocFormat == 0
        {
            let entry = Slice.loadAt!{#type [2] u16}(locations, cast(u64, glyphIndex) * 2)
            return {cast(u32, Math.bigEndianToNative(entry[0])) * 2, cast(u32, Math.bigEndianToNative(entry[1])) * 2}
        }

        let entry = Slice.loadAt!{#type [2] u32}(locations, cast(u64, glyphIndex) * 4)
        return {Math.bigEndianToNative(entry[0]), Math.bigEndianToNative(entry[1])}
    }

    // Returns the glyph selected by a PostScript glyph name, or zero when no name matches.
    //
    // CFF1 and Type 1 names come from their charstring programs. CFF2 and TrueType use
    // the names in `post` formats 1, 2, or 2.5.
    // When a name occurs more than once, the lowest glyph index is returned.
    internal mtd findGlyphByName(name: string)->u32
        where locks FontPart
    {
        switch #complete .outlineSource
        {
        case .Cff:
            let font = .cffFont()
            return font.isCff2 ? .findPostName(name) : font.glyphIndexByName(name)

        case .Type1:
            return .type1Font().glyphIndexByName(name)

        case .Glyf:
            return .findPostName(name)
        }
    }

    private mtd findPostName(name: string)->u32
        where locks FontPart
    {
        let names = .postNames.getMutable()
        return names ? names.glyphIndex(name) : 0
    }

    private mtd const postNameOf(glyphIndex: u32)->maybe string
        where result from me
    {
        let names = .postNames.get()
        return names ? names.nameOf(glyphIndex) : null
    }

    // Returns the glyph name held at an index, or null when unavailable.
    internal mtd const nameOfGlyph(glyphIndex: u32)->maybe string
        where result from me
    {
        if glyphIndex >= .glyphCount
        {
            return null
        }

        switch #complete .outlineSource
        {
        case .Cff:
            let font = .cffFont()
            return font.isCff2 ? .postNameOf(glyphIndex) : nameUnlessEmpty(font.nameOf(glyphIndex))

        case .Type1:
            return nameUnlessEmpty(.type1Font().nameOf(glyphIndex))

        case .Glyf:
            return .postNameOf(glyphIndex)
        }
    }

    // Returns the glyph the font's own built-in encoding places at one code.
    internal mtd findGlyphByCode(code: u32)->u32
        where locks FontPart
    {
        switch #complete .outlineSource
        {
        case .Cff:   return .cffFont().glyphIndexByCode(code)
        case .Type1: return .type1Font().codeToGid.getOrDefault(code, 0)
        case .Glyf:  return 0
        }
    }

    // Returns the character identifier map of a CID-keyed CFF, or nothing for another font.
    internal mtd findGlyphByCid(cid: u32)->u32
        where locks FontPart
    {
        if .outlineSource != .Cff
        {
            return 0
        }

        let font = .cffFont()
        return font.isCid ? font.glyphIndexByCid(cid) : 0
    }
}

// A font program may give a glyph an empty name, which is no name.
private func nameUnlessEmpty(name: maybe string)->maybe string
    where result from name => name and name.count ? name : null

func findTable(face: *const Face, tag: u32)->TableRecord
{
    let directory = face.sfntDirectory.of(face.fontBytes())
    let target    = Math.nativeToBigEndian(tag)
    for index in directory.count / 16
    {
        let entry = Slice.loadAt!{#type [4] u32}(directory, index * 16)
        if entry[0] == target
        {
            return {tag: tag, offset: Math.bigEndianToNative(entry[2]), length: Math.bigEndianToNative(entry[3])}
        }
    }

    for ref record in face.tables where record.tag == tag
    {
        return deref record
    }

    return {}
}

// Returns the place of an optional table, or an empty one when the face has none.
func findTableRange(face: *const Face, tag: u32)->FontRange fail
{
    let record = findTable(face, tag)
    return record.tag ? try FontRange.inside(face.fontBytes(), record.offset, record.length) : FontRange{}
}

// Returns the bytes of an optional table, or null when the face has none.
func findTableBytes(face: *const Face, tag: u32)->maybe [..] const u8 fail
    where result from face.fontData
{
    let record = findTable(face, tag)
    return record.tag ? try getSlice(face.fontBytes(), record.offset, record.length) : null
}

func getTableRange(face: *const Face, tag: u32, missing: FontFault)->FontRange fail
{
    let record = findTable(face, tag)
    if not record.tag
    {
        try fault(missing)
    }

    return try FontRange.inside(face.fontBytes(), record.offset, record.length)
}

func getTableSlice(face: *const Face, tag: u32, missing: FontFault)->[..] const u8 fail
    where result from face.fontData => (try getTableRange(face, tag, missing)).of(face.fontBytes())
