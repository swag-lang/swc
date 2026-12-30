//! Composition of visible, clipped XCF raster layers.
#global namespace Xcf
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

private struct Canvas
{
    #[Swag.View]
    pixels: [..] [4] f32 = []

    #[Swag.View]
    packed: [..] u8 = []     // Pixels of the output image, which one layer or a pair of layers fill directly.

    #[Swag.View]
    blendTable: maybe *const ([65536] u8)

    labColorOpacity: f32
    width, height:   u64
    x, y:            s64
    linear:          bool
}

private enum SourceClip: u32
{
    None
    Layer
    Intersection
}

private func sourceClipFor(compositing: s32, first: bool)->SourceClip
{
    if not first
    {
        switch compositing
        {
        case -3, 3: return .Layer
        case -4, 4: return .Intersection
        }
    }

    return .None
}

private struct Paint
{
    blend:            u32
    modern:           bool
    componentBlend:   bool
    alphaBlend:       bool
    linearBlend:      bool
    interpolateBlend: bool
    clipBackdrop:     bool
    sourceClip:       SourceClip = .None
    opacity:          f32
}

private func toLinear(value: f32)->f32
{
    return value <= 0.04045 ? value / 12.92 : Math.pow((value + 0.055) / 1.055, 2.4)
}

private func toEncoded(value: f32)->f32
{
    return value <= 0.0031308 ? value * 12.92 : Math.pow(value, 1.0 / 2.4) * 1.055 - 0.055
}

private func makeProfile(linear: bool)->[256] f32
{
    var result: #returntype
    for value in 256
    {
        let normalized = cast(f32, value) / 255.0
        result[value] = linear ? toLinear(normalized) : toEncoded(normalized)
    }

    return result
}

private const SrgbToLinear = #run makeProfile(true)
private const LinearToSrgb = #run makeProfile(false)

#[Swag.Inline]
private func normalize!{T}(value: T)->f32
{
    #static if T == u8
    {
        return cast(f32, value) / 255.0
    }
    else if T == u16
    {
        return cast(f32, value) / 65535.0
    }
    else
    {
        return value
    }
}

#[Swag.Inline]
private func coverageSample!{T}(value: T)->f32
{
    #static if T == f32
    {
        return Math.saturate(value)
    }
    else
    {
        return normalize(value)
    }
}

#[Swag.Inline]
private func sampleColor!{T}(value: T, sourceLinear, targetLinear: bool)->f32
{
    if sourceLinear == targetLinear
    {
        return normalize(value)
    }

    #static if T == u8
    {
        return targetLinear ? SrgbToLinear[value] : LinearToSrgb[value]
    }
    else
    {
        let sample = normalize(value)
        return targetLinear ? toLinear(sample) : toEncoded(sample)
    }
}

#[Swag.Inline]
private func toByte(value: f32)->u8 => cast(u8, Math.round(Math.saturate(value) * 255.0))

#[Swag.Inline]
private func toWord(value: f32)->u16 => cast(u16, Math.round(Math.saturate(value) * 65535.0))

#[Swag.Inline]
private func packSample!{T}(value: f32)->T
{
    #static if T == u8
    {
        return toByte(value)
    }
    else if T == u16
    {
        return toWord(value)
    }
    else
    {
        return Math.saturate(value)
    }
}

// These are the boundaries at which a linear value rounds to the next sRGB byte.
private func makeSrgbThresholds()->[255] f32
{
    var result: #returntype
    for value in result.count
    {
        result[value] = toLinear((cast(f32, value) + 0.5) / 255.0)
    }

    return result
}

private const SrgbThresholds = #run makeSrgbThresholds()
private const SrgbBuckets    = 4096

private func makeSrgbBuckets()->[SrgbBuckets + 1] u8
{
    var result:  #returntype
    var current: u8
    for bucket in result.count
    {
        let value = cast(f32, bucket) / SrgbBuckets
        while current < 255 and value >= SrgbThresholds[current]
        {
            current += 1
        }

        result[bucket] = current
    }

    return result
}

private const SrgbBytes = #run makeSrgbBuckets()

#[Swag.Inline]
private func linearByte(value: f32)->u8
{
    let normalized = Math.saturate(value)
    let candidate  = SrgbBytes[cast(u32, normalized * SrgbBuckets)]

    // Even at black, a bucket contains at most one sRGB quantization boundary.
    return candidate < 255 and normalized >= SrgbThresholds[candidate] ? candidate + 1 : candidate
}

private impl Canvas
{
    mtd setSpace(linear: bool)
    {
        if .linear == linear
        {
            return
        }

        for ref pixel in .pixels
        {
            for channel in 3
            {
                (deref pixel)[channel] = linear ? toLinear((deref pixel)[channel]) : toEncoded((deref pixel)[channel])
            }
        }

        .linear = linear
    }
}

#[Swag.Inline]
private func readTileByte(tile: *const Tile, pixel, component: u64)->u8
{
    return tile.data[pixel * tile.pixelStride + component * tile.planeStride]
}

#[Swag.Inline]
private func readTileSample!{T}(tile: *const Tile, pixel, component: u64, encoding: SampleEncoding)->T fail
{
    #static if T == u8
    {
        return readTileByte(tile, pixel, component)
    }
    else if T == u16
    {
        let hi = readTileByte(tile, pixel, component * 2)
        let lo = readTileByte(tile, pixel, component * 2 + 1)
        return (cast(u16, hi) << 8) | lo
    }
    else
    {
        var value: f32
        if encoding == .Half
        {
            value = halfToFloat(try readTileSample!{u16}(tile, pixel, component, encoding))
        }
        else
        {
            let base = component * 4
            let b0   = cast(u32, readTileByte(tile, pixel, base))
            let b1   = cast(u32, readTileByte(tile, pixel, base + 1))
            let b2   = cast(u32, readTileByte(tile, pixel, base + 2))
            let b3   = cast(u32, readTileByte(tile, pixel, base + 3))
            let bits = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
            if encoding == .Unsigned
            {
                return cast(f32, cast(f64, bits) / 4_294_967_295.0)
            }

            value = cast #bit(f32, bits)
        }

        if not Math.isFinite(value)
        {
            fail InvalidFormatError{"XCF tile contains a nonfinite floating-point sample"}
        }

        return value
    }
}

