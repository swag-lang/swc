//! Format: JPEG XL color encodings.
//! Role: Converts samples between their coded primaries and transfer and the displayed ones.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private
#global #[Swag.Safety(.NaN, false)]

using Core.Math.Simd
using Swag, Core, Core.Errors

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
    result.system = hlgSystemGamma(image.intensity)

    let display = try SrgbPrimaries.toXyz()
    var source  = display
    result.toDisplay.setIdentity()
    if color.rgb and not color.standard
    {
        source           = try color.primaries.toXyz()
        result.toDisplay = source.multiplied(display.inverted())
        deref fromSrgb   = display.multiplied(source.inverted())
    }

    for i in 3
    {
        result.luminance[i] = source.m[i][1]
    }

    return result
}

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
            case .Pq:    light = decodePq(size) / coding.intensity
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
            case .Pq:    sample = encodePq(size * coding.intensity)
            default:     sample = encodeHlg(size)
            }

            return value < 0 ? -sample : sample
        }

        let light = .transfer == .Hlg ? linear * .systemScale(linear, 1 / .system) : linear
        return {code(light.x, me), code(light.y, me), code(light.z, me)}
    }

    // Converts a row to the displayed primaries. High dynamic range reaches linear light where one is
    // the diffuse white, and the other samples stay ready for their display curve.
    internal mtd const displayRow(rows: [3] [..] f32, width: u32, linear: bool)
    {
        let scale = .isHighRange() ? .intensity / HdrDiffuseWhite : 1_f32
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
