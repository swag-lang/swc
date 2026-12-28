#global #[Swag.StrictSafety]
#global internal
#global namespace Metafile

using Core

// The work of one picture, counted in points and pixels. Every operation spends some of it, so a hostile file stops
// within about a second.
private const WorkLimit = 32_000_000_s64

// The bytes that the drawing may take, its bitmaps left out.
private const SourceLimit = 64 * 1024 * 1024_u64

private const PixelLimit      = 48 * 1024 * 1024_s64
private const LayerLimit      = 8
private const RegionPoints    = 50_000_u64
private const RegionScale     = 1000.0_f64
private const TileSideLimit   = 4096_s32
private const SmallTilePixels = 64 * 64

// The parts of a metafile that a drawing leaves out or simplifies.
#[Swag.EnumFlags]
public enum Omission: u32
{
    Damage        // Records that are cut short or malformed, or a file without its end.
    Limit         // Everything after the work that one picture may take.
    Record        // Records of another kind than those this reader knows.
    Operation     // Raster operations that invert the picture below them. White paper stands in for it.
    Bitmap        // Bitmaps in an encoding that no codec here reads.
    Brush         // Brushes drawn in a plain color in place of their pattern.
    Pen           // Line ends, patterns and parallel lines that a plain line stands in for.
    Region        // Clipping regions too complex to combine.
    Font          // Text whose font is not available.
    Character     // Characters without a glyph or an encoding here.
    Effect        // Image effects and color adjustments.
}

// Ternary raster operations, as the truth table of pattern, source and destination.
namespace Rop
{
    const PatternCopy = 0xF0_u32
    const SourceCopy  = 0xCC_u32
    const Destination = 0xAA_u32

    // Combines three colors bit by bit.
    func apply(code, pattern, source, destination: u32)->u32
    {
        switch code
        {
        case PatternCopy: return pattern
        case SourceCopy:  return source
        }

        var result = 0_u32
        for bit in 8 where code & (1_u32 << cast(u32, bit))
        {
            result |= (bit & 4 ? pattern : ~pattern) &
                      (bit & 2 ? source : ~source) &
                      (bit & 1 ? destination : ~destination)
        }

        return result & 0xFFFFFF
    }

    func readsDestination(code: u32)->bool => ((code ^ (code >> 1)) & 0x55) != 0
    func readsSource(code: u32)->bool      => ((code ^ (code >> 2)) & 0x33) != 0
    func readsPattern(code: u32)->bool     => ((code ^ (code >> 4)) & 0x0F) != 0

    // The ternary code of a binary operation of a pen or a brush, numbered from 1 to 16.
    func fromBinary(operation: u32)->u32
    {
        if operation < 1 or operation > 16
        {
            return PatternCopy
        }

        // The four results for (pattern, destination) stand once for each value of the source.
        let table = operation - 1
        return ((table & 3) * 0x05) | ((table >> 2) * 0x50)
    }
}

// What an operation does to each bit of the picture below: `(below & keep) ^ change`.
private struct BitChange
{
    keep, change: u32
}

private impl BitChange
{
    func of(code, pattern, source: u32)->BitChange
    {
        let onBlack = Rop.apply(code, pattern, source, 0)
        let onWhite = Rop.apply(code, pattern, source, 0xFFFFFF)
        return {onBlack ^ onWhite, onBlack}
    }

    mtd const after(first: BitChange)->BitChange => {first.keep & .keep, (first.change & .keep) ^ .change}

    // The color and the opacity that do the same to a picture. Reports false when they only do it over white paper.
    mtd const asCover()->struct {color, alpha: u32, isExact: bool}
    {
        if not .keep
        {
            return {.change, 255, true}
        }

        let onBlack = .change
        let onWhite = .change ^ .keep
        var lowest  = 255_u32
        var highest = 0_u32
        for index in 3
        {
            let shift = cast(u32, index * 8)
            let black = (onBlack >> shift) & 255
            let white = (onWhite >> shift) & 255
            if black > white
            {
                return {onWhite, 255, false}
            }

            lowest  = Math.min(lowest, white - black)
            highest = Math.max(highest, white - black)
        }

        let alpha = 255 - lowest
        if not alpha
        {
            return {0, 0, true}
        }

        // The color matches over black, and over white paper when it only darkens.
        var color = 0_u32
        for index in 3
        {
            let shift = cast(u32, index * 8)
            let black = (onBlack >> shift) & 255
            let white = (onWhite >> shift) & 255
            let ink   = onBlack ? black : white - lowest
            color |= Math.min((ink * 255 + alpha / 2) / alpha, 255) << shift
        }

        return {color, alpha, lowest == highest}
    }
}

// What fills an outline or a line.
struct Paint
{
    code:        u32 = Rop.PatternCopy
    color:       u32     // `RRGGBB`, as every color here.
    alpha:       u32 = 255
    hatch:       s32 = -1     // One of the six standard hatches.
    hatchOpaque: bool         // The space between the lines takes `hatchPaper`, and is transparent otherwise.
    hatchPaper:  u32
    paperAlpha:  u32 = 255
    bits:        u64          // Another hatch, as eight rows of eight pixels from the top left corner on.
    tile:        s32 = -1     // The index among the tiles of the canvas of a bitmap that repeats from the origin of the picture.
    server:      u32          // A gradient or a pattern of the drawing, which wins over the color.
}

