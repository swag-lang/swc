#global internal
#global namespace Viewers.Package.Metafile

using Core, Pixel

// The work of one picture, counted in painted pixels and crossed edges. Every operation spends some of it, so a
// hostile file stops within about a second.
private const WorkLimit = 900_000_000_s64

private const MaskLimit = 4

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

// The pixels that an operation may change: a rectangle, and a mask when the region has another shape.
struct Clip
{
    left, top, right, bottom: s32
    mask: s32 = -1
}

// The three color channels of a gradient, each an affine function of the position.
struct Ramp
{
    base, alongX, alongY: [3] f64
}

// What fills an outline.
struct Paint
{
    code:        u32 = Rop.PatternCopy
    color:       u32          // `RRGGBB`, as every color here.
    hatch:       s32 = -1     // One of the six standard hatches.
    hatchOpaque: bool         // The space between the lines takes `hatchPaper`, and is transparent otherwise.
    hatchPaper:  u32
    tile:        maybe *const Dib     // A bitmap that repeats from the origin of the picture.
    unit:        f64 = 1              // The size of a hatch or tile pixel.
    bitmap:      maybe *const Dib     // The source of a block transfer.
    toBitmap:    Matrix               // From the surface to the pixels of `bitmap`.
    area:        [4] s32              // The left, top, right and bottom pixels of `bitmap` that take part.
    blended:     bool                 // Mix the source by its opacity in place of a raster operation.
    opacity:     u32 = 255
    ownAlpha:    bool     // The source is multiplied by its own alpha.
    keyed:       bool     // Leave out the source pixels of color `key`.
    key:         u32
    ramp:        maybe *const Ramp
}

private struct Edge
{
    first, last: s32
    x, step:     f64
    winding:     s32
}

// Pixels larger than the final ones, without antialiasing. Raster operations and shapes that share an edge are then
// exact, and reducing the surface smooths the edges.
struct Surface
{
    width:     s32
    height:    s32
    pixels:    Array!{u32}
    masks:     Array!{Array!{u8}}
    selection: Array!{u8}     // Receives the shape of a fill in place of the pixels, while `selecting`.
    selecting: bool
    workLeft:  s64 = WorkLimit
    touched:   bool
}

impl Surface
{
    func create(width, height: s32)->Surface
    {
        var result = Surface{width: width, height: height}
        result.pixels.resize(cast(u64, width) * cast(u64, height))
        return result
    }

    mtd const wholeClip()->Clip => {0, 0, .width, .height}

    mtd const isExhausted()->bool => .workLeft <= 0
    mtd spend(work: u64) { .workLeft -= cast(s64, work) }

    // Fills the pixels whose center lies inside the outline.
    mtd fill(outline: *const Outline, evenOdd: bool, paint: Paint, clip: Clip)
    {
        if .isExhausted() or clip.left >= clip.right or clip.top >= clip.bottom
        {
            return
        }

        var edges: Array!{Edge}
        for index in outline.contours.count
        {
            let points = outline.contour(index)
            if points.count < 2
            {
                continue
            }

            var from = points[points.count - 1]
            for target in points
            {
                addEdge(ref edges, from, deref target, clip)
                from = deref target
            }
        }

        .spend(outline.points.count * 4)
        if edges.isEmpty()
        {
            return
        }

        edges.sort(func(a, b) => a.first <=> b.first)

        var active: Array!{Edge}
        var next = 0_u64
        var row  = edges[0].first
        while row < clip.bottom and not .isExhausted()
        {
            if active.isEmpty()
            {
                if next == edges.count
                {
                    break
                }

                row = Math.max(row, edges[next].first)
            }

            while next < edges.count and edges[next].first <= row
            {
                active.add(edges[next])
                next += 1
            }

            // Drop the finished edges, and keep the others in the order of their crossings.
            var count = 0_u64
            var moves = 0_u64
            for index in active.count where active[index].last > row
            {
                let edge = active[index]
                var at   = count
                while at and active[at - 1].x > edge.x
                {
                    active[at] = active[at - 1]
                    at         -= 1
                    moves      += 1
                }

                active[at] = edge
                count      += 1
            }

            active.resize(count)
            .spend(moves + count * 2 + 1)

            var winding = 0_s32
            for index in count
            {
                winding += evenOdd ? 1 : active[index].winding
                let inside = evenOdd ? (winding & 1) != 0 : winding != 0
                if inside and index + 1 < count
                {
                    let start = Math.clamp(Math.ceil(active[index].x - 0.5), cast(f64, clip.left), cast(f64, clip.right))
                    let end   = Math.clamp(Math.ceil(active[index + 1].x - 0.5), cast(f64, clip.left), cast(f64, clip.right))
                    if end > start
                    {
                        .paintSpan(row, cast(s32, start), cast(s32, end), paint, clip)
                    }
                }
            }

            for ref edge in active
            {
                edge.x += edge.step
            }

            row += 1
        }
    }

