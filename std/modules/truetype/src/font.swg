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
    fontName:   String
    unitsPerEm: u16 = 1000
    xMin:       s16
    yMin:       s16
    xMax:       s16
    yMax:       s16
    italic:     bool
    bold:       bool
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
}

// Forward names borrow the owned font data or a static vocabulary. The reverse index
// is only needed by callers that address glyphs by name.
struct GlyphNames
{
    entries: Array!{string}

    // Format 2 maps glyphs to the standard names or to Pascal strings in the font.
    // Only the custom strings need an index because their records have variable length.
    postIndices:      maybe [..] const u8
    late postStrings: [..] const u8
    postOffsets:      Array!{u32}

    byName: HashTable!{string, u32}
    ready:  Swag.AtomicFlag
    lock:   Swag.Mutex
}

impl GlyphNames
{
    mtd const count()->u64
    {
        if let indices = .postIndices
        {
            return indices.count / 2
        }

        return .entries.count
    }

    mtd const nameOf(glyphIndex: u32)->maybe string
    {
        if let indices = .postIndices
        {
            if glyphIndex >= indices.count / 2
            {
                return null
            }

            return packedPostGlyphName(me, indices, glyphIndex)
        }

        if glyphIndex >= .entries.count
        {
            return null
        }

        let name = .entries[glyphIndex]
        return name.count ? name : null
    }

    mtd buildIndex()
    {
        // Allocate the reverse index with the same allocator as the forward names.
        Memory.withAllocator(.entries.allocator orelse .postOffsets.allocator orelse Swag.getContext().allocator)
        {
            let glyphCount = .count()
            .byName.reserve(glyphCount * 2)
            for glyphIndex in glyphCount
            {
                if let name = .nameOf(cast(u32, glyphIndex))
                {
                    .byName.add(name, cast(u32, glyphIndex), updateValue: false)
                }
            }
        }

        .ready.raise()
    }

    mtd glyphIndex(name: string)->u32
    {
        if not name.count or not .count()
        {
            return 0
        }

        if not .ready.isRaised()
        {
            Sync.scopedLock(ref .lock)
            if not .ready.isRaised()
            {
                .buildIndex()
            }
        }

        return .byName.getOrDefault(name, 0)
    }
}

struct ProgramTables
{
    advances: Array!{u16}
    cmap:     HashTable!{u32, u32}
}

// Internal backing store for a public Face. The public Face is the first field so
// that a *Face can be reinterpreted as a *FaceImpl and vice versa.
struct FaceImpl
{
    face: Face

    late allocationAllocator: IAllocator

    fontData:               Array!{u8}
    fontSource:             FontSource
    tables:                 Array!{TableRecord}
    sfntDirectory:          maybe [..] const u8     // Validated directory borrowed from the owned sfnt bytes.
    verticalMetrics:        maybe *VerticalMetricTable
    ownsVerticalMetrics:    bool
    glyphLocations:         maybe [..] const u8
    late glyphOutlines:     [..] const u8
    late horizontalMetrics: [..] const u8
    late chosenCMap:        [..] const u8
    cmapFormat:             u16
    unitsPerEm:             u16
    numLongMetrics:         u16
    lineGap:                s16
    macStyle:               u16
    indexToLocFormat:       s16

    // Format-14 subtable holding the Unicode variation sequences, when the face
    // declares one. It supplements the selected map instead of replacing it.
    variationCMap: maybe [..] const u8

    // Blue-zone metrics for vertical hinting, in font design units (0 = unknown).
    xHeight:   s16
    capHeight: s16

    // PostScript outlines and the tables that address them. Only the source named by
    // `outlineSource` is populated.
    outlineSource: OutlineSource = OutlineSource.Glyf
    cff:           CffFont
    sharedCff:     maybe *CffFont
    type1:         Type1Font
    sharedType1:   maybe *const Type1Font

    // Unicode map built from the font's own encoding, for a program that ships no `cmap`.
    // A bare CFF or Type 1 file is addressed by name or by code, and this is what still
    // lets it answer a character lookup.
    programTables:       ProgramTables
    sharedProgramTables: maybe *const ProgramTables
    hasCMap:             bool

    // The color lookup checks a packed base directory once for each face.
    colorBaseGlyphsValidated: Swag.AtomicFlag