// How the pixels of a bitmap combine with the picture.
struct Transfer
{
    code:     u32 = Rop.SourceCopy
    blended:  bool     // Mix the source by its opacity in place of a raster operation.
    opacity:  u32 = 255
    ownAlpha: bool     // The source is multiplied by its own alpha.
    keyed:    bool     // Leave out the source pixels of color `key`.
    key:      u32
    masked:   bool     // `backCode` applies in place of `code` where the mask is black.
    maskX:    s32      // From a pixel of the source to that of the mask.
    maskY:    s32
    backCode: u32
}

enum Spread
{
    Pad
    Reflect
    Repeat
}

struct ColorStop
{
    offset: f64
    color:  u32
    alpha:  u32
}

enum LineCap
{
    Round
    Square
    Flat
}

enum LineJoin
{
    Round
    Bevel
    Miter
}

// The shape of a line, in units of the drawing.
struct StrokeStyle
{
    width:      f64 = 1
    cap:        LineCap
    join:       LineJoin
    miterLimit: f64 = 10
    dashes:     Array!{f64}     // Marks and gaps. A solid line has none.
    dashOffset: f64
}

// The part of the picture that an operation may change: a box, and the common part of some layers.
struct Clip
{
    box:    Box
    layers: [LayerLimit] u32
    count:  u32
}

impl Clip
{
    mtd const isSame(other: *const Clip)->bool
    {
        if .count != other.count or
           .box.left != other.box.left or
           .box.top != other.box.top or
           .box.right != other.box.right or
           .box.bottom != other.box.bottom
        {
            return false
        }

        for index in .count where .layers[index] != other.layers[index]
        {
            return false
        }

        return true
    }
}

// How a new region combines with the current one, in the order of the records.
enum ClipMode
{
    None
    And
    Or
    Xor
    Diff
    Copy
}

private struct ClipLayer
{
    outline: Outline
    evenOdd: bool
    name:    u32     // Zero until an element uses the layer.
}

private struct NamedBox
{
    box:  Box
    name: u32
}

// A hatch or a small bitmap already written as a pattern.
private struct NamedPattern
{
    hatch:      s32
    bits:       u64
    ink, paper: u32
    alpha:      u32
    paperAlpha: u32
    hasPaper:   bool
    tile:       s32
    name:       u32
}

// A bitmap that waits for the next one: drawing a picture with a mask takes two or three transfers to one place.
private struct WaitingTransfer
{
    width, height: s32
    changes:       Array!{BitChange}
    place:         Matrix
    clip:          Clip
    waits:         bool
}

// The drawing that the records turn into, as the source of an SVG document.
struct Canvas
{
    width, height: f64
    unit:          f64 = 1     // The size of what the picture takes for one device pixel.
    thinnest:      f64 = 1     // The width of the thinnest line.
    defs, body:    String
    omitted:       Omission
    layers:        Array!{ClipLayer}
    boxes:         Array!{NamedBox}
    patterns:      Array!{NamedPattern}
    tiles:         Array!{Tile}
    opened:        Clip
    openGroups:    u32
    names:         u32
    workLeft:      s64 = WorkLimit
    pixelsLeft:    s64 = PixelLimit
    muted:         bool     // The records only change the state.
    touched:       bool
    transfer:      WaitingTransfer
}

// Limits and names.
impl Canvas
{
    func create(width, height, unit: f64)->Canvas
    {
        var result = Canvas{width: width, height: height, unit: unit}
        result.opened = result.wholeClip()
        return result
    }

    mtd const wholeClip()->Clip => {box: {0, 0, .width, .height}}

    mtd leaveOut(part: Omission) { .omitted |= part }

    mtd isExhausted()->bool
    {
        if .workLeft > 0 and .body.count + .defs.count < SourceLimit
        {
            return false
        }

        .leaveOut(.Limit)
        return true
    }

    mtd spend(work: u64)
    {
        .workLeft -= cast(s64, Math.min(work, 1_u64 << 40))
    }

    mtd nextName()->u32
    {
        .names += 1
        return .names
    }
}

// Writes a number without exponent, with at most `digits` decimals.
func appendNumber(output: *String, value: f64, digits: u32 = 3)
    where ends output.buffer
{
    const Powers: [?] u64 = [1, 10, 100, 1000, 10_000, 100_000, 1_000_000, 10_000_000, 100_000_000]
    if not Math.isFinite(value)
    {
        output.append('0'_u8)
        return
    }

    let power = Powers[Math.min(digits, 8)]
    let whole = cast(u64, Math.round(Math.min(Math.abs(value), 1e9) * power))
    if value < 0 and whole
    {
        output.append('-'_u8)
    }

    var buffer: [24] u8
    var at   = 0_u64
    var left = whole / power
    while true
    {
        buffer[at] = cast(u8, '0'_u64 + left % 10)
        at         += 1
        left       /= 10
        if not left
        {
            break
        }
    }

    while at
    {
        at -= 1
        output.append(buffer[at])
    }

    var rest  = whole % power
    var scale = power / 10
    if rest
    {
        output.append('.'_u8)
        while rest
        {
            output.append(cast(u8, '0'_u64 + rest / scale))
            rest  %= scale
            scale /= 10
        }
    }
}

private func appendColor(output: *String, color: u32)
{
    const Digits = "0123456789abcdef"
    output.append('#'_u8)
    for index in 6
    {
        output.append(Digits[(color >> cast(u32, 20 - index * 4)) & 15])
    }
}

