//! Format: DNG embedded SDR color profiles with linear hue/saturation maps and tone curves.
//! Role: Applies profile rendering in linear ProPhoto RGB before converting to display sRGB.

#global namespace Raw
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

private const ProPhotoToXyzD50 = Math.Matrix3x3{m: [
    [0.7976749, 0.2880402, 0],
    [0.1351917, 0.7118741, 0],
    [0.0313534, 0.0000857, 0.8252100]]}
private const DngToneRampSize = 4096_u32

internal struct DngColorProfile
{
    toWorking:   Math.Matrix3x3
    toSrgb:      Math.Matrix3x3
    cameraWhite: Math.Vector3
    gain:        f32
    hueCount:    u32
    satCount:    u32
    valCount:    u32
    hueSatMap:   Array!{Math.Vector3}
    toneRamp:    Array!{f32}
}

private func dngProfileFloat(field: DngSensorField, index: u32)->f32 fail
{
    let value = cast #bit (f32, field.reader.read32(field.data + cast(u64, index) * 4))
    if not Math.isFinite(value)
    {
        fail InvalidFormatError{"DNG profile contains a nonfinite value"}
    }

    return value
}

private func readDngHueSatMap(profile: *const DngSensorIfd, result: *DngColorProfile, fraction: f32, dual: bool) fail
{
    let dimensions = try profile.field(50937)
    let first      = try profile.field(50938)
    let second     = try profile.field(50939)
    if not dimensions.kind and not first.kind and not second.kind
    {
        return
    }

    if dimensions.kind != 4 or
       dimensions.count != 3 or
       first.kind != 11 or
       (second.kind and (second.kind != 11 or not dual))
    {
        fail InvalidFormatError{"DNG profile has inconsistent hue and saturation map tags"}
    }

    if try profile.integer(51107)
    {
        fail UnsupportedFormatError{"DNG preview needs a linear hue and saturation map"}
    }

    let hues = try dimensions.readInteger(0)
    let sats = try dimensions.readInteger(1)
    let vals = try dimensions.readInteger(2)
    if not hues or sats < 2 or not vals
    {
        fail InvalidFormatError{"DNG hue and saturation map has invalid dimensions"}
    }

    if hues > 256 or sats > 128 or vals > 128
    {
        fail UnsupportedFormatError{"DNG hue and saturation map dimensions exceed the preview limit"}
    }

    let count = hues * sats * vals
    if count > 65_536
    {
        fail UnsupportedFormatError{"DNG hue and saturation map exceeds the preview limit"}
    }

    if first.count != count * 3 or (second.kind and second.count != first.count)
    {
        fail InvalidFormatError{"DNG hue and saturation map size does not match its dimensions"}
    }

    result.hueCount = hues
    result.satCount = sats
    result.valCount = vals
    result.hueSatMap.resize(count)
    for index in count
    {
        var entry = Math.Vector3{try dngProfileFloat(first, index * 3),
                                 try dngProfileFloat(first, index * 3 + 1),
                                 try dngProfileFloat(first, index * 3 + 2)}
        if Math.abs(entry.x) > 360 or
           entry.y < 0 or
           entry.y > 64 or
           entry.z < 0 or
           entry.z > 64 or
           (index % sats == 0 and entry.z != 1)
        {
            fail UnsupportedFormatError{"DNG hue and saturation adjustment is outside the preview range"}
        }

        if second.kind
        {
            let end = Math.Vector3{try dngProfileFloat(second, index * 3),
                                   try dngProfileFloat(second, index * 3 + 1),
                                   try dngProfileFloat(second, index * 3 + 2)}
            if Math.abs(end.x) > 360 or
               end.y < 0 or
               end.y > 64 or
               end.z < 0 or
               end.z > 64 or
               (index % sats == 0 and end.z != 1)
            {
                fail UnsupportedFormatError{"DNG hue and saturation adjustment is outside the preview range"}
            }

            entry += (end - entry) * fraction
        }

        entry.x *= 1.0 / 60.0
        result.hueSatMap[index] = entry
    }
}

private struct DngToneKnot
{
    x, y:      f64
    curvature: f64
    carry:     f64
}