    // Current point scales are shared by all simple outlines of a composite glyph.
    pointScaleKey: u64 = Swag.U64.Max
    pointScaleX:   PointScale
    pointScaleY:   PointScale

    outlinePoints:     Array!{Vector}
    outlineTags:       Array!{u8}
    outlineContours:   Array!{s16}
    bitmapPixels:      Array!{u8}
    colorBitmapPixels: Array!{u8}

    // Raster workspaces retain their capacity across glyphs to avoid per-glyph allocations.
    rasterCommands:       Array!{OutlineCommand}
    rasterEdges:          Array!{Edge}
    rasterRowEdgeIndices: Array!{u64}
    rasterRowOffsets:     Array!{u64}
    rasterRowCursors:     Array!{u64}
    rasterCells:          Array!{RasterCell}

    // Mono strikes borrow the font bytes and use the size at which the slot was loaded.
    embeddedBitmapTables: EmbeddedBitmapTables
    emptyOutlineSize:     u32

    // A single ordered legacy kerning subtable can stay packed. Unordered or merged
    // pairs use the hash table with `(leftGlyph << 16) | rightGlyph` as the key.
    kernData:  maybe [..] const u8
    kernPairs: HashTable!{u32, s16}

    // Pair-adjustment subtables the GPOS 'kern' feature reaches, as offsets into
    // 'gposTable'. Class-based subtables describe a glyph-pair matrix far too large
    // to expand, so kerning is resolved per query rather than precomputed. These
    // answer before the legacy kerning pairs, which cover the pairs they leave at zero.
    gposTable:         maybe [..] const u8
    gposPairSubtables: Array!{u32}
    gposPairLookups:   Array!{GposPairLookup}

    // Names borrow the owned sfnt bytes or the static Macintosh glyph vocabulary.
    postNames:       GlyphNames
    sharedPostNames: maybe *GlyphNames
}

impl FaceImpl
{
    mtd opDrop()
    {
        if .ownsVerticalMetrics
        {
            let metrics   = unwrap .verticalMetrics
            let allocator = metrics.allocator
            Memory.delete(metrics, allocator)
        }
    }

    mtd const fontBytes()->[..] const u8
    {
        if .fontData.count
        {
            return .fontData.toSlice()
        }

        return .fontSource.faceBytes()
    }

    mtd loadCff(bytes: [..] const u8, cff2 = false) fail
    {
        .sharedCff = try .fontSource.cachedCff(bytes, cff2)
        if not .sharedCff
        {
            .cff = try parseCffProgram(bytes, cff2)
        }
    }

    // Shows in the slot the outline that the reusable arrays hold.
    mtd showOutline()
    {
        .face.glyph.outline.setView(.outlinePoints.toSlice(), .outlineTags.toSlice(), .outlineContours.toSlice())
    }

    #[Swag.Inline]
    mtd cffFont()->*CffFont => .sharedCff orelse ref .cff

    #[Swag.Inline]
    mtd const cffFont()->*const CffFont => .sharedCff orelse ref .cff

    mtd loadType1(bytes: [..] const u8) fail
    {
        .sharedType1 = try .fontSource.cachedType1(bytes)
        if not .sharedType1
        {
            .type1 = try parseType1Font(bytes)
        }
    }

    #[Swag.Inline]
    mtd const type1Font()->*const Type1Font => .sharedType1 orelse ref .type1

    #[Swag.Inline]
    mtd postGlyphNames()->*GlyphNames => .sharedPostNames orelse ref .postNames

    #[Swag.Inline]
    mtd const postGlyphNames()->*const GlyphNames => .sharedPostNames orelse ref .postNames

    #[Swag.Inline]
    mtd const charstringTables()->*const ProgramTables => .sharedProgramTables orelse ref .programTables

    // The validated hmtx table stores the first advances explicitly. All short metrics reuse
    // the last long advance. Bare PostScript faces supply their own charstring advances.
    mtd const glyphAdvance(glyphIndex: u32)->u16
    {
        if not .numLongMetrics
        {
            return .charstringTables().advances[glyphIndex]
        }

        let index = Math.min(glyphIndex, cast(u32, .numLongMetrics - 1))
        return Math.readBigEndian!{u16}(.horizontalMetrics, cast(u64, index) * 4)
    }

