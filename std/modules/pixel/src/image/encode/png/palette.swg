//! Format: Portable Network Graphics (PNG) encoder component.
//! Supported: Exact and quantized palettes of up to 256 colors with alpha.
//! Role: Chooses the colors of an indexed image and maps every pixel to one of them.

#global #[Swag.StrictSafety]
#global namespace Png
#global private

using Core.Math.Simd, Core, Core.Math
using Swag, Core

// Selects how the encoder uses a palette.
public enum PaletteMode
{
    None          // Write the samples of the image.
    Exact         // Write a palette when the image has few enough colors to keep all of them.
    Quantized     // Always write a palette, approximating the image when it has too many colors.
}

internal const MaximumPaletteColors = 256_u32

// Colors of an indexed image. Translucent colors come first, which shortens the transparency table.
internal struct IndexedPixels
{
    indexes:      Array!{u8}      // One index per pixel, in the row order of the image.
    colors:       Array!{u32}     // RGBA in memory order.
    translucents: u32
}

const NoColor = Swag.U32.Max

// Maps packed colors to consecutive numbers.
struct ColorTable
{
    slots:  Array!{u32}     // One-based position in the color list, or zero.
    colors: Array!{u32}
    shift:  u32
}

impl ColorTable
{
    // The table must stay at most half full.
    mtd open(bits: u32)
    {
        .slots.resize(1_u64 << bits)
        .shift = 32 - bits
    }

    // Returns the position of a color, or `NoColor` when adding it would exceed `limit`.
    #[Swag.Inline]
    mtd place(color, limit: u32)->u32
    {
        let slots  = .slots.toSlice()
        let colors = .colors.toSlice()
        let mask   = cast(u32, .slots.count - 1)
        var slot   = (color * #wrap 0x9E37_79B1_u32) >> .shift
        while slots[slot]
        {
            let index = slots[slot] - 1
            if colors[index] == color
            {
                return index
            }

            slot = (slot + 1) & mask
        }

        if colors.count == limit
        {
            return NoColor
        }

        .colors.add(color)
        slots[slot] = cast(u32, .colors.count)
        return cast(u32, .colors.count - 1)
    }
}

#[Swag.Inline]
func isOpaque(color: u32)->bool => color >> 24 == 255

// Moves the translucent colors to the front, keeping their order of appearance.
func orderColors(result: *IndexedPixels, colors: [..] const u32)
{
    var moved: [MaximumPaletteColors] u8
    for opaque in [false, true]
    {
        for color, index in colors where isOpaque(color) == opaque
        {
            moved[index] = cast(u8, result.colors.count)
            result.colors.add(color)
        }

        if not opaque
        {
            result.translucents = cast(u32, result.colors.count)
        }
    }

    let indexes = result.indexes.toSlice()
    for i in indexes.count
    {
        indexes[i] = moved[indexes[i]]
    }
}

// Keeps every color of an RGBA image, or returns false when they exceed `limit`.
internal func buildExactPalette(result: *IndexedPixels, pixels: [..] const u32, limit: u32)->bool
    where ends result.colors
    where ends result.indexes
{
    var table: ColorTable
    table.open(10)
    result.indexes.reserve(pixels.count)
    result.indexes.resizeUninitialized(pixels.count)
    let target   = result.indexes.toSlice()
    var previous = ~pixels[0]
    var index: u32
    for color, i in pixels
    {
        if color != previous
        {
            index    = table.place(color, limit)
            previous = color
            if index == NoColor
            {
                return false
            }
        }

        target[i] = cast(u8, index)
    }

    orderColors(result, table.colors.toSlice())
    return true
}

// Rounding decides between colors at the same distance and spreads with the dithering errors.
// 'Math.mulAdd' keeps both roundings, so the indexes do not depend on the contractions that the
// compiler finds in the loops that choose them.

// Distances are measured between premultiplied colors, so hidden colors weigh nothing.
// Green errors are the most visible ones.
const AxisScale: F32x4 = [0.75, 1, 0.6, 1]

const LaneNumbers: U32x8 = [0, 1, 2, 3, 4, 5, 6, 7]

#[Swag.Inline]
func premultiplied(color: u32)->F32x4
{
    let alpha = cast(f32, color >> 24) / 255
    let scale = alpha / 255
    return [cast(f32, color & 255) * scale, cast(f32, (color >> 8) & 255) * scale, cast(f32, (color >> 16) & 255) * scale, alpha]
}

#[Swag.Inline]
func toPoint(color: u32)->F32x4 => premultiplied(color) * AxisScale

func toColor(point: F32x4)->u32
{
    let straight = point / AxisScale
    let alpha    = Math.clamp(straight[3], 0_f32, 1_f32)
    if alpha * 255 < 0.5
    {
        return 0
    }

    var result = cast(u32, alpha * 255 + 0.5) << 24
    for c in 3_u32
    {
        result |= cast(u32, Math.clamp(straight[c] / alpha, 0_f32, 1_f32) * 255 + 0.5) << (8 * c)
    }

    return result
}

struct ColorSample
{
    point:  F32x4     // Mean of the pixels it stands for.
    weight: f32
}

struct ColorBox
{
    start, end: u32
    axis:       u32     // Axis with the widest distribution.
    middle:     f32     // Mean along that axis.
    spread:     f32     // Weighted squared error along that axis.
}

// Eight candidate colors stored by axis, with the color each lane stands for.
struct CandidateGroup
{
    axes:    [4] F32x8
    indexes: U32x8
}

// Finds the palette color nearest to a point.
//
// The color space is cut into cells. The first search in a cell lists the colors that are the
// nearest one of some point of that cell, and later searches only visit this short list.
internal struct PaletteSearch
{
    cells:  Array!{u32}     // First group and group count of a visited cell, or zero.
    groups: Array!{CandidateGroup}     // All colors, then the list of every visited cell.
    all:    u32             // Groups holding all colors.
}

internal impl PaletteSearch
{
    const ColorSteps       = 32_u32
    const AlphaSteps       = 4_u32
    const CellCount        = ColorSteps * ColorSteps * ColorSteps * AlphaSteps
    const CountBits        = 6_u32
    const MaxGroups        = 65_536_u64
    const MinSearches      = 16_384_u64
    const Unreachable      = 1e9_f32
    const CellSize:  F32x4 = [0.75 / 32, 1.0 / 32, 0.6 / 32, 1.0 / 4]
    const CellScale: F32x4 = [32 / 0.75, 32, 32 / 0.6, 4]

