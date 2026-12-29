//! Format: Camera profiles for a developed DNG color preview.
//! Supported: Three-plane, scene-referred profiles with camera neutral and calibrated matrices.
//! Role: Builds the row-vector transform from linear camera values to linear sRGB.

#global namespace Raw
#global #[Swag.StrictSafety]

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

private func interpolateDngMatrix(first, second: *const Math.Matrix3x3, fraction: f32)->Math.Matrix3x3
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

private func dngCalibrationTemperature(illuminant: u32)->f32 fail
{
    switch illuminant
    {
    case 17:
        return 2856     // Standard A

    case 21:
        return 6504     // D65

    case 23:
        return 5003     // D50
    }

    fail UnsupportedFormatError{"DNG uses a calibration illuminant outside the preview reader"}
}

private func dngProfileFraction(first, second: *const Math.Matrix3x3, neutral: Math.Vector3, firstTemperature, lastTemperature: f32)->f32 fail
{
    // DNG profile interpolation is linear in reciprocal temperature. Estimate the
    // white-balance temperature from the current camera-to-XYZ solution and iterate.
    let low             = Math.min(firstTemperature, lastTemperature)
    let high            = Math.max(firstTemperature, lastTemperature)
    let firstReciprocal = 1.0 / firstTemperature
    let reciprocalRange = 1.0 / lastTemperature - firstReciprocal
    var fraction        = 0.5_f32
    for _ in 12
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
        let temperature = Math.clamp(estimate, low, high)
        let next        = (1.0 / temperature - firstReciprocal) / reciprocalRange
        if Math.abs(next - fraction) < 0.00001
        {
            return next
        }

        fraction = next
    }

    fail UnsupportedFormatError{"DNG white-balance interpolation did not converge"}
}

private func forwardDngToXyz(forward: Math.Matrix3x3, neutral: Math.Vector3)->Math.Matrix3x3 fail
{
    let white = forward.transformVector({1, 1, 1})
    if Math.abs(white.x - D50.x) > 0.01 or
       Math.abs(white.y - D50.y) > 0.01 or
       Math.abs(white.z - D50.z) > 0.01
    {
        fail InvalidFormatError{"DNG forward matrix does not map unit values to D50"}
    }

    let scale   = [D50.x / white.x, D50.y / white.y, D50.z / white.z]
    let balance = [1.0_f32 / neutral.x, 1.0_f32 / neutral.y, 1.0_f32 / neutral.z]
    return Math.Matrix3x3{m: [
        [forward.m[0, 0] * balance[0] * scale[0], forward.m[0, 1] * balance[0] * scale[1],
         forward.m[0, 2] * balance[0] * scale[2]],
        [forward.m[1, 0] * balance[1] * scale[0], forward.m[1, 1] * balance[1] * scale[1],
         forward.m[1, 2] * balance[1] * scale[2]],
        [forward.m[2, 0] * balance[2] * scale[0], forward.m[2, 1] * balance[2] * scale[1],
         forward.m[2, 2] * balance[2] * scale[2]]]}
}

internal func adaptDngColorMatrixToD50(xyzToCamera: Math.Matrix3x3, neutral: Math.Vector3)->Math.Matrix3x3 fail
{
    if Math.abs(xyzToCamera.determinant()) < 0.00001
    {
        fail InvalidFormatError{"DNG color matrix is singular"}
    }

    // DNG Chapter 6 uses a chromatic adaptation in XYZ when there is no forward matrix.
    // Matrices act on row vectors, so multiply in camera-to-XYZ, Bradford, and reverse order.
    const Bradford = Math.Matrix3x3{m: [[0.8951, -0.7502, 0.0389],
                                        [0.2664, 1.7135, -0.0685],
                                        [-0.1614, 0.0367, 1.0296]]}
    let cameraToXyz = xyzToCamera.inverted()
    let sourceWhite = cameraToXyz.transformVector(neutral)
    let sourceCone  = Bradford.transformVector(sourceWhite)
    if Math.min(sourceWhite.x, sourceWhite.y, sourceWhite.z) <= 0 or
       Math.min(sourceCone.x, sourceCone.y, sourceCone.z) < 0.00001
    {
        fail UnsupportedFormatError{"DNG camera neutral does not define a positive white point"}
    }

    // Normalize to the brightest unsaturated camera channel. The provided neutral
    // can be an arbitrary multiple of the camera response to white.
    let maxNeutral = Math.max(neutral.x, neutral.y, neutral.z)
    let targetCone = Bradford.transformVector(D50)
    let scales     = [maxNeutral * targetCone.x / sourceCone.x,
                      maxNeutral * targetCone.y / sourceCone.y,
                      maxNeutral * targetCone.z / sourceCone.z]
    var scaled = Bradford
    for row in 3
    {
        for column in 3
        {
            scaled.m[row, column] *= scales[column]
        }
    }

    return cameraToXyz.multiplied(scaled).multiplied(Bradford.inverted())
}

