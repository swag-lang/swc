//! Format: Fujifilm RAF sensor mosaics with the 6×6 X-Trans filter arrangement.
//! Supported: Packed 12- and 14-bit samples and lossless compressed strips.
//! Role: Exposes the original mosaic with its calibration and develops a one-third resolution preview.

#global #[Swag.StrictSafety]
#global namespace Raw

using Swag, Core, Core.Errors

// Owns the samples and calibration of a Fujifilm X-Trans mosaic.
public struct FujifilmSensor
{
    public
    {
        width, height:         s32             // Stored sample dimensions, including any border samples.
        cropX, cropY:          s32             // Top-left photosite of the camera's recorded picture area.
        cropWidth, cropHeight: s32             // Dimensions of the camera's recorded picture area.
        bits:                  u32             // Number of significant bits per sample.
        orientation:           u32             // EXIF orientation. The samples retain their stored orientation.
        cfa:                   [6, 6] u8       // Filter of each photosite by row and column, repeated from the top left: 0 red, 1 green, 2 blue.
        black:                 [6, 6] u16      // Black level of each photosite, in the same arrangement as `cfa`.
        whiteBalance:          [3] u32         // Camera gains for red, green and blue, relative to each other.
        samples:               Array!{u16}     // Native-endian unsigned values in row order, starting at the top.
    }
}

// Loads the X-Trans mosaic of a Fujifilm RAF file.
//
// Reads packed 12- and 14-bit samples, and lossless compressed samples. The returned value
// owns the original samples, without black level subtraction or white balance.
// With `decodePixels: false`, the result describes the same mosaic without its samples.
// File and image limits in [[Pixel.DecodeOptions]] apply.
//
// Fails with a file access error, `InvalidFormatError` for malformed data, or
// `UnsupportedFormatError` for Bayer mosaics, lossy compression or exceeded limits.
public func loadFujifilmSensor(fileName: string, options: DecodeOptions = {})->FujifilmSensor fail
{
    const Format: ImageFormat = {"Fujifilm sensor", ".raf"}
    if not Format.matches(fileName)
    {
        fail UnsupportedFormatError{"no matching Fujifilm sensor decoder"}
    }

    var file = try File.MappedFile.open(fileName)
    let size = try file.size()
    try checkInputSize(size, options)
    let region = try file.map(0, size)
    return try decodeFujifilmSensor(region.bytes(), options)
}

// The arrangement of every X-Trans sensor when read from its first stored photosite.
internal const RafXTransPattern: [36] u8 = [1, 1, 0, 1, 1, 2,
                                            1, 1, 2, 1, 1, 0,
                                            2, 0, 1, 0, 2, 1,
                                            1, 1, 2, 1, 1, 0,
                                            1, 1, 0, 1, 1, 2,
                                            0, 2, 1, 2, 0, 1]

private struct RafColorProfile
{
    models:      [..] const string
    xyzToCamera: Math.Matrix3x3
}

