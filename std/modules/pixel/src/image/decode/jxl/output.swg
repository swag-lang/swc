//! Format: JPEG XL decoded pictures.
//! Role: Converts reconstructed planes to display colors and stores them in an image.

#global namespace Jxl
#global private
#global #[Swag.Safety(.NaN, false)]

using Core.Math.Simd, Core.Math
using Swag, Core, Core.Errors

// Describes the conversion from the internal color representation.
internal struct OutputCoding
{
    matrix:   [9] f32
    bias:     [3] f32
    roots:    [3] f32
    gamma = 0_f32     // Encoding exponent. Zero selects the sRGB curve.
    source:   SourceEncoding
    converts: bool     // The coded samples need more than their own curve to be displayed.
}

internal func prepareOutput(image: *const ImageHeader)->OutputCoding fail
{
    var result: OutputCoding
    let scale = 255 / image.intensity
    for value, i in image.inverse
    {
        result.matrix[i] = value * scale
    }

    result.bias = image.bias
    for value, i in image.bias
    {
        let root = Math.pow(Math.abs(value), 1_f32 / 3)
        result.roots[i] = value < 0 ? -root : root
    }

    if image.color.transfer == .Gamma
    {
        result.gamma = cast(f32, image.color.gamma) / 10_000_000
    }

    if image.color.needsConversion()
    {
        var fromSrgb: Math.Matrix3x3
        fromSrgb.setIdentity()
        result.converts = true
        result.source   = try prepareEncoding(image, ref fromSrgb)

        // Frames are blended in the coded color space.
        var matrix: [9] f32
        for row in 3
        {
            for column in 3
            {
                for i in 3
                {
                    matrix[row * 3 + column] += fromSrgb.m[i][row] * result.matrix[i * 3 + column]
                }
            }
        }

        result.matrix = matrix
    }

    return result
}

// Encodes linear light with the sRGB curve. The rational approximation is accurate to 1e-7.
#[Swag.Inline]
func encodeDisplay(value: F32x4)->F32x4
{
    let size = Math.abs(value)
    let root = Math.sqrt(size)
    let top  = (((root * Simd.splat(7.352629620e-01_f32) + Simd.splat(1.474205315_f32)) * root + Simd.splat(3.903842876e-01_f32)) * root +
                Simd.splat(5.287254571e-03_f32)) * root + Simd.splat(-5.135152395e-04_f32)
    let low = (((root * Simd.splat(2.424867759e-02_f32) + Simd.splat(9.258482155e-01_f32)) * root + Simd.splat(1.340816930_f32)) * root +
               Simd.splat(3.036675394e-01_f32)) * root + Simd.splat(1.004519624e-02_f32)
    let curve = Simd.select(size > Simd.splat(0.0031308_f32), top / low, size * Simd.splat(12.92_f32))
    return Simd.select(value < Simd.splat(0_f32), Simd.splat(0_f32) - curve, curve)
}

#[Swag.Inline]
func encodeSamples(value: F32x4, gamma: f32)->F32x4
{
    if not gamma
    {
        return encodeDisplay(value)
    }

    if gamma == 1
    {
        return value
    }

    var result = value
    for i in 4_u32
    {
        result[i] = value[i] > 0 ? Math.pow(value[i], gamma) : 0
    }

    return result
}

struct ColorWork
{
    canvas:  *Canvas
    coding:  *const OutputCoding
    color:   FrameColor
    encodes: bool
}

// Encodes one row of linear samples with a curve of the source.
func encodeRow(source: *const SourceEncoding, rows: [3] [*] f32, width: u32)
{
    for x in width
    {
        let color = source.encode({rows[0][x], rows[1][x], rows[2][x]})
        rows[0][x] = color.x
        rows[1][x] = color.y
        rows[2][x] = color.z
    }
}