    private func addEdge(edges: *Array!{Edge}, from, target: Spot, clip: Clip)
    {
        let upper = from.y < target.y ? from : target
        let lower = from.y < target.y ? target : from
        let first = Math.max(Math.ceil(upper.y - 0.5), cast(f64, clip.top))
        let last  = Math.min(Math.ceil(lower.y - 0.5), cast(f64, clip.bottom))
        if first >= last
        {
            return
        }

        let step = (lower.x - upper.x) / (lower.y - upper.y)
        edges.add(Edge{cast(s32, first), cast(s32, last), upper.x + (first + 0.5 - upper.y) * step, step, from.y < target.y ? 1 : -1})
    }

    private mtd paintSpan(row, start, end: s32, paint: Paint, clip: Clip)
    {
        let line  = cast(u64, row) * cast(u64, .width)
        let count = cast(u64, end - start)
        let plain = paint.code == Rop.PatternCopy and
                    not paint.blended and
                    not paint.bitmap and
                    not paint.tile and
                    not paint.ramp and
                    paint.hatch < 0
        .spend(plain ? count : count * 8)
        if .selecting
        {
            for column in start until end
            {
                .selection[line + cast(u64, column)] = 1
            }

            return
        }

        .touched = true
        if plain and clip.mask < 0
        {
            let ink = paint.color | 0xFF000000
            for ref pixel in .pixels.toSlice()[line + cast(u64, start) until line + cast(u64, end)]
            {
                deref pixel = ink
            }

            return
        }

        for column in start until end
        {
            let at = line + cast(u64, column)
            if clip.mask < 0 or .masks[cast(u64, clip.mask)][at]
            {
                .paintPixel(at, column, row, paint)
            }
        }
    }

    private mtd paintPixel(at: u64, column, row: s32, paint: Paint)
    {
        var pattern = paint.color
        if let tile = paint.tile
        {
            pattern = tile.color(cast(s32, column / paint.unit) % tile.width, cast(s32, row / paint.unit) % tile.height) & 0xFFFFFF
        }
        else if paint.hatch >= 0 and not hatchInk(paint.hatch, cast(s32, column / paint.unit), cast(s32, row / paint.unit))
        {
            if not paint.hatchOpaque
            {
                return
            }

            pattern = paint.hatchPaper
        }
        else if let ramp = paint.ramp
        {
            pattern = 0
            for index in 3
            {
                let value = ramp.base[index] + ramp.alongX[index] * column + ramp.alongY[index] * row
                pattern = pattern << 8 | cast(u32, Math.clamp(value, 0.0, 255.0))
            }
        }

        var source      = 0_u32
        var sourceAlpha = 255_u32
        if let bitmap = paint.bitmap
        {
            let from = paint.toBitmap.apply({column + 0.5, row + 0.5})
            let x    = Math.clamp(cast(s32, Math.floor(from.x)), paint.area[0], paint.area[2] - 1)
            let y    = Math.clamp(cast(s32, Math.floor(from.y)), paint.area[1], paint.area[3] - 1)
            if x < 0 or y < 0 or x >= bitmap.width or y >= bitmap.height
            {
                return
            }

            source      = bitmap.color(x, y)
            sourceAlpha = source >> 24
            source      &= 0xFFFFFF
            if paint.keyed and source == paint.key
            {
                return
            }
        }

        let previous = .pixels[at]
        if paint.blended
        {
            .pixels[at] = blend(previous, source, paint.ownAlpha ? sourceAlpha : 255_u32, paint.opacity, paint.ownAlpha)
            return
        }

        // Untouched pixels stand for white paper, and stay transparent when an operation leaves the paper as it is.
        let paper  = previous >> 24 == 255 ? previous & 0xFFFFFF : blend(0xFFFFFFFF, previous & 0xFFFFFF, previous >> 24, 255, false) & 0xFFFFFF
        let result = Rop.apply(paint.code, pattern, source, paper)
        if result != paper or not Rop.readsDestination(paint.code)
        {
            .pixels[at] = result | 0xFF000000
        }
    }

    // Reduces the surface by a whole factor.
    mtd const reduced(factor: s32)->Image
    {
        let width  = .width / factor
        let height = .height / factor
        var result = Image.create(width, height, .RGBA8)
        let output = result.pixels.toSlice()
        let count  = cast(u32, factor * factor)
        for y in height
        {
            var at = cast(u64, height - 1 - y) * cast(u64, result.rowStride)
            for x in width
            {
                var alpha = 0_u32
                var red   = 0_u32
                var green = 0_u32
                var blue  = 0_u32
                for row in factor
                {
                    let first = cast(u64, y * factor + row) * cast(u64, .width) + cast(u64, x * factor)
                    for pixel in .pixels.toSlice()[first until first + cast(u64, factor)] where pixel >> 24
                    {
                        let weight = pixel >> 24
                        alpha += weight
                        red   += ((pixel >> 16) & 255) * weight
                        green += ((pixel >> 8) & 255) * weight
                        blue  += (pixel & 255) * weight
                    }
                }

                let half = alpha / 2
                output[at]     = alpha ? cast(u8, (red + half) / alpha) : 0_u8
                output[at + 1] = alpha ? cast(u8, (green + half) / alpha) : 0_u8
                output[at + 2] = alpha ? cast(u8, (blue + half) / alpha) : 0_u8
                output[at + 3] = cast(u8, (alpha + count / 2) / count)
                at             += 4
            }
        }

        tintClearPixels(output, cast(u64, width), cast(u64, height))
        return result
    }
}

