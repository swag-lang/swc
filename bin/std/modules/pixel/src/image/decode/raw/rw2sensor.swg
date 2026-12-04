//! Format: 12-bit formats 4 and 6 and 14-bit format 7 CFA mosaics in Panasonic RW2.
//! Role: Reads a bounded sensor strip and returns the original photosites.

#global namespace Raw

using Swag, Core, Core.Errors

// Owns unscaled Panasonic photosites, including the sensor borders.
public struct PanasonicSensor
{
    public
    {
        width, height: s32             // Stored mosaic dimensions.
        bits:          u32             // Nominal precision of the stored samples.
        orientation:   u32             // EXIF orientation. Samples retain their stored orientation.
        cfa:           [4] u8          // Top-left, top-right, bottom-left and bottom-right: 0 red, 1 green, 2 blue.
        samples:       Array!{u16}     // Native-endian unsigned values, top row first.
    }
}

private struct PanasonicSensorLayout
{
    width, height, orientation, directory, mode, bits: u32
    cfa:  [4] u8
    data: ByteRange
}

private func readPanasonicSensorLayout(reader: const *Reader, root: Rw2Root)->PanasonicSensorLayout fail
{
    let fields      = try DngSensorIfd.open(reader, root.directory)
    let mode        = try fields.integer(0x002D)
    let bits        = try fields.integer(0x000A)
    let predictive  = (mode == 4 or mode == 6) and bits == 12
    let compression = try fields.integer(0x000B)
    if not (predictive or (mode == 7 and bits == 14)) or (compression != 34316 and (mode != 6 or compression))
    {
        fail UnsupportedFormatError{"unsupported Panasonic sensor format or sample precision"}
    }

    let block = predictive ? 14_u32 : 9_u32

    let width  = try fields.integer(0x0002)
    let height = try fields.integer(0x0003)
    let cfa    = try fields.integer(0x0009)
    if width < block or
       width > Swag.S32.Max / 2 or
       width % block or
       not height or
       height > Swag.S32.Max or
       not cfa or
       cfa > 4 or
       try fields.integer(0x0116, height) != height
    {
        fail InvalidFormatError{"Panasonic sensor geometry is invalid"}
    }

    let offset   = try fields.integer(0x0118)
    let declared = try fields.integer(0x0117)
    var length   = cast(u64, width / block) * height * 16
    if mode == 4
    {
        const PageMask = PanasonicC4Page - 1
        length = (length + PageMask) & ~PageMask
    }

    if offset < reader.headerBytes or (declared != length and (not predictive or declared))
    {
        fail InvalidFormatError{"Panasonic sensor strip does not cover the mosaic"}
    }

    discard try reader.checkedRange(offset, length)

    const Patterns: [4][4] u8 = [[0, 1, 1, 2], [1, 0, 2, 1], [1, 2, 0, 1], [2, 1, 1, 0]]
    return {width, height, root.orientation ? root.orientation : 1, root.directory, mode, bits, Patterns[cfa - 1], {offset, length}}
}

private func unpackPanasonicSensor(bytes: const [..] u8, layout: const *PanasonicSensorLayout, options: DecodeOptions)->PanasonicSensor fail
{
    let width  = cast(s32, layout.width)
    let height = cast(s32, layout.height)
    try options.checkImage(width, height, .Gray16)
    var result = PanasonicSensor{width, height, layout.bits, layout.orientation, layout.cfa}
    if options.decodePixels
    {
        let count = cast(u64, layout.width) * layout.height
        result.samples.reserve(count)
        result.samples.count = count
        let input = bytes[layout.data.offset until layout.data.offset + layout.data.length]
        switch layout.mode
        {
        case 4: try decodePanasonicC4(result.samples.toSlice(), input, layout.width, layout.height)
        case 6: try decodePanasonicC6(result.samples.toSlice(), input, layout.width, layout.height)
        case 7: try decodePanasonicC7(result.samples.toSlice(), input, layout.width, layout.height)
        }
    }

    return #move result
}

