#global #[Swag.StrictSafety]
#global namespace Raw

using Swag, Core, Core.Errors

private struct CanonSmallChroma
{
    blue, red: s32
}

#[Swag.Inline]
private func readCanonSmallChroma(pair: [..] const u16)->CanonSmallChroma
{
    return {cast(s32, pair[2]) - 16384, cast(s32, pair[3]) - 16384}
}

#[Swag.Inline]
private func interpolateCanonSmallChroma(left, right: CanonSmallChroma)->CanonSmallChroma
{
    return {(left.blue + right.blue + 1) >> 1, (left.red + right.red + 1) >> 1}
}

#[Swag.Inline]
private func canon40DSmallRgb(luma: u16, chroma: CanonSmallChroma, gains: [3] s32)->[3] u16
{
    let y = cast(s32, luma) - 512
    let r = y + chroma.red
    let g = y + ((-778 * chroma.blue - (chroma.red * 2048)) >> 12)
    let b = y + chroma.blue
    return [cast(u16, Math.clamp((r * gains[0]) >> 10, 0, 32767)),
            cast(u16, Math.clamp((g * gains[1]) >> 10, 0, 32767)),
            cast(u16, Math.clamp((b * gains[2]) >> 10, 0, 32767))]
}

// D65 XYZ-to-camera calibration for EOS 40D sRAW, stored by columns.
private const Canon40DSmallD65 = Math.Matrix3x3{m: [[0.6071, -0.7653, -0.2025],
                                                    [-0.0747, 1.5365, 0.2553],
                                                    [-0.0856, 0.2441, 0.7315]]}

private struct CanonSmallLayout
{
    data:        ByteRange
    slices:      CanonSliceLayout
    gain:        [3] s32
    toSrgb:      Math.Matrix3x3
    orientation: u32
}

internal func hasCanonSmallPreviewProfile(reader: *Reader, root: *const Directory, rawDirectory: u32)->bool fail
{
    if try readTiffRawText(reader, root.model) != "Canon EOS 40D"
    {
        return false
    }

    let fields = try DngSensorIfd.open(reader, rawDirectory)
    return try fields.integer(0xC6C5) == 4
}

private func inspectCanonSmallPreview(reader: *Reader, root: *const Directory)->CanonSmallLayout fail
{
    if not try hasCanonSmallPreviewProfile(reader, root, reader.read32(12))
    {
        fail UnsupportedFormatError{"Canon sRAW is missing a calibrated preview profile"}
    }

    let sensor = try inspectCanonSensor(reader, root)
    var slices = sensor.slices
    if slices.width != 1944 or slices.height != 1296
    {
        fail UnsupportedFormatError{"Canon EOS 40D sRAW dimensions differ from its camera profile"}
    }

    // The slice table counts encoded samples. Each two pixels have four samples.
    if (slices.fullWidth | slices.lastWidth) & 1
    {
        fail InvalidFormatError{"Canon sRAW slice table has an odd sample count"}
    }

    slices.fullWidth /= 2
    slices.lastWidth /= 2

    let note   = try readCanonCr2Note(reader, root)
    let fields = try DngSensorIfd.open(ref note, note.headerBytes)
    let color  = try fields.field(0x4001)
    if color.kind != 3 or color.count != 692 or try color.readInteger(0) != 3
    {
        fail UnsupportedFormatError{"Canon EOS 40D sRAW needs known camera color metadata"}
    }

    let redGain   = try color.readInteger(0x4E)
    let greenGain = try color.readInteger(0x4F)
    let otherGain = try color.readInteger(0x50)
    let blueGain  = try color.readInteger(0x51)
    let highest   = Math.max(redGain, greenGain, otherGain, blueGain)
    if not redGain or not greenGain or not otherGain or not blueGain or highest > 4096
    {
        fail InvalidFormatError{"Canon sRAW color gains are out of range"}
    }

    let gain = [cast(s32, redGain * highest / 1024),
                cast(s32, greenGain * highest / 1024),
                cast(s32, blueGain * highest / 1024)]
    let red   = try color.readInteger(0x3F)
    let green = try color.readInteger(0x40)
    let blue  = try color.readInteger(0x42)
    if not red or not green or not blue
    {
        fail InvalidFormatError{"Canon sRAW needs positive as-shot gains"}
    }

    let neutral = Math.Vector3{cast(f32, green) / cast(f32, red), 1.0, cast(f32, green) / cast(f32, blue)}
    if Math.min(neutral.x, neutral.z) < 0.001 or Math.max(neutral.x, neutral.z) > 4.0
    {
        fail InvalidFormatError{"Canon sRAW white balance is out of range"}
    }

    let xyz = try adaptDngColorMatrixToD50(Canon40DSmallD65, neutral)
    return {data: sensor.data, slices, gain, toSrgb: cameraXyzToSrgb(xyz, 1.0), orientation: sensor.orientation}
}

