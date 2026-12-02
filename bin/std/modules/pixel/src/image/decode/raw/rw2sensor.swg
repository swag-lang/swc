//! Format: 14-bit CFA mosaics in Panasonic RW2 raw format 7.
//! Role: Reads a bounded sensor strip and returns the original photosites.

#global namespace Raw

using Swag, Core, Core.Errors

// Owns unscaled Panasonic photosites, including the sensor borders.
public struct PanasonicSensor
{
    public
    {
        width, height: s32        // Stored mosaic dimensions.
        bits:          u32        // Nominal precision of the stored samples.
        orientation:   u32        // EXIF orientation. Samples retain their stored orientation.
        cfa:           [4] u8     // Top-left, top-right, bottom-left and bottom-right: 0 red, 1 green, 2 blue.
        samples:       Array!{u16} // Native-endian unsigned values, top row first.
    }
}

private struct PanasonicC7Layout
{
    width, height, orientation, directory: u32
    cfa:  [4] u8
    data: ByteRange
}

private func readPanasonicC7(reader: const *Reader, root: Rw2Root)->PanasonicC7Layout fail
{
    let fields = try DngSensorIfd.open(reader, root.directory)
    if try fields.integer(0x002D) != 7 or try fields.integer(0x000B) != 34316 or try fields.integer(0x000A) != 14
    {
        fail UnsupportedFormatError{"Panasonic sensor needs 14-bit raw format 7"}
    }

    let width  = try fields.integer(0x0002)
    let height = try fields.integer(0x0003)
    let cfa    = try fields.integer(0x0009)
    if width < 9 or width > Swag.S32.Max / 2 or width % 9 or not height or height > Swag.S32.Max or
       not cfa or cfa > 4 or try fields.integer(0x0116, height) != height
    {
        fail InvalidFormatError{"Panasonic sensor geometry is invalid"}
    }

    let offset = try fields.integer(0x0118)
    let length = try fields.integer(0x0117)
    let expected = cast(u64, width / 9) * height * 16
    if offset < reader.headerBytes or length != expected
    {
        fail InvalidFormatError{"Panasonic sensor strip does not cover the mosaic"}
    }
    discard try reader.checkedRange(offset, length)

    const Patterns: [4][4] u8 = [[0, 1, 1, 2], [1, 0, 2, 1], [1, 2, 0, 1], [2, 1, 1, 0]]
    return {width, height, root.orientation ? root.orientation : 1, root.directory, Patterns[cfa - 1], {offset, length}}
}

private func unpackPanasonicSensor(bytes: const [..] u8, layout: const *PanasonicC7Layout, options: DecodeOptions)->PanasonicSensor fail
{
    let width = cast(s32, layout.width)
    let height = cast(s32, layout.height)
    try options.checkImage(width, height, .Gray16)
    var result = PanasonicSensor{width, height, 14, layout.orientation, layout.cfa}
    if options.decodePixels
    {
        let count = cast(u64, layout.width) * layout.height
        result.samples.reserve(count)
        result.samples.count = count
        let input = bytes[layout.data.offset until layout.data.offset + layout.data.length]
        try decodePanasonicC7(result.samples.toSlice(), input, layout.width, layout.height)
    }
    return #move result
}

// Maps a Panasonic RW2 or Leica RWL file and returns its stored 14-bit format 7 mosaic.
// A request with `decodePixels: false` validates the layout without allocating samples.
public func loadPanasonicSensor(fileName: string, options: DecodeOptions = {})->PanasonicSensor fail
{
    const Format: ImageFormat = {"Panasonic sensor", ".rw2;.rwl"}
    if not Format.matches(fileName)
    {
        fail UnsupportedFormatError{"no matching Panasonic sensor decoder"}
    }

    var file = try File.MappedFile.open(fileName)
    let size = try file.size()
    try checkInputSize(size, options)
    let region = try file.map(0, size)
    let bytes = region.bytes()
    let root = try readRw2Root(bytes)
    var reader = Reader{bytes: bytes, littleEndian: true, headerBytes: Rw2HeaderSize}
    let layout = try readPanasonicC7(&reader, root)
    return try unpackPanasonicSensor(bytes, &layout, options)
}

// Panasonic DC-S5 color matrix and saturation from the RawSpeed camera calibration table.
private const PanasonicS5D65 = Math.Matrix3x3{m: [[0.9744, -0.4899, -0.0798],
                                                  [-0.3905, 1.2807, 0.1630],
                                                  [-0.0779, 0.2324, 0.5827]]}
private const PanasonicS5White = 16_380_u32