// Maps a Panasonic RW2 or Leica RWL file and returns its stored Bayer mosaic.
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
    let bytes  = region.bytes()
    let root   = try readRw2Root(bytes)
    var reader = Reader{bytes: bytes, littleEndian: true, headerBytes: Rw2HeaderSize}
    let fields = try DngSensorIfd.open(&reader, root.directory)
    if try fields.integer(0x002D) == 8
    {
        return try loadPanasonicC8Sensor(bytes, &fields, root.orientation, options)
    }

    let layout = try readPanasonicSensorLayout(&reader, root)
    return try unpackPanasonicSensor(bytes, &layout, options)
}

private struct PanasonicPreviewCalibration
{
    width, height, left, top, right, bottom, mode, white: u32
    xyzToCamera: Math.Matrix3x3
}

// The camera stores the crop, black levels and white balance. The matrix and
// saturation for each measured camera mode come from the RawSpeed camera table.
private func panasonicCalibration(reader: *Reader, directory: u32)->PanasonicPreviewCalibration fail
{
    let root = try reader.readDirectory(directory)
    if not root.model
    {
        return {}
    }

    switch try readTiffRawText(reader, root.model)
    {
    case "DC-S9": return {6016, 4016, 8, 8, 6008, 4008, 8, 4095,
                          Math.Matrix3x3{m: [[0.9983, -0.4180, -0.0249], [-0.3890, 1.2164, 0.1139], [-0.0841, 0.2263, 0.5766]]}}

    case "DC-S5": return {6048, 4016, 12, 8, 6012, 4008, 7, 16380,
                          Math.Matrix3x3{m: [[0.9744, -0.4899, -0.0798], [-0.3905, 1.2807, 0.1630], [-0.0779, 0.2324, 0.5827]]}}

    case "DMC-FZ70": return {4816, 3088, 8, 8, 4616, 3080, 4, 3956,
                             Math.Matrix3x3{m: [[1.1532, -0.2375, -0.0564], [-0.4324, 1.0847, 0.1699], [-0.1066, 0.1749, 0.4351]]}}

    case "DC-GH5M2": return {5264, 3904, 12, 8, 5196, 3896, 6, 4088,
                             Math.Matrix3x3{m: [[0.9300, -0.2981, -0.0190], [-0.3659, 1.0988, 0.1077], [-0.0755, 0.2287, 0.5016]]}}

    case "DC-G9": return {5264, 3904, 12, 8, 5196, 3896, 4, 4095,
                          Math.Matrix3x3{m: [[0.7685, -0.3687, -0.0748], [-0.2375, 1.1700, 0.1546], [-0.0634, 0.2249, 0.5111]]}}
    }

    return {}
}

internal func hasPanasonicPreviewProfile(bytes: const [..] u8, directory: u32)->bool fail
{
    var reader      = Reader{bytes: bytes, littleEndian: true, headerBytes: Rw2HeaderSize}
    let calibration = try panasonicCalibration(&reader, directory)
    if not calibration.mode
    {
        return false
    }

    let fields = try DngSensorIfd.open(&reader, directory)
    return try fields.integer(0x002D) == calibration.mode and try fields.integer(0x000A) == (calibration.mode == 7 ? 14 : 12)
}

#[Swag.Inline]
private func(Format: u32) readPanasonicPredictiveBlock(source: const [*] u8, offset: u64, output: [*] u16)
{
    #static if Format == 4
    {
        readPanasonicC4Block(source, offset, output)
    }
    else
    {
        readPanasonicC6Block(source, offset, output)
    }
}