private func readDngToneCurve(field: DngSensorField, ramp: *Array!{f32}) fail
{
    if not field.kind
    {
        return
    }

    if field.kind != 11 or field.count < 4 or field.count & 1
    {
        fail InvalidFormatError{"DNG tone curve needs pairs of floating-point coordinates"}
    }

    let count = field.count / 2
    if count > 2048
    {
        fail UnsupportedFormatError{"DNG tone curve exceeds the preview limit"}
    }

    var pieces: Array!{DngToneKnot}
    pieces.resize(count)
    for index in count
    {
        let x = cast(f64, try dngProfileFloat(field, index * 2))
        let y = cast(f64, try dngProfileFloat(field, index * 2 + 1))
        if x < 0 or x > 1 or y < 0 or y > 1 or (index and x <= pieces[index - 1].x)
        {
            fail InvalidFormatError{"DNG tone curve coordinates are out of sequence or range"}
        }

        pieces[index] = {x, y}
    }

    if pieces[0].x != 0 or pieces[0].y != 0 or pieces[count - 1].x != 1 or pieces[count - 1].y != 1
    {
        fail UnsupportedFormatError{"DNG preview tone curve needs standard dynamic range endpoints"}
    }

    // Solve the tridiagonal system for a natural cubic spline and sample it once.
    for index in count - 2
    {
        let prev        = ref pieces[index]
        let mid         = ref pieces[index + 1]
        let next        = ref pieces[index + 2]
        let left        = mid.x - prev.x
        let right       = next.x - mid.x
        let denominator = 2.0 * (left + right) - left * prev.carry
        let change      = (next.y - mid.y) / right - (mid.y - prev.y) / left
        mid.curvature = (6.0 * change - left * prev.curvature) / denominator
        mid.carry     = right / denominator
    }

    for index in count - 2
    {
        let at = count - 2 - index
        pieces[at].curvature -= pieces[at].carry * pieces[at + 1].curvature
    }

    ramp.resize(DngToneRampSize + 1)
    var index: u32
    for sample in DngToneRampSize + 1
    {
        let x = cast(f64, sample) / cast(f64, DngToneRampSize)
        while index < count - 2 and pieces[index + 1].x < x
        {
            index += 1
        }

        let left  = ref pieces[index]
        let right = ref pieces[index + 1]
        let width = right.x - left.x
        let b     = (x - left.x) / width
        let a     = 1.0 - b
        let y     = a * left.y + b * right.y + ((a * a * a - a) * left.curvature + (b * b * b - b) * right.curvature) * width * width / 6.0
        ramp[sample] = cast(f32, Math.clamp(y, 0.0, 1.0))
    }
}

internal func prepareDngColorProfile(profile: *const DngSensorIfd, result: *DngColorProfile, cameraToXyz, xyzToSrgb: Math.Matrix3x3, neutral: Math.Vector3, fraction, gain: f32, dual: bool) fail
    where ends result.hueSatMap
    where ends result.toneRamp
{
    try readDngHueSatMap(profile, result, fraction, dual)
    try readDngToneCurve(try profile.field(50940), ref result.toneRamp)
    if result.hueSatMap.count or result.toneRamp.count
    {
        result.toWorking   = cameraToXyz.multiplied(ProPhotoToXyzD50.inverted())
        result.toSrgb      = ProPhotoToXyzD50.multiplied(xyzToSrgb)
        result.cameraWhite = neutral / Math.max(neutral.x, neutral.y, neutral.z)
        result.gain        = gain
    }
}

#[Swag.Inline]
private func dngRgbFromHsv(hue, saturation, value: f32)->Math.Vector3
{
    var h = hue
    if h < 0
    {
        h += 6
    }
    else if h >= 6
    {
        h -= 6
    }

    let sector = cast(u32, h)
    let step   = h - cast(f32, sector)
    let floor  = value * (1.0 - saturation)
    let fall   = value * (1.0 - saturation * step)
    let rise   = value * (1.0 - saturation * (1.0 - step))
    switch sector
    {
    case 0:  return {value, rise, floor}
    case 1:  return {fall, value, floor}
    case 2:  return {floor, value, rise}
    case 3:  return {floor, fall, value}
    case 4:  return {rise, floor, value}
    default: return {value, floor, fall}
    }
}

