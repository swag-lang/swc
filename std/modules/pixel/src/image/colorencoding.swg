#global #[Swag.StrictSafety]
#global #[Swag.Safety(.NaN, false)]

using Swag, Core

private const SrgbSteps = 16384

// Encodes one linear component with the sRGB curve. Values outside [0, 1] follow the ends of the curve.
public func linearToSrgb(value: f32)->f32
{
    if value <= 0.0031308
    {
        return value * 12.92
    }

    return 1.055 * Math.pow(value, 1.0 / 2.4) - 0.055
}

// Encodes the linear components of a color with the sRGB curve. Values outside [0, 1] follow the ends of the curve.
//
// Like the other functions on packed colors, it can be called in a shader.
public func linearToSrgb(light: Math.Simd.F32x3)->Math.Simd.F32x3
{
    let curve = Swag.pow(Swag.max(light, 0.0_f32), 1 / 2.4_f32) * 1.055 - 0.055
    return Swag.vecSelect(light <= 0.0031308, light * 12.92, curve)
}

// Returns the linear components of a color encoded with the sRGB curve.
public func srgbToLinear(color: Math.Simd.F32x3)->Math.Simd.F32x3
{
    let curve = Swag.pow(Swag.max((color + 0.055) / 1.055, 0.0_f32), 2.4_f32)
    return Swag.vecSelect(color <= 0.04045, color / 12.92, curve)
}

// Folds linear light of any strength into the range 0 to 1, as film does: dark values keep their contrast, and bright
// ones approach white slowly. The result is still linear.
//
// This is the filmic curve that Krzysztof Narkowicz fitted to the reference tone mapping of ACES.
public func toneMapFilmic(light: Math.Simd.F32x3)->Math.Simd.F32x3
{
    let x = Swag.max(light, 0.0_f32)
    return Swag.min(x * (x * 2.51 + 0.03) / (x * (x * 2.43 + 0.59) + 0.14), 1.0_f32)
}

// Returns the opaque color to show for linear light of any strength: [[Pixel.toneMapFilmic]], then the sRGB curve.
public func displayColor(light: Math.Simd.F32x3)->Math.Simd.F32x4 => [linearToSrgb(toneMapFilmic(light)), 1]

#[Swag.Compiler]
private func buildSrgbBytes()->[SrgbSteps + 1] u8
{
    var result: #returntype
    for ref value, index in result
    {
        let light = cast(f32, index) / cast(f32, SrgbSteps)
        deref value = cast(u8, Math.round(Math.saturate(linearToSrgb(light)) * 255.0))
    }

    return result
}

private const SrgbBytes = #run buildSrgbBytes()

#[Swag.Compiler]
private func buildSrgbLevels()->[SrgbSteps + 2] f32
{
    var result: #returntype
    for ref value, index in result
    {
        deref value = linearToSrgb(Math.min(cast(f32, index) / cast(f32, SrgbSteps), 1)) * 65535.0
    }

    return result
}

// Interpolating between two entries stays within a tenth of a word of the curve.
private const SrgbLevels = #run buildSrgbLevels()

// Clips light to [0, 1]. An undefined value has no light.
#[Swag.Inline]
private func clipLight(light: f32)->f32 => light > 0 ? Math.min(light, 1) : 0

// Encodes linear light as the sRGB byte that shows it.
//
// One is the diffuse white. Values outside [0, 1] are clipped without tone mapping, and NaN gives zero.
public func linearToSrgbByte(light: f32)->u8 => SrgbBytes[cast(u64, clipLight(light) * cast(f32, SrgbSteps) + 0.5)]

// Encodes linear light as an sRGB word. Values outside [0, 1] are clipped, and NaN gives zero.
internal func linearToSrgbWord(light: f32)->u16
{
    let position = clipLight(light) * cast(f32, SrgbSteps)
    let index    = cast(u64, position)
    let level    = SrgbLevels[index]
    return cast(u16, level + (SrgbLevels[index + 1] - level) * (position - cast(f32, index)) + 0.5)
}