private func(Format: u32, KeepRows: bool) developPanasonicPredictiveReduced(bytes: const [..] u8, source: const *DngSensorPreview, options: DecodeOptions, step: u32, retained: [..] u16 = [], decodedRows: [..] bool = [])->Image fail
{
    let width  = (source.width + step - 1) / step
    let height = (source.height + step - 1) / step
    let packed = bytes.buffer + source.data.offset
    let stride = cast(u64, source.rawWidth / 14) * 16
    try options.checkImage(cast(s32, width), cast(s32, height), .RGB8)
    let count = cast(u64, width) * height * 4
    if options.maxDecodedBytes and count > options.maxDecodedBytes / 2
    {
        fail UnsupportedFormatError{"Panasonic reduced mosaic exceeds the decoded byte limit"}
    }

    var mosaic: Array!{u16}
    mosaic.reserve(count)
    mosaic.count = count
    for row in height
    {
        if Swag.isCancelled()
        {
            fail PanasonicDecodeCancelledError{"Panasonic sensor decoding was cancelled"}
        }

        let first     = row * step
        let center    = first + Math.min(step, source.height - first) / 2
        let y         = source.cropY + center * 2
        let top       = mosaic.storage() + cast(u64, row) * width * 4
        let bottom    = top + width * 2
        let rowOffset = cast(u64, y) * stride
        #static if KeepRows
        {
            let decodedTop    = retained.buffer + cast(u64, y) * source.rawWidth
            let decodedBottom = decodedTop + source.rawWidth
            for block in source.rawWidth / 14
            {
                let offset = rowOffset + cast(u64, block) * 16
                readPanasonicPredictiveBlock!{Format}(packed, offset, decodedTop + block * 14)
                readPanasonicPredictiveBlock!{Format}(packed, offset + stride, decodedBottom + block * 14)
            }

            decodedRows[y]     = true
            decodedRows[y + 1] = true
        }
        else
        {
            var last = Swag.U32.Max
            var topBlock, bottomBlock: [14] u16
        }

        for column in width
        {
            let firstColumn  = column * step
            let centerColumn = firstColumn + Math.min(step, source.width - firstColumn) / 2
            let x = source.cropX + centerColumn * 2
            #static if KeepRows
            {
                top[column * 2]        = decodedTop[x]
                top[column * 2 + 1]    = decodedTop[x + 1]
                bottom[column * 2]     = decodedBottom[x]
                bottom[column * 2 + 1] = decodedBottom[x + 1]
            }
            else
            {
                let block = x / 14
                let lane  = x - block * 14
                if block != last
                {
                    let offset = rowOffset + cast(u64, block) * 16
                    readPanasonicPredictiveBlock!{Format}(packed, offset, topBlock.buffer)
                    readPanasonicPredictiveBlock!{Format}(packed, offset + stride, bottomBlock.buffer)
                    last = block
                }

                top[column * 2]        = topBlock[lane]
                top[column * 2 + 1]    = topBlock[lane + 1]
                bottom[column * 2]     = bottomBlock[lane]
                bottom[column * 2 + 1] = bottomBlock[lane + 1]
            }
        }
    }

    return try developPanasonicSampleGrid(mosaic.toSlice(), source, options, width, height)
}

private func developPanasonicSampleGrid(samples: const [..] u16, source: const *DngSensorPreview,
                                         options: DecodeOptions, width, height: u32)->Image fail
{
    let words   = Swag.makeSlice(cast(const [*] u8, samples.buffer), samples.count * 2)
    let layout  = DngSensorPreview{width: width, height: height, rawWidth: width * 2, rawHeight: height * 2,
                                   activeWidth: width * 2, activeHeight: height * 2, bits: 16, compression: 1,
                                   data: {0, words.count}, channels: source.channels, black: source.black,
                                   inverseRange: source.inverseRange, toSrgb: source.toSrgb, orientation: source.orientation,
                                   littleEndian: source.littleEndian}
    return try decodeDngSensorPreview(words, &layout, options)
}

private func developPanasonicReduced(bytes: const [..] u8, layout: const *DngSensorPreview, options: DecodeOptions, mode, side: u32)->Image fail
{
    if mode == 7
    {
        return try decodeDngSensorPreview(bytes, layout, options, side)
    }

    let step = Math.max(layout.width, layout.height) / side
    if mode == 4
    {
        return try developPanasonicPredictiveReduced!{4, false}(bytes, layout, options, step)
    }

    return try developPanasonicPredictiveReduced!{6, false}(bytes, layout, options, step)
}