// Color matrices for the D65 illuminant, as published in LibRaw's camera tables.
private const RafXTransProfiles: [..] const RafColorProfile = [
    RafColorProfile{models: ["X-Pro1", "X-E1", "X-M1"], xyzToCamera: Math.Matrix3x3{m: [[1.0413, -0.3721, -0.0733], [-0.3996, 1.164, 0.154], [-0.0993, 0.2361, 0.6011]]}},
    RafColorProfile{models: ["X-T1", "X-T10", "X-E2"], xyzToCamera: Math.Matrix3x3{m: [[0.8458, -0.4597, -0.1475], [-0.2451, 1.2447, 0.2482], [-0.0855, 0.2407, 0.6526]]}},
    RafColorProfile{models: ["X-E2S"], xyzToCamera: Math.Matrix3x3{m: [[1.1562, -0.3022, -0.0525], [-0.5118, 1.1007, 0.1569], [-0.0961, 0.2311, 0.6097]]}},
    RafColorProfile{models: ["X100S", "X100T"], xyzToCamera: Math.Matrix3x3{m: [[1.0592, -0.3514, -0.087], [-0.4262, 1.1355, 0.2025], [-0.1008, 0.2465, 0.6386]]}},
    RafColorProfile{models: ["X70"], xyzToCamera: Math.Matrix3x3{m: [[1.045, -0.3217, -0.0752], [-0.4329, 1.1105, 0.1758], [-0.0878, 0.2421, 0.6519]]}},
    RafColorProfile{models: ["X-Pro2", "X-T2", "X-T20", "X-E3", "X-H1", "X100F"], xyzToCamera: Math.Matrix3x3{m: [[1.1434, -0.3746, -0.0666], [-0.4948, 1.2042, 0.1479], [-0.121, 0.1903, 0.5235]]}},
    RafColorProfile{models: ["X-T3", "X-T30", "X-T30 II", "X-T4", "X-Pro3", "X-E4", "X-S10"], xyzToCamera: Math.Matrix3x3{m: [[1.3426, -0.4244, -0.058], [-0.6334, 1.2136, 0.1303], [-0.1177, 0.2371, 0.598]]}},
    RafColorProfile{models: ["X100V"], xyzToCamera: Math.Matrix3x3{m: [[1.3717, -0.4348, -0.069], [-0.649, 1.2266, 0.1286], [-0.1154, 0.2335, 0.6134]]}},
    RafColorProfile{models: ["X-T5", "X-T50", "X-H2", "X-E5", "X100VI"], xyzToCamera: Math.Matrix3x3{m: [[1.1809, -0.4248, -0.0514], [-0.5358, 1.2164, 0.1097], [-0.1141, 0.2343, 0.5848]]}},
    RafColorProfile{models: ["X-H2S", "X-S20", "X-M5", "X-T30 III"], xyzToCamera: Math.Matrix3x3{m: [[1.2836, -0.3087, -0.0035], [-0.5909, 1.1132, 0.0872], [-0.1032, 0.2236, 0.533]]}}]

private struct RafXTransLayout
{
    width, height, bits, orientation: u32
    crop:       RafGeometry
    black:      [36] u32
    balance:    [3] u32     // Red, green and blue.
    data:       ByteRange
    compressed: bool
}

private func findRafXTransProfile(bytes: [..] const u8)->maybe *const RafColorProfile
{
    // The header holds the model name in a zero-terminated field.
    let field  = bytes[28 until 60]
    var length = 0_u64
    while length < field.count and field[length]
    {
        length += 1
    }

    let model = cast(string, field[until length])
    for ref profile in RafXTransProfiles
    {
        for name in profile.models
        {
            if name == model
            {
                return profile
            }
        }
    }

    return null
}

internal func hasRafXTransProfile(bytes: [..] const u8)->bool
{
    return bytes.count >= 108 and findRafXTransProfile(bytes) != null
}

private func inspectRafXTrans(bytes: [..] const u8)->RafXTransLayout fail
{
    let directory = try openRafSensorDirectory(bytes)
    let reader    = ref directory.reader
    let fields    = try DngSensorIfd.open(reader, directory.sensor)
    let width     = try fields.integer(0xF001)
    let height    = try fields.integer(0xF002)
    let bits      = try fields.integer(0xF003)
    if width < 6 or height < 6 or width > 0xFFFF or height > 0xFFFF
    {
        fail InvalidFormatError{"Fujifilm RAF sensor dimensions are out of range"}
    }

    var layout = RafXTransLayout{width: width, height: height, bits: bits}
    layout.crop = try readRafGeometry(directory.metadata, width, height)
    if not layout.crop.xtrans
    {
        fail UnsupportedFormatError{"Fujifilm RAF sensor has no X-Trans filter arrangement"}
    }

    let strip = try fields.integer(0xF007)
    let size  = try fields.integer(0xF008)
    if strip < reader.headerBytes
    {
        fail InvalidFormatError{"Fujifilm RAF strip overlaps its directory header"}
    }

    discard try reader.checkedRange(strip, size)
    layout.data = {directory.offset + strip, size}
    let packedBits = cast(u64, width) * height * bits
    layout.compressed = cast(u64, size) * 8 < packedBits
    if bits != 12 and bits != 14 and (bits != 16 or not layout.compressed)
    {
        fail UnsupportedFormatError{"Fujifilm RAF sensor needs 12-bit, 14-bit or compressed samples"}
    }

    // Uncompressed samples fill whole 32-bit words.
    if not layout.compressed and (packedBits & 31 or cast(u64, size) * 8 != packedBits)
    {
        fail InvalidFormatError{"Fujifilm RAF strip does not cover the sensor"}
    }

    let blacks  = try fields.field(0xF00A)
    let balance = try fields.field(0xF00E)
    if blacks.kind != 4 or blacks.count != 36 or balance.kind != 4 or balance.count != 3
    {
        fail UnsupportedFormatError{"Fujifilm RAF needs X-Trans black levels and camera white balance"}
    }

    for index in 36_u32
    {
        let black = try blacks.readInteger(index)
        if black >= (1_u32 << bits) - 1
        {
            fail InvalidFormatError{"Fujifilm RAF black level meets or exceeds the white level"}
        }

        layout.black[index] = black
    }

    layout.orientation = readRafOrientation(bytes)
    if not layout.orientation
    {
        layout.orientation = directory.orientation ? directory.orientation : 1
    }

    layout.balance = [try balance.readInteger(1), try balance.readInteger(0), try balance.readInteger(2)]
    return layout
}