#[Swag.Inline]
private func readColor!{T}(tile: *const Tile, pixel: u64, kind: u32, layout: *const Layout)->[4] T fail
{
    const Opaque = cast(T, #sizeof(T) == 1 ? 255 : (#sizeof(T) == 2 ? 65535 : 1))
    let first = try readTileSample!{T}(tile, pixel, 0, layout.sampleEncoding)
    switch kind
    {
    case 0, 1:
        return [first, try readTileSample!{T}(tile, pixel, 1, layout.sampleEncoding), try readTileSample!{T}(tile, pixel, 2, layout.sampleEncoding), kind == 1 ? try readTileSample!{T}(tile, pixel, 3, layout.sampleEncoding) : Opaque]

    case 2, 3:
        return [first, first, first, kind == 3 ? try readTileSample!{T}(tile, pixel, 1, layout.sampleEncoding) : Opaque]

    default:
        #static if T == u8
        {
            if first >= layout.colors
            {
                fail InvalidFormatError{"XCF tile uses an absent colormap entry"}
            }

            let rgb = layout.palette[first]
            return [rgb[0], rgb[1], rgb[2], kind == 5 ? try readTileSample!{T}(tile, pixel, 1, layout.sampleEncoding) : Opaque]
        }
        else
        {
            fail UnsupportedFormatError{"XCF wide indexed layers are unsupported"}
        }
    }
}

// These are the separable RGB blend modes in the XCF layer mode registry.
private const BlendDissolve = 1_u32

private const BlendOverlay      = 23_u32
private const BlendLchHue       = 24_u32
private const BlendLchChroma    = 25_u32
private const BlendLchColor     = 26_u32
private const BlendLchLightness = 27_u32
private const BlendMultiply     = 30_u32
private const BlendScreen       = 31_u32
private const BlendDifference   = 32_u32
private const BlendAddition     = 33_u32
private const BlendSubtract     = 34_u32
private const BlendDarken       = 35_u32
private const BlendLighten      = 36_u32
private const BlendHue          = 37_u32
private const BlendSaturation   = 38_u32
private const BlendColor        = 39_u32
private const BlendValue        = 40_u32
private const BlendDivide       = 41_u32
private const BlendDodge        = 42_u32
private const BlendBurn         = 43_u32
private const BlendHardLight    = 44_u32
private const BlendSoftLight    = 45_u32
private const BlendGrainExtract = 46_u32
private const BlendGrainMerge   = 47_u32
private const BlendVividLight   = 48_u32
private const BlendPinLight     = 49_u32
private const BlendLinearLight  = 50_u32
private const BlendHardMix      = 51_u32
private const BlendExclusion    = 52_u32
private const BlendLinearBurn   = 53_u32
private const BlendLumaDarken   = 54_u32
private const BlendLumaLighten  = 55_u32
private const BlendLuminance    = 56_u32

private const BlendColorErase = 57_u32
private const BlendErase      = 58_u32
private const BlendMerge      = 59_u32
private const BlendSplit      = 60_u32

private func isAlphaBlend(mode: u32)->bool => mode >= BlendColorErase and mode <= BlendSplit

private func clipsToBackdrop(mode: u32, compositing: s32)->bool
{
    return compositing == 2 or
           compositing == -2 or
           (not compositing and
            (isModernBlend(mode) or
             mode == BlendColorErase or
             mode == BlendErase or
             mode == BlendSplit))
}

private func isLabBlend(mode: u32)->bool => mode >= BlendLchHue and mode <= BlendLchLightness

private func isComponentBlend(mode: u32)->bool
{
    return isLabBlend(mode) or
           (mode >= BlendHue and mode <= BlendValue) or
           (mode >= BlendLumaDarken and mode <= BlendLuminance)
}

private func isModernBlend(mode: u32)->bool
{
    switch mode
    {
    case BlendOverlay, BlendMultiply, BlendScreen, BlendDifference, BlendAddition,
         BlendSubtract, BlendDarken, BlendLighten, BlendDivide, BlendDodge, BlendBurn,
         BlendHardLight, BlendSoftLight, BlendGrainExtract, BlendGrainMerge, BlendVividLight,
         BlendPinLight, BlendLinearLight, BlendHardMix, BlendExclusion, BlendLinearBurn:
        return true
    }

    return isComponentBlend(mode)
}

private func isRgbSpace(space: s32)->bool
{
    return space >= -4 and space <= 4 and space != 3 and space != -3
}

private func isLinearSpace(space: s32)->bool
{
    return space >= -1 and space <= 1
}

private func validBlendSpace(mode: u32, space: s32)->bool
{
    return isLabBlend(mode) ? space == 0 or space == 3 or space == -3 : isRgbSpace(space)
}

private func isLinearBlend(mode: u32, space: s32, linearComposite: bool)->bool
{
    if isLabBlend(mode)
    {
        return true
    }

    if space
    {
        return space == 1 or space == -1
    }

    switch mode
    {
    case BlendMultiply, BlendAddition, BlendSubtract, BlendDivide,
         BlendLumaDarken, BlendLumaLighten, BlendLuminance:
        return true

    case BlendDarken, BlendLighten: return linearComposite
    }

    return false
}

private func screen(below, source: f32)->f32 => 1 - (1 - below) * (1 - source)

private func overlay(below, source: f32)->f32
{
    return below < 0.5 ? 2 * below * source : 1 - 2 * (1 - below) * (1 - source)
}

// GIMP bounds ratios so division by a nearly zero blend sample remains finite.
private func blendRatio(numerator, denominator: f32)->f32
{
    const Limit = 1_000_000_f32
    if Math.abs(numerator) <= 0.000001
    {
        return 0
    }

    if not denominator
    {
        let signs = cast #bit(u32, numerator) ^ cast #bit(u32, denominator)
        return signs >> 31 ? -Limit : Limit
    }

    return Math.clamp(numerator / denominator, -Limit, Limit)
}

private func vividLight(below, source: f32)->f32
{
    if source <= 0.5
    {
        return Math.max(0, 1 - blendRatio(1 - below, 2 * source))
    }

    return Math.min(1, blendRatio(below, 2 * (1 - source)))
}

private func rgbMin(rgb: [3] f32)->f32 => Math.min(rgb[0], Math.min(rgb[1], rgb[2]))
private func rgbMax(rgb: [3] f32)->f32 => Math.max(rgb[0], Math.max(rgb[1], rgb[2]))

// The Y row of the Bradford-adapted sRGB matrix used by GIMP's default image space.
private func luminance(rgb: [3] f32)->f32
{
    return cast(f32, cast(f64, rgb[0]) * 0.2224879400268659 + cast(f64, rgb[1]) * 0.7169038388792531 + cast(f64, rgb[2]) * 0.060608257216285655)
}

private func rescaleRgb(rgb: [3] f32, scale: f32, offset = 0_f32)->[3] f32
{
    return [rgb[0] * scale + offset, rgb[1] * scale + offset, rgb[2] * scale + offset]
}

private const WhiteX   = 0.964202880859375_f64
private const WhiteZ   = 0.8249053359031677_f64
private const LabDelta = 6.0_f64 / 29.0_f64

#[Swag.Inline]
private func labCubeRoot(value: f64)->f64
{
    // Dividing the exponent by three gives a seed for two Halley refinements.
    let bits = cast #bit(u64, value) / 3 + (682_u64 << 52)
    var root = cast #bit(f64, bits)
    for _ in 2
    {
        let cube = root * root * root
        root *= (cube + 2 * value) / (2 * cube + value)
    }

    return root
}

private struct LabRootSample
{
    root:    f64
    inverse: f64
}

private const LabRootBase         = 1016_u64 << 52
private const LabRootFractionBits = 44
private const LabRootCells        = 7 * 256

private func makeLabRootSamples()->[LabRootCells + 1] LabRootSample
{
    var result: #returntype
    for index in result.count
    {
        let bits  = LabRootBase + (cast(u64, index) << LabRootFractionBits)
        let value = cast #bit(f64, bits)
        result[index] = {Math.pow(value, 1.0 / 3.0), 1 / value}
    }

    return result
}

private const LabRootSamples = #run makeLabRootSamples()

#[Swag.Inline]
private func interpolateLabRoot(value: f64)->f64
{
    if value > 1
    {
        return labCubeRoot(value)
    }

    let bits     = cast #bit(u64, value)
    let index    = (bits - LabRootBase) >> LabRootFractionBits
    let baseBits = LabRootBase + (index << LabRootFractionBits)
    let table    = ref LabRootSamples[index]
    let fraction = (value - cast #bit(f64, baseBits)) * table.inverse

    // Cubic expansion around the sampled mantissa keeps the error below 1e-11.
    return table.root * (1 + fraction * (1.0 / 3.0 + fraction * (-1.0 / 9.0 + fraction * (5.0 / 81.0))))
}

private func xyzToLabSample(value: f64)->f64
{
    return value > LabDelta * LabDelta * LabDelta ? interpolateLabRoot(value) : value / (3 * LabDelta * LabDelta) + 4.0 / 29.0
}

private func labToXyzSample(value: f64)->f64
{
    return value > LabDelta ? value * value * value : 3 * LabDelta * LabDelta * (value - 4.0 / 29.0)
}

private func linearRgbToLab(rgb: [3] f32)->[3] f32
{
    let r = cast(f64, rgb[0])
    let g = cast(f64, rgb[1])
    let b = cast(f64, rgb[2])
    if r == g and r == b
    {
        return [cast(f32, 116 * xyzToLabSample(r) - 16), 0_f32, 0_f32]
    }

    let x = xyzToLabSample((0.4360348582267761 * r + 0.38511666655540466 * g + 0.1430513709783554 * b) / WhiteX)
    let y = xyzToLabSample(0.2224879400268659 * r + 0.7169038388792531 * g + 0.060608257216285655 * b)
    let z = xyzToLabSample((0.01391588430851698 * r + 0.09706050902605057 * g + 0.7139289379119873 * b) / WhiteZ)
    return [cast(f32, 116 * y - 16), cast(f32, 500 * (x - y)), cast(f32, 200 * (y - z))]
}

private func labToLinearRgb(lab: [3] f32)->[3] f32
{
    let y = (cast(f64, lab[0]) + 16) / 116
    let x = labToXyzSample(y + cast(f64, lab[1]) / 500) * WhiteX
    let z = labToXyzSample(y - cast(f64, lab[2]) / 200) * WhiteZ
    let Y = labToXyzSample(y)
    return [cast(f32, 3.13427555 * x - 1.61727657 * Y - 0.49072405 * z),
            cast(f32, -0.97879354 * x + 1.91616041 * Y + 0.03345237 * z),
            cast(f32, 0.07197633 * x - 0.22898311 * Y + 1.40571687 * z)]
}

private func labLightness(rgb: [3] f32)->f32
{
    let r = cast(f64, rgb[0])
    let g = cast(f64, rgb[1])
    let b = cast(f64, rgb[2])
    let y = r == g and r == b ? r : 0.2224879400268659 * r + 0.7169038388792531 * g + 0.060608257216285655 * b
    return cast(f32, 116 * xyzToLabSample(y) - 16)
}

private func blendLab(mode: u32, below, source: [3] f32)->[3] f32
{
    if mode == BlendLchColor
    {
        let above = linearRgbToLab(source)
        return labToLinearRgb([labLightness(below), above[1], above[2]])
    }

    if mode == BlendLchLightness
    {
        let base = linearRgbToLab(below)
        return labToLinearRgb([labLightness(source), base[1], base[2]])
    }

    var result       = linearRgbToLab(below)
    let above        = linearRgbToLab(source)
    let useSourceHue = mode == BlendLchHue
    let hue          = useSourceHue ? above : result
    let magnitude    = useSourceHue ? result : above
    let chroma       = Math.sqrt(hue[1] * hue[1] + hue[2] * hue[2])
    if chroma <= 0.000001
    {
        return below
    }

    let desired = Math.sqrt(magnitude[1] * magnitude[1] + magnitude[2] * magnitude[2])
    result[1] = desired * hue[1] / chroma
    result[2] = desired * hue[2] / chroma

    return labToLinearRgb(result)
}

private func blendRgbComponents(mode: u32, below, source: [3] f32)->[3] f32
{
    if isLabBlend(mode)
    {
        return blendLab(mode, below, source)
    }

    if mode >= BlendLumaDarken
    {
        let destinationY = luminance(below)
        let sourceY      = luminance(source)
        switch mode
        {
        case BlendLumaDarken:  return destinationY <= sourceY ? below : source
        case BlendLumaLighten: return destinationY >= sourceY ? below : source
        default: return rescaleRgb(below, blendRatio(sourceY, destinationY))
        }
    }

    const Epsilon = 0.000001_f32
    let dstMax   = rgbMax(below)
    let srcMax   = rgbMax(source)
    let dstMin   = rgbMin(below)
    let srcMin   = rgbMin(source)
    let dstRange = dstMax - dstMin
    let srcRange = srcMax - srcMin
    switch mode
    {
    case BlendHue:
        if srcRange > Epsilon
        {
            let saturation = dstMax ? dstRange / dstMax : 0_f32
            let scale      = saturation * dstMax / srcRange
            return rescaleRgb(source, scale, dstMax - srcMax * scale)
        }

        return below

    case BlendSaturation:
        if dstRange > Epsilon
        {
            let saturation = srcMax ? srcRange / srcMax : 0_f32
            let scale      = saturation * dstMax / dstRange
            return rescaleRgb(below, scale, (1 - scale) * dstMax)
        }

        return [dstMax, dstMax, dstMax]

    case BlendColor:
        let dstLight = (dstMin + dstMax) * 0.5
        let srcLight = (srcMin + srcMax) * 0.5
        if Math.abs(srcLight) <= Epsilon or Math.abs(1 - srcLight) <= Epsilon
        {
            return [dstLight, dstLight, dstLight]
        }

        let range  = Math.min(dstLight, 1 - dstLight)
        let scale  = range / Math.min(srcLight, 1 - srcLight)
        let offset = (dstLight > 0.5 ? 1 - 2 * range : 0) + (srcLight > 0.5 ? 2 * range - scale : 0)
        return rescaleRgb(source, scale, offset)

    default:
        if Math.abs(dstMax) > Epsilon
        {
            return rescaleRgb(below, srcMax / dstMax)
        }

        return [srcMax, srcMax, srcMax]
    }
}

private func blendColor(mode: u32, below, source: f32)->f32
{
    switch mode
    {
    case BlendOverlay:      return overlay(below, source)
    case BlendMultiply:     return below * source
    case BlendScreen:       return screen(below, source)
    case BlendDifference:   return Math.abs(below - source)
    case BlendAddition:     return below + source
    case BlendSubtract:     return below - source
    case BlendDarken:       return Math.min(below, source)
    case BlendLighten:      return Math.max(below, source)
    case BlendDivide:       return blendRatio(below, source)
    case BlendDodge:        return blendRatio(below, 1 - source)
    case BlendBurn:         return 1 - blendRatio(1 - below, source)
    case BlendHardLight:    return Math.min(1.0, overlay(source, below))
    case BlendSoftLight:    return (1 - below) * below * source + below * screen(below, source)
    case BlendGrainExtract: return below - source + 0.5
    case BlendGrainMerge:   return below + source - 0.5
    case BlendVividLight:   return vividLight(below, source)
    case BlendPinLight:     return source > 0.5 ? Math.max(below, 2 * (source - 0.5)) : Math.min(below, 2 * source)
    case BlendLinearLight:  return source <= 0.5 ? below + 2 * source - 1 : below + 2 * (source - 0.5)
    case BlendHardMix:      return below + source < 1 ? 0 : 1
    case BlendExclusion:    return 0.5 - 2 * (below - 0.5) * (source - 0.5)
    case BlendLinearBurn:   return below + source - 1
    }

    return source
}

private func isLegacyBlend(mode: u32)->bool
{
    return mode >= 3 and mode <= 21
}

private const LegacyHue        = 11_u32
private const LegacySaturation = 12_u32
private const LegacyColor      = 13_u32
private const LegacyValue      = 14_u32

private func legacyHue(color: [3] f64, maximum, delta: f64)->f64
{
    if maximum == color[0]
    {
        let hue = (color[1] - color[2]) / delta
        return hue < 0 ? hue + 6 : hue
    }

    return maximum == color[1] ? 2 + (color[2] - color[0]) / delta : 4 + (color[0] - color[1]) / delta
}

private func legacyHsvRgb(hue, saturation, value: f64)->[3] f64
{
    if not saturation
    {
        return [value, value, value]
    }

    let sector = cast(u32, hue)
    let part   = hue - cast(f64, sector)
    let low    = value * (1 - saturation)
    let rise   = value * (1 - saturation * (1 - part))
    let fall   = value * (1 - saturation * part)
    switch sector
    {
    case 1: return [fall, value, low]
    case 2: return [low, value, rise]
    case 3: return [low, fall, value]
    case 4: return [rise, low, value]
    case 5: return [value, low, fall]
    }

    return [value, rise, low]
}

private func legacyHslHue(hue, low, high: f64)->f64
{
    let position = hue < 0 ? hue + 6 : (hue > 6 ? hue - 6 : hue)
    if position < 1
    {
        return low + (high - low) * position
    }

    if position < 3
    {
        return high
    }

    return position < 4 ? low + (high - low) * (4 - position) : low
}

private func blendLegacyComponents(mode: u32, below, source: [3] f64)->[3] f64
{
    let belowMax   = Math.max(below[0], Math.max(below[1], below[2]))
    let belowMin   = Math.min(below[0], Math.min(below[1], below[2]))
    let sourceMax  = Math.max(source[0], Math.max(source[1], source[2]))
    let sourceMin  = Math.min(source[0], Math.min(source[1], source[2]))
    let sourceSpan = sourceMax - sourceMin
    if mode == LegacyColor
    {
        let lightness = (belowMax + belowMin) * 0.5
        if not sourceSpan
        {
            return [lightness, lightness, lightness]
        }

        let hue        = legacyHue(source, sourceMax, sourceSpan)
        let saturation = sourceSpan / (sourceMax + sourceMin <= 1 ? sourceMax + sourceMin : 2 - sourceMax - sourceMin)
        let high       = lightness <= 0.5 ? lightness * (1 + saturation) : lightness + saturation - lightness * saturation
        let low        = 2 * lightness - high
        return [legacyHslHue(hue + 2, low, high), legacyHslHue(hue, low, high), legacyHslHue(hue - 2, low, high)]
    }

    let belowSpan = belowMax - belowMin
    let painted   = sourceSpan > 0.0001
    let colored   = belowSpan > 0.0001
    let hue       = mode == LegacyHue and painted ? legacyHue(source, sourceMax, sourceSpan) : (colored ? legacyHue(below, belowMax, belowSpan) : 0)
    let sat       = mode == LegacySaturation ? (painted ? sourceSpan / sourceMax : 0) : (colored ? belowSpan / belowMax : 0)
    return legacyHsvRgb(hue, sat, mode == LegacyValue ? sourceMax : belowMax)
}

private func legacyRatio(numerator, denominator: f32)->f32
{
    if not denominator
    {
        let signs = cast #bit(u32, numerator) ^ cast #bit(u32, denominator)
        return numerator and not (signs >> 31) ? 1 : 0
    }

    return Math.saturate(numerator / denominator)
}

private const LegacyMidpoint = 128.0_f32 / 255.0_f32

private func legacyHardLight(below, source: f32)->f32
{
    if source <= LegacyMidpoint
    {
        return Math.min(1, below * (2 * source))
    }

    let upper = cast(f64, 2 * (source - LegacyMidpoint))
    return Math.min(1, 1 - cast(f32, (1 - cast(f64, below)) * (1 - upper)))
}

private func blendLegacyColor(mode: u32, below, source: f32)->f32
{
    switch mode
    {
    case 3:     return below * source
    case 4:     return screen(below, source)
    case 5, 19: return blendColor(BlendSoftLight, below, source)
    case 6:     return Math.abs(below - source)
    case 7:     return Math.saturate(below + source)
    case 8:     return Math.saturate(below - source)
    case 9:     return Math.min(below, source)
    case 10:    return Math.max(below, source)
    case 15:    return legacyRatio(below, source)
    case 16:    return legacyRatio(below, 1 - source)
    case 17:    return 1 - legacyRatio(1 - below, source)
    case 18:    return legacyHardLight(below, source)
    case 20:    return Math.saturate(below - source + LegacyMidpoint)
    case 21:    return Math.saturate(below + source - LegacyMidpoint)
    }

    return source
}

// A relative step keeps interpolation accuracy uniform from black to white.
private const EncodedIndexBits  = 15
private const EncodedIndexBase  = 118_u32 << 23     // IEEE-754 representation of 2^-9.
private const EncodedIndexCount = 9 * (1 << (23 - EncodedIndexBits))

private func makeEncodedSamples()->[EncodedIndexCount + 1] f32
{
    var result: #returntype
    for index in result.count
    {
        let bits = EncodedIndexBase + (cast(u32, index) << EncodedIndexBits)
        result[index] = toEncoded(cast #bit(f32, bits))
    }

    return result
}

private const EncodedSamples = #run makeEncodedSamples()

#[Swag.Inline]
private func interpolateEncoded(value: f32)->f32
{
    if value <= 0.0031308 or value >= 1
    {
        return toEncoded(value)
    }

    let index = cast #bit(u32, value) - EncodedIndexBase
    let cell  = index >> EncodedIndexBits
    let ratio = cast(f32, index & ((1 << EncodedIndexBits) - 1)) / (1 << EncodedIndexBits)
    return EncodedSamples[cell] + ratio * (EncodedSamples[cell + 1] - EncodedSamples[cell])
}

private const LinearSampleCount = 2048

private func makeLinearSamples()->[LinearSampleCount + 1] f32
{
    var result: #returntype
    for index in result.count
    {
        result[index] = toLinear(cast(f32, index) / LinearSampleCount)
    }

    return result
}

private const LinearSamples = #run makeLinearSamples()

#[Swag.Inline]
private func interpolateLinear(value: f32)->f32
{
    if value <= 0.04045 or value >= 1
    {
        return toLinear(value)
    }

    let index = value * LinearSampleCount
    let cell  = cast(u32, index)
    let ratio = index - cast(f32, cell)
    return LinearSamples[cell] + ratio * (LinearSamples[cell + 1] - LinearSamples[cell])
}

#[Swag.Inline]
private func convertBlendColor(value: f32, linear, interpolate: bool)->f32
{
    if interpolate
    {
        return linear ? interpolateLinear(value) : interpolateEncoded(value)
    }

    return linear ? toLinear(value) : toEncoded(value)
}

#[Swag.Inline]
private func blendModernColor!{T}(value: T, source, below: f32, paint: *const Paint, sourceLinear, targetLinear: bool)->f32
{
    if paint.linearBlend == targetLinear
    {
        return blendColor(paint.blend, below, source)
    }

    let blendBelow = convertBlendColor(below, paint.linearBlend, paint.interpolateBlend)
    let blendAbove = sampleColor(value, sourceLinear, paint.linearBlend)
    if paint.blend == BlendHardMix and
       targetLinear and
       Math.abs(blendBelow + blendAbove - 1) <= 0.000001
    {
        // Complementary encoded bytes meet exactly at the discontinuous blend threshold.
        let belowByte  = linearByte(below)
        let sourceByte = linearByte(source)
        if SrgbToLinear[belowByte] == below and SrgbToLinear[sourceByte] == source
        {
            return cast(u32, belowByte) + sourceByte < 255 ? 0 : 1
        }
    }

    let blended = blendColor(paint.blend, blendBelow, blendAbove)
    return convertBlendColor(blended, targetLinear, paint.interpolateBlend)
}

private func blendComponentColors!{T}(target: *const ([4] f32), values: [4] T, paint: *const Paint, sourceLinear, targetLinear: bool)->[3] f32
{
    let blendLinear = paint.linearBlend
    var below, source: [3] f32
    for channel in 3
    {
        let color = (deref target)[channel]
        below[channel]  = blendLinear == targetLinear ? color : convertBlendColor(color, blendLinear, false)
        source[channel] = sampleColor(values[channel], sourceLinear, blendLinear)
    }

    var result = blendRgbComponents(paint.blend, below, source)
    if blendLinear != targetLinear
    {
        for channel in 3
        {
            result[channel] = convertBlendColor(result[channel], targetLinear, false)
        }
    }

    return result
}

private func blendSourceClip!{T}(target: *[4] f32, values: [4] T, mask: f32, paint: *const Paint, sourceLinear, targetLinear: bool)
{
    let backdrop  = (deref target)[3]
    let intersect = paint.sourceClip == .Intersection
    var alpha     = coverageSample(values[3]) * paint.opacity * mask
    if intersect
    {
        alpha *= backdrop
    }

    if not alpha
    {
        deref target = [0_f32, 0, 0, 0]
        return
    }

    var componentColors: [3] f32
    if paint.componentBlend and backdrop
    {
        componentColors = blendComponentColors(target, values, paint, sourceLinear, targetLinear)
    }

    for channel in 3
    {
        let source = sampleColor(values[channel], sourceLinear, targetLinear)
        if paint.modern and backdrop
        {
            let blended = paint.componentBlend ? componentColors[channel] : blendModernColor(values[channel], source, (deref target)[channel], paint, sourceLinear, targetLinear)
            (deref target)[channel] = intersect ? blended : blended * backdrop + source * (1 - backdrop)
        }
        else
        {
            (deref target)[channel] = source
        }
    }

    (deref target)[3] = alpha
}

private func blendModernPixel!{T, COMPONENTS: bool}(target: *[4] f32, values: [4] T, alpha: f32, paint: *const Paint, sourceLinear, targetLinear: bool)
{
    let backdrop = (deref target)[3]
    if not backdrop and paint.clipBackdrop
    {
        return
    }

    let combined = paint.clipBackdrop ? backdrop : alpha + backdrop * (1 - alpha)
    let ratio    = paint.clipBackdrop ? alpha : alpha / combined
    var componentColors: [3] f32
    #static if COMPONENTS
    {
        if backdrop
        {
            componentColors = blendComponentColors(target, values, paint, sourceLinear, targetLinear)
        }
    }

    for channel in 3
    {
        let source = sampleColor(values[channel], sourceLinear, targetLinear)
        if not backdrop
        {
            (deref target)[channel] = source
            continue
        }

        let below  = (deref target)[channel]
        let result = COMPONENTS ? componentColors[channel] : blendModernColor(values[channel], source, below, paint, sourceLinear, targetLinear)

        if paint.clipBackdrop
        {
            (deref target)[channel] = result * ratio + below * (1 - ratio)
        }
        else
        {
            let overlap = source + backdrop * (result - source)
            (deref target)[channel] = below + ratio * (overlap - below)
        }
    }

    (deref target)[3] = combined
}

private func blendColorErasePixel!{T}(target: *[4] f32, values: [4] T, mask: f32, paint: *const Paint, sourceLinear, targetLinear: bool)
{
    let sourceAlpha = coverageSample(values[3]) * paint.opacity * mask
    let backdrop    = (deref target)[3]
    let blendLinear = paint.linearBlend
    var source, belowBlend, sourceBlend, mixed: [3] f32
    var remaining: f32
    for channel in 3
    {
        let below = (deref target)[channel]
        source[channel]      = sampleColor(values[channel], sourceLinear, targetLinear)
        belowBlend[channel]  = blendLinear == targetLinear ? below : convertBlendColor(below, blendLinear, false)
        sourceBlend[channel] = sampleColor(values[channel], sourceLinear, blendLinear)
        if sourceAlpha and backdrop
        {
            let base       = Math.saturate(belowBlend[channel])
            let erase      = Math.saturate(sourceBlend[channel])
            let difference = base - erase
            if Math.abs(difference) > 0.000001
            {
                let fraction = difference > 0 ? difference / (1 - erase) : -difference / erase
                remaining = Math.max(remaining, fraction)
            }
        }
    }

    if remaining > 0.000001
    {
        let inverse = 1 / remaining
        for channel in 3
        {
            let color = sourceBlend[channel] + (belowBlend[channel] - sourceBlend[channel]) * inverse
            mixed[channel] = blendLinear == targetLinear ? color : convertBlendColor(color, targetLinear, false)
        }
    }

    var alpha: f32
    if paint.sourceClip == .Intersection
    {
        alpha = backdrop * sourceAlpha * remaining
        for channel in 3
        {
            (deref target)[channel] = mixed[channel]
        }
    }
    else if paint.sourceClip == .Layer
    {
        let overlap  = backdrop * remaining
        let fraction = 1 - backdrop + overlap
        alpha = sourceAlpha * fraction
        let weight = fraction ? overlap / fraction : 0_f32
        for channel in 3
        {
            (deref target)[channel] = mixed[channel] * weight + source[channel] * (1 - weight)
        }
    }
    else if paint.clipBackdrop
    {
        let overlap  = sourceAlpha * remaining
        let fraction = 1 - sourceAlpha + overlap
        alpha = backdrop * fraction
        if overlap and fraction
        {
            let weight = overlap / fraction
            for channel in 3
            {
                (deref target)[channel] = mixed[channel] * weight + (deref target)[channel] * (1 - weight)
            }
        }
    }
    else
    {
        alpha = backdrop + sourceAlpha - (2 - remaining) * backdrop * sourceAlpha
        if sourceAlpha and alpha
        {
            if not backdrop
            {
                for channel in 3
                {
                    (deref target)[channel] = source[channel]
                }
            }
            else
            {
                let ratio        = backdrop / alpha
                let sourceWeight = 1 / backdrop - 1
                for channel in 3
                {
                    let below = (deref target)[channel]
                    (deref target)[channel] = ratio * (sourceAlpha * (remaining * mixed[channel] + sourceWeight * source[channel] - below) + below)
                }
            }
        }
    }

    if not alpha
    {
        deref target = [0_f32, 0, 0, 0]
    }
    else
    {
        (deref target)[3] = alpha
    }
}

private func blendAlphaPixel!{T}(target: *[4] f32, values: [4] T, mask: f32, paint: *const Paint, sourceLinear, targetLinear: bool)
{
    if paint.blend == BlendColorErase
    {
        blendColorErasePixel(target, values, mask, paint, sourceLinear, targetLinear)
        return
    }

    let source     = coverageSample(values[3]) * paint.opacity * mask
    let backdrop   = (deref target)[3]
    let onlySource = paint.sourceClip == .Layer
    let intersect  = paint.sourceClip == .Intersection
    var alpha, weight: f32
    switch paint.blend
    {
    case BlendErase:
        if onlySource
        {
            alpha  = (1 - backdrop) * source
            weight = 1
        }
        else if paint.clipBackdrop
        {
            alpha = (1 - source) * backdrop
        }
        else if not intersect
        {
            alpha = backdrop + source - 2 * backdrop * source
            if alpha
            {
                weight = (1 - backdrop) * source / alpha
            }
        }

    case BlendSplit:
        if onlySource
        {
            alpha  = Math.max(source - backdrop, 0)
            weight = 1
        }
        else if paint.clipBackdrop
        {
            alpha = Math.max(backdrop - source, 0)
        }
        else if not intersect
        {
            alpha  = Math.abs(backdrop - source)
            weight = source > backdrop ? 1 : 0
        }

    case BlendMerge:
        if intersect
        {
            alpha  = Math.max(source - (1 - backdrop), 0)
            weight = 1
        }
        else if onlySource
        {
            alpha  = source
            weight = 1
        }
        else if paint.clipBackdrop
        {
            alpha = backdrop
            let overlap = source - (1 - backdrop)
            if overlap > 0 and alpha
            {
                weight = overlap / alpha
            }
        }
        else
        {
            alpha = Math.min(backdrop, 1 - source) + source
            if alpha
            {
                weight = source / alpha
            }
        }
    }

    if not alpha
    {
        deref target = [0_f32, 0, 0, 0]
        return
    }

    if weight
    {
        for channel in 3
        {
            let above = sampleColor(values[channel], sourceLinear, targetLinear)
            let below = (deref target)[channel]
            (deref target)[channel] = paint.blend == BlendMerge ? below + (above - below) * weight : above * weight + below * (1 - weight)
        }
    }

    (deref target)[3] = alpha
}

#[Swag.Inline]
private func dissolveCoverage!{T}(alpha: T, opacity, mask: f32, random: *DissolveRandom)->bool
{
    return cast(f32, random.nextSample()) < coverageSample(alpha) * opacity * 255 * mask
}

private func blendDissolvePixel!{T}(target: *[4] f32, values: [4] T, mask: f32, paint: *const Paint, random: *DissolveRandom, sourceLinear, targetLinear: bool)
{
    if dissolveCoverage(values[3], paint.opacity, mask, random)
    {
        for channel in 3
        {
            (deref target)[channel] = sampleColor(values[channel], sourceLinear, targetLinear)
        }

        if not paint.clipBackdrop and paint.sourceClip != .Intersection
        {
            (deref target)[3] = 1
        }
    }
    else if paint.sourceClip != .None
    {
        deref target = [0_f32, 0, 0, 0]
    }
}

private func blendPixel!{T}(target: *[4] f32, values: [4] T, mask: f32, paint: *const Paint, sourceLinear, targetLinear: bool)
{
    if paint.alphaBlend
    {
        blendAlphaPixel(target, values, mask, paint, sourceLinear, targetLinear)
        return
    }

    if paint.sourceClip != .None
    {
        blendSourceClip(target, values, mask, paint, sourceLinear, targetLinear)
        return
    }

    let coverage = coverageSample(values[3])
    if paint.modern
    {
        let alpha = coverage * paint.opacity * mask
        if alpha
        {
            if paint.componentBlend
            {
                blendModernPixel!{T, true}(target, values, alpha, paint, sourceLinear, targetLinear)
            }
            else
            {
                blendModernPixel!{T, false}(target, values, alpha, paint, sourceLinear, targetLinear)
            }
        }

        return
    }

    let backdrop = (deref target)[3]
    var weight, combined: f32
    if paint.blend
    {
        let overlap = Math.min(coverage, backdrop) * paint.opacity * mask
        if not overlap
        {
            return
        }

        weight   = overlap / (backdrop + (1 - backdrop) * overlap)
        combined = backdrop
    }
    else
    {
        let alpha = coverage * paint.opacity * mask
        if not alpha
        {
            return
        }

        combined = paint.clipBackdrop ? backdrop : alpha + backdrop - alpha * backdrop
        if not combined
        {
            return
        }

        weight = paint.clipBackdrop ? alpha : alpha / combined
    }

    if weight == 1 and not paint.blend
    {
        for channel in 3
        {
            (deref target)[channel] = sampleColor(values[channel], sourceLinear, targetLinear)
        }

        (deref target)[3] = combined
        return
    }

    let previous = 1 - weight
    if paint.blend >= LegacyHue and paint.blend <= LegacyValue
    {
        var below, source: [3] f64
        for channel in 3
        {
            below[channel]  = cast(f64, (deref target)[channel])
            source[channel] = cast(f64, sampleColor(values[channel], sourceLinear, targetLinear))
        }

        let result = blendLegacyComponents(paint.blend, below, source)
        for channel in 3
        {
            (deref target)[channel] = cast(f32, result[channel] * cast(f64, weight) + cast(f64, (deref target)[channel] * previous))
        }

        return
    }

    for channel in 3
    {
        let source = sampleColor(values[channel], sourceLinear, targetLinear)
        let below  = (deref target)[channel]
        let result = blendLegacyColor(paint.blend, below, source)
        (deref target)[channel] = result * weight + below * previous
    }

    (deref target)[3] = combined
}

// Returns `width` bytes of the byte plane `plane` of a planar tile, from the pixel `pixel`.
#[Swag.Inline]
private func planeRow(tile: *const Tile, pixel, plane, width: u64)->[..] const u8
    where result from tile
{
    let start = pixel + plane * tile.planeStride
    return tile.data[start until start + width]
}

// A sole unmasked layer at unit opacity can be reoriented and interleaved directly.
private func writePlanarRow!{HAS_ALPHA: bool}(tile: *const Tile, pixel, width: u64, output: [..] u8)
{
    using Math.Simd
    let red   = planeRow(tile, pixel, 0, width)
    let green = planeRow(tile, pixel, 1, width)
    let blue  = planeRow(tile, pixel, 2, width)
    let alpha = HAS_ALPHA ? planeRow(tile, pixel, 3, width) : red
    let zero  = splat(0_u8)
    var x: u64
    while width - x >= 16
    {
        let values = HAS_ALPHA ? Slice.loadAt!{U8x16}(alpha, x) : splat(255_u8)
        let absent = values == zero
        let r      = select(absent, zero, Slice.loadAt!{U8x16}(red, x))
        let g      = select(absent, zero, Slice.loadAt!{U8x16}(green, x))
        let b      = select(absent, zero, Slice.loadAt!{U8x16}(blue, x))
        PackedPixel.storeQuads16(output[x * 4 until x * 4 + 64], r, g, b, values)
        x += 16
    }

    for i in x until width
    {
        let coverage = HAS_ALPHA ? alpha[i] : 255_u8
        if coverage
        {
            let dest = output[i * 4 until i * 4 + 4]
            dest[0] = red[i]
            dest[1] = green[i]
            dest[2] = blue[i]
            dest[3] = coverage
        }
    }
}

private func normalizeBytes()->[256] f32
{
    var result: #returntype
    for i in result.count
    {
        result[i] = cast(f32, i) / 255.0
    }

    return result
}

private const ByteSamples = #run normalizeBytes()

private func writeNormalPlanarFloatRow!{HAS_ALPHA: bool}(tile: *const Tile, pixel, width: u64, output: [..] [4] f32, first, linear: bool)
{
    let red   = planeRow(tile, pixel, 0, width)
    let green = planeRow(tile, pixel, 1, width)
    let blue  = planeRow(tile, pixel, 2, width)
    let alpha = HAS_ALPHA ? planeRow(tile, pixel, 3, width) : red
    let samples: *const ([256] f32) = linear ? ref SrgbToLinear : ref ByteSamples
    for x in width
    {
        let coverage = HAS_ALPHA ? alpha[x] : 255_u8
        if not coverage
        {
            continue
        }

        let r     = (deref samples)[red[x]]
        let g     = (deref samples)[green[x]]
        let b     = (deref samples)[blue[x]]
        let a     = ByteSamples[coverage]
        let target: *[4] f32 = ref output[x]
        let below = (deref target)[3]
        if first or coverage == 255 or not below
        {
            deref target = [r, g, b, a]
        }
        else
        {
            let combined  = a + below - a * below
            let weight    = a / combined
            let remaining = 1 - weight
            (deref target)[0] = r * weight + (deref target)[0] * remaining
            (deref target)[1] = g * weight + (deref target)[1] * remaining
            (deref target)[2] = b * weight + (deref target)[2] * remaining
            (deref target)[3] = combined
        }
    }
}

private func labRootValues(inverse: bool)->[LabRootCells + 1] f32
{
    var result: #returntype
    for index in result.count
    {
        result[index] = cast(f32, inverse ? LabRootSamples[index].inverse : LabRootSamples[index].root)
    }

    return result
}

private const LabRoot32    = #run labRootValues(false)
private const LabInverse32 = #run labRootValues(true)

private func srgbWords()->[SrgbBuckets + 1] s32
{
    var result: #returntype
    for index in result.count
    {
        result[index] = cast(s32, SrgbBytes[index])
    }

    return result
}

private const SrgbWords = #run srgbWords()

// Returns four values of a table. An index past its end reads the last one.
#[Swag.Inline]
private func gatherWords!{N: u64}(values: *const ([N] s32), indices: Math.Simd.U32x4)->Math.Simd.S32x4
{
    let bounded = Swag.min(indices, Math.Simd.splat(cast(u32, N - 1)))
    #[Swag.Trusted("Each index is below the count of the table")]
    {
        return Swag.vecGather(cast([*] const s32, values), bounded)
    }
}

#[Swag.Inline]
private func gatherFloat!{N: u64}(values: *const ([N] f32), indices: Math.Simd.U32x4)->Math.Simd.F32x4
{
    let bounded = Swag.min(indices, Math.Simd.splat(cast(u32, N - 1)))
    #[Swag.Trusted("Each index is below the count of the table, and any bytes make a valid number")]
    {
        return cast #bit(Math.Simd.F32x4, Swag.vecGather(cast([*] const s32, values), bounded))
    }
}

// Converts the bytes at the offsets 0, `STRIDE`, 2 * `STRIDE` and 3 * `STRIDE` of `source` to linear light.
#[Swag.Inline]
private func linearFour!{STRIDE: u64}(source: [..] const u8, offset: u64)->Math.Simd.F32x4
{
    let bytes   = source[offset until offset + 3 * STRIDE + 1]
    let indices = cast(Math.Simd.U32x4, [cast(u32, bytes[0]), cast(u32, bytes[STRIDE]), cast(u32, bytes[STRIDE * 2]), cast(u32, bytes[STRIDE * 3])])
    #[Swag.Trusted("Each index is a byte, and the table has a value for each one")]
    {
        return cast #bit(Math.Simd.F32x4, Swag.vecGather(cast([*] const s32, SrgbToLinear.buffer), indices))
    }
}

#[Swag.Inline]
private func labCurveFour(value: Math.Simd.F32x4)->Math.Simd.F32x4
{
    using Math.Simd
    const Base      = 120_u32 << 23
    const Threshold = cast(f32, LabDelta * LabDelta * LabDelta)
    let bounded  = Swag.min(Swag.max(value, splat(Threshold)), splat(1_f32))
    let bits     = cast #bit(U32x4, bounded)
    let index    = (bits - Base) >> 15
    let sampled  = cast #bit(F32x4, splat(Base) + (index << 15))
    let fraction = (value - sampled) * gatherFloat(ref LabInverse32, index)
    let cubic    = gatherFloat(ref LabRoot32, index) * (1 + fraction * (1.0 / 3.0 + fraction * (-1.0 / 9.0 + fraction * (5.0 / 81.0))))
    let linear   = value * cast(f32, 1 / (3 * LabDelta * LabDelta)) + 4.0 / 29.0
    return Swag.vecSelect(value > splat(Threshold), cubic, linear)
}

#[Swag.Inline]
private func labInverseFour(value: Math.Simd.F32x4)->Math.Simd.F32x4
{
    return Swag.vecSelect(value > Math.Simd.splat(cast(f32, LabDelta)), value * value * value, (value - 4.0 / 29.0) * cast(f32, 3 * LabDelta * LabDelta))
}

#[Swag.Inline]
private func linearBytesFour(values, tolerance: Math.Simd.F32x4)->struct {bytes: Math.Simd.U32x4, nearBoundary: Math.Simd.U32x4}
{
    using Math.Simd
    let clamped        = Math.saturate(values)
    let index          = cast #bit(U32x4, Swag.vecTruncToS32(clamped * SrgbBuckets))
    let candidate      = cast #bit(U32x4, gatherWords(ref SrgbWords, index))
    let threshold      = gatherFloat(ref SrgbThresholds, candidate)
    let roundUp        = (candidate < splat(255_u32)) & (clamped >= threshold)
    let adjacent       = Swag.vecSelect(roundUp, candidate + 1_u32, Swag.max(candidate, splat(1_u32)) - 1_u32)
    let otherThreshold = gatherFloat(ref SrgbThresholds, adjacent)
    let difference     = Swag.min(Swag.abs(clamped - threshold), Swag.abs(clamped - otherThreshold))
    return {candidate + (roundUp & 1_u32), difference <= tolerance}
}

private func writePackedLabColorPixel(pixel: [..] u8, prior: u32, red, green, blue: u8, opacity, remaining: f32)
{
    let below: [3] f32 = [SrgbToLinear[prior & 255], SrgbToLinear[(prior >> 8) & 255], SrgbToLinear[(prior >> 16) & 255]]
    let above: [3] f32 = [SrgbToLinear[red], SrgbToLinear[green], SrgbToLinear[blue]]
    let mixed = blendLab(BlendLchColor, below, above)
    for channel in 3
    {
        pixel[channel] = linearByte(mixed[channel] * opacity + below[channel] * remaining)
    }
}

private func writePackedLabColorRow(tile: *const Tile, column, width: u64, output: [..] u8, opacity: f32)
{
    using Math.Simd
    let red       = planeRow(tile, column, 0, width)
    let green     = planeRow(tile, column, 1, width)
    let blue      = planeRow(tile, column, 2, width)
    let remaining = 1 - opacity
    let blocks    = width / 4
    for block in blocks
    {
        let at      = block * 4
        let pixel   = output[at * 4 until at * 4 + 16]
        let r       = linearFour!{1}(red, at)
        let g       = linearFour!{1}(green, at)
        let b       = linearFour!{1}(blue, at)
        let dstR    = linearFour!{4}(pixel, 0)
        let dstG    = linearFour!{4}(pixel, 1)
        let dstB    = linearFour!{4}(pixel, 2)
        let sourceX = labCurveFour((r * 0.4360348582 + g * 0.3851166666 + b * 0.1430513710) / cast(f32, WhiteX))
        let sourceY = labCurveFour(r * 0.2224879400 + g * 0.7169038389 + b * 0.0606082572)
        let sourceZ = labCurveFour((r * 0.0139158843 + g * 0.0970605090 + b * 0.7139289379) / cast(f32, WhiteZ))
        let dstY    = labCurveFour(dstR * 0.2224879400 + dstG * 0.7169038389 + dstB * 0.0606082572)
        let fx      = dstY + (sourceX - sourceY)
        let fz      = dstY + (sourceZ - sourceY)
        let x       = labInverseFour(fx) * cast(f32, WhiteX)
        let y       = labInverseFour(dstY)
        let z       = labInverseFour(fz) * cast(f32, WhiteZ)

        // Cubic conversion error grows with the square of the Lab coordinates.
        let magnitude = Swag.max(splat(cast(f32, LabDelta)), Swag.max(dstY, Swag.max(Swag.abs(fx), Swag.abs(fz))))
        let tolerance = 0.000001 + 0.000034 * magnitude * magnitude
        let outR      = linearBytesFour((3.13427555 * x - 1.61727657 * y - 0.49072405 * z) * opacity + dstR * remaining, tolerance)
        let outG      = linearBytesFour((-0.97879354 * x + 1.91616041 * y + 0.03345237 * z) * opacity + dstG * remaining, tolerance)
        let outB      = linearBytesFour((0.07197633 * x - 0.22898311 * y + 1.40571687 * z) * opacity + dstB * remaining, tolerance)
        let packed    = outR.bytes | (outG.bytes << 8) | (outB.bytes << 16) | splat(0xFF00_0000_u32)
        var ambiguous = Swag.vecMask(outR.nearBoundary | outG.nearBoundary | outB.nearBoundary)
        if ambiguous
        {
            // Resolve quantization boundaries with the same conversion as the general renderer.
            let previous = cast #bit([4] u32, Slice.loadAt!{U32x4}(pixel))
            Slice.storeAt(pixel, 0, packed)
            while ambiguous
            {
                let lane   = cast(u64, Swag.trailingZeros(ambiguous))
                let sample = at + lane
                writePackedLabColorPixel(pixel[lane * 4 until lane * 4 + 4], previous[lane], red[sample], green[sample], blue[sample], opacity, remaining)
                ambiguous &= ambiguous - 1
            }
        }
        else
        {
            Slice.storeAt(pixel, 0, packed)
        }
    }

    for at in blocks * 4 until width
    {
        let pixel = output[at * 4 until at * 4 + 4]
        let prior = Slice.loadAt!{u32}(pixel)
        writePackedLabColorPixel(pixel, prior, red[at], green[at], blue[at], opacity, remaining)
    }
}

private func writePackedBlendRow(tile: *const Tile, column, width: u64, output: [..] u8, table: *const ([65536] u8))
{
    let red   = planeRow(tile, column, 0, width)
    let green = planeRow(tile, column, 1, width)
    let blue  = planeRow(tile, column, 2, width)
    for x in width
    {
        let pixel = output[x * 4 until x * 4 + 4]
        pixel[0] = (deref table)[(cast(u32, pixel[0]) << 8) | red[x]]
        pixel[1] = (deref table)[(cast(u32, pixel[1]) << 8) | green[x]]
        pixel[2] = (deref table)[(cast(u32, pixel[2]) << 8) | blue[x]]
    }
}

#[Swag.Inline]
private func writeWordQuads8(target: [..] u8, r, g, b, a: Math.Simd.U16x8)
{
    using Math.Simd
    let rgLow  = cast #bit(U32x4, interleaveLow(r, g))
    let rgHigh = cast #bit(U32x4, interleaveHigh(r, g))
    let baLow  = cast #bit(U32x4, interleaveLow(b, a))
    let baHigh = cast #bit(U32x4, interleaveHigh(b, a))
    Slice.storeAt(target, 0, cast #bit(U16x8, interleaveLow(rgLow, baLow)))
    Slice.storeAt(target, 16, cast #bit(U16x8, interleaveHigh(rgLow, baLow)))
    Slice.storeAt(target, 32, cast #bit(U16x8, interleaveLow(rgHigh, baHigh)))
    Slice.storeAt(target, 48, cast #bit(U16x8, interleaveHigh(rgHigh, baHigh)))
}

private func writePlanarWords!{COLOR: bool, HAS_ALPHA: bool}(tile: *const Tile, column, width: u64, output: [..] u8)
{
    using Math.Simd
    let redHigh   = planeRow(tile, column, 0, width)
    let redLow    = planeRow(tile, column, 1, width)
    let greenHigh = COLOR ? planeRow(tile, column, 2, width) : redHigh
    let greenLow  = COLOR ? planeRow(tile, column, 3, width) : redLow
    let blueHigh  = COLOR ? planeRow(tile, column, 4, width) : redHigh
    let blueLow   = COLOR ? planeRow(tile, column, 5, width) : redLow
    let alphaHigh = HAS_ALPHA ? planeRow(tile, column, COLOR ? 6 : 2, width) : redHigh
    let alphaLow  = HAS_ALPHA ? planeRow(tile, column, COLOR ? 7 : 3, width) : redLow
    let zero      = splat(0_u16)
    let full      = splat(65535_u16)
    var x: u64
    while width - x >= 16
    {
        let redLo   = Slice.loadAt!{U8x16}(redLow, x)
        let redHi   = Slice.loadAt!{U8x16}(redHigh, x)
        let greenLo = Slice.loadAt!{U8x16}(greenLow, x)
        let greenHi = Slice.loadAt!{U8x16}(greenHigh, x)
        let blueLo  = Slice.loadAt!{U8x16}(blueLow, x)
        let blueHi  = Slice.loadAt!{U8x16}(blueHigh, x)
        let aLo     = HAS_ALPHA ? Slice.loadAt!{U8x16}(alphaLow, x) : splat(255_u8)
        let aHi     = HAS_ALPHA ? Slice.loadAt!{U8x16}(alphaHigh, x) : splat(255_u8)
        let a0      = HAS_ALPHA ? cast #bit(U16x8, interleaveLow(aLo, aHi)) : full
        let a1      = HAS_ALPHA ? cast #bit(U16x8, interleaveHigh(aLo, aHi)) : full
        let empty0  = a0 == zero
        let empty1  = a1 == zero
        let r0      = select(empty0, zero, cast #bit(U16x8, interleaveLow(redLo, redHi)))
        let r1      = select(empty1, zero, cast #bit(U16x8, interleaveHigh(redLo, redHi)))
        let g0      = select(empty0, zero, cast #bit(U16x8, interleaveLow(greenLo, greenHi)))
        let g1      = select(empty1, zero, cast #bit(U16x8, interleaveHigh(greenLo, greenHi)))
        let b0      = select(empty0, zero, cast #bit(U16x8, interleaveLow(blueLo, blueHi)))
        let b1      = select(empty1, zero, cast #bit(U16x8, interleaveHigh(blueLo, blueHi)))
        writeWordQuads8(output[x * 8 until x * 8 + 64], r0, g0, b0, a0)
        writeWordQuads8(output[x * 8 + 64 until x * 8 + 128], r1, g1, b1, a1)
        x += 16
    }

    for i in x until width
    {
        let coverage = HAS_ALPHA ? (cast(u16, alphaHigh[i]) << 8) | alphaLow[i] : 65535_u16
        if coverage
        {
            let dest = output[i * 8 until i * 8 + 8]
            Slice.storeAt(dest, 0, (cast(u16, redHigh[i]) << 8) | redLow[i])
            Slice.storeAt(dest, 2, (cast(u16, greenHigh[i]) << 8) | greenLow[i])
            Slice.storeAt(dest, 4, (cast(u16, blueHigh[i]) << 8) | blueLow[i])
            Slice.storeAt(dest, 6, coverage)
        }
    }
}

private func writeDissolvePlanarRow!{HAS_ALPHA: bool}(tile: *const Tile, column, width: u64, output: [..] u8, opacity: f32, random: *DissolveRandom, keepAlpha: bool)
{
    let red      = planeRow(tile, column, 0, width)
    let green    = planeRow(tile, column, 1, width)
    let blue     = planeRow(tile, column, 2, width)
    let alpha    = HAS_ALPHA ? planeRow(tile, column, 3, width) : red
    let strength = opacity * 255
    for x in width
    {
        let coverage = HAS_ALPHA ? normalize(alpha[x]) * opacity * 255 : strength
        if cast(f32, random.nextSample()) < coverage
        {
            let pixel = output[x * 4 until x * 4 + 4]
            pixel[0] = red[x]
            pixel[1] = green[x]
            pixel[2] = blue[x]
            if not keepAlpha
            {
                pixel[3] = 255
            }
        }
    }
}

private func writeMultiplyPlanarRow!{HAS_ALPHA: bool}(tile: *const Tile, pixel, width: u64, output: [..] [4] f32, opacity: f32, linear: bool)
{
    let red   = planeRow(tile, pixel, 0, width)
    let green = planeRow(tile, pixel, 1, width)
    let blue  = planeRow(tile, pixel, 2, width)
    let alpha = HAS_ALPHA ? planeRow(tile, pixel, 3, width) : red
    let samples: *const ([256] f32) = linear ? ref SrgbToLinear : ref ByteSamples
    for x in width
    {
        let coverage         = HAS_ALPHA ? ByteSamples[alpha[x]] * opacity : opacity
        let target: *[4] f32 = ref output[x]
        if not coverage or not (deref target)[3]
        {
            continue
        }

        let remaining = 1 - coverage
        let belowR    = (deref target)[0]
        let belowG    = (deref target)[1]
        let belowB    = (deref target)[2]
        (deref target)[0] = belowR * (deref samples)[red[x]] * coverage + belowR * remaining
        (deref target)[1] = belowG * (deref samples)[green[x]] * coverage + belowG * remaining
        (deref target)[2] = belowB * (deref samples)[blue[x]] * coverage + belowB * remaining
    }
}

private func clearOutsideLayer(canvas: *Canvas, layer: *const Layer)
{
    let width  = cast(s64, canvas.width)
    let height = cast(s64, canvas.height)
    let x      = cast(s64, layer.x) - canvas.x
    let y      = cast(s64, layer.y) - canvas.y
    let minX   = cast(u64, Math.clamp(x, 0, width))
    let maxX   = cast(u64, Math.clamp(x + layer.width, 0, width))
    let minY   = cast(u64, Math.clamp(y, 0, height))
    let maxY   = cast(u64, Math.clamp(y + layer.height, 0, height))
    if minX == maxX or minY == maxY
    {
        Slice.clear(canvas.pixels)
        return
    }

    let rowBegin = canvas.height - maxY
    let rowEnd   = canvas.height - minY
    Slice.clear(canvas.pixels[until rowBegin * canvas.width])
    Slice.clear(canvas.pixels[rowEnd * canvas.width until canvas.height * canvas.width])
    for row in rowBegin until rowEnd
    {
        let pixels = canvas.pixels[row * canvas.width until (row + 1) * canvas.width]
        Slice.clear(pixels[until minX])
        Slice.clear(pixels[maxX to])
    }
}

private struct SelectionCoverage
{
    samples: Array!{f32}
    x, y:    s64
    width:   u64
}

private impl SelectionCoverage
{
    // Returns the samples of the canvas row `y`, or an empty slice when nothing is selected.
    mtd const row(y: s64)->[..] const f32
        where result from .samples
    {
        if not .samples.count
        {
            return []
        }

        let start = cast(u64, y - .y) * .width
        return .samples[start until start + .width]
    }
}

private func readSelectionCoverage!{T}(bytes: [..] const u8, layout: *const Layout, layer: *const Layer, canvas: *const Canvas, options: DecodeOptions, zlib: maybe *Compress.ZLib, workBytes: u64)->SelectionCoverage fail
    where zlib keeps bytes
{
    let x      = Math.max(canvas.x, cast(s64, layer.x))
    let y      = Math.max(canvas.y, cast(s64, layer.y))
    let right  = Math.min(canvas.x + cast(s64, canvas.width), cast(s64, layer.x) + layer.width)
    let bottom = Math.min(canvas.y + cast(s64, canvas.height), cast(s64, layer.y) + layer.height)
    var coverage: SelectionCoverage
    if x >= right or y >= bottom
    {
        return #move coverage
    }

    let hierarchy = try maskHierarchy(bytes, layer.selection, layout.offsetBytes, layout.width, layout.height)
    let level     = try TileLevel.read(bytes, hierarchy, layout.offsetBytes, layout.width, layout.height, layout.sampleBytes)
    if not level.populated
    {
        return #move coverage
    }

    coverage.x     = x - canvas.x
    coverage.y     = y - canvas.y
    coverage.width = cast(u64, right - x)
    let count = coverage.width * cast(u64, bottom - y)
    if options.maxDecodedBytes and count > (options.maxDecodedBytes - workBytes) / #sizeof(f32)
    {
        fail UnsupportedFormatError{"XCF floating selection exceeds the decoded byte limit"}
    }

    coverage.samples.resize(count)
    let firstX = cast(u64, x) / TileSide
    let firstY = cast(u64, y) / TileSide
    let endX   = (cast(u64, right) + TileSide - 1) / TileSide
    let endY   = (cast(u64, bottom) + TileSide - 1) / TileSide
    var tile: Tile
    for tileY in firstY until endY
    {
        let tileTop = cast(s64, tileY * TileSide)
        let height  = Math.min(TileSide, cast(u64, layout.height) - tileY * TileSide)
        let minY    = Math.max(y, tileTop)
        let maxY    = Math.min(bottom, tileTop + cast(s64, height))
        for tileX in firstX until endX
        {
            let tileLeft = cast(s64, tileX * TileSide)
            let width    = Math.min(TileSide, cast(u64, layout.width) - tileX * TileSide)
            let minX     = Math.max(x, tileLeft)
            let maxX     = Math.min(right, tileLeft + cast(s64, width))
            try tile.load(bytes, ref level, tileY * level.columns + tileX, width * height, layout.sampleBytes, layout, zlib)
            for row in minY until maxY
            {
                let columns = cast(u64, maxX - minX)
                let start   = cast(u64, row - y) * coverage.width + cast(u64, minX - x)
                let output  = coverage.samples[start until start + columns]
                let input   = cast(u64, row - tileTop) * width + cast(u64, minX - tileLeft)
                for column in columns
                {
                    let sample = try readTileSample!{T}(ref tile, input + column, 0, layout.sampleEncoding)
                    let value  = coverageSample(sample)

                    // The image selection channel follows image precision even when the target is a linear layer mask.
                    #static if T == u8
                    {
                        output[column] = layer.selectionLinear ? value : SrgbToLinear[sample]
                    }
                    else
                    {
                        output[column] = layer.selectionLinear ? value : toLinear(value)
                    }
                }
            }
        }
    }

    return #move coverage
}

private func paintLayer!{SINGLE: bool, T}(bytes: [..] const u8, layout: *const Layout, layer: *const Layer, canvas: *Canvas, first: bool, options: DecodeOptions, zlib: maybe *Compress.ZLib, workBytes: u64 = 0) fail
    where zlib keeps bytes
{
    const Channels: [6] u64 = [3, 4, 1, 2, 1, 2]
    let showMask     = layer.showMask and layer.mask
    let kind         = showMask ? 2_u32 : layer.kind
    let sourceLinear = showMask or layer.linearMask or layout.linearSamples
    if kind >= Channels.count
    {
        fail UnsupportedFormatError{"unsupported XCF layer color model"}
    }

    if layer.hasEffects
    {
        fail UnsupportedFormatError{"XCF layer effects are unsupported"}
    }

    let mode     = showMask ? 28_u32 : layer.mode
    let modern   = isModernBlend(mode)
    let alpha    = isAlphaBlend(mode)
    let dissolve = mode == BlendDissolve
    if not modern and
       mode != 0 and
       mode != 28 and
       not isLegacyBlend(mode) and
       not alpha and
       not dissolve
    {
        fail UnsupportedFormatError{"unsupported XCF layer blend mode"}
    }

    try options.checkImage(layer.width, layer.height, layout.outputFormat())
    let space       = showMask ? 1_s32 : layer.compSpace
    let compositing = showMask ? 1_s32 : layer.compMode
    let maxMode     = modern or alpha or dissolve or mode == 28 ? 4 : 2
    if not isRgbSpace(space) or
       compositing < -maxMode or
       compositing > maxMode or
       ((modern or mode == BlendColorErase) and not validBlendSpace(mode, layer.blendSpace))
    {
        fail UnsupportedFormatError{"unsupported XCF layer compositing space or mode"}
    }

    let linear = dissolve ? (first ? sourceLinear : canvas.linear) : (modern or alpha or mode == 28) and isLinearSpace(space)
    #static if not SINGLE
    {
        if first
        {
            canvas.linear = linear
        }
        else
        {
            canvas.setSpace(linear)
        }
    }

    let pixelBytes = Channels[kind] * layout.sampleBytes
    let hierarchy  = showMask ? try maskHierarchy(bytes, layer.mask, layout.offsetBytes, layer.width, layer.height) : layer.hierarchy
    let level      = try TileLevel.read(bytes, hierarchy, layout.offsetBytes, layer.width, layer.height, pixelBytes)
    let hasMask    = not showMask and layer.mask and layer.applyMask
    var maskLevel: TileLevel
    if hasMask
    {
        let hierarchy = try maskHierarchy(bytes, layer.mask, layout.offsetBytes, layer.width, layer.height)
        maskLevel = try TileLevel.read(bytes, hierarchy, layout.offsetBytes, layer.width, layer.height, layout.sampleBytes)
    }

    var selection: SelectionCoverage
    #static if not SINGLE
    {
        if layer.selection
        {
            selection = try readSelectionCoverage!{T}(bytes, layout, layer, canvas, options, zlib, workBytes)
        }
    }

    let blend = first or mode == 28 ? 0_u32 : mode
    let clip  = clipsToBackdrop(mode, compositing)
    var sourceClip: SourceClip = .None
    #static if not SINGLE
    {
        sourceClip = sourceClipFor(compositing, first)
        if sourceClip != .None
        {
            clearOutsideLayer(canvas, layer)
        }
    }

    let paint: Paint = {
        blend: blend,
        clipBackdrop: not first and clip,
        sourceClip: sourceClip,
        modern: modern and not first,
        componentBlend: modern and not first and isComponentBlend(mode),
        alphaBlend: alpha and not first,
        linearBlend: (modern or mode == BlendColorErase) and isLinearBlend(mode, layer.blendSpace, linear),
        interpolateBlend: T == u8 and (mode == BlendScreen or mode == BlendOverlay),
        opacity: layer.opacity}
    let planarMultiply = T == u8 and
                         kind <= 1 and
                         not sourceLinear and
                         not hasMask and
                         not selection.samples.count and
                         layout.compression == .Rle and
                         paint.blend == BlendMultiply and
                         paint.clipBackdrop and
                         paint.linearBlend == canvas.linear
    var tile, maskTile: Tile
    var dissolvedRows:  Array!{DissolveRandom}
    if dissolve
    {
        dissolvedRows.resize(Math.min(TileSide, canvas.height))
    }

    for tileY in level.rows
    {
        let tileTop    = cast(s64, layer.y) - canvas.y + cast(s64, tileY * TileSide)
        let tileHeight = Math.min(TileSide, cast(u64, layer.height) - tileY * TileSide)
        let minY       = Math.max(tileTop, 0)
        let maxY       = Math.min(tileTop + cast(s64, tileHeight), cast(s64, canvas.height))
        if minY >= maxY
        {
            continue
        }

        if dissolve
        {
            let x = cast(u64, Math.max(canvas.x, cast(s64, layer.x)))
            for row in minY until maxY
            {
                dissolvedRows[cast(u64, row - minY)].startRow(x, cast(u64, canvas.y + row))
            }
        }

        for tileX in level.columns
        {
            let tileLeft  = cast(s64, layer.x) - canvas.x + cast(s64, tileX * TileSide)
            let tileWidth = Math.min(TileSide, cast(u64, layer.width) - tileX * TileSide)
            let minX      = Math.max(tileLeft, 0)
            let maxX      = Math.min(tileLeft + cast(s64, tileWidth), cast(s64, canvas.width))
            if minX >= maxX
            {
                continue
            }

            let index       = tileY * level.columns + tileX
            let countPixels = tileWidth * tileHeight
            try tile.load(bytes, ref level, index, countPixels, pixelBytes, layout, zlib)
            if hasMask
            {
                try maskTile.load(bytes, ref maskLevel, index, countPixels, layout.sampleBytes, layout, zlib)
            }

            for y in minY until maxY
            {
                let dest     = (canvas.height - 1 - cast(u64, y)) * canvas.width + cast(u64, minX)
                let source   = cast(u64, y - tileTop) * tileWidth
                let rowIndex = cast(u64, y - minY)
                let width    = cast(u64, maxX - minX)
                #static if SINGLE
                {
                    let output = canvas.packed[dest * 4 * #sizeof(T) until (dest + width) * 4 * #sizeof(T)]
                    #static if T == u8
                    {
                        if let table = canvas.blendTable
                        {
                            let column = source + cast(u64, minX - tileLeft)
                            writePackedBlendRow(ref tile, column, width, output, table)
                            continue
                        }

                        if canvas.labColorOpacity
                        {
                            let column = source + cast(u64, minX - tileLeft)
                            writePackedLabColorRow(ref tile, column, width, output, canvas.labColorOpacity)
                            continue
                        }

                        if dissolve and
                           kind <= 1 and
                           not sourceLinear and
                           not hasMask and
                           layout.compression == .Rle
                        {
                            let column = source + cast(u64, minX - tileLeft)
                            let random = ref dissolvedRows[rowIndex]
                            if kind == 1
                            {
                                writeDissolvePlanarRow!{true}(ref tile, column, width, output, paint.opacity, random, paint.clipBackdrop)
                            }
                            else
                            {
                                writeDissolvePlanarRow!{false}(ref tile, column, width, output, paint.opacity, random, paint.clipBackdrop)
                            }

                            continue
                        }

                        if kind <= 1 and
                           not dissolve and
                           not sourceLinear and
                           not hasMask and
                           layer.opacity == 1 and
                           layout.compression == .Rle
                        {
                            let sample = source + cast(u64, minX - tileLeft)
                            if kind == 1
                            {
                                writePlanarRow!{true}(ref tile, sample, width, output)
                            }
                            else
                            {
                                writePlanarRow!{false}(ref tile, sample, width, output)
                            }

                            continue
                        }
                    }

                    else if T == u16
                    {
                        if kind <= 3 and
                           not dissolve and
                           not sourceLinear and
                           not hasMask and
                           layer.opacity == 1 and
                           layout.compression == .Rle
                        {
                            let column = source + cast(u64, minX - tileLeft)
                            switch kind
                            {
                            case 0: writePlanarWords!{true, false}(ref tile, column, width, output)
                            case 1: writePlanarWords!{true, true}(ref tile, column, width, output)
                            case 2: writePlanarWords!{false, false}(ref tile, column, width, output)
                            case 3: writePlanarWords!{false, true}(ref tile, column, width, output)
                            }

                            continue
                        }
                    }

                    for x in minX until maxX
                    {
                        let sample  = source + cast(u64, x - tileLeft)
                        let values  = try readColor!{T}(ref tile, sample, kind, layout)
                        let mask    = hasMask ? coverageSample(try readTileSample!{T}(ref maskTile, sample, 0, layout.sampleEncoding)) : 1.0
                        var opacity = coverageSample(values[3]) * paint.opacity * mask
                        if dissolve
                        {
                            let random = ref dissolvedRows[rowIndex]
                            opacity = dissolveCoverage(values[3], paint.opacity, mask, random) ? 1.0 : 0.0
                        }

                        let alpha = packSample!{T}(opacity)
                        if alpha
                        {
                            let at    = cast(u64, x - minX) * 4 * #sizeof(T)
                            let pixel = output[at until at + 4 * #sizeof(T)]
                            for channel in 3
                            {
                                #static if T == u8
                                {
                                    pixel[channel] = sourceLinear ? toByte(LinearToSrgb[values[channel]]) : values[channel]
                                }
                                else if T == u16
                                {
                                    Slice.storeAt(pixel, channel * 2, sourceLinear ? toWord(toEncoded(normalize(values[channel]))) : values[channel])
                                }
                                else
                                {
                                    Slice.storeAt(pixel, channel * 4, sourceLinear ? values[channel] : toLinear(values[channel]))
                                }
                            }

                            Slice.storeAt(pixel, 3 * #sizeof(T), alpha)
                        }
                    }
                }
                else
                {
                    let output      = canvas.pixels[dest until dest + width]
                    let selectedRow = selection.row(y)
                    if dissolve
                    {
                        let random = ref dissolvedRows[rowIndex]
                        for x in minX until maxX
                        {
                            let sample = source + cast(u64, x - tileLeft)
                            let values = try readColor!{T}(ref tile, sample, kind, layout)
                            let mask   = selectedRow.count ? selectedRow[cast(u64, x - selection.x)] : (hasMask ? coverageSample(try readTileSample!{T}(ref maskTile, sample, 0, layout.sampleEncoding)) : 1.0)
                            blendDissolvePixel(ref output[cast(u64, x - minX)], values, mask, ref paint, random, sourceLinear, canvas.linear)
                        }

                        continue
                    }

                    if planarMultiply
                    {
                        let sample = source + cast(u64, minX - tileLeft)
                        if kind == 1
                        {
                            writeMultiplyPlanarRow!{true}(ref tile, sample, width, output, paint.opacity, canvas.linear)
                        }
                        else
                        {
                            writeMultiplyPlanarRow!{false}(ref tile, sample, width, output, paint.opacity, canvas.linear)
                        }

                        continue
                    }

                    if #sizeof(T) == 1 and
                       kind <= 1 and
                       not sourceLinear and
                       not hasMask and
                       not selectedRow.count and
                       layer.opacity == 1 and
                       layout.compression == .Rle and
                       not paint.blend and
                       not paint.clipBackdrop and
                       paint.sourceClip == .None
                    {
                        let sample = source + cast(u64, minX - tileLeft)
                        if kind == 1
                        {
                            writeNormalPlanarFloatRow!{true}(ref tile, sample, width, output, first, canvas.linear)
                        }
                        else
                        {
                            writeNormalPlanarFloatRow!{false}(ref tile, sample, width, output, first, canvas.linear)
                        }

                        continue
                    }

                    for x in minX until maxX
                    {
                        let sample = source + cast(u64, x - tileLeft)
                        if paint.sourceClip == .None and
                           kind == 1 and
                           not (try readTileSample!{T}(ref tile, sample, 3, layout.sampleEncoding))
                        {
                            continue
                        }

                        let values = try readColor!{T}(ref tile, sample, kind, layout)
                        let mask   = selectedRow.count ? selectedRow[cast(u64, x - selection.x)] : (hasMask ? coverageSample(try readTileSample!{T}(ref maskTile, sample, 0, layout.sampleEncoding)) : 1.0)
                        blendPixel(ref output[cast(u64, x - minX)], values, mask, ref paint, sourceLinear, canvas.linear)
                    }
                }
            }
        }
    }
}

// Counts the bytes of a projection of `count` pixels in `workBytes`, and returns them.
private func chargeProjection(count: u64, options: DecodeOptions, workBytes: *u64)->u64 fail
{
    let bytes = count * #sizeof(#type [4] f32)
    let limit = options.maxDecodedBytes ? options.maxDecodedBytes : Swag.U64.Max
    if bytes > limit - deref workBytes
    {
        fail UnsupportedFormatError{"XCF layer projection exceeds the decoded byte limit"}
    }

    deref workBytes += bytes
    return bytes
}

// Returns `count` cleared pixels of `storage`.
private func clearedPixels(storage: *Array!{#type [4] f32}, count: u64)->[..] [4] f32
    where result from storage
    where ends storage
{
    storage.resize(count)
    Slice.clear(storage.toSlice())
    return storage.toSlice()
}

// Returns the bytes of an image of floating-point pixels as the pixels themselves.
private func floatPixels(bytes: [..] u8)->[..] [4] f32
    where result from bytes
{
    #[Swag.Trusted("The slice has the bytes of each pixel, and any bytes make valid numbers")]
    {
        return Swag.makeSlice(cast([*] [4] f32, bytes.buffer), bytes.count / #sizeof(#type [4] f32))
    }
}

// Returns `width` pixels of the image row `y` of a projection, from the image column `x`. Rows are stored from the bottom one.
private func rowOf(canvas: *const Canvas, x, y: s64, width: u64)->[..] [4] f32
    where result from canvas.pixels
{
    let start = (canvas.height - 1 - cast(u64, y - canvas.y)) * canvas.width + cast(u64, x - canvas.x)
    return canvas.pixels[start until start + width]
}

private func compositeGroupPixel(target: *[4] f32, source: *const ([4] f32), mask: f32, paint: *const Paint, linear, replace: bool)
{
    if not replace
    {
        blendPixel(target, deref source, mask, paint, linear, linear)
        return
    }

    let strength = paint.opacity * mask
    if not strength
    {
        return
    }

    let combined = (deref target)[3] + ((deref source)[3] - (deref target)[3]) * strength
    if not combined
    {
        deref target = [0_f32, 0, 0, 0]
        return
    }

    let ratio = strength * ((deref source)[3] / combined)
    for channel in 3
    {
        (deref target)[channel] += ((deref source)[channel] - (deref target)[channel]) * ratio
    }

    (deref target)[3] = combined
}

private func groupClipsBackdrop(layers: [..] const Layer, begin, end: u64)->bool
{
    var index = begin
    while index < end
    {
        let layer = ref layers[index]
        index += 1
        let active = layer.visible and
                     layer.opacity and
                     not layer.floatingTarget and
                     not (layer.showMask and layer.mask)
        if active and (layer.compMode == 3 or layer.compMode == -3 or layer.compMode == 4 or layer.compMode == -4)
        {
            return true
        }

        if layer.group and (not active or layer.mode != 61)
        {
            index = layer.subtreeEnd
        }
    }

    return false
}

private func quantizeGroup8(group: *Canvas, linearSamples, targetLinear: bool)
{
    for ref pixel in group.pixels
    {
        for channel in 3
        {
            let value  = (deref pixel)[channel]
            let sample = linearSamples ? toByte(group.linear ? value : toLinear(value)) : (group.linear ? linearByte(value) : toByte(value))
            (deref pixel)[channel] = sampleColor(sample, linearSamples, targetLinear)
        }

        (deref pixel)[3] = normalize(toByte((deref pixel)[3]))
    }

    group.linear = targetLinear
}

private func paintGroup(bytes: [..] const u8, layout: *const Layout, layers: [..] const Layer, index: u64, canvas: *Canvas, first: bool, options: DecodeOptions, zlib: maybe *Compress.ZLib, workBytes: *u64, maskProjection: maybe *const Canvas = null) fail
    where zlib keeps bytes
{
    let layer            = ref layers[index]
    let mode             = layer.mode
    let passThrough      = mode == 61
    let modern           = isModernBlend(mode)
    let alpha            = isAlphaBlend(mode)
    let dissolve         = mode == BlendDissolve
    let excludesBackdrop = passThrough and not first and groupClipsBackdrop(layers, index + 1, layer.subtreeEnd)
    let sourceClip       = sourceClipFor(layer.compMode, first)
    let maxMode          = modern or alpha or dissolve or mode == 28 ? 4 : 2
    let legacy           = isLegacyBlend(mode)
    if (mode != 0 and
        mode != 28 and
        not passThrough and
        not modern and
        not legacy and
        not alpha and
        not dissolve) or
       layer.showMask or
       not isRgbSpace(layer.compSpace) or
       layer.compMode < -maxMode or
       layer.compMode > maxMode or
       ((modern or mode == BlendColorErase) and not validBlendSpace(mode, layer.blendSpace))
    {
        fail UnsupportedFormatError{"unsupported XCF layer group compositing mode"}
    }

    if sourceClip != .None
    {
        clearOutsideLayer(canvas, layer)
    }

    let x      = cast(s64, layer.x)
    let y      = cast(s64, layer.y)
    let right  = x + layer.width
    let bottom = y + layer.height
    let left   = Math.max(x, canvas.x)
    let top    = Math.max(y, canvas.y)
    let endX   = Math.min(right, canvas.x + cast(s64, canvas.width))
    let endY   = Math.min(bottom, canvas.y + cast(s64, canvas.height))
    if left >= endX or top >= endY
    {
        if excludesBackdrop
        {
            Slice.clear(canvas.pixels)
        }

        return
    }

    var group:   Canvas = {width: cast(u64, endX - left), height: cast(u64, endY - top), x: left, y: top}
    let allocation      = try chargeProjection(group.width * group.height, options, workBytes)
    var storage: Array!{#type [4] f32}
    group.pixels = clearedPixels(ref storage, group.width * group.height)
    defer deref workBytes -= allocation
    if passThrough
    {
        group.linear = canvas.linear
        for row in group.height
        {
            let below = rowOf(canvas, left, top + cast(s64, row), group.width)
            let above = rowOf(ref group, left, top + cast(s64, row), group.width)
            Slice.copy(above, below)
        }
    }

    discard try paintRange(bytes, layout, layers, index + 1, layer.subtreeEnd, layer.depth + 1, ref group, options, zlib, workBytes, not passThrough or first)

    let linear = dissolve ? (first ? group.linear : canvas.linear) : (mode == 28 or passThrough or modern or alpha) and isLinearSpace(layer.compSpace)
    if excludesBackdrop
    {
        // Child clipping removes the external backdrop from the group's own composite.
        Slice.clear(canvas.pixels)
    }

    if first or excludesBackdrop
    {
        canvas.linear = linear
    }
    else
    {
        canvas.setSpace(linear)
    }

    if not passThrough and layout.sampleBytes == 1
    {
        quantizeGroup8(ref group, layout.linearSamples, linear)
    }
    else
    {
        group.setSpace(linear)
    }

    let hasMask      = layer.mask and layer.applyMask
    let paint: Paint = {
        blend: (modern or legacy or alpha) and not first ? mode : 0_u32,
        clipBackdrop: not first and clipsToBackdrop(mode, layer.compMode),
        sourceClip: sourceClip,
        modern: modern and not first,
        componentBlend: modern and not first and isComponentBlend(mode),
        alphaBlend: alpha and not first,
        linearBlend: (modern or mode == BlendColorErase) and isLinearBlend(mode, layer.blendSpace, linear),
        opacity: layer.opacity}
    if not hasMask
    {
        var random: DissolveRandom
        for row in group.height
        {
            let below = rowOf(canvas, left, top + cast(s64, row), group.width)
            let above = rowOf(ref group, left, top + cast(s64, row), group.width)
            if dissolve
            {
                random.startRow(cast(u64, left), cast(u64, top) + row)
                for column in group.width
                {
                    blendDissolvePixel(ref below[column], above[column], 1, ref paint, ref random, linear, linear)
                }
            }
            else
            {
                for column in group.width
                {
                    compositeGroupPixel(ref below[column], ref above[column], 1, ref paint, linear, passThrough)
                }
            }
        }

        return
    }

    if let coverage = maskProjection
    {
        var random: DissolveRandom
        for row in group.height
        {
            let below = rowOf(canvas, left, top + cast(s64, row), group.width)
            let above = rowOf(ref group, left, top + cast(s64, row), group.width)
            let masks = rowOf(coverage, left, top + cast(s64, row), group.width)
            if dissolve
            {
                random.startRow(cast(u64, left), cast(u64, top) + row)
            }

            for column in group.width
            {
                let amount = Math.saturate(masks[column][0])
                if dissolve
                {
                    blendDissolvePixel(ref below[column], above[column], amount, ref paint, ref random, linear, linear)
                }
                else
                {
                    compositeGroupPixel(ref below[column], ref above[column], amount, ref paint, linear, passThrough)
                }
            }
        }

        return
    }

    let hierarchy = try maskHierarchy(bytes, layer.mask, layout.offsetBytes, layer.width, layer.height)
    let maskLevel = try TileLevel.read(bytes, hierarchy, layout.offsetBytes, layer.width, layer.height, layout.sampleBytes)
    let mask      = Memory.new!{Tile}()
    defer Memory.delete(mask)
    let firstTileY = cast(u64, top - y) / TileSide
    let lastTileY  = (cast(u64, endY - y) + TileSide - 1) / TileSide
    let firstTileX = cast(u64, left - x) / TileSide
    let lastTileX  = (cast(u64, endX - x) + TileSide - 1) / TileSide
    var dissolvedRows: Array!{DissolveRandom}
    if dissolve
    {
        dissolvedRows.resize(Math.min(TileSide, group.height))
    }

    for tileY in firstTileY until lastTileY
    {
        let maskY  = y + cast(s64, tileY * TileSide)
        let height = Math.min(TileSide, cast(u64, bottom - maskY))
        let minY   = Math.max(top, maskY)
        let maxY   = Math.min(endY, maskY + cast(s64, height))
        if dissolve
        {
            for row in minY until maxY
            {
                dissolvedRows[cast(u64, row - minY)].startRow(cast(u64, left), cast(u64, row))
            }
        }

        for tileX in firstTileX until lastTileX
        {
            let maskX = x + cast(s64, tileX * TileSide)
            let width = Math.min(TileSide, cast(u64, right - maskX))
            let minX  = Math.max(left, maskX)
            let maxX  = Math.min(endX, maskX + cast(s64, width))
            try mask.load(bytes, ref maskLevel, cast(u64, tileY) * maskLevel.columns + cast(u64, tileX), width * height, layout.sampleBytes, layout, zlib)
            let columns = cast(u64, maxX - minX)
            for row in minY until maxY
            {
                let below   = rowOf(canvas, minX, row, columns)
                let above   = rowOf(ref group, minX, row, columns)
                let maskRow = cast(u64, row - maskY) * width + cast(u64, minX - maskX)
                for column in columns
                {
                    let sample = maskRow + column
                    var amount: f32
                    switch layout.outputFormat()
                    {
                    case .RGBA8:  amount = normalize(try readTileSample!{u8}(mask, sample, 0, layout.sampleEncoding))
                    case .RGBA16: amount = normalize(try readTileSample!{u16}(mask, sample, 0, layout.sampleEncoding))
                    default:      amount = coverageSample(try readTileSample!{f32}(mask, sample, 0, layout.sampleEncoding))
                    }

                    if dissolve
                    {
                        blendDissolvePixel(ref below[column], above[column], amount, ref paint, ref dissolvedRows[cast(u64, row - minY)], linear, linear)
                    }
                    else
                    {
                        compositeGroupPixel(ref below[column], ref above[column], amount, ref paint, linear, passThrough)
                    }
                }
            }
        }
    }
}

private func floatingBaseLayer(target: *const Layer, linear: bool)->Layer
{
    var result = deref target
    result.depth      = 1
    result.floating   = 0
    result.mask       = 0
    result.showMask   = false
    result.mode       = linear ? 28 : 0
    result.blendSpace = 0
    result.compSpace  = 0
    result.compMode   = 0
    result.opacity    = 1
    return result
}

private func floatingProjectionLayer(target: *const Layer, subtreeEnd: u64)->Layer
{
    var result = deref target
    result.depth      = 0
    result.subtreeEnd = subtreeEnd
    result.floating   = 0
    result.group      = true
    return result
}

private func paintFloatingMask(bytes: [..] const u8, layout: *const Layout, targetLayers: [..] const Layer, targetIndex: u64, floating: *const Layer, canvas: *Canvas, first: bool, options: DecodeOptions, zlib: maybe *Compress.ZLib, workBytes: *u64) fail
    where zlib keeps bytes
{
    let target = ref targetLayers[targetIndex]
    let left   = Math.max(canvas.x, cast(s64, target.x))
    let top    = Math.max(canvas.y, cast(s64, target.y))
    let right  = Math.min(canvas.x + cast(s64, canvas.width), cast(s64, target.x) + target.width)
    let bottom = Math.min(canvas.y + cast(s64, canvas.height), cast(s64, target.y) + target.height)
    if left >= right or top >= bottom
    {
        return
    }

    var coverage: Canvas = {width: cast(u64, right - left), height: cast(u64, bottom - top), x: left, y: top}
    let allocation       = try chargeProjection(coverage.width * coverage.height, options, workBytes)
    var storage:  Array!{#type [4] f32}
    coverage.pixels = clearedPixels(ref storage, coverage.width * coverage.height)
    defer deref workBytes -= allocation
    var mask: Layer = {width: target.width, height: target.height, x: target.x, y: target.y, kind: 2, mode: 28, linearMask: true}
    mask.hierarchy = try maskHierarchy(bytes, target.mask, layout.offsetBytes, target.width, target.height)
    var layers: [2] Layer = [deref floating, mask]
    layers[0].depth = 0
    layers[0].floatingTarget = 0
    discard try paintRange(bytes, layout, layers, 0, layers.count, 0, ref coverage, options, zlib, workBytes)
    if layout.sampleBytes == 1
    {
        quantizeGroup8(ref coverage, true, true)
    }
    else
    {
        coverage.setSpace(true)
    }

    if target.showMask
    {
        canvas.setSpace(true)
        let paint: Paint = {opacity: target.opacity}
        for row in coverage.height
        {
            let below = rowOf(canvas, left, top + cast(s64, row), coverage.width)
            let above = rowOf(ref coverage, left, top + cast(s64, row), coverage.width)
            for column in coverage.width
            {
                let sample = above[column][0]
                blendPixel(ref below[column], [sample, sample, sample, 1_f32], 1, ref paint, true, true)
            }
        }

        return
    }

    if target.group
    {
        return try paintGroup(bytes, layout, targetLayers, targetIndex, canvas, first, options, zlib, workBytes, ref coverage)
    }

    layers[0] = floatingProjectionLayer(target, layers.count)
    layers[1] = floatingBaseLayer(target, layout.linearSamples)
    try paintGroup(bytes, layout, layers, 0, canvas, first, options, zlib, workBytes, ref coverage)
}

private func paintFloatingLayer(bytes: [..] const u8, layout: *const Layout, target, floating: *const Layer, canvas: *Canvas, first: bool, options: DecodeOptions, zlib: maybe *Compress.ZLib, workBytes: *u64) fail
    where zlib keeps bytes
{
    var layers: [3] Layer = [floatingProjectionLayer(target, 3), deref floating, floatingBaseLayer(target, layout.linearSamples)]
    let proxy = ref layers[0]
    if (target.kind & 1) and not target.lockPosition and not (target.mask and target.applyMask)
    {
        // A floating layer can enlarge an alpha-bearing drawable's visible bounds.
        let left   = Math.max(canvas.x, Math.min(cast(s64, target.x), cast(s64, floating.x)))
        let top    = Math.max(canvas.y, Math.min(cast(s64, target.y), cast(s64, floating.y)))
        let right  = Math.min(canvas.x + cast(s64, canvas.width), Math.max(cast(s64, target.x) + target.width, cast(s64, floating.x) + floating.width))
        let bottom = Math.min(canvas.y + cast(s64, canvas.height), Math.max(cast(s64, target.y) + target.height, cast(s64, floating.y) + floating.height))
        if left < right and top < bottom
        {
            proxy.x      = cast(s32, left)
            proxy.y      = cast(s32, top)
            proxy.width  = cast(s32, right - left)
            proxy.height = cast(s32, bottom - top)
        }
    }

    layers[1].depth = 1
    layers[1].floatingTarget = 0
    try paintGroup(bytes, layout, layers, 0, canvas, first, options, zlib, workBytes)
}

private func paintRange(bytes: [..] const u8, layout: *const Layout, layers: [..] const Layer, begin, end, depth: u64, canvas: *Canvas, options: DecodeOptions, zlib: maybe *Compress.ZLib, workBytes: *u64, firstLayer = true)->bool fail
    where zlib keeps bytes
{
    var first = firstLayer
    var index = end
    while index > begin
    {
        index -= 1
        let layer = ref layers[index]
        if layer.depth != depth or not layer.visible or not layer.opacity or layer.floatingTarget
        {
            continue
        }

        // Only a layer with a floating selection reads the other one.
        let floating = ref layers[layer.floating ? layer.floating - 1 : index]
        if layer.floating and
           floating.visible and
           floating.opacity and
           (layer.floatingMask ? layer.showMask or layer.applyMask : not (layer.showMask and layer.mask))
        {
            if layer.floatingMask
            {
                if layer.hasEffects
                {
                    fail UnsupportedFormatError{"XCF layer effects are unsupported"}
                }

                try paintFloatingMask(bytes, layout, layers, index, floating, canvas, first, options, zlib, workBytes)
            }
            else
            {
                try paintFloatingLayer(bytes, layout, layer, floating, canvas, first, options, zlib, workBytes)
            }
        }
        else if layer.group and not (layer.showMask and layer.mask)
        {
            if layer.hasEffects
            {
                fail UnsupportedFormatError{"XCF layer group effects are unsupported"}
            }

            if layer.mode == 61
            {
                if layer.showMask or layer.compMode < -1 or layer.compMode > 1
                {
                    fail UnsupportedFormatError{"unsupported XCF pass-through group display or clipping"}
                }

                if layer.opacity == 1 and not (layer.mask and layer.applyMask)
                {
                    first = try paintRange(bytes, layout, layers, index + 1, layer.subtreeEnd, depth + 1, canvas, options, zlib, workBytes, first)
                    continue
                }
            }

            try paintGroup(bytes, layout, layers, index, canvas, first, options, zlib, workBytes)
        }
        else
        {
            if layout.outputFormat() == .RGBA8
            {
                try paintLayer!{false, u8}(bytes, layout, layer, canvas, first, options, zlib, deref workBytes)
            }
            else if layout.outputFormat() == .RGBA16
            {
                try paintLayer!{false, u16}(bytes, layout, layer, canvas, first, options, zlib, deref workBytes)
            }
            else
            {
                try paintLayer!{false, f32}(bytes, layout, layer, canvas, first, options, zlib, deref workBytes)
            }
        }

        first = false
    }

    return first
}

private func canBlendPacked(layout: *const Layout, top, bottom: *const Layer)->bool
{
    return layout.sampleBytes == 1 and
           not layout.linearSamples and
           layout.compression == .Rle and
           top.kind == 0 and
           not top.mask and
           not top.hasEffects and
           (top.mode == BlendLchColor or (isModernBlend(top.mode) and not isComponentBlend(top.mode))) and
           (not top.compMode or top.compMode == 2 or top.compMode == -2) and
           isLinearSpace(top.compSpace) and
           validBlendSpace(top.mode, top.blendSpace) and
           bottom.kind == 0 and
           not bottom.mask and
           not bottom.hasEffects and
           bottom.mode == 28 and
           isLinearSpace(bottom.compSpace) and
           bottom.opacity == 1 and
           not bottom.x and
           not bottom.y and
           bottom.width == layout.width and
           bottom.height == layout.height and
           cast(u64, layout.width) * cast(u64, layout.height) >= 262_144
}

private func canDissolvePacked(layout: *const Layout, top, bottom: *const Layer)->bool
{
    return layout.sampleBytes == 1 and
           not layout.linearSamples and
           layout.compression == .Rle and
           top.kind <= 1 and
           not top.mask and
           not top.hasEffects and
           top.mode == BlendDissolve and
           top.compMode >= -2 and
           top.compMode <= 2 and
           bottom.kind <= 1 and
           not bottom.mask and
           not bottom.hasEffects and
           (bottom.mode == 0 or bottom.mode == 28) and
           bottom.opacity == 1 and
           not bottom.x and
           not bottom.y and
           bottom.width == layout.width and
           bottom.height == layout.height
}

private func paintPackedLayerPair(bytes: [..] const u8, layout: *const Layout, top, bottom: *const Layer, canvas: *Canvas, options: DecodeOptions) fail
{
    try paintLayer!{true, u8}(bytes, layout, bottom, canvas, true, options, null)

    if top.mode == BlendLchColor
    {
        canvas.labColorOpacity = top.opacity
        defer canvas.labColorOpacity = 0
        try paintLayer!{true, u8}(bytes, layout, top, canvas, false, options, null)
        return
    }

    // The opaque full-frame base is represented exactly by the packed output.
    let table = Memory.new!{#type [65536] u8}()
    defer Memory.delete(table)
    let opacity      = top.opacity
    let paint: Paint = {
        blend: top.mode,
        clipBackdrop: true,
        linearBlend: isLinearBlend(top.mode, top.blendSpace, true),
        interpolateBlend: top.mode == BlendScreen or top.mode == BlendOverlay}
    for below in 256
    {
        let backdrop = SrgbToLinear[below]
        for above in 256
        {
            var pixel: [4] f32 = [backdrop, 0, 0, 1]
            let level = cast(u8, above)

            // Match the rounding of ordinary raster composition for every byte pair.
            blendModernPixel!{u8, false}(ref pixel, [level, 0_u8, 0, 255], opacity, ref paint, false, true)
            (deref table)[below * 256 + above] = linearByte(pixel[0])
        }
    }

    canvas.blendTable = table
    defer canvas.blendTable = null
    try paintLayer!{true, u8}(bytes, layout, top, canvas, false, options, null)
}

internal func render(bytes: [..] const u8, layout: *const Layout, layers: [..] const Layer, options: DecodeOptions)->Image fail
{
    var result = Image.create(layout.width, layout.height, layout.outputFormat())
    result.setColorEncoding(layout.outputEncoding())
    var canvas:       Canvas = {packed: result.pixels.toSlice(), width: cast(u64, layout.width), height: cast(u64, layout.height)}
    var visibleCount: u32
    var groups = false
    var selected:     u64
    var upper:        u64
    for layer, index in layers
    {
        if not layer.depth and layer.visible and layer.opacity and not layer.floatingTarget
        {
            groups       = groups or layer.group or layer.floating
            visibleCount += 1
            upper        = selected
            selected     = index
        }
    }

    if visibleCount == 2 and not groups
    {
        let top    = ref layers[upper]
        let bottom = ref layers[selected]
        if canDissolvePacked(layout, top, bottom)
        {
            if bottom.kind == 1
            {
                Slice.clear(result.pixels.toSlice())
            }

            try paintLayer!{true, u8}(bytes, layout, bottom, ref canvas, true, options, null)
            try paintLayer!{true, u8}(bytes, layout, top, ref canvas, false, options, null)
            return #move result
        }

        if canBlendPacked(layout, top, bottom)
        {
            try paintPackedLayerPair(bytes, layout, top, bottom, ref canvas, options)
            return #move result
        }
    }

    var zlib: maybe *Compress.ZLib
    if layout.compression == .Zlib and (visibleCount or groups)
    {
        zlib = Memory.new!{Compress.ZLib}()
    }

    defer Memory.delete(zlib)
    if visibleCount <= 1 and not groups
    {
        Slice.clear(result.pixels.toSlice())
        if visibleCount
        {
            if layout.outputFormat() == .RGBA8
            {
                try paintLayer!{true, u8}(bytes, layout, ref layers[selected], ref canvas, true, options, zlib)
            }
            else if layout.outputFormat() == .RGBA16
            {
                try paintLayer!{true, u16}(bytes, layout, ref layers[selected], ref canvas, true, options, zlib)
            }
            else
            {
                try paintLayer!{true, f32}(bytes, layout, ref layers[selected], ref canvas, true, options, zlib)
            }
        }

        return #move result
    }

    var workBytes: u64
    discard try chargeProjection(canvas.width * canvas.height, options, ref workBytes)
    var storage: Array!{#type [4] f32}
    if layout.outputFormat() == .RGBAF32
    {
        Slice.clear(result.pixels.toSlice())
        canvas.pixels = floatPixels(result.pixels.toSlice())
    }
    else
    {
        canvas.pixels = clearedPixels(ref storage, canvas.width * canvas.height)
    }

    discard try paintRange(bytes, layout, layers, 0, layers.count, 0, ref canvas, options, zlib, ref workBytes)

    if layout.outputFormat() == .RGBA8
    {
        let target = result.pixels.toSlice()
        for ref pixel, index in canvas.pixels
        {
            let ptr = target[index * 4 until index * 4 + 4]
            for component in 3
            {
                ptr[component] = canvas.linear ? linearByte((deref pixel)[component]) : toByte((deref pixel)[component])
            }

            ptr[3] = toByte((deref pixel)[3])
        }
    }
    else if layout.outputFormat() == .RGBA16
    {
        let target = result.pixels.toSlice()
        for ref pixel, index in canvas.pixels
        {
            let ptr = target[index * 8 until index * 8 + 8]
            for component in 3
            {
                let value = (deref pixel)[component]
                Slice.storeAt(ptr, component * 2, toWord(canvas.linear ? toEncoded(value) : value))
            }

            Slice.storeAt(ptr, 6, toWord((deref pixel)[3]))
        }
    }
    else
    {
        canvas.setSpace(true)
    }

    return #move result
}