// Encodes the color of a linear pixel for storage in the integer `format`.
//
// Grayscale formats store the luminance, which is weighted before the curve applies.
internal func encodeLight(value: PixelValue, format: PixelFormat)->PixelValue
{
    #[Swag.Inline]
    func encode(light: f32, wide: bool)->f32 => wide ? linearToSrgb(clipLight(light)) : cast(f32, linearToSrgbByte(light)) / 255.0

    let wide = format.bitDepth() > 8
    if format.isGrayscale()
    {
        let level = encode(pixelLuminance(value), wide)
        return {level, level, level, value.a}
    }

    return {encode(value.r, wide), encode(value.g, wide), encode(value.b, wide), value.a}
}

// Build one entry for every binary16 pattern on the CPU. Reuse the native
// grayscale store (including its luminance weights) and the alpha round trip,
// which keeps signed zero and canonicalizes NaNs without losing their sign.
internal func halfEncodingCurve(encoding: ColorEncoding, gray: bool)->Array!{u32}
{
    var table: #returntype
    table.resize(65536)
    for ref pair, code in table
    {
        let value  = halfToFloat(cast(u16, code))
        let color  = encoding == .Linear ? Color.srgbToLinear(value) : linearToSrgb(clipLight(value))
        var result = floatToHalfBits(color)
        if gray
        {
            var bytes: [2] u8
            writePixelValue(bytes, .GrayF16, {color, color, color, 1})
            result = Slice.loadAt!{u16}(bytes, 0)
        }

        deref pair = result | (floatToHalfBits(value) << 16)
    }

    return table
}

internal impl Image
{
    // Returns the samples that hold `color` in the encoding of this image.
    mtd const sampleValue(color: Color)->PixelValue
    {
        if .colorEncoding != .Linear
        {
            return colorPixelValue(color)
        }

        let light = color.toLinear()
        return {light.x, light.y, light.z, light.w}
    }

    // Returns the straight-alpha picture that a renderer shows for linear light.
    mtd const encodedForDisplay()->Image
    {
        if .pixelFormat.hasAlpha() and .alphaMode == .Premultiplied
        {
            return .convertedAlphaTo(.Straight).convertedTo(.RGBA8)
        }

        return .convertedTo(.RGBA8)
    }
}

public impl Image
{
    // States what the color samples measure, without changing them.
    //
    // Decoders set the encoding of the formats that define it. Use this for pixels produced another
    // way. [[Pixel.ColorEncoding.Linear]] requires a floating-point format.
    mtd setColorEncoding(encoding: ColorEncoding)
    {
        Swag.assert(encoding != .Linear or .pixelFormat.isFloat(), "linear light requires a floating-point format")
        .colorEncoding = encoding
    }

    // Converts the color samples to another encoding in place, keeping the pixel format and alpha.
    //
    // Unspecified samples are read as sRGB. Encoding linear light clips it to [0, 1] without tone
    // mapping. [[Pixel.ColorEncoding.Linear]] requires a floating-point format, and
    // [[Pixel.ColorEncoding.Unspecified]] is not a target.
    mtd convertColorEncoding(encoding: ColorEncoding)
        where lends me
    {
        Swag.assert(.isValid(), "image is invalid")
        Swag.assert(encoding != .Unspecified, "color conversion requires a known encoding")
        Swag.assert(encoding != .Linear or .pixelFormat.isFloat(), "linear light requires a floating-point format")
        if encoding == .Linear and .colorEncoding != .Linear
        {
            .transformLogicalPixels()
            {
                value.r = Color.srgbToLinear(value.r)
                value.g = Color.srgbToLinear(value.g)
                value.b = Color.srgbToLinear(value.b)
            }
        }
        else if encoding == .Srgb and .colorEncoding == .Linear
        {
            .transformLogicalPixels()
            {
                value.r = linearToSrgb(clipLight(value.r))
                value.g = linearToSrgb(clipLight(value.g))
                value.b = linearToSrgb(clipLight(value.b))
            }
        }

        .colorEncoding = encoding
    }
}