private func appendReference(output: *String, kind: string, name: u32)
{
    output.append(kind)
    appendNumber(output, name, 0)
}

func appendMatrix(output: *String, matrix: Matrix)
    where ends output.buffer
{
    output.append("matrix(")
    for value, index in [matrix.m11, matrix.m12, matrix.m21, matrix.m22, matrix.dx, matrix.dy]
    {
        if index
        {
            output.append(' '_u8)
        }

        appendNumber(output, value, 6)
    }

    output.append(')'_u8)
}

private func appendOutline(output: *String, outline: *const Outline)
{
    var at = 0_u64
    for verb in outline.verbs
    {
        var count = 1_u64
        switch verb
        {
        case .Move:
            output.append('M'_u8)

        case .Line:
            output.append('L'_u8)

        case .Curve:
            output.append('C'_u8)
            count = 3

        case .Close:
            output.append('Z'_u8)
            count = 0
        }

        for index in count
        {
            let point = outline.points[at + index]
            if index
            {
                output.append(' '_u8)
            }

            appendNumber(output, point.x)
            output.append(' '_u8)
            appendNumber(output, point.y)
        }

        at += count
    }
}

// Clipping.
impl Canvas
{
    private mtd writeClip(outline: *const Outline, evenOdd: bool)->u32
    {
        let name = .nextName()
        appendReference(ref .defs, "<clipPath id=\"c", name)
        .defs.append("\"><path d=\"")
        appendOutline(ref .defs, outline)
        .defs.append(evenOdd ? "\" clip-rule=\"evenodd\"/></clipPath>" : "\"/></clipPath>")
        return name
    }

    private mtd openGroup(name: u32)
    {
        appendReference(ref .body, "<g clip-path=\"url(#c", name)
        .body.append(")\">")
        .openGroups += 1
    }

    private mtd closeGroups()
    {
        for .openGroups
        {
            .body.append("</g>")
        }

        .openGroups = 0
    }

    private mtd boxName(box: Box)->u32
    {
        for ref known in .boxes
        {
            if known.box.left == box.left and
               known.box.top == box.top and
               known.box.right == box.right and
               known.box.bottom == box.bottom
            {
                return known.name
            }
        }

        var outline: Outline
        outline.addClosed(box.corners())
        let name = .writeClip(ref outline, false)
        if .boxes.count == 64
        {
            .boxes.clear()
        }

        .boxes.add(NamedBox{box, name})
        return name
    }

    // Puts the next element inside `clip`. Returns false when nothing of it can show.
    private mtd begin(clip: *const Clip)->bool
    {
        if .muted or clip.box.isEmpty() or .isExhausted()
        {
            return false
        }

        .flush()
        .openClip(clip)
        return true
    }

    private mtd openClip(clip: *const Clip)
    {
        .touched = true
        if clip.isSame(ref .opened)
        {
            return
        }

        .closeGroups()
        let box = clip.box
        if box.left > 0 or box.top > 0 or box.right < .width or box.bottom < .height
        {
            .openGroup(.boxName(box))
        }

        for index in clip.count
        {
            let place = clip.layers[index]
            if not .layers[place].name
            {
                let layer = #copy .layers[place]
                .spend(layer.outline.points.count)
                .layers[place].name = .writeClip(ref layer.outline, layer.evenOdd)
            }

            .openGroup(.layers[place].name)
        }

        .opened = deref clip
    }

    // The region that an outline encloses.
    mtd regionOf(outline: *const Outline, evenOdd: bool)->Clip
        where ends .layers
    {
        var result       = .wholeClip()
        let {box, isBox} = outline.asBox()
        if isBox
        {
            result.box = result.box.intersected(box)
            return result
        }

        if outline.points.count < 2
        {
            result.box = {}
            return result
        }

        result.box       = result.box.intersected(outline.bounds())
        result.layers[0] = cast(u32, .layers.count)
        result.count     = 1
        .spend(outline.points.count)
        .layers.add(ClipLayer{deref outline, evenOdd, 0})
        return result
    }

    // Combines two regions. A combination that is too complex leaves the first one as it is.
    mtd combine(first, second: Clip, mode: ClipMode)->Clip
        where ends .layers
    {
        switch mode
        {
        case .Copy:
            return second

        case .None:
            return first

        case .And where first.count + second.count <= LayerLimit:
            var result = first
            result.box = first.box.intersected(second.box)
            for index in second.count
            {
                result.layers[result.count] = second.layers[index]
                result.count += 1
            }

            return result

        case .Diff where first.box.intersected(second.box).isEmpty():
            return first

        default:
            break
        }

        var from: Clipper.ClipperPaths
        var last: Clipper.ClipperPaths
        if .isExhausted() or
           not .polygonsOf(ref first, ref from) or
           not .polygonsOf(ref second, ref last)
        {
            .leaveOut(.Region)
            return first
        }

        var solved: Clipper.ClipperPaths
        let kind = mode == .And ? Clipper.ClipType.Intersection : mode == .Or ? .Union : mode == .Xor ? .Xor : .Difference
        combinePolygons(ref solved, ref from, ref last, kind, .NonZero, .NonZero)
        var outline: Outline
        for path in solved
        {
            var points: Array!{Spot}
            for point in path
            {
                points.add(Spot{point.x / RegionScale, point.y / RegionScale})
            }

            outline.addClosed(points.toSlice())
        }

        return .regionOf(ref outline, false)
    }

