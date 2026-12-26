//! Format: JPEG XL decoded pictures.
//! Role: Converts reconstructed planes to display colors and stores them in an image.

#global #[Swag.StrictSafety]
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
    #[Swag.View]
    coding:  *const OutputCoding
    color:   FrameColor
    encodes: bool
}

// Encodes one row of linear samples with a curve of the source.
func encodeRow(source: *const SourceEncoding, rows: [3] [..] f32, width: u32)
{
    for x in width
    {
        let color = source.encode({rows[0][x], rows[1][x], rows[2][x]})
        rows[0][x] = color.x
        rows[1][x] = color.y
        rows[2][x] = color.z
    }
}

impl ColorWork
{
    internal mtd const runLane(colors: *const ColorRows)
    {
        let coding = .coding
        let width  = colors.width
        let gamma  = coding.gamma

        // The sRGB and power curves are applied with the conversion.
        let curved = .color != .Ycbcr and
                     .encodes and
                     coding.converts and
                     coding.source.transfer != .Srgb and
                     coding.source.transfer != .Gamma
        let encodes = .encodes and not curved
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

        for y in colors.start until colors.end
        {
            let first  = colors.row(0, y)
            let second = colors.row(1, y)
            let third  = colors.row(2, y)
            var x: u32
            while x < width
            {
                let a = Slice.loadAt!{F32x4}(first, x)
                let b = Slice.loadAt!{F32x4}(second, x)
                let c = Slice.loadAt!{F32x4}(third, x)
                var red, green, blue: F32x4
                if .color == .Ycbcr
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

                Slice.storeAt(first, x, red)
                Slice.storeAt(second, x, green)
                Slice.storeAt(third, x, blue)
                x += 4
            }

            if curved
            {
                encodeRow(ref coding.source, [first, second, third], width)
            }
        }
    }
}

// Reverses the frame color transform. Internal colors become linear light unless `encodes` is set.
internal func convertColors(canvas: *Canvas, coding: *const OutputCoding, color: FrameColor, encodes: bool)
    where lends canvas
{
    if color == .Direct
    {
        return
    }

    let work = ColorWork{coding, color, encodes}
    let area = cast(u64, canvas.colors[0].width) * canvas.colors[0].height
    runColorLanes!{ColorWork}(ref work, ref canvas.colors, groupLanes(area, canvas.colors[0].height))
}

struct FinishWork
{
    // Samples and descriptions of the extra channels.
    #[Swag.View]
    planes: [..] const FloatPlane = []

    #[Swag.View]
    extras: [..] const ExtraChannel = []

    #[Swag.View]
    coding: *const OutputCoding
    linear: bool     // The samples hold linear light.
    black:  u32      // Index of the black extra channel, or the count of extra channels.
}

impl FinishWork
{
    internal mtd const runLane(colors: *const ColorRows)
    {
        let width  = colors.width
        let coding = .coding
        let curves = coding.converts ? not coding.source.isHighRange() : .linear
        for y in colors.start until colors.end
        {
            let rows: [3] [..] f32 = [colors.row(0, y), colors.row(1, y), colors.row(2, y)]
            for line, c in rows
            {
                for extra, index in .extras where extra.kind == .Spot
                {
                    let source = .planes[index].row(y)
                    for x in width
                    {
                        let share = extra.spot[3] * source[x]
                        line[x] = share * extra.spot[c] + (1 - share) * line[x]
                    }
                }

                if .black < .extras.count
                {
                    // Zero is full ink in every channel.
                    let ink = .planes[.black].row(y)
                    for x in width
                    {
                        line[x] *= ink[x]
                    }
                }
            }

            if coding.converts
            {
                coding.source.displayRow(rows, width, .linear)
            }

            for line in rows where curves
            {
                var x: u32
                while x < width
                {
                    Slice.storeAt(line, x, encodeSamples(Slice.loadAt!{F32x4}(line, x), coding.gamma))
                    x += 4
                }
            }
        }
    }
}

// Mixes the spot colors and the black channel, then converts the samples to the displayed encoding.
internal func finishColors(canvas: *Canvas, image: *const ImageHeader, coding: *const OutputCoding, linear: bool)
    where lends canvas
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
        let work = FinishWork{canvas.extras.toSlice(), extras, coding, linear, black}
        let area = cast(u64, canvas.colors[0].width) * canvas.colors[0].height
        runColorLanes!{FinishWork}(ref work, ref canvas.colors, groupLanes(area, canvas.colors[0].height))
    }
}

// Tells how the rows of a picture are stored.
struct StoreLayout
{
    format:   PixelFormat
    channels: u32
    height:   u32
    stride:   u64
    colors:   u32     // Number of color channels of the codestream.
    alpha:    u32     // Index of the alpha extra channel.
}

// Rows of the picture that one lane stores. Its last row is the first of `pixels`.
struct StoredRows
{
    #[Swag.View]
    pixels:     [..] u8 = []
    start, end: u32
}

impl StoredRows
{
    #[Swag.Inline]
    mtd const row(layout: *const StoreLayout, y: u32)->[..] u8
        where result from .pixels
    {
        let from = (.end - 1 - y) * layout.stride
        return .pixels[from until from + layout.stride]
    }
}