func convertStrip(work: *ColorWork, lane, lanes: u32) fail
{
    let colors = ref work.canvas.colors
    let coding = work.coding
    let height = cast(u64, (deref colors)[0].height)
    let width  = (deref colors)[0].width
    let gamma  = coding.gamma

    // The sRGB and power curves are applied with the conversion.
    let curved = work.color != .Ycbcr and
                 work.encodes and
                 coding.converts and
                 coding.source.transfer != .Srgb and
                 coding.source.transfer != .Gamma
    let encodes = work.encodes and not curved
    var matrix: [9] F32x4
    for value, i in coding.matrix
    {
        matrix[i] = Simd.splat(value)
    }

    var roots, bias: [3] F32x4
    for i in 3
    {
        roots[i] = Simd.splat(coding.roots[i])
        bias[i]  = Simd.splat(coding.bias[i])
    }

    for y in cast(u32, height * lane / lanes) until cast(u32, height * (lane + 1) / lanes)
    {
        let first  = (deref colors)[0].row(y)
        let second = (deref colors)[1].row(y)
        let third  = (deref colors)[2].row(y)
        var x: u32
        while x < width
        {
            let a = Simd.load(first + x)
            let b = Simd.load(second + x)
            let c = Simd.load(third + x)
            var red, green, blue: F32x4
            if work.color == .Ycbcr
            {
                let luma = b + Simd.splat(128.0_f32 / 255)
                red   = luma + c * Simd.splat(1.402_f32)
                green = luma - a * Simd.splat(0.114_f32 * 1.772 / 0.587) - c * Simd.splat(0.299_f32 * 1.402 / 0.587)
                blue  = luma + a * Simd.splat(1.772_f32)
            }
            else
            {
                let long   = b + a - roots[0]
                let medium = b - a - roots[1]
                let short  = c - roots[2]
                let l      = long * long * long + bias[0]
                let m      = medium * medium * medium + bias[1]
                let s      = short * short * short + bias[2]
                red   = matrix[0] * l + matrix[1] * m + matrix[2] * s
                green = matrix[3] * l + matrix[4] * m + matrix[5] * s
                blue  = matrix[6] * l + matrix[7] * m + matrix[8] * s
                if encodes
                {
                    red   = encodeSamples(red, gamma)
                    green = encodeSamples(green, gamma)
                    blue  = encodeSamples(blue, gamma)
                }
            }

            Simd.store(first + x, red)
            Simd.store(second + x, green)
            Simd.store(third + x, blue)
            x += 4
        }

        if curved
        {
            encodeRow(ref coding.source, [first, second, third], width)
        }
    }
}

// Reverses the frame color transform. Internal colors become linear light unless `encodes` is set.
internal func convertColors(canvas: *Canvas, coding: *const OutputCoding, color: FrameColor, encodes: bool) fail
{
    if color == .Direct
    {
        return
    }

    var work = ColorWork{canvas, coding, color, encodes}
    let area = cast(u64, canvas.colors[0].width) * canvas.colors[0].height
    try runLanes(ref work, groupLanes(area, canvas.colors[0].height), ref convertStrip)
}

struct FinishWork
{
    canvas: *Canvas
    extras: [..] const ExtraChannel
    coding: *const OutputCoding
    linear: bool     // The samples hold linear light.
    black:  u32      // Index of the black extra channel, or the count of extra channels.
}