    // The same region at another place.
    mtd movedClip(clip: *const Clip, x, y: f64)->Clip
        where ends .layers
    {
        var result = deref clip
        let whole  = .wholeClip().box
        result.box = {clip.box.left + x, clip.box.top + y, clip.box.right + x, clip.box.bottom + y}

        // An edge of the picture is no edge of the region.
        result.box.left   = clip.box.left <= whole.left ? whole.left : result.box.left
        result.box.top    = clip.box.top <= whole.top ? whole.top : result.box.top
        result.box.right  = clip.box.right >= whole.right ? whole.right : result.box.right
        result.box.bottom = clip.box.bottom >= whole.bottom ? whole.bottom : result.box.bottom
        result.box        = result.box.intersected(whole)
        for index in clip.count
        {
            let layer = ref .layers[clip.layers[index]]
            var moved: Outline
            moved.append(ref layer.outline, Matrix{dx: x, dy: y})
            let evenOdd = layer.evenOdd
            .spend(moved.points.count)
            result.layers[index] = cast(u32, .layers.count)
            .layers.add(ClipLayer{moved, evenOdd, 0})
        }

        return result
    }

    // The contours of a region, to fill with the nonzero rule.
    private mtd polygonsOf(clip: *const Clip, result: *Clipper.ClipperPaths)->bool
    {
        if clip.box.isEmpty()
        {
            return true
        }

        var box: Outline
        box.addClosed(clip.box.corners())
        discard appendPolygons(ref box, result)
        for index in clip.count
        {
            let layer  = ref .layers[clip.layers[index]]
            var paths:  Clipper.ClipperPaths
            var solved: Clipper.ClipperPaths
            let points = appendPolygons(ref layer.outline, ref paths)
            .spend(points * 64)
            if points > RegionPoints
            {
                return false
            }

            combinePolygons(ref solved, result, ref paths, .Intersection, .NonZero, layer.evenOdd ? .EvenOdd : .NonZero)
            deref result = #move solved
        }

        return true
    }
}

private func combinePolygons(result: *Clipper.ClipperPaths, first, second: *Clipper.ClipperPaths, kind: Clipper.ClipType, firstRule, secondRule: Clipper.PolyFillType)
{
    var solver: Clipper.Transform
    for ref path in deref first
    {
        solver.addPath(path, .Subject)
    }

    for ref path in deref second
    {
        solver.addPath(path, .Clip)
    }

    solver.execute(kind, result, firstRule, secondRule)
}

// Appends the contours of an outline with their curves cut into lines, and returns the number of points.
private func appendPolygons(outline: *const Outline, result: *Clipper.ClipperPaths)->u64
{
    const Steps = 16

    func scaled(point: Spot)->Clipper.IntPoint => {cast(s64, Math.round(point.x * RegionScale)), cast(s64, Math.round(point.y * RegionScale))}

    var at    = 0_u64
    var total = 0_u64
    var last: Spot
    for verb in outline.verbs
    {
        switch verb
        {
        case .Move:
            result.add(Clipper.ClipperPath{})
            last = outline.points[at]
            result.backPtr().add(scaled(last))
            at    += 1
            total += 1

        case .Line:
            last = outline.points[at]
            result.backPtr().add(scaled(last))
            at    += 1
            total += 1

        case .Curve:
            let begin    = last
            let control0 = outline.points[at]
            let control1 = outline.points[at + 1]
            let end      = outline.points[at + 2]
            for step in 1 to Steps
            {
                last = curvePoint(begin, control0, control1, end, cast(f64, step) / Steps)
                result.backPtr().add(scaled(last))
            }

            at    += 3
            total += Steps

        case .Close:
            break
        }
    }

    return total
}

// Shapes.
impl Canvas
{
    // Fills an outline and draws its contours, in this order. Either paint can be missing.
    mtd draw(outline: *const Outline, evenOdd: bool, fill, line: maybe *const Paint, style: maybe *const StrokeStyle, clip: *const Clip)
        where ends .boxes
        where ends .layers
        where ends .patterns
        where ends .body
        where ends .defs
        where ends .transfer.changes
    {
        if outline.points.count < 2 or not .begin(clip)
        {
            return
        }

        .spend(outline.points.count + 8)

        // A large tile is a picture that the outline clips.
        var filled = fill
        if let paint = fill where paint.tile >= 0 and not .isSmallTile(paint.tile)
        {
            .drawTiled(outline, evenOdd, paint, clip)
            .openClip(clip)
            filled = null
        }

        let start = .body.count
        .body.append("<path d=\"")
        appendOutline(ref .body, outline)
        .body.append('"'_u8)
        let hasFill = .appendPaint("fill", filled)
        let hasLine = style != null and .appendPaint("stroke", line)
        if not hasFill and not hasLine
        {
            .body.removeBack(.body.count - start)
            return
        }

        if not hasFill
        {
            .body.append(" fill=\"none\"")
        }
        else if evenOdd
        {
            .body.append(" fill-rule=\"evenodd\"")
        }

        if hasLine
        {
            .appendStyle(unwrap style)
        }

        .body.append("/>")
    }

    mtd fill(outline: *const Outline, evenOdd: bool, paint: Paint, clip: *const Clip)
        where ends .boxes
        where ends .layers
        where ends .patterns
        where ends .body
        where ends .defs
        where ends .transfer.changes
    {
        .draw(outline, evenOdd, ref paint, null, null, clip)
    }