    // Prepares the colors for about `searches` calls of `nearest`.
    mtd open(points: [..] const F32x4, searches: u64)
        where ends .cells
        where ends .groups
    {
        .groups.clear()
        var group = emptyGroup()
        var used: u32

        // Equally distant colors resolve to the first one in this order.
        for first in 4_u32
        {
            var index = first
            while index < points.count
            {
                .push(ref group, ref used, points[index], index)
                index += 4
            }
        }

        .flush(ref group, ref used)
        .all = cast(u32, .groups.count)

        // Neither a short list nor a few searches pay for the cells.
        .cells.clear()
        if .all > 2 and searches >= MinSearches
        {
            .cells.resize(CellCount)
        }
    }

    func emptyGroup()->CandidateGroup
    {
        var result: #returntype
        for ref axis in result.axes
        {
            deref axis = Simd.splatWide(Unreachable)
        }

        return result
    }

    #[Swag.Inline]
    mtd push(group: *CandidateGroup, used: *u32, point: F32x4, index: u32)
        where ends .groups
    {
        let lane = deref used
        for axis in 4
        {
            group.axes[axis][lane] = point[axis]
        }

        group.indexes[lane] = index
        deref used += 1
        if deref used == 8
        {
            .flush(group, used)
        }
    }

    mtd flush(group: *CandidateGroup, used: *u32)
        where ends .groups
    {
        if deref used
        {
            .groups.add(deref group)
            deref group = emptyGroup()
            deref used  = 0
        }
    }

    // Lists the colors that can be the nearest one inside a cell.
    mtd fillCell(cell: u32)->u32
        where ends .groups
    {
        // The margin covers the rounding of the cell position and of the distances.
        const Margin = 1e-4_f32
        let coordinates: [4] u32 = [cell % ColorSteps,
                                    cell / ColorSteps % ColorSteps,
                                    cell / (ColorSteps * ColorSteps) % ColorSteps,
                                    cell / (ColorSteps * ColorSteps * ColorSteps)]
        var closest: [MaximumPaletteColors / 8] F32x8
        var reach = Simd.splatWide(1e30_f32)
        for i in .all
        {
            let group = ref .groups[i]
            var low, high: F32x8
            for axis in 4
            {
                let start  = cast(f32, coordinates[axis]) * CellSize[axis] - Margin
                let end    = start + CellSize[axis] + 2 * Margin
                let before = Simd.splatWide(start) - group.axes[axis]
                let after  = group.axes[axis] - Simd.splatWide(end)
                let gap    = Math.max(Math.max(before, after), Simd.splatWide(0_f32))
                let far    = Math.max(Math.abs(before), Math.abs(after))
                low  += gap * gap
                high += far * far
            }

            closest[i] = low
            reach      = Math.min(reach, high)
        }

        let limit = Simd.splatWide(Simd.minimum(reach) + Margin)
        let first = cast(u32, .groups.count)
        var group = emptyGroup()
        var used: u32
        for i in .all
        {
            var mask = Simd.bitmask(closest[i] <= limit)
            while mask
            {
                let lane         = Math.trailingZeros(mask)
                let source       = ref .groups[i]
                let point: F32x4 = [source.axes[0][lane], source.axes[1][lane], source.axes[2][lane], source.axes[3][lane]]
                let index        = source.indexes[lane]
                .push(ref group, ref used, point, index)
                mask &= mask - 1
            }
        }

        .flush(ref group, ref used)
        return (first << CountBits) | (cast(u32, .groups.count) - first)
    }