private func preparePanasonicRaster(fields: const *DngSensorIfd, sensor: const *PanasonicSensorLayout, calibration: const *PanasonicPreviewCalibration)->DngSensorPreview fail
{
    let left   = try fields.integer(0x0005)
    let top    = try fields.integer(0x0004)
    let right  = try fields.integer(0x0007)
    let bottom = try fields.integer(0x0006)
    if sensor.mode != calibration.mode or
       sensor.width != calibration.width or
       sensor.height != calibration.height or
       left != calibration.left or
       top != calibration.top or
       right != calibration.right or
       bottom != calibration.bottom or
       sensor.cfa != [0_u8, 1, 1, 2]
    {
        fail UnsupportedFormatError{"Panasonic preview has no calibration for this Bayer geometry"}
    }

    let blackR = try fields.integer(0x001C, calibration.white)
    let blackG = try fields.integer(0x001D, calibration.white)
    let blackB = try fields.integer(0x001E, calibration.white)
    let black  = Math.max(blackG, Math.max(blackR, blackB))
    let red    = try fields.integer(0x0024)
    let green  = try fields.integer(0x0025)
    let blue   = try fields.integer(0x0026)
    if black >= calibration.white or not red or not green or not blue
    {
        fail InvalidFormatError{"Panasonic preview has invalid black level or white balance"}
    }

    let neutral = Math.Vector3{cast(f32, green) / cast(f32, red), 1.0, cast(f32, green) / cast(f32, blue)}
    if neutral.x < 0.001 or neutral.x > 4 or neutral.z < 0.001 or neutral.z > 4
    {
        fail InvalidFormatError{"Panasonic preview white balance is out of range"}
    }

    let cameraToXyz = try adaptDngColorMatrixToD50(calibration.xyzToCamera, neutral)
    return DngSensorPreview{rawWidth: sensor.width, rawHeight: sensor.height, bits: 16, compression: 1,
                            activeWidth: sensor.width, activeHeight: sensor.height,
                            width: (right - left) / 2, height: (bottom - top) / 2, cropX: left, cropY: top,
                            black: [cast(f32, blackR), cast(f32, blackG), cast(f32, blackG), cast(f32, blackB)],
                            channels: [0, 1, 2, 3], inverseRange: 1.0 / cast(f32, calibration.white - black),
                            toSrgb: cameraXyzToSrgb(cameraToXyz, 1.0), orientation: sensor.orientation,
                            littleEndian: Math.littleEndianToNative(1_u16) == 1}
}

