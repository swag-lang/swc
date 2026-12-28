#global namespace Pdf

using Core, Core.Errors, Core.Math, Pixel

// The soft mask an `ExtGState` establishes, and the coverage it produces over a page.
//
// A soft mask is how a document expresses a feathered shadow, a vignette, and a gradient fade:
// `/SMask` names a transparency group, and the group's luminosity — or its own alpha — becomes
// the coverage every later mark is painted through. Without it the marks arrive at full
// strength, which is why an unmasked drop shadow reads as an opaque black block sitting on top
// of the illustration it was meant to sit behind.

// What `/S` selects as the coverage the group contributes.
enum SoftMaskKind
{
    Luminosity     // The group is composited over the backdrop and its brightness is the coverage.
    Alpha          // The group's own alpha is the coverage, whatever it painted.
}

// Samples per PDF point a mask is rasterized at.
//
// A mask is a coverage field rather than a picture: it is almost always a blur or a gradient, so
// it carries far less detail than the marks it covers. Two samples per point keeps a shadow
// smooth at the scales a page is read at, and keeps the rasterization small enough to pay once
// per mark the mask covers.
const SoftMaskSamplesPerPoint = 2.0_f32

// Largest coverage raster produced for one mark.
const SoftMaskMaxDimension = 2048_s32

// Keeps at most 8 MiB of reusable coverage samples in the parser.
const SoftMaskCoverageCacheGroupLimit = 16
const SoftMaskCoverageCacheByteLimit  = 512 * 1024

// Cache one small composed image per group. The source reference keeps its identity alive.
const SoftMaskImageCacheByteLimit = 2 * 1024 * 1024

// One soft mask as the graphics state carries it.
//
// `q` copies the whole graphics state, so this names the group rather than holding its coverage:
// the decoded group lives in the parser's cache, keyed by this reference.
struct SoftMaskRef
{
    groupId:  u32 = InvalidNode     // Transparency group the coverage comes from.
    ctm:      Transform2            // Transform in force when `gs` selected the mask.
    backdrop: Color                 // Colour outside the group's own box, from `/BC`.
    kind:     SoftMaskKind          // What the group contributes.
}

impl SoftMaskRef
{
    // Reports whether a mask is in force, which `/SMask /None` clears.
    mtd const isActive()->bool => .groupId != InvalidNode

    // An integral translation can be applied to the region instead of every group item.
    mtd const groupTransform()->Transform2
    {
        var result = .ctm
        if result.m11 == 1 and
           result.m22 == 1 and
           not result.m12 and
           not result.m21 and
           Math.abs(result.tx) <= 65536 and
           Math.abs(result.ty) <= 65536 and
           result.tx == Math.round(result.tx) and
           result.ty == Math.round(result.ty)
        {
            result.tx, result.ty = 0
        }

        return result
    }
}

struct SoftMaskKey
{
    groupId:   u32
    transform: Transform2
    pageWidth, pageHeight: f32
    backdrop:  Color
    kind:      SoftMaskKind
}

impl SoftMaskKey
{
    mtd const opEquals(other: SoftMaskKey)->bool
    {
        return .groupId == other.groupId and
               .transform == other.transform and
               .pageWidth == other.pageWidth and
               .pageHeight == other.pageHeight and
               .backdrop == other.backdrop and
               .kind == other.kind
    }
}

impl Hash.IHash32 for SoftMaskKey
{
    mtd const impl compute()->u32
    {
        let t    = ref .transform
        var hash = .groupId
        for value in [t.m11, t.m12, t.m21, t.m22, t.tx, t.ty, .pageWidth, .pageHeight]
        {
            let bits = value == 0 ? 0_u32 : cast #bit(u32, value)
            hash = (hash << 5 | hash >> 27) ^ bits
        }

        return hash ^ .backdrop.argb ^ cast(u32, .kind)
    }
}

// The sampled mask addresses describe a composition regardless of its page translation.
struct MaskedImageCache
{
    source:        ImageReference
    image:         ImageReference
    columns, rows: Array!{u32}
}

// One soft mask group after its content stream has been read.
//
// The page holds the decoded group marks. The coverage cache can hold one small
// image region in group coordinates for placements that repeat the same bounds.
struct SoftMaskGroup
{
    page:           Page
    backdrop:       Color
    kind:           SoftMaskKind
    cachedRegion:   Math.Rectangle
    cachedCoverage: Image
    cachedImage:    MaskedImageCache
}

