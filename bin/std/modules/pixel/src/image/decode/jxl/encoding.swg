//! Format: JPEG XL color encodings.
//! Role: Converts samples between their coded primaries and transfer and the displayed ones.

#global namespace Jxl
#global private
#global #[Swag.Safety(.NaN, false)]

using Core.Math.Simd
using Swag, Core, Core.Errors

// Linear light of one in high dynamic range pictures, in candelas per square meter. This is the diffuse
// white of Rec. ITU-R BT.2408, so ordinary content keeps its usual level.
const DiffuseWhite = 203_f32

// The largest luminance that the PQ curve codes.
const PqPeak = 10_000_f32

// Chromaticities of red, green, blue and white.
internal struct Primaries
{
    x, y: [4] f32
}

internal const SrgbPrimaries = Primaries{[0.64, 0.30, 0.15, 0.3127], [0.33, 0.60, 0.06, 0.3290]}

// Returns the matrix from linear RGB to XYZ, adapted to the D65 white. White has a luminance of one.
func matrixToXyz(primaries: Primaries)->Math.Matrix3x3 fail
{
    // The Bradford transform, for vectors in rows.
    const Bradford = Math.Matrix3x3{m: [[0.8951, -0.7502, 0.0389], [0.2664, 1.7135, -0.0685], [-0.1614, 0.0367, 1.0296]]}

    func tristimulus(primaries: Primaries, index: u32)->Math.Vector3 fail
    {
        let x = primaries.x[index]
        let y = primaries.y[index]
        if Math.abs(y) < 1e-4
        {
            fail InvalidFormatError{"JPEG XL primaries have a chromaticity without luminance"}
        }

        return {x / y, 1, (1 - x - y) / y}
    }

    var colors: Math.Matrix3x3
    for i in 3_u32
    {
        let color = try tristimulus(primaries, i)
        colors.m[i] = [color.x, color.y, color.z]
    }

    if Math.abs(colors.determinant()) < 1e-6
    {
        fail InvalidFormatError{"JPEG XL primaries do not span a color space"}
    }

    let white  = try tristimulus(primaries, 3)
    let levels = colors.inverted().transformVector(white)
    var scale  = Math.Matrix3x3{m: [[levels.x, 0, 0], [0, levels.y, 0], [0, 0, levels.z]]}
    let source = Bradford.transformVector(white)
    let target = Bradford.transformVector(try tristimulus(SrgbPrimaries, 3))
    if Math.min(Math.abs(source.x), Math.min(Math.abs(source.y), Math.abs(source.z))) < 1e-4
    {
        fail InvalidFormatError{"JPEG XL white point cannot be adapted"}
    }

    let adapted = Math.Matrix3x3{m: [[target.x / source.x, 0, 0], [0, target.y / source.y, 0], [0, 0, target.z / source.z]]}
    scale = scale.multiplied(colors)
    return scale.multiplied(Bradford).multiplied(adapted).multiplied(Bradford.inverted())
}

// Conversions between coded samples and displayed ones.
internal struct SourceEncoding
{
    transfer:  Transfer
    gamma:     f32     // Encoding exponent of the Gamma transfer.
    intensity: f32     // Luminance of a linear sample of one.
    system:    f32     // Exponent from scene to display light of the HLG transfer.
    luminance: [3] f32
    toDisplay: Math.Matrix3x3
    gray:      bool
}

// Prepares the conversions of an image. `fromSrgb` receives the matrix from linear sRGB to the coded primaries.
internal func prepareEncoding(image: *const ImageHeader, fromSrgb: *Math.Matrix3x3)->SourceEncoding fail
{
    let color  = ref image.color
    var result = SourceEncoding{transfer: color.transfer, intensity: image.intensity, gray: not color.rgb}
    result.gamma  = cast(f32, color.gamma) / 10_000_000
    result.system = 1.2 * Math.pow(1.111_f32, Math.log2(image.intensity / 1000))

    let display = try matrixToXyz(SrgbPrimaries)
    var source  = display
    result.toDisplay.setIdentity()
    if color.rgb and not color.standard
    {
        source           = try matrixToXyz(color.primaries)
        result.toDisplay = source.multiplied(display.inverted())
        deref fromSrgb   = display.multiplied(source.inverted())
    }

    for i in 3
    {
        result.luminance[i] = source.m[i][1]
    }

    return result
}

