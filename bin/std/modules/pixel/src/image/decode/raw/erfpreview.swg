#global #[Swag.Proven(.BoundCheck)]
//! Format: Calibrated Epson R-D1 Bayer previews.
//! Role: Develops a half-resolution preview when the ERF contains no usable rendered image.

#global namespace Raw

using Swag, Core, Core.Errors

// Transposed XYZ-to-camera calibration from the published R-D1 profiles in LibRaw and libopenraw.
private const EpsonRd1Matrix = Math.Matrix3x3{m: [[0.6827, -0.8429, -0.0704],
                                                  [-0.1878, 1.6012, 0.0592],
                                                  [-0.0732, 0.2564, 0.7145]]}
private const EpsonRd1White = 4095_u32

internal func hasEpsonPreviewProfile(reader: *const Reader, model: u64)->bool fail
{
    const Model = "R-D1\0"
    if not model or reader.read16(model + 2) != 2
    {
        return false
    }

    let field = try reader.entryData(model, 1)
    return field.count == Model.count and Memory.compare(reader.bytes.buffer + field.offset, Model.buffer, Model.count) == 0
}

private func inspectEpsonPreview(bytes: [..] const u8, sensor: *const EpsonSensor, packedStrip: *ByteRange)->DngSensorPreview fail
{
    if sensor.width != 3040 or sensor.height != 2024 or sensor.cfa != [0_u8, 1, 1, 2]
    {
        fail UnsupportedFormatError{"Epson preview needs the calibrated R-D1 mosaic"}
    }

    var reader = Reader{bytes: bytes}
    let root   = try reader.readExifRoot()
    if not try hasEpsonPreviewProfile(ref reader, root.model)
    {
        fail UnsupportedFormatError{"Epson preview needs a validated R-D1 camera profile"}
    }

    let exifAt = try reader.scalar(root.exifDirectory)
    if not exifAt
    {
        fail UnsupportedFormatError{"Epson preview needs camera calibration metadata"}
    }

    let exif   = try reader.readDirectory(exifAt)
    let fields = try DngSensorIfd.open(ref reader, exifAt)
    if try fields.integer(0xA001) != 1
    {
        fail UnsupportedFormatError{"Epson preview needs an sRGB camera exposure"}
    }

    if not exif.makerNote or reader.read16(exif.makerNote + 2) != 7
    {
        fail UnsupportedFormatError{"Epson preview needs camera calibration metadata"}
    }

    let maker = try reader.entryData(exif.makerNote, 1)
    const Signature: [6] u8 = ['E', 'P', 'S', 'O', 'N', 0]
    if maker.count < 14 or
       maker.offset + 8 > Swag.U32.Max or
       Memory.compare(bytes.buffer + maker.offset, Signature.buffer, Signature.count)
    {
        fail UnsupportedFormatError{"Epson preview needs an Epson maker note"}
    }

    let note = try DngSensorIfd.open(ref reader, cast(u32, maker.offset + 8))
    if cast(u64, note.count) * 12 > maker.count - 14
    {
        fail InvalidFormatError{"Epson calibration directory exceeds its maker note"}
    }

    let area   = try note.field(0x0400)
    let black  = try note.field(0x0401)
    let white  = try note.field(0x0E80)
    let width  = try note.integer(0x020B)
    let height = try note.integer(0x020C)
    if area.kind != 7 or
       area.count != 8 or
       black.kind != 4 or
       black.count != 4 or
       white.kind != 7 or
       white.count < 52 or
       width != 3008 or
       height != 2000 or
       reader.read16(area.data) or
       reader.read16(area.data + 2) or
       reader.read16(area.data + 4) != sensor.width or
       reader.read16(area.data + 6) != sensor.height
    {
        fail UnsupportedFormatError{"Epson preview needs the calibrated R-D1 crop, black levels and white balance"}
    }

    let red  = cast(f32, reader.read16(white.data + 48)) * (567.0_f32 / 65_536.0)
    let blue = cast(f32, reader.read16(white.data + 50)) * (431.0_f32 / 65_536.0)
    if red < 0.25 or blue < 0.25 or red > 8 or blue > 8
    {
        fail InvalidFormatError{"Epson preview white balance is out of range"}
    }

    let rawWidth  = cast(u32, sensor.width)
    let rawHeight = cast(u32, sensor.height)
    var layout    = DngSensorPreview{rawWidth: rawWidth, rawHeight: rawHeight, bits: 16, compression: 1,
                                     cropX: (rawWidth - width) / 2, cropY: (rawHeight - height) / 2,
                                     width: width / 2, height: height / 2, channels: [0, 1, 2, 3],
                                     activeWidth: rawWidth, activeHeight: rawHeight, littleEndian: true,
                                     orientation: sensor.orientation}
    var highest: u32
    for channel in 4_u32
    {
        let level = try black.readInteger(channel)
        if level >= EpsonRd1White
        {
            fail InvalidFormatError{"Epson black level meets or exceeds the white level"}
        }

        layout.black[channel] = cast(f32, level)
        highest = Math.max(highest, level)
    }

    let neutral     = Math.Vector3{1.0 / red, 1.0, 1.0 / blue}
    let cameraToXyz = try adaptDngColorMatrixToD50(EpsonRd1Matrix, neutral)
    layout.toSrgb       = cameraXyzToSrgb(cameraToXyz, 1.0)
    layout.inverseRange = 1.0 / cast(f32, EpsonRd1White - highest)
    let directories = try reader.values(root.subDirectories)
    if directories.count == 1
    {
        let mosaic  = try DngSensorIfd.open(ref reader, reader.valueAt(directories, 0))
        let offsets = try mosaic.field(273)
        let lengths = try mosaic.field(279)
        if offsets.count == 1 and lengths.count == 1
        {
            deref packedStrip = {try offsets.readInteger(0), try lengths.readInteger(0)}
        }
    }

    return #move layout
}