// Reads the soft mask an `ExtGState` dictionary names.
//
// A dictionary with no `/G`, and the name `/None`, both clear the mask rather than failing the
// page: a graphics state may legitimately turn masking off.
internal func readSoftMask(parser: *PdfParser, entry: u32, ctm: Transform2)->SoftMaskRef
    where ends parser
{
    var result: #returntype
    let maskId = parser.dict(entry, "SMask")
    if maskId == InvalidNode or parser.nodes[maskId].kind != .Dictionary
    {
        return result
    }

    let groupId = parser.resolve(parser.dictRaw(maskId, "G"))
    if groupId == InvalidNode
    {
        return result
    }

    result.groupId = groupId
    result.ctm     = ctm
    result.kind    = parser.name(parser.dict(maskId, "S")) == "Alpha" ? SoftMaskKind.Alpha : SoftMaskKind.Luminosity

    // Outside the group's own box the coverage is whatever the backdrop contributes, which for a
    // luminosity mask is the colour `/BC` names in the group's space and is black by default. An
    // alpha mask has no backdrop colour: nothing painted is nothing covered.
    if result.kind == .Alpha
    {
        result.backdrop = Color.fromArgb(0_u32)
        return result
    }

    result.backdrop = Color.fromArgb(Argb.Black)
    let backdropId = parser.dict(maskId, "BC")
    if backdropId == InvalidNode or parser.nodes[backdropId].kind != .Array
    {
        return result
    }

    // The backdrop is stated in the group's own colour space, so it is reduced the same way a
    // colour operator's operands are.
    let group = parser.dict(groupId, "Group")
    var spaceErrorOutcome: Swag.Error
    var space: #decltype(expect resolveImageSpace(parser, parser.dictRaw(group, "CS"), parser.dict(groupId, "Resources"), 0))
    catch { space = try resolveImageSpace(parser, parser.dictRaw(group, "CS"), parser.dict(groupId, "Resources"), 0) } into spaceErrorOutcome
    let spaceError = spaceErrorOutcome.value()
    var values: [8] f32
    let count      = Math.min(parser.nodes[backdropId].values.count, 8_u64)
    for i in count
    {
        values[i] = cast(f32, parser.number(parser.nodes[backdropId].values[i]))
    }

    if spaceError == null
    {
        result.backdrop = spaceColor(ref space, values[0 until count])
    }
    else if count >= 1
    {
        result.backdrop = grayColor(values[0])
    }

    return result
}

// A large mark still needs coverage across its entire box. Limit the sampling density
// so each raster fits, and use that same grid for a shading combined with the mask.
internal func softMaskRasterOptions(region: Math.Rectangle, background: Color)->RenderOptions
{
    with var result: #returntype
    {
        .scale        = SoftMaskSamplesPerPoint
        .background   = background
        .sourceRect   = region
        .maxDimension = SoftMaskMaxDimension
    }

    let longest = Math.max(region.width, region.height)
    if longest * result.scale > cast(f32, SoftMaskMaxDimension)
    {
        result.scale = cast(f32, SoftMaskMaxDimension - 1) / longest
    }

    return result
}

// Returns the coverage a mask produces over one page-space rectangle.
//
// The rectangle is the box of the mark being painted, so the coverage comes back aligned to it
// and can be anchored there without resampling. Rendering the group is what PDF defines the mask
// to be: the group is composited over its backdrop, and its luminosity — or its alpha — is read
// back as coverage.
internal func softMaskCoverage(group: *SoftMaskGroup, region: Math.Rectangle)->Image fail
{
    if not validLinkBounds(region)
    {
        return {}
    }

    let options  = softMaskRasterOptions(region, group.backdrop)
    let bounds   = try checkRasterBounds(group.page.width, group.page.height, options)
    let rendered = #move try renderPageRaster(ref group.page, options, bounds, isolatedLayer: group.kind == .Alpha)
    if not rendered.isValid()
    {
        return {}
    }

    return coverageImage(ref rendered, group.kind)
}

// Turns a rendered mask group into an image whose alpha is the coverage.
//
// The colour is left white so the image is a pure multiplier: a brush tinted with the mark's own
// colour then produces exactly that colour at the coverage the mask states.
private func coverageImage(rendered: *const Image, kind: SoftMaskKind)->Image
{
    var result = #move Image.create(rendered.width, rendered.height, .RGBA8)
    Swag.assert(rendered.pixelFormat == .BGRA8)
    if kind == .Luminosity
    {
        copyMaskCoverage!{true}(ref result, rendered)
    }
    else
    {
        copyMaskCoverage!{false}(ref result, rendered)
    }

    return #move result
}

private func copyMaskCoverage!{Luminosity: bool}(result: *Image, rendered: *const Image)
{
    const White = 0x00FF_FFFF_u32
    let count  = cast(u64, rendered.width) * cast(u64, rendered.height)
    var source = rendered.pixels.storage()
    var target = result.pixels.storage()
    for _ in count / 4
    {
        let pixels = cast #bit(Math.Simd.U32x4, Math.Simd.load(source))
        #static if Luminosity
        {
            // Rendered masks come from a BGRA surface. The coefficients follow red, green, blue.
            let blue  = pixels & 255_u32
            let green = (pixels >> 8) & 255_u32
            let red   = (pixels >> 16) & 255_u32
            let alpha = (77_u32 * red + 151_u32 * green + 28_u32 * blue) >> 8
            Math.Simd.store(target, cast #bit(Math.Simd.U8x16, (alpha << 24) | White))
        }
        else
        {
            Math.Simd.store(target, cast #bit(Math.Simd.U8x16, pixels | White))
        }

        source += 16
        target += 16
    }

    for _ in count % 4
    {
        target[0], target[1], target[2] = 0xFF
        #static if Luminosity
        {
            target[3] = cast(u8, (77_u32 * source[2] + 151_u32 * source[1] + 28_u32 * source[0]) >> 8)
        }
        else
        {
            target[3] = source[3]
        }

        source += 4
        target += 4
    }
}