func finishStrip(work: *FinishWork, lane, lanes: u32) fail
{
    let colors = ref work.canvas.colors
    let height = cast(u64, (deref colors)[0].height)
    let width  = (deref colors)[0].width
    let coding = work.coding
    let curves = coding.converts ? not coding.source.isHighRange() : work.linear
    for y in cast(u32, height * lane / lanes) until cast(u32, height * (lane + 1) / lanes)
    {
        let rows: [3] [*] f32 = [(deref colors)[0].row(y), (deref colors)[1].row(y), (deref colors)[2].row(y)]
        for line, c in rows
        {
            for extra, index in work.extras where extra.kind == .Spot
            {
                let source = work.canvas.extras[index].row(y)
                for x in width
                {
                    let share = extra.spot[3] * source[x]
                    line[x] = share * extra.spot[c] + (1 - share) * line[x]
                }
            }

            if work.black < work.extras.count
            {
                // Zero is full ink in every channel.
                let ink = work.canvas.extras[work.black].row(y)
                for x in width
                {
                    line[x] *= ink[x]
                }
            }
        }

        if coding.converts
        {
            coding.source.displayRow(rows, width, work.linear)
        }

        for line in rows where curves
        {
            var x: u32
            while x < width
            {
                Simd.store(line + x, encodeSamples(Simd.load(line + x), coding.gamma))
                x += 4
            }
        }
    }
}

// Mixes the spot colors and the black channel, then converts the samples to the displayed encoding.
internal func finishColors(canvas: *Canvas, image: *const ImageHeader, coding: *const OutputCoding, linear: bool) fail
{
    let extras = image.extras.toSlice()
    var needed = linear or coding.converts
    var black  = cast(u32, extras.count)
    for extra, index in extras
    {
        // The internal colors of lossy pictures already include their black channel.
        if extra.kind == .Black and not image.xyb and black == extras.count
        {
            black  = cast(u32, index)
            needed = true
        }

        needed = needed or extra.kind == .Spot
    }

    if needed
    {
        var work = FinishWork{canvas, extras, coding, linear, black}
        let area = cast(u64, canvas.colors[0].width) * canvas.colors[0].height
        try runLanes(ref work, groupLanes(area, canvas.colors[0].height), ref finishStrip)
    }
}

struct StoreWork
{
    image:   *Image
    canvas:  maybe *const Canvas
    modular: maybe *const ModularImage
    header:  *const ImageHeader
    alpha:   u32     // Index of the alpha extra channel.
}

