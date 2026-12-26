//! Converts high dynamic range samples to linear light.
//! Role: Owns the PQ and HLG curves and the color primaries that the picture decoders share.
#global #[Swag.StrictSafety]

#global #[Swag.Safety(.NaN, false)]

using Swag, Core, Core.Errors

// The luminance of a linear sample of one in a high dynamic range picture, in candelas per square meter.
//
// This is the diffuse white of Rec. ITU-R BT.2408, so ordinary content keeps its usual level.
public const HdrDiffuseWhite = 203_f32

// The largest luminance that the PQ curve codes.
private const PqPeak = 10_000_f32

private const HlgA = 0.17883277_f32
private const HlgB = 0.28466892_f32
private const HlgC = 0.55991073_f32

// Selects the transfer function of high dynamic range samples.
public enum HdrTransfer
{
    Pq      // Perceptual quantizer of Rec. ITU-R BT.2100, which codes absolute luminance.
    Hlg     // Hybrid log-gamma of Rec. ITU-R BT.2100, which codes relative scene light.
}

// Describes the CIE 1931 chromaticities of a color space.
public struct ColorPrimaries
{
    public
    {
        x: [4] f32     // Horizontal coordinates of red, green, blue and white.
        y: [4] f32     // Vertical coordinates of red, green, blue and white.
    }
}

internal const SrgbPrimaries = ColorPrimaries{[0.64, 0.30, 0.15, 0.3127], [0.33, 0.60, 0.06, 0.3290]}

public impl ColorPrimaries
{
    // Returns the primaries of a color primaries code of Rec. ITU-T H.273.
    //
    // Fails with `UnsupportedFormatError` for unspecified, reserved and other uncommon codes.
    func fromCicp(code: u32)->ColorPrimaries fail
    {
        switch code
        {
        case 1:    return SrgbPrimaries
        case 5:    return ColorPrimaries{[0.64, 0.29, 0.15, 0.3127], [0.33, 0.60, 0.06, 0.3290]}
        case 6, 7: return ColorPrimaries{[0.630, 0.310, 0.155, 0.3127], [0.340, 0.595, 0.070, 0.3290]}
        case 9:    return ColorPrimaries{[0.708, 0.170, 0.131, 0.3127], [0.292, 0.797, 0.046, 0.3290]}
        case 11:   return ColorPrimaries{[0.680, 0.265, 0.150, 0.314], [0.320, 0.690, 0.060, 0.351]}
        case 12:   return ColorPrimaries{[0.680, 0.265, 0.150, 0.3127], [0.320, 0.690, 0.060, 0.3290]}
        }

        fail UnsupportedFormatError{"color primaries code is not supported"}
    }
}

internal impl ColorPrimaries
{
    private mtd const tristimulus(index: u32)->Math.Vector3 fail
    {
        let x = .x[index]
        let y = .y[index]
        if Math.abs(y) < 1e-4
        {
            fail InvalidFormatError{"color primaries have a chromaticity without luminance"}
        }

        return {x / y, 1, (1 - x - y) / y}
    }

    // Returns the matrix from linear RGB to XYZ, adapted to the D65 white. White has a luminance of one.
    mtd const toXyz()->Math.Matrix3x3 fail
    {
        // The Bradford transform, for vectors in rows.
        const Bradford = Math.Matrix3x3{m: [[0.8951, -0.7502, 0.0389], [0.2664, 1.7135, -0.0685], [-0.1614, 0.0367, 1.0296]]}
        var colors: Math.Matrix3x3
        for i in 3_u32
        {
            let color = try .tristimulus(i)
            colors.m[i] = [color.x, color.y, color.z]
        }

        if Math.abs(colors.determinant()) < 1e-6
        {
            fail InvalidFormatError{"color primaries do not span a color space"}
        }

        let white  = try .tristimulus(3)
        let levels = colors.inverted().transformVector(white)
        var scale  = Math.Matrix3x3{m: [[levels.x, 0, 0], [0, levels.y, 0], [0, 0, levels.z]]}
        let source = Bradford.transformVector(white)
        let target = Bradford.transformVector(try SrgbPrimaries.tristimulus(3))
        if Math.min(Math.abs(source.x), Math.min(Math.abs(source.y), Math.abs(source.z))) < 1e-4
        {
            fail InvalidFormatError{"color primaries have a white point that cannot be adapted"}
        }

        let adapted = Math.Matrix3x3{m: [[target.x / source.x, 0, 0], [0, target.y / source.y, 0], [0, 0, target.z / source.z]]}
        scale = scale.multiplied(colors)
        return scale.multiplied(Bradford).multiplied(adapted).multiplied(Bradford.inverted())
    }
}