internal func developPanasonicPreview(bytes: const [..] u8, options: DecodeOptions, rasterSide: u32, progress: SensorPreviewProgress)->Preview fail
{
    let root        = try readRw2Root(bytes)
    var reader      = Reader{bytes: bytes, littleEndian: true, headerBytes: Rw2HeaderSize}
    let fields      = try DngSensorIfd.open(&reader, root.directory)
    let calibration = try panasonicCalibration(&reader, root.directory)
    if calibration.mode == 8
    {
        return try developPanasonicC8Preview(bytes, &fields, root.orientation, &calibration, options, rasterSide, progress)
    }

    let sensor  = try readPanasonicSensorLayout(&reader, root)
    var layout  = try preparePanasonicRaster(&fields, &sensor, &calibration)
    let longest = Math.max(layout.width, layout.height)
    let packed  = sensor.mode == 7
    layout.panasonicPacked = packed
    layout.data = sensor.data
    if not options.decodePixels
    {
        return {image: try decodeDngSensorPreview(bytes, &layout, options, rasterSide),
                orientation: layout.orientation, encodedBytes: sensor.data.length, format: .Developed}
    }

    if rasterSide and longest / rasterSide > 1
    {
        return {image: try developPanasonicReduced(bytes, &layout, options, sensor.mode, rasterSide),
                orientation: layout.orientation, encodedBytes: sensor.data.length, format: .Developed}
    }

    var probeOptions = options
    probeOptions.decodePixels = false
    discard try decodeDngSensorPreview([], &layout, probeOptions, rasterSide)
    var sensorOptions = options
    sensorOptions.maxPixels = 0
    try sensorOptions.checkImage(cast(s32, sensor.width), cast(s32, sensor.height), .Gray16)
    let area = cast(u64, layout.width) * layout.height
    var mosaic: Array!{u16}
    if let publish = progress.onReady where progress.side and
                                            longest / progress.side > 1 and
                                            area >= progress.minFullPixels and
                                            not Swag.isCancelled()
    {
        if packed
        {
            var first = try decodeDngSensorPreview(bytes, &layout, options, progress.side)
            publish(&first, layout.orientation)
        }
        else
        {
            // Decode the sampled Bayer rows first and retain them for the full frame.
            let count = cast(u64, sensor.width) * sensor.height
            mosaic.reserve(count)
            mosaic.count = count
            var decodedRows: Array!{bool}
            decodedRows.resize(sensor.height)
            let step  = longest / progress.side
            var first = sensor.mode == 4 ? try developPanasonicPredictiveReduced!{4, true}(bytes, &layout, options, step, mosaic.toSlice(), decodedRows.toSlice()) :
                        try developPanasonicPredictiveReduced!{6, true}(bytes, &layout, options, step, mosaic.toSlice(), decodedRows.toSlice())
            publish(&first, layout.orientation)
            let input = bytes[sensor.data.offset until sensor.data.offset + sensor.data.length]
            if sensor.mode == 4
            {
                try decodePanasonicC4(mosaic.toSlice(), input, sensor.width, sensor.height, decodedRows.toSlice())
            }
            else
            {
                try decodePanasonicC6(mosaic.toSlice(), input, sensor.width, sensor.height, decodedRows.toSlice())
            }
        }
    }

    if mosaic.isEmpty()
    {
        var sensorImage = try unpackPanasonicSensor(bytes, &sensor, sensorOptions)
        mosaic = #move sensorImage.samples
    }

    let samples = mosaic.toSlice()
    let words   = Swag.makeSlice(cast(const [*] u8, samples.buffer), samples.count * 2)
    layout.panasonicPacked = false
    layout.data = {0, words.count}
    var image = try decodeDngSensorPreview(words, &layout, options, rasterSide)
    return {image: #move image, orientation: layout.orientation, encodedBytes: sensor.data.length, format: .Developed}
}

private func developPanasonicC8Preview(bytes: const [..] u8, fields: const *DngSensorIfd, orientation: u32, calibration: const *PanasonicPreviewCalibration, options: DecodeOptions, rasterSide: u32, progress: SensorPreviewProgress)->Preview fail
{
    var headerOptions = options
    headerOptions.decodePixels    = false
    headerOptions.maxPixels       = 0
    headerOptions.maxDecodedBytes = 0
    var encoded: u64
    let header   = try loadPanasonicC8Sensor(bytes, fields, orientation, headerOptions, &encoded)
    let geometry = PanasonicSensorLayout{width: cast(u32, header.width), height: cast(u32, header.height),
                                         bits: header.bits, cfa: header.cfa, mode: 8, orientation: header.orientation}
    var layout       = try preparePanasonicRaster(fields, &geometry, calibration)
    var probeOptions = options
    probeOptions.decodePixels = false
    var image = try decodeDngSensorPreview([], &layout, probeOptions, rasterSide)
    if options.decodePixels
    {
        var sensorOptions = options
        sensorOptions.maxPixels = 0
        if rasterSide
        {
            let step = Math.max(layout.width, layout.height) / rasterSide
            if step > 1
            {
                let grid = PanasonicC8SampleGrid{layout.cropX, layout.cropY, layout.width, layout.height, step}
                let compact = try loadPanasonicC8Sensor(bytes, fields, orientation, sensorOptions, null, &grid)
                image = try developPanasonicSampleGrid(compact.samples.toSlice(), &layout, options, grid.widthOut(), grid.heightOut())
                return {image: #move image, orientation: layout.orientation, encodedBytes: encoded, format: .Developed}
            }
        }
        let mosaic = try loadPanasonicC8Sensor(bytes, fields, orientation, sensorOptions)
        let values = mosaic.samples.toSlice()
        let words  = Swag.makeSlice(cast(const [*] u8, values.buffer), values.count * 2)
        layout.data.length = words.count
        image = try decodeDngSensorPreview(words, &layout, options, rasterSide, progress)
    }

    return {image: #move image, orientation: layout.orientation, encodedBytes: encoded, format: .Developed}
}
