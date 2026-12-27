#global #[Swag.StrictSafety]
//! Format: Calibrated Canon CR2 Bayer previews when no rendered image is stored.

#global namespace Raw

using Swag, Core, Core.Errors

private struct CanonPreviewProfile
{
    matrix: Math.Matrix3x3
    colorWords, colorVersion, white: u32
    balanceAt, blackAt, whiteAt:     u32
}

// Camera-specific D65 XYZ-to-camera profiles from RawSpeed, stored by columns.
private func canonPreviewProfile(model: string)->CanonPreviewProfile
{
    switch model
    {
    case "Canon EOS 350D DIGITAL", "Canon EOS DIGITAL REBEL XT", "Canon EOS Kiss Digital N": return {matrix: {m: [[0.6018, -0.8645, -0.1530],
                                                                                                                  [-0.0617, 1.5881, 0.1719],
                                                                                                                  [-0.0965, 0.2975, 0.7642]]},
                                                                                                     colorWords: 582, white: 4095, balanceAt: 0x19, blackAt: 0xA6}

    case "Canon EOS 5D Mark II": return {matrix: {m: [[0.4716, -0.7798, -0.1496],
                                                      [0.0603, 1.5474, 0.1937],
                                                      [-0.0830, 0.2480, 0.6651]]},
                                         colorWords: 1250, colorVersion: 6, balanceAt: 0x3F, blackAt: 0x2CB, whiteAt: 0x2CF}

    case "Canon EOS 5D Mark IV": return {matrix: {m: [[0.6446, -0.4436, -0.0952],
                                                      [-0.0366, 1.2204, 0.2496],
                                                      [-0.0864, 0.2513, 0.6348]]},
                                         colorWords: 1592, colorVersion: 13, balanceAt: 0x3F, blackAt: 0x30A, whiteAt: 0x30E}

    case "Canon EOS 5DS", "Canon EOS 5DS R": return {matrix: {m: [[0.6250, -0.5153, -0.1249],
                                                                  [-0.0711, 1.2794, 0.2198],
                                                                  [-0.0808, 0.2636, 0.5610]]},
                                                     colorWords: 1560, colorVersion: 12, balanceAt: 0x3F, blackAt: 0x30A, whiteAt: 0x30E}
    }

    return {}
}

internal func hasCanonPreviewProfile(model: string)->bool
{
    return canonPreviewProfile(model).colorWords != 0
}