// The curves below convert magnitudes. PQ luminance is in candelas per square meter.
internal func decodePq(value: f32)->f32
{
    let level = Math.pow(Math.min(value, 1), 32_f32 / 2523)
    return PqPeak * Math.pow(Math.max(level - 0.8359375, 0) / (18.8515625 - 18.6875 * level), 16384_f32 / 2610)
}

internal func encodePq(luminance: f32)->f32
{
    let level = Math.pow(luminance / PqPeak, 2610_f32 / 16384)
    return Math.pow((0.8359375 + 18.8515625 * level) / (1 + 18.6875 * level), 2523_f32 / 32)
}

internal func decodeHlg(value: f32)->f32 => value <= 0.5 ? value * value / 3 : (Math.exp((value - HlgC) / HlgA) + HlgB) / 12
internal func encodeHlg(value: f32)->f32 => value <= 1.0 / 12 ? Math.sqrt(3 * value) : HlgA * Math.log(12 * value - HlgB) + HlgC

// Returns the exponent from scene to display light of the HLG transfer.
internal func hlgSystemGamma(peakLuminance: f32)->f32 => 1.2 * Math.pow(1.111_f32, Math.log2(peakLuminance / 1000))

// Converts coded high dynamic range samples to linear sRGB light.
//
// One is [[Pixel.HdrDiffuseWhite]] and brighter samples exceed it. There is no tone mapping. Colors
// outside the sRGB gamut have negative components.
public struct HdrColor
{
    toSrgb:    Math.Matrix3x3
    luminance: [3] f32
    scale:     f32     // Factor from the light of the transfer to a white of one.
    system:    f32
    transfer:  HdrTransfer
}

public impl HdrColor
{
    // Prepares the conversion of samples in `primaries`.
    //
    // `peakLuminance` is the luminance of the largest HLG sample, in candelas per square meter. PQ
    // samples do not depend on it. Fails with `InvalidFormatError` if the primaries do not span a
    // color space.
    func create(transfer: HdrTransfer, primaries: ColorPrimaries, peakLuminance = 1000_f32)->HdrColor fail
    {
        let source  = try primaries.toXyz()
        let display = try SrgbPrimaries.toXyz()
        return {toSrgb: source.multiplied(display.inverted()), luminance: [source.m[0][1], source.m[1][1], source.m[2][1]],
                scale: (transfer == .Hlg ? peakLuminance : 1) / HdrDiffuseWhite, system: hlgSystemGamma(peakLuminance), transfer: transfer}
    }

    // Converts one coded color, whose components are nominally from zero to one.
    //
    // It is [[Pixel.HdrColor.displayOf]] over the [[Pixel.HdrColor.lightOf]] each component.
    mtd const toLinear(color: Math.Vector3)->Math.Vector3 => .displayOf({.lightOf(color.x), .lightOf(color.y), .lightOf(color.z)})

    // Returns the light that one coded component carries in the primaries of the source.
    //
    // PQ gives display light in candelas per square meter. HLG gives relative scene light, before the
    // system gamma. A negative component gives the opposite of the light of its magnitude.
    mtd const lightOf(value: f32)->f32
    {
        let size  = Math.abs(value)
        let light = .transfer == .Pq ? decodePq(size) : decodeHlg(size)
        return value < 0 ? -light : light
    }

    // Converts a color of [[Pixel.HdrColor.lightOf]] components to linear sRGB light.
    mtd const displayOf(light: Math.Vector3)->Math.Vector3
    {
        var display = light
        if .transfer == .Hlg
        {
            let luma = light.x * .luminance[0] + light.y * .luminance[1] + light.z * .luminance[2]
            display = luma > 0 ? light * Math.pow(luma, .system - 1) : light
        }

        return .toSrgb.transformVector(display) * .scale
    }