    private mtd appendStyle(style: *const StrokeStyle)
    {
        .body.append(" stroke-width=\"")
        appendNumber(ref .body, style.width)
        .body.append('"'_u8)
        switch style.cap
        {
        case .Round:  .body.append(" stroke-linecap=\"round\"")
        case .Square: .body.append(" stroke-linecap=\"square\"")
        case .Flat:   break
        }

        switch style.join
        {
        case .Round:
            .body.append(" stroke-linejoin=\"round\"")

        case .Bevel:
            .body.append(" stroke-linejoin=\"bevel\"")

        case .Miter:
            .body.append(" stroke-miterlimit=\"")
            appendNumber(ref .body, Math.max(style.miterLimit, 1))
            .body.append('"'_u8)
        }

        if style.dashes.isEmpty()
        {
            return
        }

        .body.append(" stroke-dasharray=\"")
        for dash, index in style.dashes
        {
            if index
            {
                .body.append(' '_u8)
            }

            appendNumber(ref .body, dash)
        }

        .body.append('"'_u8)
        if style.dashOffset != 0
        {
            .body.append(" stroke-dashoffset=\"")
            appendNumber(ref .body, style.dashOffset)
            .body.append('"'_u8)
        }
    }

    // Writes the color of a fill or a line, or returns false when it leaves the picture as it is.
    private mtd appendPaint(name: string, wanted: maybe *const Paint)->bool
    {
        let paint = wanted
        if not paint
        {
            return false
        }

        var color  = paint.color
        var alpha  = paint.alpha
        var server = paint.server
        if paint.hatch >= 0 or paint.bits or paint.tile >= 0
        {
            server = .patternName(paint)
            if paint.code != Rop.PatternCopy
            {
                .leaveOut(.Operation)
            }
        }
        else if paint.code != Rop.PatternCopy
        {
            let cover = BitChange.of(paint.code, color, 0).asCover()
            color = cover.color
            alpha = cover.alpha
            if not cover.isExact
            {
                .leaveOut(.Operation)
            }
        }

        if not alpha and not server
        {
            return false
        }

        .body.append(' '_u8)
        .body.append(name)
        .body.append("=\"")
        if server
        {
            appendReference(ref .body, "url(#p", server)
            .body.append(")\"")
            return true
        }

        appendColor(ref .body, color)
        .body.append('"'_u8)
        if alpha < 255
        {
            .body.append(' '_u8)
            .body.append(name)
            .body.append("-opacity=\"")
            appendNumber(ref .body, alpha / 255.0, 4)
            .body.append('"'_u8)
        }

        return true
    }
}

// The pixels of a hatch as path data.
private func hatchRuns(bits: u64)->String
{
    var result: #returntype
    for y in 8_u64
    {
        let row = cast(u32, bits >> cast(u32, 56 - y * 8)) & 255
        var x   = 0_u64
        while x < 8
        {
            let first = x
            while x < 8 and row & (0x80_u32 >> cast(u32, x))
            {
                x += 1
            }

            if x == first
            {
                x += 1
                continue
            }

            result.append('M'_u8)
            appendNumber(ref result, first)
            result.append(' '_u8)
            appendNumber(ref result, y)
            result.append('H'_u8)
            appendNumber(ref result, x)
            result.append('V'_u8)
            appendNumber(ref result, y + 1)
            result.append('H'_u8)
            appendNumber(ref result, first)
            result.append('Z'_u8)
        }
    }

    return result
}

// Patterns.
impl Canvas
{
    private mtd const isSmallTile(index: s32)->bool
    {
        let tile = ref .tiles[cast(u64, index)]
        return tile.width * tile.height <= SmallTilePixels and tile.colorCount(8) <= 8
    }

    private mtd patternName(paint: *const Paint)->u32
    {
        for ref known in .patterns
        {
            if known.hatch == paint.hatch and
               known.bits == paint.bits and
               known.tile == paint.tile and
               known.alpha == paint.alpha and
               known.ink == paint.color and
               known.hasPaper == paint.hatchOpaque and
               (not known.hasPaper or (known.paper == paint.hatchPaper and known.paperAlpha == paint.paperAlpha))
            {
                return known.name
            }
        }

        let name = .nextName()
        if paint.tile >= 0
        {
            let tile = ref .tiles[cast(u64, paint.tile)]
            .openPattern(name, tile.width * .unit, tile.height * .unit)
            .writeTilePixels(tile)
        }
        else
        {
            .openPattern(name, 8 * .unit, 8 * .unit)
            if paint.hatchOpaque
            {
                .writeRun(paint.hatchPaper, paint.paperAlpha, "M0 0H8V8H0Z")
            }

            if paint.bits
            {
                .writeRun(paint.color, paint.alpha, hatchRuns(paint.bits).toString())
            }
            else
            {
                .writeHatch(paint)
            }
        }

        .defs.append("</pattern>")
        if .patterns.count == 64
        {
            .patterns.clear()
        }

        .patterns.add(NamedPattern{paint.hatch, paint.bits, paint.color, paint.hatchPaper, paint.alpha, paint.paperAlpha, paint.hatchOpaque, paint.tile, name})
        return name
    }