private func unpackRafSamples(samples: [..] u16, source: [..] const u8, bits: u32)
{
    let count = samples.count
    if bits == 14
    {
        for index in count
        {
            samples[index] = cast(u16, readRafPacked!{14}(source, index * 14))
        }

        return
    }

    for pair in count / 2
    {
        let input = source[pair * 3 until pair * 3 + 3]
        samples[pair * 2]     = cast(u16, input[0]) | ((cast(u16, input[1]) & 15) << 8)
        samples[pair * 2 + 1] = cast(u16, input[1] >> 4) | (cast(u16, input[2]) << 4)
    }
}

private func readRafXTransSamples(bytes: [..] const u8, layout: *const RafXTransLayout, options: DecodeOptions)->Array!{u16} fail
{
    let data = bytes[layout.data.offset until layout.data.offset + layout.data.length]
    let area = cast(u64, layout.width) * layout.height
    if options.maxDecodedBytes and area > options.maxDecodedBytes / 2
    {
        fail UnsupportedFormatError{"Fujifilm sensor samples exceed the decoded byte limit"}
    }

    var result: #returntype
    if layout.compressed
    {
        let compression = try readRafCompression(data, layout.width, layout.height, layout.bits)
        result.resize(area)
        try decodeRafCompression(result.toSlice(), data, ref compression, layout.width, layout.height, layout.bits)
    }
    else
    {
        result.resizeUninitialized(area)
        unpackRafSamples(result.toSlice(), data, layout.bits)
    }

    return #move result
}

internal func decodeFujifilmSensor(bytes: [..] const u8, options: DecodeOptions)->FujifilmSensor fail
{
    try checkInputSize(bytes.count, options)
    if not hasRafSignature(bytes)
    {
        fail InvalidFormatError{"Fujifilm RAF signature is missing"}
    }

    let layout = try inspectRafXTrans(bytes)
    let crop   = ref layout.crop
    try options.checkImage(cast(s32, layout.width), cast(s32, layout.height), .Gray16)
    var result = FujifilmSensor{width: cast(s32, layout.width), height: cast(s32, layout.height),
                                cropX: cast(s32, crop.x), cropY: cast(s32, crop.y),
                                cropWidth: cast(s32, crop.width), cropHeight: cast(s32, crop.height),
                                bits: layout.bits, orientation: layout.orientation, whiteBalance: layout.balance}
    for row in 6
    {
        for column in 6
        {
            result.cfa[row, column]   = RafXTransPattern[row * 6 + column]
            result.black[row, column] = cast(u16, layout.black[row * 6 + column])
        }
    }

    if layout.compressed
    {
        // A request without samples still reports unsupported compression.
        discard try readRafCompression(bytes[layout.data.offset until layout.data.offset + layout.data.length], layout.width, layout.height, layout.bits)
    }

    if options.decodePixels
    {
        result.samples = try readRafXTransSamples(bytes, ref layout, options)
    }

    return #move result
}

// Averages the photosites of square cells. Every 3×3 window of the arrangement holds the three colors.
private struct RafXTransRaster
{
    #[Swag.View]
    layout:       *const RafXTransLayout
    #[Swag.View]
    samples:      [..] const u16
    inverseRange: f32
    toSrgb:       Math.Matrix3x3
}