    // Reads a validated pair of offsets for a glyph whose index the caller has checked.
    #[Swag.Inline]
    mtd const glyphByteRange(glyphIndex: u32)->{ start: u32, stop: u32 }
    {
        let locations = .glyphLocations
        if not locations
        {
            return {0, 0}
        }

        if .indexToLocFormat == 0
        {
            let entry = Slice.loadAt!{[2] u16}(locations, cast(u64, glyphIndex) * 2)
            return {cast(u32, Math.bigEndianToNative(entry[0])) * 2, cast(u32, Math.bigEndianToNative(entry[1])) * 2}
        }

        let entry = Slice.loadAt!{[2] u32}(locations, cast(u64, glyphIndex) * 4)
        return {Math.bigEndianToNative(entry[0]), Math.bigEndianToNative(entry[1])}
    }

    // Returns the glyph selected by a PostScript glyph name, or zero when no name matches.
    //
    // CFF1 and Type 1 names come from their charstring programs. CFF2 and TrueType use
    // the names in `post` formats 1, 2, or 2.5.
    // When a name occurs more than once, the lowest glyph index is returned.
    mtd glyphIndexByName(name: string)->u32
    {
        switch #complete .outlineSource
        {
        case .Cff:
            let font = .cffFont()
            return font.isCff2 ? .postGlyphNames().glyphIndex(name) : font.glyphNames.glyphIndex(name)

        case .Type1:
            return .type1Font().nameToGid.getOrDefault(name, 0)

        case .Glyf:
            return .postGlyphNames().glyphIndex(name)
        }
    }

    // Returns the glyph name held at an index, or null when unavailable.
    mtd const glyphName(glyphIndex: u32)->maybe string
    {
        if glyphIndex >= .face.glyphCount
        {
            return null
        }

        switch #complete .outlineSource
        {
        case .Cff:
            let font = .cffFont()
            return font.isCff2 ? .postGlyphNames().nameOf(glyphIndex) : font.glyphNames.nameOf(glyphIndex)

        case .Type1:
            let names = ref .type1Font().glyphNames
            return glyphIndex < names.count and names[glyphIndex].count ? names[glyphIndex] : null

        case .Glyf:
            return .postGlyphNames().nameOf(glyphIndex)
        }
    }

    // Returns the glyph the font's own built-in encoding places at one code.
    mtd glyphIndexByCode(code: u32)->u32
    {
        switch #complete .outlineSource
        {
        case .Cff:   return .cffFont().glyphIndexByCode(code)
        case .Type1: return .type1Font().codeToGid.getOrDefault(code, 0)
        case .Glyf:  return 0
        }
    }

    // Returns the character identifier map of a CID-keyed CFF, or nothing for another font.
    mtd glyphIndexByCid(cid: u32)->u32
        where ends .cff.denseCidToGid
        where ends any CffFont.denseCidToGid
    {
        if .outlineSource != .Cff
        {
            return 0
        }

        let font = .cffFont()
        return font.isCid ? font.glyphIndexByCid(cid) : 0
    }
}

// The public Face is the first field of its backing store.
#[Swag.Inline]
func faceImpl(face: *Face)->*FaceImpl => cast(*FaceImpl, cast(*void, face))

#[Swag.Inline]
func faceImpl(face: *const Face)->*const FaceImpl => cast(*const FaceImpl, cast(*const void, face))

func findTable(faceData: *const FaceImpl, tag: u32)->TableRecord
{
    if let directory = faceData.sfntDirectory
    {
        let target = Math.nativeToBigEndian(tag)
        for index in directory.count / 16
        {
            let entry = Slice.loadAt!{[4] u32}(directory, index * 16)
            if entry[0] == target
            {
                return {tag: tag, offset: Math.bigEndianToNative(entry[2]), length: Math.bigEndianToNative(entry[3])}
            }
        }

        return {}
    }

    for ref record in faceData.tables where record.tag == tag
    {
        return deref record
    }

    return {}
}

// Returns the bytes of an optional table, or null when the face has none.
func findTableBytes(faceData: *const FaceImpl, tag: u32)->maybe [..] const u8 fail
{
    let record = findTable(faceData, tag)
    return record.tag ? try getSlice(faceData.fontBytes(), record.offset, record.length) : null
}

func getTableSlice(faceData: *const FaceImpl, tag: u32, missing: FontFault)->[..] const u8 fail
{
    let table = try findTableBytes(faceData, tag)
    if not table
    {
        try fault(missing)
    }

    return unwrap table
}