    // Defines a gradient between two points and returns its name as a `server` of paints.
    mtd linearGradient(from, last: Spot, stops: [..] const ColorStop, transform: Matrix, spread: Spread)->u32
        where ends .defs
    {
        if .muted
        {
            return 0
        }

        const Digits = 6
        let name = .nextName()
        .spend(stops.count + 16)
        appendReference(ref .defs, "<linearGradient id=\"p", name)
        .defs.append("\" gradientUnits=\"userSpaceOnUse\" x1=\"")
        appendNumber(ref .defs, from.x, Digits)
        .defs.append("\" y1=\"")
        appendNumber(ref .defs, from.y, Digits)
        .defs.append("\" x2=\"")
        appendNumber(ref .defs, last.x, Digits)
        .defs.append("\" y2=\"")
        appendNumber(ref .defs, last.y, Digits)
        .defs.append("\" gradientTransform=\"")
        appendMatrix(ref .defs, transform)
        switch spread
        {
        case .Pad:     break
        case .Reflect: .defs.append("\" spreadMethod=\"reflect")
        case .Repeat:  .defs.append("\" spreadMethod=\"repeat")
        }

        .defs.append("\">")
        for stop in stops
        {
            .defs.append("<stop offset=\"")
            appendNumber(ref .defs, Math.clamp(stop.offset, 0.0, 1.0), 5)
            .defs.append("\" stop-color=\"")
            appendColor(ref .defs, stop.color)
            if stop.alpha < 255
            {
                .defs.append("\" stop-opacity=\"")
                appendNumber(ref .defs, stop.alpha / 255.0, 4)
            }

            .defs.append("\"/>")
        }

        .defs.append("</linearGradient>")
        return name
    }

    private mtd writeHatch(paint: *const Paint)
    {
        // A second copy at the corners keeps the diagonals whole where the pattern repeats.
        const Lines: [?] string = ["M0 4.5H8", "M4.5 0V8", "M-1 -1L9 9M-1 7L1 9M7 -1L9 1", "M-1 9L9 -1M-1 1L1 -1M7 9L9 7", "M0 4.5H8M4.5 0V8",
                                   "M-1 -1L9 9M-1 7L1 9M7 -1L9 1M-1 9L9 -1M-1 1L1 -1M7 9L9 7"]
        .defs.append("<path fill=\"none\" stroke=\"")
        appendColor(ref .defs, paint.color)
        .defs.append("\" stroke-width=\"")
        appendNumber(ref .defs, .unit)
        .defs.append("\" d=\"")
        .appendScaled(Lines[cast(u64, paint.hatch) % Lines.count])
        .defs.append("\"/>")
    }

    private mtd openPattern(name: u32, width, height: f64)
    {
        appendReference(ref .defs, "<pattern id=\"p", name)
        .defs.append("\" patternUnits=\"userSpaceOnUse\" width=\"")
        appendNumber(ref .defs, width)
        .defs.append("\" height=\"")
        appendNumber(ref .defs, height)
        .defs.append("\">")
    }

    // Writes path data whose numbers count device pixels.
    private mtd appendScaled(data: string)
    {
        var at = 0_u64
        while at < data.count
        {
            let start = at
            while at < data.count and (Latin1.isDigit(data[at]) or data[at] == '.' or data[at] == '-')
            {
                at += 1
            }

            if at > start
            {
                let number = catch StrConv.toF64(data[start until at]) orelse 0.0
                appendNumber(ref .defs, number * .unit)
            }
            else
            {
                .defs.append(data[at])
                at += 1
            }
        }
    }

    private mtd writeRun(color, alpha: u32, data: string)
    {
        .defs.append("<path fill=\"")
        appendColor(ref .defs, color)
        if alpha < 255
        {
            .defs.append("\" fill-opacity=\"")
            appendNumber(ref .defs, alpha / 255.0, 4)
        }

        .defs.append("\" d=\"")
        .appendScaled(data)
        .defs.append("\"/>")
    }

    // Writes the pixels of a small bitmap as runs of one color. The color of the first pixel covers the whole
    // tile below the others, which leaves fewer seams.
    private mtd writeTilePixels(tile: *const Tile)
    {
        .spend(cast(u64, tile.width * tile.height * 8))
        let ground = tile.color(0, 0) & 0xFFFFFF
        .defs.append("<path fill=\"")
        appendColor(ref .defs, ground)
        .defs.append("\" d=\"M0 0H")
        appendNumber(ref .defs, tile.width * .unit)
        .defs.append('V'_u8)
        appendNumber(ref .defs, tile.height * .unit)
        .defs.append("H0Z\"/>")

        var done: Array!{u32}
        done.add(ground)
        for y in tile.height
        {
            for x in tile.width
            {
                let color = tile.color(x, y) & 0xFFFFFF
                if done.contains(color)
                {
                    continue
                }

                done.add(color)
                .defs.append("<path fill=\"")
                appendColor(ref .defs, color)
                .defs.append("\" d=\"")
                for row in y until tile.height
                {
                    var column = 0_s32
                    while column < tile.width
                    {
                        let first = column
                        while column < tile.width and tile.color(column, row) & 0xFFFFFF == color
                        {
                            column += 1
                        }

                        if column > first
                        {
                            .defs.append('M'_u8)
                            appendNumber(ref .defs, first * .unit)
                            .defs.append(' '_u8)
                            appendNumber(ref .defs, row * .unit)
                            .defs.append('H'_u8)
                            appendNumber(ref .defs, column * .unit)
                            .defs.append('V'_u8)
                            appendNumber(ref .defs, (row + 1) * .unit)
                            .defs.append('H'_u8)
                            appendNumber(ref .defs, first * .unit)
                            .defs.append('Z'_u8)
                        }
                        else
                        {
                            column += 1
                        }
                    }
                }

                .defs.append("\"/>")
            }
        }
    }