internal impl DngColorProfile
{
    #[Swag.Inline]
    mtd const hasAdjustments()->bool => .hueSatMap.count or .toneRamp.count

    #[Swag.Inline]
    mtd const hueSatBilinear(h, s: f32, plane: u32)->Math.Vector3
    {
        let hue        = Math.min(cast(u32, h), .hueCount - 1)
        let nextHue    = hue + 1 < .hueCount ? hue + 1 : 0
        let saturation = Math.min(cast(u32, s), .satCount - 2)
        let mixHue     = h - cast(f32, hue)
        let mixSat     = s - cast(f32, saturation)
        let base       = plane * .hueCount * .satCount + saturation
        let left       = .hueSatMap[base + hue * .satCount]
        let right      = .hueSatMap[base + nextHue * .satCount]
        let top        = left + (right - left) * mixHue
        let leftNext   = .hueSatMap[base + hue * .satCount + 1]
        let rightNext  = .hueSatMap[base + nextHue * .satCount + 1]
        let bottom     = leftNext + (rightNext - leftNext) * mixHue
        return top + (bottom - top) * mixSat
    }

    #[Swag.Inline]
    mtd const applyHueSatMap(rgb: Math.Vector3)->Math.Vector3
    {
        let value  = Math.max(rgb.x, rgb.y, rgb.z)
        let chroma = value - Math.min(rgb.x, rgb.y, rgb.z)
        if chroma <= 0.0000001
        {
            return rgb
        }

        var hue: f32
        if value == rgb.x
        {
            hue = (rgb.y - rgb.z) / chroma
            if hue < 0
            {
                hue += 6
            }
        }
        else if value == rgb.y
        {
            hue = 2.0 + (rgb.z - rgb.x) / chroma
        }
        else
        {
            hue = 4.0 + (rgb.x - rgb.y) / chroma
        }

        let saturation = chroma / value
        let h = hue * cast(f32, .hueCount) / 6.0
        let s = saturation * cast(f32, .satCount - 1)
        var adjusted: Math.Vector3
        if .valCount == 1
        {
            adjusted = .hueSatBilinear(h, s, 0)
        }
        else
        {
            let v     = value * cast(f32, .valCount - 1)
            let layer = Math.min(cast(u32, v), .valCount - 2)
            let base  = .hueSatBilinear(h, s, layer)
            let next  = .hueSatBilinear(h, s, layer + 1)
            adjusted = base + (next - base) * (v - cast(f32, layer))
        }

        return dngRgbFromHsv(hue + adjusted.x, Math.saturate(saturation * adjusted.y), Math.saturate(value * adjusted.z))
    }

    #[Swag.Inline]
    mtd const tone(input: f32)->f32
    {
        let at    = Math.saturate(input) * cast(f32, DngToneRampSize)
        let index = Math.min(cast(u32, at), DngToneRampSize - 1)
        return Math.lerp(.toneRamp[index], .toneRamp[index + 1], at - cast(f32, index))
    }

    #[Swag.Inline]
    mtd const render(camera: Math.Vector3)->Math.Vector3
    {
        let limited = Math.Vector3{Math.min(camera.x, .cameraWhite.x),
                                   Math.min(camera.y, .cameraWhite.y),
                                   Math.min(camera.z, .cameraWhite.z)}
        var working = .toWorking.transformVector(limited)
        if .hueSatMap.count
        {
            working = .applyHueSatMap({Math.saturate(working.x), Math.saturate(working.y), Math.saturate(working.z)})
        }

        working *= .gain
        if .toneRamp.count
        {
            // Apply the tone curve to the extrema and retain the channel's relative position.
            working = {Math.saturate(working.x), Math.saturate(working.y), Math.saturate(working.z)}
            let high      = Math.max(working.x, working.y, working.z)
            let low       = Math.min(working.x, working.y, working.z)
            let mappedLow = .tone(low)
            if high > low
            {
                working = (working - low) * ((.tone(high) - mappedLow) / (high - low)) + mappedLow
            }
            else
            {
                working = mappedLow
            }
        }

        return .toSrgb.transformVector(working)
    }
}