func storeIntegers!{T}(layout: *const StoreLayout, header: *const ImageHeader, modular: *const ModularImage, rows: *const StoredRows)
{
    const Full = (1_u32 << (8 * #sizeof(T))) - 1
    let channels = layout.channels
    for c in channels
    {
        let isAlpha = c == layout.colors
        let plane   = ref modular.planes[isAlpha ? layout.colors + layout.alpha : c]
        let depth   = isAlpha ? header.extras[layout.alpha].depth.bits : header.depth.bits
        let maximum = cast(s32, (1_u32 << depth) - 1)
        for y in rows.start until rows.end
        {
            let source = plane.samples.toSlice()[cast(u64, y) * plane.width until (cast(u64, y) + 1) * plane.width]
            let target = rows.row(layout, y)
            for value, x in source
            {
                let sample = cast(u32, Math.clamp(value, 0_s32, maximum))
                let stored = maximum == Full ? sample : (sample * Full + (cast(u32, maximum) >> 1)) / cast(u32, maximum)
                Slice.storeAt(target, (x * channels + c) * #sizeof(T), cast(T, stored))
            }
        }
    }
}

// Rounds eight samples to bytes held in words.
#[Swag.Inline]
func loadDisplayWords(source: [..] const f32, x: u32)->S16x8
{
    let sample = Math.min(Math.max(Slice.loadAt!{F32x8}(source, x), splatWide(0_f32)), splatWide(1_f32))
    return packSigned(truncateToS32(sample * 255_f32 + 0.5_f32))
}

// Stores whole groups of sixteen RGB pixels and returns their count.
func storeRgbRow(target: [..] u8, red, green, blue: [..] const f32, width: u32)->u32
{
    let count = width & ~15_u32
    var x: u32
    while x < count
    {
        PackedPixel.storeTriplets16(target[x * 3 until x * 3 + 48],
                                    packUnsigned(loadDisplayWords(red, x), loadDisplayWords(red, x + 8)),
                                    packUnsigned(loadDisplayWords(green, x), loadDisplayWords(green, x + 8)),
                                    packUnsigned(loadDisplayWords(blue, x), loadDisplayWords(blue, x + 8)))
        x += 16
    }

    return count
}

func storeFloats!{T}(layout: *const StoreLayout, canvas: *const Canvas, rows: *const StoredRows)
{
    let channels = layout.channels
    let half     = layout.format.isFloat()
    for y in rows.start until rows.end
    {
        let target = rows.row(layout, y)
        var stored: u32
        #static if #typeof(T) == u8
        {
            if layout.format == .RGB8
            {
                stored = storeRgbRow(target,
                                     canvas.colors[0].row(y),
                                     canvas.colors[1].row(y),
                                     canvas.colors[2].row(y),
                                     canvas.colors[0].width)
            }
        }

        for c in channels
        {
            let plane  = c == layout.colors ? ref canvas.extras[layout.alpha] : ref canvas.colors[c]
            let source = plane.row(y)
            #static if #typeof(T) == f32
            {
                for x in plane.width
                {
                    Slice.storeAt(target, (cast(u64, x) * channels + c) * #sizeof(T), source[x])
                }
            }
            else
            {
                if half
                {
                    for x in plane.width
                    {
                        Slice.storeAt(target, (cast(u64, x) * channels + c) * #sizeof(T), cast #wrap(T, floatToHalf(source[x])))
                    }

                    continue
                }

                const Full = cast(f32, (1_u32 << (8 * #sizeof(T))) - 1)
                var x = stored
                while x < plane.width
                {
                    let sample = Math.min(Math.max(Slice.loadAt!{F32x4}(source, x), Simd.splat(0_f32)), Simd.splat(1_f32))
                    let value  = Simd.truncateToS32(sample * Simd.splat(Full) + Simd.splat(0.5_f32))
                    let count  = Math.min(plane.width - x, 4)
                    for i in count
                    {
                        Slice.storeAt(target, (cast(u64, x + i) * channels + c) * #sizeof(T), cast(T, value[i]))
                    }

                    x += 4
                }
            }
        }
    }
}

// Writes the picture of a finished frame, from its integer planes when no stage changed them.
internal func storeImage(image: *Image, header: *const ImageHeader, frame: *const FrameWork, direct: bool, alpha: u32) fail
    where lends frame
    where lends header
    where lends image
{
    let width  = cast(u32, image.width)
    let height = cast(u32, image.height)
    if not direct and (frame.canvas.colors[0].width != width or frame.canvas.colors[0].height != height)
    {
        fail InvalidFormatError{"JPEG XL visible frame does not cover the image"}
    }

    let format = image.pixelFormat
    let layout = StoreLayout{format, cast(u32, format.channels()), height, cast(u64, image.rowStride), header.color.rgb ? 3_u32 : 1_u32, alpha}
    let bytes  = format.bitDepth() / 8
    let lines  = rowsByLane(height, groupLanes(cast(u64, width) * height, height))
    let parts  = Swag.partsOf(image.pixels.toSlice()[until layout.stride * height], lines * layout.stride)
    parallel for |const parts, const layout, frame, header, lines, bytes, direct| lane in parts.count()
    {
        // The rows are stored from the last one to the first one.
        let end  = layout.height - cast(u32, lane) * lines
        let rows = StoredRows{parts[lane], end - Math.min(end, lines), end}
        if direct
        {
            if bytes == 1
            {
                storeIntegers!{u8}(ref layout, header, ref frame.modular, ref rows)
            }
            else
            {
                storeIntegers!{u16}(ref layout, header, ref frame.modular, ref rows)
            }
        }
        else if bytes == 1
        {
            storeFloats!{u8}(ref layout, ref frame.canvas, ref rows)
        }
        else if bytes == 2
        {
            storeFloats!{u16}(ref layout, ref frame.canvas, ref rows)
        }
        else
        {
            storeFloats!{f32}(ref layout, ref frame.canvas, ref rows)
        }
    }
}
