//! Format: Portable Network Graphics (PNG) encoder component.
//! Supported: Exact and quantized palettes of up to 256 colors with alpha.
//! Role: Chooses the colors of an indexed image and maps every pixel to one of them.

#global namespace Png
#global private

using Core.Math.Simd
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
        let slots = .slots.storage()
        let mask  = cast(u32, .slots.count - 1)
        var slot  = (color * #wrap 0x9E37_79B1_u32) >> .shift
        while slots[slot]
        {
            let index = slots[slot] - 1
            if .colors.storage()[index] == color
            {
                return index
            }

            slot = (slot + 1) & mask
        }

        if .colors.count == limit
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

    for ref index in result.indexes
    {
        deref index = moved[deref index]
    }
}

// Keeps every color of an RGBA image, or returns false when they exceed `limit`.
internal func buildExactPalette(result: *IndexedPixels, pixels: [..] const u32, limit: u32)->bool
{
    var table: ColorTable
    table.open(10)
    result.indexes.reserve(pixels.count)
    result.indexes.count = pixels.count
    let target   = result.indexes.storage()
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

// Distances are measured between premultiplied colors, so hidden colors weigh nothing.
// Green errors are the most visible ones.
const AxisScale: F32x4 = [0.75, 1, 0.6, 1]

#[Swag.Inline]
func toPoint(color: u32)->F32x4
{
    let alpha        = cast(f32, color >> 24) / 255
    let scale        = alpha / 255
    let point: F32x4 = [cast(f32, color & 255) * scale, cast(f32, (color >> 8) & 255) * scale, cast(f32, (color >> 16) & 255) * scale, alpha]
    return point * AxisScale
}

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

// Candidate colors stored by axis, four at a time.
struct PaletteSearch
{
    axes:   [4] Array!{F32x4}
    groups: u32
}

impl PaletteSearch
{
    mtd open(points: [..] const F32x4)
    {
        const Unreachable = 1e9_f32
        .groups = cast(u32, (points.count + 3) / 4)
        for ref axis, a in .axes
        {
            axis.clear()
            for group in .groups
            {
                var lanes: [4] f32
                for lane in 4_u32
                {
                    let index = group * 4 + lane
                    lanes[lane] = index < points.count ? points[index][a] : Unreachable
                }

                axis.add(Simd.load(lanes))
            }
        }
    }

    #[Swag.Inline]
    mtd const nearest(point: F32x4)->u32
    {
        const Step: F32x4 = [4, 4, 4, 4]
        let red            = Simd.splat(point[0])
        let green          = Simd.splat(point[1])
        let blue           = Simd.splat(point[2])
        let alpha          = Simd.splat(point[3])
        let reds           = .axes[0].storage()
        let greens         = .axes[1].storage()
        let blues          = .axes[2].storage()
        let alphas         = .axes[3].storage()
        var best           = Simd.splat(1e30_f32)
        var chosen:  F32x4
        var current: F32x4 = [0, 1, 2, 3]
        for group in .groups
        {
            let r        = reds[group] - red
            let g        = greens[group] - green
            let b        = blues[group] - blue
            let a        = alphas[group] - alpha
            let distance = r * r + g * g + b * b + a * a
            let closer   = distance < best
            best    = Simd.select(closer, distance, best)
            chosen  = Simd.select(closer, current, chosen)
            current += Step
        }

        var lane: u32
        for i in 1_u32 until 4 where best[i] < best[lane]
        {
            lane = i
        }

        return cast(u32, chosen[lane])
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

            let sample = ref samples.storage()[index]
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
        search.open(points.toSlice())
        sums.clear()
        sums.resize(points.count)
        for sample in samples
        {
            let sum = ref sums[search.nearest(sample.point)]
            sum.point  += sample.point * Simd.splat(sample.weight)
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
    search.open(points)
    var errors: [2] Array!{F32x4}
    for ref line in errors
    {
        line.resize(width + 2)
    }

    let height = pixels.count / width
    const Zero: F32x4 = [0, 0, 0, 0]
    for y in height
    {
        let source  = pixels.buffer + y * width
        let target  = result.indexes.storage() + y * width
        let current = errors[y & 1].storage() + 1
        let next    = errors[(y & 1) ^ 1].storage() + 1
        for x in width + 2
        {
            (next - 1)[x] = Zero
        }

        // Alternate directions so that errors do not drift to one side.
        let forward = not (y & 1)
        let ahead   = forward ? 1_s64 : -1_s64
        for step in width
        {
            let x     = forward ? step : width - 1 - step
            let wish  = Math.clamp(toPoint(source[x]) + current[x], Zero, AxisScale)
            let index = search.nearest(wish)
            let gap   = wish - points[index]
            target[x] = cast(u8, index)
            let place = current + x
            let below = next + x
            (place + ahead)[0] += gap * Simd.splat(0.4375_f32)
            (below - ahead)[0] += gap * Simd.splat(0.1875_f32)
            below[0] += gap * Simd.splat(0.3125_f32)
            (below + ahead)[0] += gap * Simd.splat(0.0625_f32)
        }
    }
}

// Approximates an RGBA image with at most `limit` colors.
internal func buildQuantizedPalette(result: *IndexedPixels, pixels: [..] const u32, width, limit: u32, dither: bool)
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
    result.indexes.count = pixels.count
    if dither
    {
        ditherPixels(result, pixels, width, points.toSlice())
    }
    else
    {
        var search: PaletteSearch
        search.open(points.toSlice())
        let target   = result.indexes.storage()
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