    #[Swag.Inline]
    mtd nearest(point: F32x4)->u32
        where ends .groups
    {
        var span = .all
        if .cells.count
        {
            let place = Simd.truncateToS32(point * CellScale)
            let red   = Math.min(cast(u32, place[0]), ColorSteps - 1)
            let green = Math.min(cast(u32, place[1]), ColorSteps - 1)
            let blue  = Math.min(cast(u32, place[2]), ColorSteps - 1)
            let alpha = Math.min(cast(u32, place[3]), AlphaSteps - 1)
            let cell  = red + ColorSteps * (green + ColorSteps * (blue + ColorSteps * alpha))
            let known = .cells[cell]
            if known
            {
                span = known
            }
            else if .groups.count < MaxGroups
            {
                span         = .fillCell(cell)
                .cells[cell] = span
            }
        }

        let red    = Simd.splatWide(point[0])
        let green  = Simd.splatWide(point[1])
        let blue   = Simd.splatWide(point[2])
        let alpha  = Simd.splatWide(point[3])
        let first  = span >> CountBits
        let groups = .groups.toSlice()[first until first + (span & ((1 << CountBits) - 1))]
        var best   = Simd.splatWide(1e30_f32)
        var chosen: U32x8
        for ref group, i in groups
        {
            let r        = group.axes[0] - red
            let g        = group.axes[1] - green
            let b        = group.axes[2] - blue
            let a        = group.axes[3] - alpha
            let distance = r * r + g * g + b * b + a * a
            let closer   = distance < best
            best   = Simd.select(closer, distance, best)
            chosen = Simd.select(closer, Simd.splatWide(cast(u32, i)), chosen)
        }

        // Ties go to the first color of the list.
        let ties = best == Simd.splatWide(Simd.minimum(best))
        let slot = Simd.select(ties, chosen * 8 + LaneNumbers, Simd.splatWide(Swag.U32.Max))
        let at   = Simd.minimum(slot)
        return groups[at / 8].indexes[at & 7]
    }
}

// Merges the pixels into a bounded number of samples, dropping low bits only when needed.
func collectSamples(pixels: [..] const u32)->Array!{ColorSample}
{
    const Masks: [4] u32 = [0xFFFF_FFFF, 0xFEFE_FEFE, 0xFCFC_FCFC, 0xF8F8_F8F8]
    const Limit = 32768_u32
    var samples: Array!{ColorSample}
    for mask in Masks
    {
        let final = mask == Masks[3]
        var table: ColorTable
        table.open(final ? 21 : 16)
        samples.clear()
        var complete = true
        for color in pixels
        {
            // Hidden colors are equivalent.
            let index = table.place(color >> 24 ? color & mask : 0, final ? 1 << 20 : Limit)
            if index == NoColor
            {
                complete = false
                break
            }

            if index == samples.count
            {
                samples.add({})
            }

            let sample = ref samples[index]
            sample.point  += toPoint(color)
            sample.weight += 1
        }

        if complete
        {
            break
        }
    }

    for ref sample in samples
    {
        sample.point /= Simd.splat(sample.weight)
    }

    return #move samples
}

func measureBox(samples: [..] const ColorSample, start, end: u32)->ColorBox
{
    var weight: f32
    var sum:    F32x4
    for i in start until end
    {
        sum    += samples[i].point * Simd.splat(samples[i].weight)
        weight += samples[i].weight
    }

    let mean = sum / Simd.splat(weight)
    var spread: F32x4
    for i in start until end
    {
        let gap = samples[i].point - mean
        spread += gap * gap * Simd.splat(samples[i].weight)
    }

    var result = ColorBox{start: start, end: end}
    for a in 1_u32 until 4 where spread[a] > spread[result.axis]
    {
        result.axis = a
    }

    result.middle = mean[result.axis]
    result.spread = end - start > 1 ? spread[result.axis] : 0
    return result
}

// Splits the samples where it removes the most error, then settles the means.
func choosePoints(samples: [..] ColorSample, limit: u32)->Array!{F32x4}
{
    var boxes: Array!{ColorBox}
    boxes.add(measureBox(samples, 0, cast(u32, samples.count)))
    while boxes.count < limit
    {
        var widest: u32
        for box, i in boxes where box.spread > boxes[widest].spread
        {
            widest = cast(u32, i)
        }

        let box = boxes[widest]
        if box.spread <= 0
        {
            break
        }

        var low  = box.start
        var high = box.end
        while low < high
        {
            if samples[low].point[box.axis] <= box.middle
            {
                low += 1
            }
            else
            {
                high -= 1
                swap(ref samples[low], ref samples[high])
            }
        }

        // Rounding can leave one side empty when the samples nearly coincide.
        if low == box.start or low == box.end
        {
            boxes[widest].spread = 0
            continue
        }

        boxes[widest] = measureBox(samples, box.start, low)
        boxes.add(measureBox(samples, low, box.end))
    }

    var points: Array!{F32x4}
    var sums:   Array!{ColorSample}
    for box in boxes
    {
        var sum: ColorSample
        for i in box.start until box.end
        {
            sum.point  += samples[i].point * Simd.splat(samples[i].weight)
            sum.weight += samples[i].weight
        }

        points.add(sum.point / Simd.splat(sum.weight))
    }

    const Rounds = 6
    var search: PaletteSearch
    for Rounds
    {
        search.open(points.toSlice(), samples.count)
        sums.clear()
        sums.resize(points.count)
        for sample in samples
        {
            let sum = ref sums[search.nearest(sample.point)]
            sum.point  = Math.mulAdd(sample.point, Simd.splat(sample.weight), sum.point)
            sum.weight += sample.weight
        }

        for sum, i in sums where sum.weight > 0
        {
            points[i] = sum.point / Simd.splat(sum.weight)
        }
    }

    return #move points
}

// Spreads the error of each pixel over its unvisited neighbors.
func ditherPixels(result: *IndexedPixels, pixels: [..] const u32, width: u32, points: [..] const F32x4)
{
    var search: PaletteSearch
    search.open(points, pixels.count)
    var errors: [2] Array!{F32x4}
    for ref line in errors
    {
        line.resize(width + 2)
    }

    let height = pixels.count / width
    const Zero: F32x4 = [0, 0, 0, 0]
    for y in height
    {
        let source = pixels[y * width until (y + 1) * width]
        let target = result.indexes.toSlice()[y * width until (y + 1) * width]

        // The error of the pixel 'x' is at 'x + 1', since one entry comes before the first pixel.
        let current = errors[y & 1].toSlice()
        let next    = errors[(y & 1) ^ 1].toSlice()
        for x in width + 2
        {
            next[x] = Zero
        }

        // Alternate directions so that errors do not drift to one side.
        let forward = not (y & 1)
        for step in width
        {
            let x     = forward ? step : width - 1 - step
            let wish  = Math.clamp(Math.mulAdd(premultiplied(source[x]), AxisScale, current[x + 1]), Zero, AxisScale)
            let index = search.nearest(wish)
            let gap   = wish - points[index]
            target[x] = cast(u8, index)
            let front   = forward ? x + 2 : x
            let back    = forward ? x : x + 2
            var ahead0  = current[front]
            var behind1 = next[back]
            var under1  = next[x + 1]
            var ahead1  = next[front]
            ahead0         += gap * Simd.splat(0.4375_f32)
            behind1        += gap * Simd.splat(0.1875_f32)
            under1         += gap * Simd.splat(0.3125_f32)
            ahead1         += gap * Simd.splat(0.0625_f32)
            current[front] = ahead0
            next[back]     = behind1
            next[x + 1]    = under1
            next[front]    = ahead1
        }
    }
}

// Approximates an RGBA image with at most `limit` colors.
internal func buildQuantizedPalette(result: *IndexedPixels, pixels: [..] const u32, width, limit: u32, dither: bool)
    where ends result.colors
    where ends result.indexes
{
    var samples = collectSamples(pixels)
    var points  = choosePoints(samples.toSlice(), limit)
    var colors: Array!{u32}
    for ref point in points
    {
        // Search among the colors that the file can store.
        let color = toColor(deref point)
        colors.add(color)
        deref point = toPoint(color)
    }

    result.indexes.reserve(pixels.count)
    result.indexes.resizeUninitialized(pixels.count)
    if dither
    {
        ditherPixels(result, pixels, width, points.toSlice())
    }
    else
    {
        var search: PaletteSearch
        search.open(points.toSlice(), pixels.count)
        let target   = result.indexes.toSlice()
        var previous = ~pixels[0]
        var index: u32
        for color, i in pixels
        {
            if color != previous
            {
                previous = color
                index    = search.nearest(toPoint(color))
            }

            target[i] = cast(u8, index)
        }
    }

    orderColors(result, colors.toSlice())
}
