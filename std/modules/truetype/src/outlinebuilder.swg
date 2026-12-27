#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// How deep a charstring may call subroutines before the font is treated as malformed.
const MaxCharstringDepth = 10_u32

// Largest operand stack a Type 2 charstring may use, as the format defines it.
const MaxCharstringStack = 48_u32

// The points of a glyph under construction.
struct OutlineWork
{
    points:   Array!{Vector}
    tags:     Array!{u8}
    contours: Array!{s16}
}

impl OutlineWork
{
    mtd clear()
        where ends .contours
        where ends .points
        where ends .tags
    {
        .points.clear()
        .tags.clear()
        .contours.clear()
    }
}

// Accumulates a PostScript outline.
//
// Charstring coordinates are design units; the builder scales them to the 26.6 pixels the
// rest of the module works in, so a PostScript glyph reaches the rasterizer in exactly the
// shape a `glyf` glyph does.
struct OutlineBuilder
{
    work:         OutlineWork
    scale:        Math.Simd.F64x2
    contourStart: u32
    open:         bool
}

// Refuses an outline with more points than a contour can name: it ends with the signed 16-bit index of its last one.
func checkPointCount(work: *const OutlineWork) fail
{
    if work.points.count > Swag.S16.Max
    {
        try fault(.InvalidOutline)
    }
}

impl OutlineBuilder
{
    func create(xPpem, yPpem: u32, unitsPerEm: u32)->OutlineBuilder
    {
        var result: #returntype
        let divisor = cast(f64, Math.max(1_u32, unitsPerEm))
        let xScale  = cast(f64, xPpem) * 64.0 / divisor
        let yScale  = cast(f64, yPpem) * 64.0 / divisor
        result.scale = cast(Math.Simd.F64x2, [xScale, yScale])
        return result
    }

    #[Swag.Inline]
    mtd const scaledPoint(x, y: f64)->Vector
    {
        let rounded = Math.round(cast(Math.Simd.F64x2, [x, y]) * .scale)
        return {x: cast(s32, rounded[0]), y: cast(s32, rounded[1])}
    }

    private mtd addPoint(x, y: f64, tag: u8)
    {
        .work.points.add(.scaledPoint(x, y))
        .work.tags.add(tag)
    }

    mtd moveTo(x, y: f64)
        where ends .work.contours
        where ends .work.points
        where ends .work.tags
    {
        .closeContour()
        .contourStart = cast(u32, .work.points.count)
        .addPoint(x, y, CURVE_TAG_ON)
        .open = true
    }

    mtd lineTo(x, y: f64)
        where ends .work.points
        where ends .work.tags
    {
        if .open
        {
            .addPoint(x, y, CURVE_TAG_ON)
        }
    }

    mtd curveTo(c1x, c1y, c2x, c2y, x, y: f64)
        where ends .work.points
        where ends .work.tags
    {
        if not .open
        {
            return
        }

        let points = .work.points.emplaceSlice(3)
        let tags   = .work.tags.emplaceSlice(3)
        points[0] = .scaledPoint(c1x, c1y)
        points[1] = .scaledPoint(c2x, c2y)
        points[2] = .scaledPoint(x, y)
        tags[0]   = CURVE_TAG_CUBIC
        tags[1]   = CURVE_TAG_CUBIC
        tags[2]   = CURVE_TAG_ON
    }

    // Ends the contour under construction.
    //
    // A PostScript contour is implicitly closed, and its last segment usually lands back on
    // the point it started from. That duplicate is dropped so the decomposer sees the final
    // curve wrap onto the contour start instead of an extra zero-length segment.
    mtd closeContour()
        where ends .work.contours
        where ends .work.points
        where ends .work.tags
    {
        if not .open
        {
            return
        }

        .open = false

        let points = ref .work.points
        let tags   = ref .work.tags
        var last   = cast(u32, points.count)
        if last > .contourStart + 1
        {
            let tail = last - 1
            if pointsEqual(points[tail], points[.contourStart]) and isOnCurve(tags[tail])
            {
                points.removeBack()
                tags.removeBack()
                last = tail
            }
        }

        // A contour needs a start and at least one segment; anything shorter is a stray
        // move that would confuse the winding computation.
        if last > .contourStart + 1
        {
            .work.contours.add(cast(s16, (last - 1)))
            return
        }

        points.resize(.contourStart)
        tags.resize(.contourStart)
    }

    // Displaces the points added since `first` by a design-unit offset.
    mtd translateFrom(first: u64, x, y: f64)
    {
        let delta  = .scaledPoint(x, y)
        let points = .work.points.toSlice()
        for ref point in points[first to]
        {
            point.x += delta.x
            point.y += delta.y
        }
    }
}

// The two glyphs a composed character draws, and where the second one goes.
//
// Both are named by their code in StandardEncoding, never by glyph index.
struct ComposedGlyph
{
    base:   s32 = -1
    accent: s32 = -1
    adx:    f64
    ady:    f64
}

impl ComposedGlyph
{
    mtd const isDeclared()->bool => .base >= 0 and .base < 256 and .accent >= 0 and .accent < 256
}

// Operators of a charstring. The two formats share the numbers of the operators they share.
namespace CharstringOp
{
    const HStem      = 1_u8
    const VStem      = 3_u8
    const VMoveTo    = 4_u8
    const RLineTo    = 5_u8
    const HLineTo    = 6_u8
    const VLineTo    = 7_u8
    const RrCurveTo  = 8_u8
    const ClosePath  = 9_u8     // Type 1 only.
    const CallSubr   = 10_u8
    const Return     = 11_u8
    const Escape     = 12_u8     // The operator is the byte that follows.
    const Hsbw       = 13_u8     // Type 1 only: horizontal sidebearing and width.
    const EndChar    = 14_u8
    const VsIndex    = 15_u8     // CFF2 only.
    const Blend      = 16_u8     // CFF2 only.
    const HStemHm    = 18_u8
    const HintMask   = 19_u8
    const CntrMask   = 20_u8
    const RMoveTo    = 21_u8
    const HMoveTo    = 22_u8
    const VStemHm    = 23_u8
    const RCurveLine = 24_u8
    const RLineCurve = 25_u8
    const VvCurveTo  = 26_u8
    const HhCurveTo  = 27_u8
    const ShortInt   = 28_u8     // A 16-bit operand rather than an operator.
    const CallGsubr  = 29_u8
    const VhCurveTo  = 30_u8
    const HvCurveTo  = 31_u8
}