// The curves below convert magnitudes.
func decodePq(value: f32)->f32
{
    let level = Math.pow(Math.min(value, 1), 32_f32 / 2523)
    return Math.pow(Math.max(level - 0.8359375, 0) / (18.8515625 - 18.6875 * level), 16384_f32 / 2610)
}

func encodePq(value: f32)->f32
{
    let level = Math.pow(value, 2610_f32 / 16384)
    return Math.pow((0.8359375 + 18.8515625 * level) / (1 + 18.6875 * level), 2523_f32 / 32)
}

const HlgA = 0.17883277_f32
const HlgB = 0.28466892_f32
const HlgC = 0.55991073_f32

func decodeHlg(value: f32)->f32 => value <= 0.5 ? value * value / 3 : (Math.exp((value - HlgC) / HlgA) + HlgB) / 12
func encodeHlg(value: f32)->f32 => value <= 1.0 / 12 ? Math.sqrt(3 * value) : HlgA * Math.log(12 * value - HlgB) + HlgC

impl SourceEncoding
{
    internal mtd const isHighRange()->bool => .transfer == .Pq or .transfer == .Hlg

    // Scales scene light to display light, or the reverse with the inverse exponent.
    mtd const systemScale(color: Math.Vector3, exponent: f32)->f32
    {
        let light = .gray ? color.x : color.x * .luminance[0] + color.y * .luminance[1] + color.z * .luminance[2]
        return light > 0 ? Math.pow(light, exponent - 1) : 1
    }

    // Converts coded samples to linear light of the coded primaries.
    mtd const linearize(color: Math.Vector3)->Math.Vector3
    {
        func decode(value: f32, coding: *const SourceEncoding)->f32
        {
            let size = Math.abs(value)
            var light: f32
            switch coding.transfer
            {
            case .Gamma: light = Math.pow(size, 1 / coding.gamma)
            case .Bt709: light = size < 0.081 ? size / 4.5 : Math.pow((size + 0.099) / 1.099, 1 / 0.45_f32)
            case .Dci:   light = Math.pow(size, 2.6_f32)
            case .Pq:    light = decodePq(size) * PqPeak / coding.intensity
            case .Hlg:   light = decodeHlg(size)
            default:     light = size <= 0.04045 ? size / 12.92 : Math.pow((size + 0.055) / 1.055, 2.4_f32)
            }

            return value < 0 ? -light : light
        }

        let light = Math.Vector3{decode(color.x, me), decode(color.y, me), decode(color.z, me)}
        return .transfer == .Hlg ? light * .systemScale(light, .system) : light
    }

    // Converts linear light of the coded primaries to coded samples.
    internal mtd const encode(linear: Math.Vector3)->Math.Vector3
    {
        func code(value: f32, coding: *const SourceEncoding)->f32
        {
            let size = Math.abs(value)
            var sample: f32
            switch coding.transfer
            {
            case .Bt709: sample = size < 0.018 ? size * 4.5 : 1.099 * Math.pow(size, 0.45_f32) - 0.099
            case .Dci:   sample = Math.pow(size, 1 / 2.6_f32)
            case .Pq:    sample = encodePq(size * coding.intensity / PqPeak)
            default:     sample = encodeHlg(size)
            }

            return value < 0 ? -sample : sample
        }

        let light = .transfer == .Hlg ? linear * .systemScale(linear, 1 / .system) : linear
        return {code(light.x, me), code(light.y, me), code(light.z, me)}
    }

    // Converts a row to the displayed primaries. High dynamic range reaches linear light where one is
    // the diffuse white, and the other samples stay ready for their display curve.
    internal mtd const displayRow(rows: [3] [*] f32, width: u32, linear: bool)
    {
        let scale = .isHighRange() ? .intensity / DiffuseWhite : 1_f32
        for x in width
        {
            var color = Math.Vector3{rows[0][x], rows[1][x], rows[2][x]}
            if not linear
            {
                color = .linearize(color)
            }

            color      = .toDisplay.transformVector(color) * scale
            rows[0][x] = color.x
            rows[1][x] = color.y
            rows[2][x] = color.z
        }
    }
}