    // Repeats a bitmap over the box of an outline, and shows it through the outline.
    private mtd drawTiled(outline: *const Outline, evenOdd: bool, paint: *const Paint, clip: *const Clip)
    {
        let tile = ref .tiles[cast(u64, paint.tile)]
        let area = outline.bounds().intersected(clip.box)
        if area.isEmpty()
        {
            return
        }

        let left   = cast(s32, Math.floor(area.left / .unit))
        let top    = cast(s32, Math.floor(area.top / .unit))
        let width  = cast(s32, Math.ceil(area.right / .unit)) - left
        let height = cast(s32, Math.ceil(area.bottom / .unit)) - top
        if width > TileSideLimit or height > TileSideLimit
        {
            .leaveOut(.Brush)
            var plain = deref paint
            plain.tile  = -1
            plain.color = tile.color(0, 0) & 0xFFFFFF
            .fill(outline, evenOdd, plain, clip)
            return
        }

        if not .takePixels(width, height)
        {
            return
        }

        if paint.code != Rop.PatternCopy
        {
            .leaveOut(.Operation)
        }

        var image = PixelGrid.create(width, height)
        for y in height
        {
            for x in width
            {
                image.set(x, y, tile.color((x + left) % tile.width, (y + top) % tile.height) | 0xFF000000)
            }
        }

        let place = Matrix{.unit, 0, 0, .unit, left * .unit, top * .unit}
        .drawThrough(outline, evenOdd, ref image, place, clip)
    }

    // Shows a picture through an outline.
    mtd drawThrough(outline: *const Outline, evenOdd: bool, image: *PixelGrid, place: Matrix, clip: *const Clip)
        where ends .boxes
        where ends .layers
        where ends .body
        where ends .defs
        where ends .transfer.changes
    {
        let shown = .combine(deref clip, .regionOf(outline, evenOdd), .And)
        if .begin(ref shown)
        {
            .writeImage(image, place, 255)
        }
    }
}

// Pixels as `AARRGGBB`, from the top row down.
struct PixelGrid
{
    width, height: s32
    pixels:        Array!{u32}
}

impl PixelGrid
{
    func create(width, height: s32)->PixelGrid
    {
        var result = PixelGrid{width: width, height: height}
        result.pixels.resize(cast(u64, width) * cast(u64, height))
        return result
    }

    #[Swag.Inline]
    mtd set(x, y: s32, color: u32)
    {
        .pixels[cast(u64, y) * cast(u64, .width) + cast(u64, x)] = color
    }

    // Encodes the pixels as PNG, without their opacity when all are opaque.
    mtd const encoded()->Array!{u8}
    {
        var isOpaque = true
        for pixel in .pixels where pixel >> 24 != 255
        {
            isOpaque = false
            break
        }

        var image  = Image.create(.width, .height, isOpaque ? .RGB8 : .RGBA8)
        let step   = isOpaque ? 3_u64 : 4_u64
        let output = image.pixels.toSlice()
        for y in .height
        {
            let row = cast(u64, .height - 1 - y) * cast(u64, image.rowStride)
            for x in .width
            {
                let color = .pixels[cast(u64, y) * cast(u64, .width) + cast(u64, x)]
                let at    = row + cast(u64, x) * step
                output[at]     = cast(u8, (color >> 16) & 255)
                output[at + 1] = cast(u8, (color >> 8) & 255)
                output[at + 2] = cast(u8, color & 255)
                if not isOpaque
                {
                    output[at + 3] = cast(u8, color >> 24)
                }
            }
        }

        return catch Png.encodeToBytes(image) orelse {}
    }
}

// Divides the channels of an `AARRGGBB` color by its alpha.
func straightColor(color: u32)->u32
{
    let alpha = color >> 24
    if alpha == 255 or not alpha
    {
        return alpha ? color : 0_u32
    }

    var result = alpha
    for index in 3
    {
        let channel = (color >> cast(u32, 16 - index * 8)) & 255
        result = result << 8 | Math.min((channel * 255 + alpha / 2) / alpha, 255)
    }

    return result
}

// Pictures.
impl Canvas
{
    mtd takePixels(width, height: s32)->bool
    {
        let count = cast(s64, width) * cast(s64, height)
        if width <= 0 or height <= 0 or count > .pixelsLeft
        {
            .leaveOut(.Limit)
            return false
        }

        .pixelsLeft -= count
        return true
    }

    private mtd writeImage(image: *const PixelGrid, place: Matrix, opacity: u32)
    {
        .writeEncoded(image.encoded().toSlice(), "image/png", image.width, image.height, place, opacity)
    }

    // Writes an encoded picture. `place` takes its pixels to the drawing.
    private mtd writeEncoded(bytes: [..] const u8, mediaType: string, width, height: s32, place: Matrix, opacity: u32)
    {
        if not bytes.count or not place.isBounded()
        {
            .leaveOut(.Bitmap)
            return
        }

        // The pixels have their own limit, and do not count as drawing.
        let start = .body.count
        .body.append("<image width=\"")
        appendNumber(ref .body, width, 0)
        .body.append("\" height=\"")
        appendNumber(ref .body, height, 0)
        .body.append("\" preserveAspectRatio=\"none\" transform=\"")
        appendMatrix(ref .body, place)
        if opacity < 255
        {
            .body.append("\" opacity=\"")
            appendNumber(ref .body, opacity / 255.0, 4)
        }

        .body.append("\" href=\"data:")
        .body.append(mediaType)
        .body.append(";base64,")
        .body.append(Base64.encode(bytes).toString())
        .body.append("\"/>")
        .spend((.body.count - start) / 16)
    }

