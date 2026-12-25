//! Rebuilds OpenEXR luminance and chroma images, whose color differences usually have half the
//! resolution of the luminance in both directions.
//
#global namespace Exr

using Core, Core.Math

// Samples of the luminance, RY and BY channels, stored from the top row.
struct ChromaPlanes
{
    samples:         [3] Array!{f32}
    widths, heights: [3] u64
    weights:         [3] f32     // Contribution of each linear primary to luminance.
}

// Half of the symmetric filter that rebuilds the samples between two stored color differences.
private const ChromaTaps: [7] f32 = [0.002128, -0.007540, 0.019597, -0.043159, 0.087929, -0.186077, 0.627123]

// Derives the luminance weights of the RGB primaries from their chromaticities and white point,
// in the order of the file attribute. Returns the BT.709 weights when they are degenerate.
func computeLuminanceWeights(chromaticities: [8] f32)->[3] f32
{
    const Default: [3] f32 = [0.2126, 0.7152, 0.0722]
    let rx = cast(f64, chromaticities[0])
    let ry = cast(f64, chromaticities[1])
    let gx = cast(f64, chromaticities[2])
    let gy = cast(f64, chromaticities[3])
    let bx = cast(f64, chromaticities[4])
    let by = cast(f64, chromaticities[5])
    let wx = cast(f64, chromaticities[6])
    let wy = cast(f64, chromaticities[7])

    // Barycentric coordinates of the white point, scaled by each primary's height.
    let area  = (gx - rx) * (by - ry) - (bx - rx) * (gy - ry)
    let red   = ((gx - wx) * (by - wy) - (bx - wx) * (gy - wy)) * ry
    let green = ((bx - wx) * (ry - wy) - (rx - wx) * (by - wy)) * gy
    let blue  = ((rx - wx) * (gy - wy) - (gx - wx) * (ry - wy)) * by
    let sum   = red + green + blue
    if not Math.isFinite(sum) or
       Math.abs(area) < 1e-9 or
       Math.abs(sum) < 1e-9 or
       Math.abs(green) < 1e-9
    {
        return Default
    }

    return [cast(f32, red / sum), cast(f32, green / sum), cast(f32, blue / sum)]
}

impl ChromaPlanes
{
    mtd init(width, height: u64, sampling: u64)
    {
        for index in 3_u64
        {
            .widths[index]  = index ? width / sampling : width
            .heights[index] = index ? height / sampling : height
            .samples[index].resize(.widths[index] * .heights[index])
        }
    }

    mtd store(index: u64, source: [..] const u8, plane: ChunkPlane, firstX: u64)
    {
        for row in plane.rows
        {
            let input  = source.buffer + plane.offset + row * plane.stride
            let output = .samples[index].storage() + (plane.firstRow + row) * .widths[index] + firstX
            for x in plane.width
            {
                output[x] = readSample(input + x * plane.sampleBytes, plane.pixelType)
            }
        }
    }

    // Doubles the horizontal resolution of one row of color differences. Edges repeat.
    private mtd const widenRow(index, row: u64, output: [*] f32)
    {
        let width = .widths[index]
        let input = .samples[index].storage() + row * width
        for x in width
        {
            var between: f32
            for tap in 7_u64
            {
                let left  = x + tap >= 6 ? x + tap - 6 : 0
                let right = Math.min(x + 7 - tap, width - 1)
                between += (input[left] + input[right]) * ChromaTaps[tap]
            }

            output[x * 2]     = input[x]
            output[x * 2 + 1] = between
        }
    }

    // Produces one linear RGB row. `y` may lie one row outside the image, where edges repeat.
    private mtd const colorRow(y: s64, wide: [..] const f32, chroma, output: *Array!{f32})
    {
        let width     = .widths[0]
        let height    = cast(s64, .heights[0])
        let lumaRow   = y < 0 ? 0_s64 : (y >= height ? Math.max(height - 2, 0) : y)
        let luma      = .samples[0].storage() + cast(u64, lumaRow) * width
        let subsample = .heights[1] != .heights[0]
        let rows      = cast(s64, .heights[1])
        for index in 2_u64
        {
            let target = chroma.storage() + index * width
            if not subsample
            {
                Memory.copy(target, .samples[index + 1].storage() + cast(u64, lumaRow) * width, width * 4)
                continue
            }

            // Wide rows hold both color differences one after the other.
            let base = wide.buffer + index * width
            if (y & 1) == 0
            {
                Memory.copy(target, base + cast(u64, Math.clamp(y / 2, 0, rows - 1)) * 2 * width, width * 4)
                continue
            }

            let center = (y - 1) / 2
            Memory.clear(target, width * 4)
            for tap in 7_s64
            {
                let above  = base + cast(u64, Math.clamp(center - 6 + tap, 0, rows - 1)) * 2 * width
                let below  = base + cast(u64, Math.clamp(center + 7 - tap, 0, rows - 1)) * 2 * width
                let weight = Simd.splat(ChromaTaps[cast(u64, tap)])
                var x: u64
                while width - x >= 4
                {
                    Simd.store(target + x, Simd.load(target + x) + (Simd.load(above + x) + Simd.load(below + x)) * weight)
                    x += 4
                }

                while x < width
                {
                    target[x] += (above[x] + below[x]) * ChromaTaps[cast(u64, tap)]
                    x         += 1
                }
            }
        }

        let redRow  = chroma.storage()
        let blueRow = redRow + width
        let target  = output.storage()
        for x in width
        {
            let brightness = luma[x]
            var red        = brightness
            var green      = brightness
            var blue       = brightness
            if redRow[x] != 0 or blueRow[x] != 0
            {
                red   = (redRow[x] + 1) * brightness
                blue  = (blueRow[x] + 1) * brightness
                green = (brightness - red * .weights[0] - blue * .weights[2]) / .weights[1]
            }

            target[x * 3]     = red
            target[x * 3 + 1] = green
            target[x * 3 + 2] = blue
        }
    }

