//! Format: Camera profiles for a developed DNG color preview.
//! Supported: Three-plane, scene-referred profiles with forward matrices and camera neutral.
//! Role: Builds the row-vector transform from linear camera values to linear sRGB.

#global namespace Raw

using Core, Core.Errors

// Bradford adaptation D50 to D65 composed with the XYZ D65 to linear sRGB transform.
private const XyzD50ToSrgb = Math.Matrix3x3{m: [
    [3.13385618, -0.97876835, 0.07194526],
    [-1.61686665, 1.91614144, -0.22899141],
    [-0.49061463, 0.03345396, 1.40524272]]}
private const D50 = Math.Vector3{0.96422, 1.0, 0.82521}

private func readDngMatrix(field: DngSensorField)->Math.Matrix3x3 fail
{
    if field.count != 9 or field.kind != 10
    {
        fail InvalidFormatError{"DNG camera matrix needs nine signed rational values"}
    }

    var result: #returntype
    for row in 3
    {
        for col in 3
        {
            let number = try field.readNumber(row * 3 + col)
            if Math.abs(number) > 16.0
            {
                fail InvalidFormatError{"DNG camera matrix coefficient is out of range"}
            }

            // DNG writes a column-vector matrix. Core uses row-vector transforms.
            result.m[col, row] = number
        }
    }

    return result
}

private func interpolateDngMatrix(first, second: const *Math.Matrix3x3, fraction: f32)->Math.Matrix3x3
{
    var result: #returntype
    for row in 3
    {
        for col in 3
        {
            result.m[row, col] = Math.lerp(first.m[row, col], second.m[row, col], fraction)
        }
    }

    return result
}

private func dngProfileFraction(first, second: const *Math.Matrix3x3, neutral: Math.Vector3)->f32 fail
{
    // DNG profile interpolation is linear in reciprocal temperature. Estimate the
    // white-balance temperature from the current camera-to-XYZ solution and iterate.
    const IlluminantA   = 2856.0_f32
    const IlluminantD65 = 6504.0_f32
    var fraction = 0.5_f32
    for 12
    {
        let combined = interpolateDngMatrix(first, second, fraction)
        if Math.abs(combined.determinant()) < 0.00001
        {
            fail InvalidFormatError{"DNG color matrix is singular"}
        }

        let white = combined.inverted().transformVector(neutral)
        let sum   = white.x + white.y + white.z
        if sum <= 0 or white.x <= 0 or white.y <= 0 or white.z <= 0
        {
            fail UnsupportedFormatError{"DNG camera neutral does not define a positive white point"}
        }

        let x = white.x / sum
        let y = white.y / sum
        if y <= 0.2 or y >= 0.5
        {
            fail UnsupportedFormatError{"DNG white point is outside the preview calibration range"}
        }

        // McCamy approximation for correlated color temperature within the profile range.
        let n           = (x - 0.3320) / (y - 0.1858)
        let estimate    = 5520.33 + n * (-6823.3 + n * (3525.0 - n * 449.0))
        let temperature = Math.clamp(estimate, IlluminantA, IlluminantD65)
        let next        = (1.0 / temperature - 1.0 / IlluminantA) / (1.0 / IlluminantD65 - 1.0 / IlluminantA)
        if Math.abs(next - fraction) < 0.00001
        {
            return next
        }

        fraction = next
    }

    fail UnsupportedFormatError{"DNG white-balance interpolation did not converge"}
}

internal func dngCameraToSrgb(profile: const *DngSensorIfd)->Math.Matrix3x3 fail
{
    // A developed preview needs an unambiguous in-file profile. Leave specialized
    // profile transforms to a full raw developer rather than silently bypassing them.
    const Excluded = [50723_u32, 50724, 50729, 50831, 50833, 50933, 50937, 50938, 50939, 50940, 50981, 50982, 52529]
    for tag in Excluded
    {
        if (try profile.field(tag)).count
        {
            fail UnsupportedFormatError{"DNG uses a camera profile transform outside the preview reader"}
        }
    }

    if try profile.integer(50879)
    {
        fail UnsupportedFormatError{"DNG sensor preview needs scene-referred color"}
    }

    let analog = try profile.field(50727)
    if analog.count
    {
        if analog.count != 3 or
           try analog.readNumber(0) != 1 or
           try analog.readNumber(1) != 1 or
           try analog.readNumber(2) != 1
        {
            fail UnsupportedFormatError{"DNG sensor preview needs unit analog balance"}
        }
    }

    let neutralField = try profile.field(50728)
    let forwardField = try profile.field(50964)
    if not neutralField.count or not forwardField.count
    {
        fail UnsupportedFormatError{"DNG sensor preview needs a camera neutral and forward matrix"}
    }

    if neutralField.count != 3 or neutralField.kind != 5
    {
        fail InvalidFormatError{"DNG camera neutral needs three unsigned rational values"}
    }

    let neutral = Math.Vector3{try neutralField.readNumber(0), try neutralField.readNumber(1), try neutralField.readNumber(2)}
    if Math.min(neutral.x, neutral.y, neutral.z) < 0.001 or Math.max(neutral.x, neutral.y, neutral.z) > 4
    {
        fail InvalidFormatError{"DNG camera neutral is out of range"}
    }

    var forward       = try readDngMatrix(forwardField)
    let secondForward = try profile.field(50965)
    let secondColor   = try profile.field(50722)
    if secondForward.count or secondColor.count
    {
        if not secondForward.count or
           not secondColor.count or
           try profile.integer(50778) != 17 or
           try profile.integer(50779) != 21
        {
            fail UnsupportedFormatError{"DNG sensor preview needs paired Standard A and D65 calibration matrices"}
        }

        let firstColor  = try readDngMatrix(try profile.field(50721))
        let lastColor   = try readDngMatrix(secondColor)
        let lastForward = try readDngMatrix(secondForward)
        let fraction    = try dngProfileFraction(&firstColor, &lastColor, neutral)
        forward = interpolateDngMatrix(&forward, &lastForward, fraction)
    }

    let white = forward.transformVector({1, 1, 1})
    if Math.abs(white.x - D50.x) > 0.01 or
       Math.abs(white.y - D50.y) > 0.01 or
       Math.abs(white.z - D50.z) > 0.01
    {
        fail InvalidFormatError{"DNG forward matrix does not map unit values to D50"}
    }

    let scale   = [D50.x / white.x, D50.y / white.y, D50.z / white.z]
    let balance = [1.0_f32 / neutral.x, 1.0_f32 / neutral.y, 1.0_f32 / neutral.z]
    for row in 3
    {
        for col in 3
        {
            forward.m[row, col] *= balance[row] * scale[col]
        }
    }

    let exposure = (try profile.number(50730)) + (try profile.number(51109))
    if Math.abs(exposure) > 8.0
    {
        fail UnsupportedFormatError{"DNG baseline exposure exceeds the preview range"}
    }

    let gain   = Math.exp2(exposure)
    var result = forward.multiplied(XyzD50ToSrgb)
    for row in 3
    {
        for col in 3
        {
            result.m[row, col] *= gain
        }
    }

    return result
}