    mtd drawImage(image: *const PixelGrid, place: Matrix, opacity: u32, clip: *const Clip)
        where ends .boxes
        where ends .body
        where ends .defs
        where ends .transfer.changes
    {
        if opacity and .begin(clip)
        {
            .writeImage(image, place, opacity)
        }
    }

    mtd drawEncoded(bytes: [..] const u8, mediaType: string, width, height: s32, place: Matrix, clip: *const Clip)
        where ends .boxes
        where ends .body
        where ends .defs
        where ends .transfer.changes
    {
        if .begin(clip)
        {
            .writeEncoded(bytes, mediaType, width, height, place, 255)
        }
    }

    // Draws an area of a bitmap with its opacity, or without the pixels of one color.
    mtd drawBlended(bitmap: *const Dib, area: [4] s32, mode: *const Transfer, place: Matrix, clip: *const Clip)
        where ends .boxes
        where ends .body
        where ends .defs
        where ends .transfer.changes
    {
        let width  = area[2] - area[0]
        let height = area[3] - area[1]
        if .muted or clip.box.isEmpty() or .isExhausted() or not .takePixels(width, height)
        {
            return
        }

        var image = PixelGrid.create(width, height)
        for y in height
        {
            for x in width
            {
                let color = bitmap.color(area[0] + x, area[1] + y)
                if mode.keyed
                {
                    image.set(x, y, color & 0xFFFFFF == mode.key ? 0 : color | 0xFF000000)
                }
                else
                {
                    image.set(x, y, mode.ownAlpha ? straightColor(color) : color | 0xFF000000)
                }
            }
        }

        .drawImage(ref image, place, mode.blended ? mode.opacity : 255_u32, clip)
    }

    // Combines an area of a bitmap with the picture. `area` holds its left, top, right and bottom pixels, and `place`
    // takes the pixels of the area to the drawing. `mask` counts only when `mode` says so.
    mtd transferBitmap(bitmap, mask: *const Dib, area: [4] s32, mode: *const Transfer, pattern: u32, place: Matrix, clip: *const Clip)
        where ends .boxes
        where ends .transfer.changes
        where ends .body
        where ends .defs
    {
        let width  = area[2] - area[0]
        let height = area[3] - area[1]
        if .muted or clip.box.isEmpty() or .isExhausted() or not .takePixels(width, height)
        {
            return
        }

        let pending = ref .transfer
        let joins   = pending.waits and
                      pending.width == width and
                      pending.height == height and
                      pending.place.isNear(place) and
                      pending.clip.isSame(clip)
        if not joins
        {
            .flush()
            pending.width  = width
            pending.height = height
            pending.place  = place
            pending.clip   = deref clip
            pending.waits  = true
            pending.changes.clear()
            pending.changes.resize(cast(u64, width) * cast(u64, height))
        }

        var at = 0_u64
        for y in area[1] until area[3]
        {
            for x in area[0] until area[2]
            {
                var code = mode.code
                if mode.masked and mask.color(x + mode.maskX, y + mode.maskY) & 0xFFFFFF == 0
                {
                    code = mode.backCode
                }

                let change = BitChange.of(code, pattern, bitmap.color(x, y) & 0xFFFFFF)
                pending.changes[at] = joins ? change.after(pending.changes[at]) : change
                at += 1
            }
        }
    }

    // Draws the bitmap that waits for others.
    mtd flush()
        where ends .boxes
        where ends .body
        where ends .transfer.changes
        where ends .defs
    {
        if not .transfer.waits
        {
            return
        }

        .transfer.waits = false
        var image   = PixelGrid.create(.transfer.width, .transfer.height)
        var isExact = true
        var isClear = true
        for change, index in .transfer.changes
        {
            let cover = change.asCover()
            isExact = isExact and cover.isExact
            isClear = isClear and cover.alpha == 0
            image.pixels[index] = cover.alpha << 24 | cover.color
        }

        .transfer.changes.clear()
        if not isExact
        {
            .leaveOut(.Operation)
        }

        if not isClear
        {
            .openClip(ref .transfer.clip)
            .writeImage(ref image, .transfer.place, 255)
        }
    }

    // The whole document.
    mtd finish(naturalWidth, naturalHeight: f64)->String
        where ends .boxes
        where ends .body
        where ends .transfer.changes
        where ends .defs
    {
        .flush()
        .closeGroups()
        var result: #returntype
        result.reserve(.defs.count + .body.count + 256)
        result.append("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"")
        appendNumber(ref result, naturalWidth)
        result.append("\" height=\"")
        appendNumber(ref result, naturalHeight)
        result.append("\" viewBox=\"0 0 ")
        appendNumber(ref result, .width)
        result.append(' '_u8)
        appendNumber(ref result, .height)
        result.append("\">")
        if .defs.count
        {
            result.append("<defs>")
            result.append(.defs.toString())
            result.append("</defs>")
        }

        result.append(.body.toString())
        result.append("</svg>")
        return result
    }
}
