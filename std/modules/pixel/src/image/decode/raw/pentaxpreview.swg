#global #[Swag.StrictSafety]
//! Format: Calibrated Pentax Bayer previews when no rendered image is stored.

#global namespace Raw

using Swag, Core, Core.Errors

// D65 XYZ-to-camera profiles for the verified single-shot PEF bodies.
private const PentaxK10D65 = Math.Matrix3x3{m: [[0.9679, -0.8622, -0.0975],
                                                [-0.2965, 1.6514, 0.0883],
                                                [-0.0811, 0.2182, 0.9793]]}
private const PentaxK5D65 = Math.Matrix3x3{m: [[0.8713, -0.4342, -0.0722],
                                               [-0.2833, 1.1900, 0.1543],
                                               [-0.0743, 0.2772, 0.6247]]}

internal func hasPentaxPreviewProfile(model: string)->bool
{
    return model == "PENTAX K10D" or model == "PENTAX K-5"
}

private func inspectPentaxPreview(reader: *Reader, root: *const Directory, sensor: *const PentaxSensorLayout)->DngSensorPreview fail
{
    let model  = try readTiffRawText(reader, root.model)
    let k5     = model == "PENTAX K-5"
    let width  = k5 ? 4992_u32 : 3936_u32
    let height = k5 ? 3284_u32 : 2624_u32
    let phase  = k5 ? 3_u32 : 0_u32
    if not hasPentaxPreviewProfile(model) or
       sensor.width != width or
       sensor.height != height or
       sensor.bits != (k5 ? 14_u32 : 12_u32) or
       sensor.cfa[phase] != 0 or
       sensor.cfa[phase ^ 3] != 2 or
       sensor.cfa[phase ^ 1] != 1 or
       sensor.cfa[phase ^ 2] != 1
    {
        fail UnsupportedFormatError{"Pentax PEF sensor differs from its calibrated preview profile"}
    }

    let note     = try readPentaxSensorNote(reader, root)
    let settings = try DngSensorIfd.open(ref note, note.headerBytes + 6)
    let black    = try settings.field(0x0200)
    let balance  = try settings.field(0x0201)
    if black.kind != 3 or black.count != 4 or balance.kind != 3 or balance.count != 4
    {
        fail UnsupportedFormatError{"Pentax PEF preview needs recorded black levels and white balance"}
    }

    let red   = try balance.readInteger(0)
    let green = try balance.readInteger(1)
    let blue  = try balance.readInteger(3)
    if not red or not green or not blue or green != try balance.readInteger(2)
    {
        fail UnsupportedFormatError{"Pentax PEF preview needs positive gains and matching greens"}
    }

    // Camera profiles supply the active framing on files without a recorded raw crop.
    let cropX  = k5 ? 12_u32 : 0_u32
    let cols   = k5 ? 4942_u32 : 3888_u32
    let rows   = k5 ? 3224_u32 : 2608_u32
    var result = DngSensorPreview{rawWidth: width, rawHeight: height, bits: 16, compression: 1,
                                  width: cols / 2, height: rows / 2, cropX, orientation: sensor.orientation,
                                  littleEndian: Math.littleEndianToNative(1_u16) == 1,
                                  channels: [phase, phase ^ 1, phase ^ 2, phase ^ 3]}
    let white = (1_u32 << sensor.bits) - 1
    var highest: u32
    for index in 4_u32
    {
        // The metadata lists levels in RGGB order for both sensor patterns.
        let level = try black.readInteger(index ^ phase)
        if level >= white
        {
            fail InvalidFormatError{"Pentax PEF black level meets or exceeds the white level"}
        }

        result.black[index] = cast(f32, level)
        highest = Math.max(highest, level)
    }

    result.inverseRange = 1.0 / cast(f32, white - highest)
    let neutral = Math.Vector3{cast(f32, green) / cast(f32, red), 1.0, cast(f32, green) / cast(f32, blue)}
    if Math.min(neutral.x, neutral.z) < 0.001 or Math.max(neutral.x, neutral.z) > 4.0
    {
        fail InvalidFormatError{"Pentax PEF white balance is out of range"}
    }

    let xyz = try adaptDngColorMatrixToD50(k5 ? PentaxK5D65 : PentaxK10D65, neutral)
    result.toSrgb = cameraXyzToSrgb(xyz, 1.0)
    return #move result
}

internal func developPentaxPreview(bytes: [..] const u8, options: DecodeOptions, rasterSide: u32, progress: SensorPreviewProgress)->Preview fail
{
    var reader        = Reader{bytes: bytes}
    let root          = try reader.readExifRoot()
    let sensor        = try inspectPentaxSensor(ref reader, ref root)
    var layout        = try inspectPentaxPreview(ref reader, ref root, ref sensor)
    var headerOptions = options
    headerOptions.decodePixels = false
    var image = try decodeDngSensorPreview([], ref layout, headerOptions, rasterSide)
    if options.decodePixels
    {
        let count = cast(u64, sensor.width) * sensor.height
        if options.maxDecodedBytes and count > options.maxDecodedBytes / 2
        {
            fail UnsupportedFormatError{"Pentax PEF sensor samples exceed the decoded byte limit"}
        }

        var words: Array!{u16}
        let samples = words.emplaceSlice(count)
        try unpackPentaxSensor(bytes, ref sensor, samples.buffer)
        let pixels = Slice.asBytes(samples)
        layout.data.length = pixels.count
        image = try decodeDngSensorPreview(pixels, ref layout, options, rasterSide, progress)
    }

    return {image: #move image, orientation: sensor.orientation, encodedBytes: sensor.data.length, format: .Developed}
}