internal func hasPanasonicPreviewProfile(bytes: const [..] u8, directory: u32)->bool fail
{
    var reader = Reader{bytes: bytes, littleEndian: true, headerBytes: Rw2HeaderSize}
    let root = try reader.readDirectory(directory)
    if not root.model or try readTiffRawText(&reader, root.model) != "DC-S5"
    {
        return false
    }
    let fields = try DngSensorIfd.open(&reader, directory)
    return try fields.integer(0x002D) == 7 and try fields.integer(0x000A) == 14
}

internal func developPanasonicPreview(bytes: const [..] u8, options: DecodeOptions, rasterSide: u32,
                                      progress: SensorPreviewProgress)->Preview fail
{
    let root = try readRw2Root(bytes)
    var reader = Reader{bytes: bytes, littleEndian: true, headerBytes: Rw2HeaderSize}
    let sensor = try readPanasonicC7(&reader, root)
    let fields = try DngSensorIfd.open(&reader, sensor.directory)
    let left = try fields.integer(0x0005)
    let top = try fields.integer(0x0004)
    let right = try fields.integer(0x0007)
    let bottom = try fields.integer(0x0006)
    if sensor.width != 6048 or sensor.height != 4016 or left != 12 or top != 8 or right != 6012 or bottom != 4008 or
       sensor.cfa != [0_u8, 1, 1, 2]
    {
        fail UnsupportedFormatError{"Panasonic preview has no calibration for this Bayer geometry"}
    }

    let blackR = try fields.integer(0x001C, PanasonicS5White)
    let blackG = try fields.integer(0x001D, PanasonicS5White)
    let blackB = try fields.integer(0x001E, PanasonicS5White)
    let black = Math.max(blackG, Math.max(blackR, blackB))
    let red = try fields.integer(0x0024)
    let green = try fields.integer(0x0025)
    let blue = try fields.integer(0x0026)
    if black >= PanasonicS5White or not red or not green or not blue
    {
        fail InvalidFormatError{"Panasonic preview has invalid black level or white balance"}
    }

    let neutral = Math.Vector3{cast(f32, green) / cast(f32, red), 1.0, cast(f32, green) / cast(f32, blue)}
    if neutral.x < 0.001 or neutral.x > 4 or neutral.z < 0.001 or neutral.z > 4
    {
        fail InvalidFormatError{"Panasonic preview white balance is out of range"}
    }
    let cameraToXyz = try adaptDngColorMatrixToD50(PanasonicS5D65, neutral)
    var layout = DngSensorPreview{rawWidth: sensor.width, rawHeight: sensor.height, bits: 16, compression: 1,
                                  activeWidth: sensor.width, activeHeight: sensor.height,
                                  width: (right - left) / 2, height: (bottom - top) / 2, cropX: left, cropY: top,
                                  black: [cast(f32, blackR), cast(f32, blackG), cast(f32, blackG), cast(f32, blackB)],
                                  channels: [0, 1, 2, 3], inverseRange: 1.0 / cast(f32, PanasonicS5White - black),
                                  toSrgb: cameraXyzToSrgb(cameraToXyz, 1.0), orientation: sensor.orientation,
                                  littleEndian: Math.littleEndianToNative(1_u16) == 1}
    let longest = Math.max(layout.width, layout.height)
    layout.panasonicPacked = true
    layout.data = sensor.data
    if not options.decodePixels or (rasterSide and longest / rasterSide > 1)
    {
        return {image: try decodeDngSensorPreview(bytes, &layout, options, rasterSide),
                orientation: layout.orientation, encodedBytes: sensor.data.length, format: .Developed}
    }

    var probeOptions = options
    probeOptions.decodePixels = false
    discard try decodeDngSensorPreview([], &layout, probeOptions, rasterSide)
    var sensorOptions = options
    sensorOptions.maxPixels = 0
    try sensorOptions.checkImage(cast(s32, sensor.width), cast(s32, sensor.height), .Gray16)
    let area = cast(u64, layout.width) * layout.height
    if let publish = progress.onReady where progress.side and longest / progress.side > 1 and
                                           area >= progress.minFullPixels and not Swag.isCancelled()
    {
        var first = try decodeDngSensorPreview(bytes, &layout, options, progress.side)
        publish(&first, layout.orientation)
    }

    let mosaic = try unpackPanasonicSensor(bytes, &sensor, sensorOptions)
    let samples = mosaic.samples.toSlice()
    let words = Swag.makeSlice(cast(const [*] u8, samples.buffer), samples.count * 2)
    layout.panasonicPacked = false
    layout.data = {0, words.count}
    var image = try decodeDngSensorPreview(words, &layout, options, rasterSide)
    return {image: #move image, orientation: layout.orientation, encodedBytes: sensor.data.length, format: .Developed}
}