private func checkIdentityDngCalibration(field: DngSensorField) fail
{
    if not field.count
    {
        return
    }

    if field.count != 9 or field.kind != 10
    {
        fail InvalidFormatError{"DNG camera calibration needs nine signed rational values"}
    }

    for index in 9_u64
    {
        let at          = field.data + index * 8
        let numerator   = field.reader.read32(at)
        let denominator = field.reader.read32(at + 4)
        if not denominator
        {
            fail InvalidFormatError{"DNG camera calibration has a zero denominator"}
        }

        if numerator != (index % 4 ? 0_u32 : denominator)
        {
            fail UnsupportedFormatError{"DNG sensor preview needs identity camera calibration"}
        }
    }
}

internal func dngCameraToSrgb(profile: *const DngSensorIfd, adjusted: *DngColorProfile)->Math.Matrix3x3 fail
    where ends adjusted.hueSatMap
    where ends adjusted.toneRamp
{
    // A developed preview needs an unambiguous in-file profile. Leave specialized
    // profile transforms to a full raw developer rather than silently bypassing them.
    const Excluded = [50729_u32, 50831, 50833, 50933, 50981, 50982, 52529]
    for tag in Excluded
    {
        if (try profile.field(tag)).count
        {
            fail UnsupportedFormatError{"DNG uses a camera profile transform outside the preview reader"}
        }
    }

    try checkIdentityDngCalibration(try profile.field(50723))
    try checkIdentityDngCalibration(try profile.field(50724))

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
    if not neutralField.count
    {
        fail UnsupportedFormatError{"DNG sensor preview needs a camera neutral"}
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

    let firstForward  = try profile.field(50964)
    let secondForward = try profile.field(50965)
    let firstColor    = try profile.field(50721)
    let secondColor   = try profile.field(50722)
    let dual          = secondColor.count != 0
    if (secondForward.count and (not firstForward.count or not dual)) or
       (firstForward.count and dual and not secondForward.count)
    {
        fail UnsupportedFormatError{"DNG sensor preview needs consistent forward calibration matrices"}
    }

    var xyzToCamera: Math.Matrix3x3
    var fraction:    f32
    if dual or not firstForward.count
    {
        if not firstColor.count
        {
            fail UnsupportedFormatError{"DNG sensor preview needs a color or forward matrix"}
        }

        xyzToCamera = try readDngMatrix(firstColor)
        if dual
        {
            let firstTemperature = try dngCalibrationTemperature(try profile.integer(50778))
            let lastTemperature  = try dngCalibrationTemperature(try profile.integer(50779))
            if firstTemperature == lastTemperature
            {
                fail UnsupportedFormatError{"DNG sensor preview needs distinct calibration illuminants"}
            }

            let lastColor = try readDngMatrix(secondColor)
            fraction    = try dngProfileFraction(ref xyzToCamera, ref lastColor, neutral, firstTemperature, lastTemperature)
            xyzToCamera = interpolateDngMatrix(ref xyzToCamera, ref lastColor, fraction)
        }
    }

    var cameraToXyz: Math.Matrix3x3
    if firstForward.count
    {
        var forward = try readDngMatrix(firstForward)
        if dual
        {
            let lastForward = try readDngMatrix(secondForward)
            forward = interpolateDngMatrix(ref forward, ref lastForward, fraction)
        }

        cameraToXyz = try forwardDngToXyz(forward, neutral)
    }
    else
    {
        cameraToXyz = try adaptDngColorMatrixToD50(xyzToCamera, neutral)
    }

    let exposure = (try profile.number(50730)) + (try profile.number(51109))
    if Math.abs(exposure) > 8.0
    {
        fail UnsupportedFormatError{"DNG baseline exposure exceeds the preview range"}
    }

    let gain = Math.exp2(exposure)
    try prepareDngColorProfile(profile, adjusted, cameraToXyz, XyzD50ToSrgb, neutral, fraction, gain, dual)
    return cameraXyzToSrgb(cameraToXyz, gain)
}

internal func cameraXyzToSrgb(cameraToXyz: Math.Matrix3x3, gain: f32)->Math.Matrix3x3
{
    var result = cameraToXyz.multiplied(XyzD50ToSrgb)
    for row in 3
    {
        for col in 3
        {
            result.m[row, col] *= gain
        }
    }

    return result
}