    // Converts one row of coded samples into row `y` of `image`, counted from the top.
    //
    // Each plane holds the image width. The image is `RGBF16` or `GrayF16`, whose samples use `red` only.
    // The caller marks the image as [[Pixel.ColorEncoding.Linear]].
    mtd const storeRow(image: *Image, y: s32, red, green, blue: [..] const f32)
    {
        Swag.assert(y >= 0 and y < image.height, "HDR row is outside the image")
        let layout = image.layout()
        let stride = cast(u64, image.rowStride)
        let start  = cast(u64, image.height - 1 - y) * stride
        .writeRow(image.pixels.toSlice()[start until start + stride], ref layout, red, green, blue)
    }

    // Converts one row of coded samples into `output`, the bytes of one row of an image that `image` describes.
    //
    // Use this in place of [[Pixel.HdrColor.storeRow]] when several tasks convert the rows of one image: each task gets only the
    // bytes of its own row, for example with [[Swag.partsOf]]. The rows of an image are stored from the bottom to the top.
    //
    // Panics when the format is not .RGBF16 or .GrayF16, or when `output` is shorter than a row.
    #[Swag.NoInline]
    mtd const writeRow(output: [..] u8, image: *const ImageLayout, red, green, blue: [..] const f32)
    {
        Swag.assert(image.pixelFormat == .RGBF16 or image.pixelFormat == .GrayF16, "HDR rows need a binary16 image without alpha")
        Swag.assert(output.count >= cast(u64, image.rowStride), "HDR row is shorter than one of the image")
        let width = cast(u64, image.width)
        if image.pixelFormat == .GrayF16
        {
            for x in width
            {
                Slice.storeAt(output, 2 * x, floatToHalf(.toLinear({red[x], red[x], red[x]}).y))
            }

            return
        }

        for x in width
        {
            let light = .toLinear({red[x], green[x], blue[x]})
            Slice.storeAt(output, 6 * x, floatToHalf(light.x))
            Slice.storeAt(output, 6 * x + 2, floatToHalf(light.y))
            Slice.storeAt(output, 6 * x + 4, floatToHalf(light.z))
        }
    }

    // Converts an image of coded unsigned normalized samples to `RGBF16`, or to `GrayF16` for one channel.
    //
    // The image must have no alpha. Metadata is kept. The result is [[Pixel.ColorEncoding.Linear]].
    mtd const convert(image: *Image)
        where ends image
    {
        Swag.assert(not image.pixelFormat.hasAlpha() and not image.pixelFormat.isFloat(), "HDR conversion needs integer samples without alpha")
        let gray = image.pixelFormat == .Gray8 or image.pixelFormat == .Gray16
        image.convertTo(gray ? .Gray16 : .RGB16)
        var result = Image.create(image.width, image.height, gray ? .GrayF16 : .RGBF16)
        let color  = me
        let output = result.layout()
        let source: *const Image = image
        let rows   = result.storedRows()
        parallel for |color, source, const output, rows| row in rows.count()
        {
            let image    = source
            let gray     = image.pixelFormat == .Gray16
            let width    = cast(u64, image.width)
            let channels = gray ? 1_u64 : 3_u64
            let source   = image.pixels.toSlice()[row * cast(u64, image.rowStride) to][until 2 * width * channels]
            var planes: Array!{f32}
            planes.resize(width * channels)
            for x in width
            {
                for channel in channels
                {
                    planes[channel * width + x] = cast(f32, Slice.loadAt!{u16}(source, 2 * (x * channels + channel))) / 65535
                }
            }

            let samples = planes.toSlice()
            let red     = samples[until width]
            if gray
            {
                color.writeRow(rows[row], ref output, red, red, red)
            }
            else
            {
                color.writeRow(rows[row], ref output, red, samples[width until 2 * width], samples[2 * width to])
            }
        }

        result.setColorEncoding(.Linear)
        result.metadata = #move image.metadata
        deref image     = #move result
    }
}