// Gives each clear pixel the color of the drawing beside it, or that of paper. A page that scales the picture mixes the
// colors of neighbors without regard to their coverage, so black in the clear pixels would draw a gray edge.
private func tintClearPixels(pixels: [..] u8, width, height: u64)
{
    for y in height
    {
        for x in width
        {
            let at = (y * width + x) * 4
            if pixels[at + 3]
            {
                continue
            }

            var count = 0_u32
            var sum: [3] u32
            for row in (y ? y - 1 : 0) until Math.min(y + 2, height)
            {
                for column in (x ? x - 1 : 0) until Math.min(x + 2, width)
                {
                    let other = (row * width + column) * 4
                    if pixels[other + 3]
                    {
                        count += 1
                        for channel in sum.count
                        {
                            sum[channel] += pixels[other + channel]
                        }
                    }
                }
            }

            for channel in sum.count
            {
                pixels[at + channel] = count ? cast(u8, sum[channel] / count) : 255_u8
            }
        }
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

impl Surface
{
    // Combines `clip` with an outline. `shared` says that a saved state still uses the mask of `clip`. Leaves it as it
    // is, and returns false, when the picture asks for more masks than it may have.
    mtd combine(clip: *Clip, outline: *const Outline, evenOdd: bool, mode: ClipMode, shared: bool)->bool
    {
        let needsMask = shared or clip.mask < 0
        if needsMask and .masks.count >= MaskLimit
        {
            return false
        }

        .spend(.pixels.count)
        .selection.resize(.pixels.count)
        .selecting = true
        .fill(outline, evenOdd, {}, .wholeClip())
        .selecting = false

        var chosen = #move .selection
        .selection = {}

        for y in .height
        {
            for x in .width
            {
                let at     = cast(u64, y) * cast(u64, .width) + cast(u64, x)
                let before = x >= clip.left and
                             x < clip.right and
                             y >= clip.top and
                             y < clip.bottom and
                             (clip.mask < 0 or .masks[cast(u64, clip.mask)][at] != 0)
                let inside = chosen[at] != 0
                var kept   = inside
                switch mode
                {
                case .And:         kept = before and inside
                case .Or:          kept = before or inside
                case .Xor:         kept = before != inside
                case .Diff:        kept = before and not inside
                case .Copy, .None: break
                }

                chosen[at] = kept ? 1 : 0
            }
        }

        let mask = clip.mask
        if mode != .And and mode != .Diff
        {
            deref clip = .wholeClip()
        }

        if needsMask
        {
            clip.mask = cast(s32, .masks.count)
            .masks.add(#move chosen)
        }
        else
        {
            clip.mask = mask
            .masks[cast(u64, mask)] = #move chosen
        }

        return true
    }

    // Forgets the masks after `last`, which no state uses any more.
    mtd releaseMasks(last: s32)
    {
        while cast(s32, .masks.count) - 1 > last
        {
            .masks.removeBack()
        }
    }
}

// Lays a color over an `AARRGGBB` pixel. `multiplied` says that the color already carries its alpha.
private func blend(previous, color, alpha, opacity: u32, multiplied: bool)->u32
{
    let cover = (alpha * opacity + 127) / 255
    if not cover
    {
        return previous
    }

    let below  = previous >> 24
    let rest   = (below * (255 - cover) + 127) / 255
    let total  = cover + rest
    var result = total
    for index in 3
    {
        let shift  = cast(u32, 16 - index * 8)
        let ink    = (color >> shift) & 255
        let weight = multiplied ? ink * opacity : ink * cover
        let mixed  = (weight + ((previous >> shift) & 255) * rest + total / 2) / total
        result = result << 8 | Math.min(mixed, 255)
    }

    return result
}

// Whether a pixel of a standard hatch belongs to a line.
private func hatchInk(hatch, x, y: s32)->bool
{
    let column = x % 8
    let line   = y % 8
    switch hatch
    {
    case 0:  return line == 4
    case 1:  return column == 4
    case 2:  return column == line
    case 3:  return column + line == 7
    case 4:  return line == 4 or column == 4
    case 5:  return column == line or column + line == 7
    default: return true
    }
}