private func renderCanonSmallPreview(result: *Image, layout: *const CanonSmallLayout, source: [..] const u16, step: u32) fail
{
    using Math.Simd

    let width  = layout.slices.width
    let height = layout.slices.height
    let rows   = cast(u32, result.height)
    let cols   = cast(u32, result.width)
    for row in rows
    {
        try Jpg.checkDecodeCancellation()
        let offsetY   = row * step
        let y         = offsetY + Math.min(step, height - offsetY) / 2
        let sourceRow = source[cast(u64, y) * width * 2 to]
        let targetRow = result.pixels.toSlice()[cast(u64, rows - 1 - row) * cast(u64, result.rowStride) to]
        for col in cols
        {
            let offsetX = col * step
            let x       = offsetX + Math.min(step, width - offsetX) / 2
            let pair    = sourceRow[(x & 0xFFFF_FFFE_u32) * 2 to]
            var chroma  = readCanonSmallChroma(pair)
            if x & 1 and x + 1 < width
            {
                chroma = interpolateCanonSmallChroma(chroma, readCanonSmallChroma(pair[4 to]))
            }

            let rgb = canon40DSmallRgb(pair[x & 1], chroma, layout.gain)
            const InverseWhite = 1.0_f32 / 16383.0
            let linear = layout.toSrgb.transformVector({Math.min(cast(f32, rgb[0]) * InverseWhite, 1.0),
                                                        Math.min(cast(f32, rgb[1]) * InverseWhite, 1.0),
                                                        Math.min(cast(f32, rgb[2]) * InverseWhite, 1.0)})
            let color = dngDisplayIndices(cast(F32x4, [linear.x, linear.y, linear.z, 0.0]))
            writeDngDisplayPixel(targetRow[col * 3 until col * 3 + 3].buffer, color[0], color[1], color[2])
        }
    }
}

internal func developCanonSmallPreview(bytes: [..] const u8, options: DecodeOptions, rasterSide: u32)->Preview fail
{
    var reader = Reader{bytes: bytes}
    let root   = try readCanonSensorRoot(ref reader)
    let layout = try inspectCanonSmallPreview(ref reader, ref root)
    let data   = layout.data
    let jpeg   = bytes[data.offset until data.offset + data.length]
    let width  = layout.slices.width
    let height = layout.slices.height
    let step   = rasterSide ? Math.max(Math.max(width, height) / rasterSide, 1_u32) : 1_u32
    let cols   = cast(s32, (width + step - 1) / step)
    let rows   = cast(s32, (height + step - 1) / step)
    try options.checkImage(cols, rows, .RGB8)
    var result = Preview{orientation: layout.orientation, encodedBytes: data.length, format: .Developed}
    result.image.init(cols, rows, .RGB8)
    if not options.decodePixels
    {
        try inspectCanonSmallLossless(jpeg, ref layout.slices)
        return #move result
    }

    let count       = cast(u64, width) * height
    let sampleBytes = count * 4
    if options.maxDecodedBytes and sampleBytes + result.image.byteCount > options.maxDecodedBytes
    {
        fail UnsupportedFormatError{"Canon sRAW samples exceed the decoded byte limit"}
    }

    var samples: Array!{u16}
    let decoded = samples.emplaceInitSlice(count * 2)
    try decodeCanonSmallLossless(jpeg, ref layout.slices, decoded.buffer)
    result.image.allocPixels()
    try renderCanonSmallPreview(ref result.image, ref layout, decoded, step)
    return #move result
}