#[Swag.Inline]
private func readEpsonPreviewPair(row: [*] const u8, x: u32)->u32
{
    let at   = x / 10 * 16 + (x % 10) / 2 * 3
    let pair = Math.bigEndianToNative(cast([*] const u32, row + at)[0]) >> 8
    return (pair >> 12) | ((pair & 0xFFF) << 16)
}

private func developEpsonReduced(source: [*] const u8, layout: *DngSensorPreview, options: DecodeOptions, step: u32)->Image fail
{
    let width  = (layout.width + step - 1) / step
    let height = (layout.height + step - 1) / step
    let count  = cast(u64, width) * height * 4
    if options.maxDecodedBytes and count > options.maxDecodedBytes / 2
    {
        fail UnsupportedFormatError{"Epson reduced mosaic exceeds the decoded byte limit"}
    }

    var samples: Array!{u16}
    samples.reserve(count)
    samples.count = count
    let target = cast([*] u32, samples.storage())
    let pitch  = cast(u64, layout.rawWidth / 10) * 16
    for y in height
    {
        try Jpg.checkDecodeCancellation()
        let row    = y * step + Math.min(step, layout.height - y * step) / 2
        let first  = source + (cast(u64, row) * 2 + layout.cropY) * pitch
        let second = first + pitch
        let output = target + cast(u64, y) * 2 * width
        for x in width
        {
            let column = x * step + Math.min(step, layout.width - x * step) / 2
            let sample = column * 2 + layout.cropX
            output[x]         = readEpsonPreviewPair(first, sample)
            output[x + width] = readEpsonPreviewPair(second, sample)
        }
    }

    layout.cropX        = 0
    layout.cropY        = 0
    layout.rawWidth     = width * 2
    layout.rawHeight    = height * 2
    layout.activeWidth  = layout.rawWidth
    layout.activeHeight = layout.rawHeight
    layout.width        = width
    layout.height       = height
    let words = samples.toSlice()
    let bytes = Swag.makeSlice(cast([*] const u8, words.buffer), words.count * 2)
    layout.data.length = bytes.count
    return try decodeDngSensorPreview(bytes, layout, options)
}

internal func developEpsonPreview(bytes: [..] const u8, options: DecodeOptions, rasterSide: u32, progress: SensorPreviewProgress)->Preview fail
{
    var calibrationOptions = options
    calibrationOptions.decodePixels    = false
    calibrationOptions.maxPixels       = 0
    calibrationOptions.maxDecodedBytes = 0
    let calibration = try decodeEpsonSensor(bytes, calibrationOptions)
    var packedStrip: ByteRange
    var layout      = try inspectEpsonPreview(bytes, ref calibration, ref packedStrip)
    let encoded     = cast(u64, layout.rawWidth / 10) * 16 * layout.rawHeight

    var probeOptions = options
    probeOptions.decodePixels = false
    var description = try decodeDngSensorPreview([], ref layout, probeOptions, rasterSide)
    if not options.decodePixels
    {
        return {image: #move description, orientation: layout.orientation, encodedBytes: encoded, format: .Developed}
    }

    let step = rasterSide ? Math.max(layout.width, layout.height) / rasterSide : 1_u32
    if step > 1 and packedStrip.length
    {
        var image = try developEpsonReduced(bytes.buffer + packedStrip.offset, ref layout, options, step)
        return {image: #move image, orientation: layout.orientation, encodedBytes: encoded, format: .Developed}
    }

    var sampleOptions = options
    sampleOptions.maxPixels = 0
    let sensor  = try decodeEpsonSensor(bytes, sampleOptions)
    let words   = sensor.samples.toSlice()
    let samples = Swag.makeSlice(cast([*] const u8, words.buffer), words.count * 2)
    layout.data.length = samples.count
    return {image: try decodeDngSensorPreview(samples, ref layout, options, rasterSide, progress),
            orientation: layout.orientation, encodedBytes: encoded, format: .Developed}
}