private impl RafXTransRaster
{
    mtd const renderRow(output: [..] u8, row, side: u32)
    {
        let layout = .layout
        let crop   = ref layout.crop
        let top    = row * side
        let bottom = Math.min(top + side, crop.height / 3 * 3)
        let right  = crop.width / 3 * 3
        for column in cast(u32, output.count / 3)
        {
            let first = column * side
            let end   = Math.min(first + side, right)
            var sums, counts: [3] u64
            for y in top until bottom
            {
                let start  = cast(u64, crop.y + y) * layout.width + crop.x
                let source = .samples[start until start + right]
                let phases = (crop.y + y) % 6 * 6
                var phase  = (crop.x + first) % 6
                for x in first until end
                {
                    let sample = cast(u32, source[x])
                    let black  = layout.black[phases + phase]
                    let color  = RafXTransPattern[phases + phase]
                    sums[color]   += sample > black ? sample - black : 0
                    counts[color] += 1
                    phase         = phase == 5 ? 0_u32 : phase + 1
                }
            }

            let camera = Math.Vector3{cast(f32, sums[0]) / cast(f32, counts[0]),
                                      cast(f32, sums[1]) / cast(f32, counts[1]),
                                      cast(f32, sums[2]) / cast(f32, counts[2])}
            let linear = .toSrgb.transformVector({Math.saturate(camera.x * .inverseRange),
                                                  Math.saturate(camera.y * .inverseRange),
                                                  Math.saturate(camera.z * .inverseRange)})
            let pixel = output[column * 3 until column * 3 + 3]
            pixel[0] = dngDisplayChannel(linear.x)
            pixel[1] = dngDisplayChannel(linear.y)
            pixel[2] = dngDisplayChannel(linear.z)
        }
    }

    mtd const render(side: u32)->Image fail
    {
        let crop = ref .layout.crop
        var result: #returntype
        result.init(cast(s32, (crop.width / 3 * 3 + side - 1) / side), cast(s32, (crop.height / 3 * 3 + side - 1) / side), .RGB8)
        result.allocPixels()
        let raster = me
        let rows   = result.storedRows()
        parallel for |raster, rows, side| row in rows.count()
        {
            // An image stores its rows from the bottom.
            raster.renderRow(rows.fromEnd(row), cast(u32, row), side)
        }

        try Jpg.checkDecodeCancellation()
        return #move result
    }
}

internal func developRafXTransPreview(bytes: [..] const u8, options: DecodeOptions, rasterSide: u32, progress: SensorPreviewProgress)->Preview fail
{
    let profile = findRafXTransProfile(bytes)
    if not profile
    {
        fail UnsupportedFormatError{"Fujifilm RAF has no camera color profile"}
    }

    let layout = try inspectRafXTrans(bytes)
    let width  = layout.crop.width / 3
    let height = layout.crop.height / 3
    let step   = rasterSide ? Math.max(Math.max(width, height) / rasterSide, 1_u32) : 1_u32
    var result = Preview{orientation: layout.orientation, encodedBytes: layout.data.length, format: .Developed}
    result.image.init(cast(s32, (width + step - 1) / step), cast(s32, (height + step - 1) / step), .RGB8)
    try options.checkImage(result.image.width, result.image.height, .RGB8)
    if not options.decodePixels
    {
        return #move result
    }

    var highest: u32
    for black in layout.black
    {
        highest = Math.max(highest, black)
    }

    let samples     = try readRafXTransSamples(bytes, ref layout, options)
    let cameraToXyz = try adaptDngColorMatrixToD50(profile.xyzToCamera, try rafNeutral(layout.balance))
    let raster      = RafXTransRaster{layout: ref layout, samples: samples.toSlice(),
                                      inverseRange: 1.0 / cast(f32, (1_u32 << layout.bits) - 1 - highest),
                                      toSrgb: cameraXyzToSrgb(cameraToXyz, 1.0)}
    if let publish = progress.onReady where progress.side and
                                            step == 1 and
                                            cast(u64, width) * height >= progress.minFullPixels and
                                            not Swag.isCancelled()
    {
        let previewStep = Math.max(width, height) / progress.side
        if previewStep > 1
        {
            var preview = try raster.render(3 * previewStep)
            publish(ref preview, layout.orientation)
        }
    }

    result.image = #move try raster.render(3 * step)
    return #move result
}