func storeIntegers!{T}(work: *StoreWork, start, end: u32)
{
    const Full = (1_u32 << (8 * #sizeof(T))) - 1
    let image    = work.image
    let modular  = unwrap work.modular
    let channels = cast(u32, image.pixelFormat.channels())
    let colors   = work.header.color.rgb ? 3_u32 : 1_u32
    for c in channels
    {
        let isAlpha = c == colors
        let plane   = ref modular.planes[isAlpha ? colors + work.alpha : c]
        let depth   = isAlpha ? work.header.extras[work.alpha].depth.bits : work.header.depth.bits
        let maximum = cast(s32, (1_u32 << depth) - 1)
        for y in start until end
        {
            let source = plane.samples.storage() + cast(u64, y) * plane.width
            let target = cast([*] T, image.pixels.storage() + cast(u64, cast(u32, image.height) - 1 - y) * cast(u64, image.rowStride)) + c
            if maximum == Full
            {
                for x in plane.width
                {
                    target[x * channels] = cast(T, Math.clamp(source[x], 0_s32, maximum))
                }
            }
            else
            {
                for x in plane.width
                {
                    let sample = cast(u32, Math.clamp(source[x], 0_s32, maximum))
                    target[x * channels] = cast(T, (sample * Full + (cast(u32, maximum) >> 1)) / cast(u32, maximum))
                }
            }
        }
    }
}

// Rounds eight samples to bytes held in words.
#[Swag.Inline]
func loadDisplayWords(source: [*] const f32)->S16x8
{
    let sample = Math.min(Math.max(loadWide(source), splatWide(0_f32)), splatWide(1_f32))
    return packSigned(truncateToS32(sample * 255_f32 + 0.5_f32))
}

// Stores whole groups of sixteen RGB pixels and returns their count.
func storeRgbRow(target: [*] u8, red, green, blue: [*] const f32, width: u32)->u32
{
    let count = width & ~15_u32
    var x: u32
    while x < count
    {
        PackedPixel.storeTriplets16(Swag.makeSlice(target + x * 3, 48),
                                    packUnsigned(loadDisplayWords(red + x), loadDisplayWords(red + x + 8)),
                                    packUnsigned(loadDisplayWords(green + x), loadDisplayWords(green + x + 8)),
                                    packUnsigned(loadDisplayWords(blue + x), loadDisplayWords(blue + x + 8)))
        x += 16
    }

    return count
}

func storeFloats!{T}(work: *StoreWork, start, end: u32)
{
    let image    = work.image
    let canvas   = unwrap work.canvas
    let channels = cast(u32, image.pixelFormat.channels())
    let colors   = work.header.color.rgb ? 3_u32 : 1_u32
    let half     = image.pixelFormat.isFloat()
    for y in start until end
    {
        var stored: u32
        #static if #typeof(T) == u8
        {
            if image.pixelFormat == .RGB8
            {
                let output = image.pixels.storage() + cast(u64, cast(u32, image.height) - 1 - y) * cast(u64, image.rowStride)
                stored = storeRgbRow(output,
                                     canvas.colors[0].row(y),
                                     canvas.colors[1].row(y),
                                     canvas.colors[2].row(y),
                                     canvas.colors[0].width)
            }
        }

        for c in channels
        {
            let plane  = c == colors ? ref canvas.extras[work.alpha] : ref canvas.colors[c]
            let source = plane.row(y)
            let target = cast([*] T, image.pixels.storage() + cast(u64, cast(u32, image.height) - 1 - y) * cast(u64, image.rowStride)) + c
            #static if #typeof(T) == f32
            {
                for x in plane.width
                {
                    target[x * channels] = source[x]
                }
            }
            else
            {
                if half
                {
                    for x in plane.width
                    {
                        target[x * channels] = cast #wrap(T, floatToHalf(source[x]))
                    }

                    continue
                }

                const Full = cast(f32, (1_u32 << (8 * #sizeof(T))) - 1)
                var x = stored
                while x < plane.width
                {
                    let sample = Math.min(Math.max(Simd.load(source + x), Simd.splat(0_f32)), Simd.splat(1_f32))
                    let value  = Simd.truncateToS32(sample * Simd.splat(Full) + Simd.splat(0.5_f32))
                    let count  = Math.min(plane.width - x, 4)
                    for i in count
                    {
                        target[(x + i) * channels] = cast(T, value[i])
                    }

                    x += 4
                }
            }
        }
    }
}

func storeStrip(work: *StoreWork, lane, lanes: u32) fail
{
    let height = cast(u64, cast(u32, work.image.height))
    let start  = cast(u32, height * lane / lanes)
    let end    = cast(u32, height * (lane + 1) / lanes)
    let bytes  = work.image.pixelFormat.bitDepth() / 8
    if work.modular
    {
        if bytes == 1
        {
            storeIntegers!{u8}(work, start, end)
        }
        else
        {
            storeIntegers!{u16}(work, start, end)
        }
    }
    else if bytes == 1
    {
        storeFloats!{u8}(work, start, end)
    }
    else if bytes == 2
    {
        storeFloats!{u16}(work, start, end)
    }
    else
    {
        storeFloats!{f32}(work, start, end)
    }
}

// Writes the picture of a finished frame, from its integer planes when no stage changed them.
internal func storeImage(image: *Image, frame: *const FrameWork, direct: bool, alpha: u32) fail
{
    let width  = cast(u32, image.width)
    let height = cast(u32, image.height)
    if not direct and (frame.canvas.colors[0].width != width or frame.canvas.colors[0].height != height)
    {
        fail InvalidFormatError{"JPEG XL visible frame does not cover the image"}
    }

    var work = StoreWork{image: image, header: frame.image, alpha: alpha}
    if direct
    {
        work.modular = ref frame.modular
    }
    else
    {
        work.canvas = ref frame.canvas
    }

    try runLanes(ref work, groupLanes(cast(u64, width) * height, height), ref storeStrip)
}