private func inspectCanonPreview(reader: *Reader, root: *const Directory, sensor: *const CanonSensorLayout, bits: u32)->DngSensorPreview fail
{
    let profile = canonPreviewProfile(try readTiffRawText(reader, root.model))
    if not profile.colorWords or bits != (profile.white ? 12_u32 : 14_u32)
    {
        fail UnsupportedFormatError{"Canon CR2 is missing a calibrated preview profile"}
    }

    let note     = try readCanonCr2Note(reader, root)
    let fields   = try DngSensorIfd.open(ref note, note.headerBytes)
    let geometry = try fields.field(0x00E0)
    if geometry.kind != 3 or geometry.count < 9
    {
        fail UnsupportedFormatError{"Canon CR2 preview needs a recorded sensor crop"}
    }

    let width  = sensor.slices.width
    let height = sensor.slices.height
    let cropX  = try geometry.readInteger(5)
    let cropY  = try geometry.readInteger(6)
    let right  = try geometry.readInteger(7)
    let bottom = try geometry.readInteger(8)
    if cropX >= right or cropY >= bottom or right >= width or bottom >= height
    {
        fail InvalidFormatError{"Canon CR2 preview crop lies outside the sensor"}
    }

    let cols = right - cropX + 1
    let rows = bottom - cropY + 1

    let color = try fields.field(0x4001)
    if color.kind != 3 or
       color.count != profile.colorWords or
       (profile.colorVersion and try color.readInteger(0) != profile.colorVersion)
    {
        fail UnsupportedFormatError{"Canon CR2 preview needs known camera color metadata"}
    }

    let white = profile.white ? profile.white : try color.readInteger(profile.whiteAt)
    if not white or white >= 1_u32 << bits
    {
        fail InvalidFormatError{"Canon CR2 preview white level exceeds the sensor precision"}
    }

    var redPhase: u32
    for phase in 4_u32
    {
        if sensor.cfa[phase] == 0
        {
            redPhase = phase
            break
        }
    }

    redPhase ^= ((cropY & 1) << 1) | (cropX & 1)
    var result = DngSensorPreview{rawWidth: width, rawHeight: height, bits: 16, compression: 1,
                                  width: cols / 2, height: rows / 2, cropX, cropY, orientation: sensor.orientation,
                                  channels: [redPhase, redPhase ^ 1, redPhase ^ 2, redPhase ^ 3],
                                  littleEndian: Math.littleEndianToNative(1_u16) == 1}
    var highest: u32
    for phase in 4_u32
    {
        // Canon records levels in RGGB order. The preview may start on a different Bayer phase.
        let level = try color.readInteger(profile.blackAt + phase)
        if level >= white
        {
            fail InvalidFormatError{"Canon CR2 preview black level meets or exceeds the white level"}
        }

        result.black[phase ^ redPhase] = cast(f32, level)
        highest = Math.max(highest, level)
    }

    result.inverseRange = 1.0 / cast(f32, white - highest)

    let red    = try color.readInteger(profile.balanceAt)
    let green1 = try color.readInteger(profile.balanceAt + 1)
    let green2 = try color.readInteger(profile.balanceAt + 2)
    let blue   = try color.readInteger(profile.balanceAt + 3)
    if not red or not blue or not green1 or not green2
    {
        fail InvalidFormatError{"Canon CR2 preview needs positive as-shot gains"}
    }

    // Both green phases feed the same output channel.
    let green   = cast(f32, green1 + green2) * 0.5
    let neutral = Math.Vector3{green / cast(f32, red), 1.0, green / cast(f32, blue)}
    if Math.min(neutral.x, neutral.z) < 0.001 or Math.max(neutral.x, neutral.z) > 4.0
    {
        fail InvalidFormatError{"Canon CR2 preview white balance is out of range"}
    }

    result.toSrgb = cameraXyzToSrgb(try adaptDngColorMatrixToD50(profile.matrix, neutral), 1.0)
    return #move result
}

internal func developCanonPreview(bytes: [..] const u8, options: DecodeOptions, rasterSide: u32, progress: SensorPreviewProgress)->Preview fail
{
    var reader        = Reader{bytes: bytes}
    let root          = try readCanonSensorRoot(ref reader)
    let sensor        = try inspectCanonSensor(ref reader, ref root)
    let data          = sensor.data
    let jpeg          = bytes[data.offset until data.offset + data.length]
    let bits          = try inspectCanonLossless(jpeg, ref sensor.slices)
    var layout        = try inspectCanonPreview(ref reader, ref root, ref sensor, bits)
    var headerOptions = options
    headerOptions.decodePixels = false
    var image = try decodeDngSensorPreview([], ref layout, headerOptions, rasterSide)
    if options.decodePixels
    {
        let count = cast(u64, sensor.slices.width) * sensor.slices.height
        if options.maxDecodedBytes and count > options.maxDecodedBytes / 2
        {
            fail UnsupportedFormatError{"Canon CR2 sensor samples exceed the decoded byte limit"}
        }

        var words: Array!{u16}
        let samples = words.emplaceInitSlice(count)
        discard try decodeCanonLossless(jpeg, ref sensor.slices, samples.buffer)
        let pixels = Slice.asBytes(samples)
        layout.data.length = pixels.count
        image = try decodeDngSensorPreview(pixels, ref layout, options, rasterSide, progress)
    }

    return {image: #move image, orientation: sensor.orientation, encodedBytes: data.length, format: .Developed}
}