    #[Swag.Inline]
    private func saturation(pixel: [*] const f32)->f32
    {
        let largest  = Math.max(pixel[0], Math.max(pixel[1], pixel[2]))
        let smallest = Math.min(pixel[0], Math.min(pixel[1], pixel[2]))
        return largest > 0 ? 1 - smallest / largest : 0
    }

    // Filtering can push a pixel far beyond the saturation of its neighbors. Pulls such a pixel
    // back while keeping its luminance.
    private mtd const desaturate(pixel: [*] const f32, factor: f32)->[3] f32
    {
        let largest = Math.max(pixel[0], Math.max(pixel[1], pixel[2]))
        var result:        #returntype
        var before, after: f32
        for index in 3_u64
        {
            result[index] = Math.max(largest - (largest - pixel[index]) * factor, 0)
            before        += pixel[index] * .weights[index]
            after         += result[index] * .weights[index]
        }

        if after > 0
        {
            for index in 3_u64
            {
                result[index] *= before / after
            }
        }

        return result
    }

    private mtd const writeRow(output: [..] u8, format: PixelFormat, above, current, below: [*] const f32)
    {
        let width  = .widths[0]
        let step   = cast(u64, format.channels())
        let half   = format.bitDepth() == 16
        let target = output.buffer
        for x in width
        {
            let left           = (x ? x - 1 : 0) * 3
            let right          = Math.min(x + 1, width - 1) * 3
            var pixel: [3] f32 = [current[x * 3], current[x * 3 + 1], current[x * 3 + 2]]
            let own            = saturation(pixel.buffer)
            let around         = saturation(above + left) + saturation(above + right) + saturation(below + left) + saturation(below + right)
            let mean           = Math.min(1_f32, around * 0.25)
            if own > mean
            {
                let limit = Math.min(1_f32, 1 - (1 - mean) * 0.25)
                if own > limit
                {
                    pixel = .desaturate(pixel.buffer, limit / own)
                }
            }

            for index in 3_u64
            {
                if half
                {
                    cast([*] u16, target)[x * step + index] = floatToHalf(pixel[index])
                }
                else
                {
                    cast([*] f32, target)[x * step + index] = pixel[index]
                }
            }
        }
    }

    // Writes the colors of the image; alpha is already in place.
    mtd const reconstruct(image: *Image)
    {
        let planes = me
        let width  = .widths[0]
        let height = .heights[0]
        var wide: Array!{f32}
        if .heights[1] != height
        {
            wide.resize(.heights[1] * 2 * width)
            let targets = Swag.partsOf(wide.toSlice(), 2 * Math.max(width, 1))
            parallel for |planes, targets, width| row in targets.count()
            {
                let target = targets[row].buffer
                for index in 2_u64
                {
                    planes.widenRow(index + 1, row, target + index * width)
                }
            }
        }

        const BandRows = 32_u64
        let widened: *const Array!{f32} = ref wide
        let format = image.pixelFormat
        let stride = cast(u64, image.rowStride)
        let bands  = image.storedBands(BandRows)
        parallel for |planes, widened, bands, format, stride| band in bands.count()
        {
            // An image stores its rows from the bottom, so the first part has the last rows.
            let pixels  = bands[band]
            let samples = widened.toSlice()
            let width   = planes.widths[0]
            let end     = planes.heights[0] - band * BandRows
            let first   = end - pixels.count / stride
            var chroma: Array!{f32}
            var rows:   [3] Array!{f32}
            chroma.resize(width * 2)
            for index in 3_u64
            {
                rows[index].resize(width * 3)
                planes.colorRow(cast(s64, first + index) - 1, samples, ref chroma, ref rows[index])
            }

            for y in first until end
            {
                let offset = y - first
                if offset
                {
                    planes.colorRow(cast(s64, y) + 1, samples, ref chroma, ref rows[(offset + 2) % 3])
                }

                planes.writeRow(pixels[(end - 1 - y) * stride until (end - y) * stride], format, rows[offset % 3].storage(), rows[(offset + 1) % 3].storage(), rows[(offset + 2) % 3].storage())
            }
        }
    }
}
