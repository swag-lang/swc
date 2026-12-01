//! Format: Camera samples in a DNG without a rendered preview.
//! Supported: Contiguous uncompressed strips or one lossless JPEG strip of calibrated 2×2 Bayer data.
//! Role: Produces a half-resolution, camera-calibrated sRGB preview.

#global namespace Raw

using Swag, Core, Core.Errors

internal struct DngSensorPreview
{
    data, linearization:       ByteRange
    width, height:             u32
    rawWidth, rawHeight, bits, compression: u32
    cropX, cropY, orientation: u32
    channels:                  [4] u32
    black:                     [4] f32
    inverseRange:              f32
    toSrgb:                    Math.Matrix3x3
    littleEndian:              bool
}

private impl DngSensorPreview
{
    mtd readGeometry(sensor: const *DngSensorIfd) fail
    {
        .rawWidth  = try sensor.integer(256)
        .rawHeight = try sensor.integer(257)
        if .rawWidth < 2 or .rawHeight < 2 or .rawWidth > Swag.S32.Max / 2 or .rawHeight > Swag.S32.Max
        {
            fail InvalidFormatError{"DNG sensor dimensions are out of range"}
        }

        let scale = try sensor.field(50718)
        if scale.count and (scale.count != 2 or try scale.readNumber(0) != 1 or try scale.readNumber(1) != 1)
        {
            fail UnsupportedFormatError{"DNG sensor preview needs square samples"}
        }

        let area   = try sensor.field(50829)
        var top, left: u32
        var bottom = .rawHeight
        var right  = .rawWidth
        if area.count
        {
            if area.count != 4
            {
                fail InvalidFormatError{"DNG active area needs four coordinates"}
            }

            top    = try area.readInteger(0)
            left   = try area.readInteger(1)
            bottom = try area.readInteger(2)
            right  = try area.readInteger(3)
            if right <= left or bottom <= top or right > .rawWidth or bottom > .rawHeight
            {
                fail InvalidFormatError{"DNG active area exceeds the sensor"}
            }
        }

        let cropOrigin = try sensor.field(50719)
        let cropSize   = try sensor.field(50720)
        var relativeX, relativeY: u32
        var cropWidth  = right - left
        var cropHeight = bottom - top
        if cropOrigin.count
        {
            if cropOrigin.count != 2
            {
                fail InvalidFormatError{"DNG crop origin needs two coordinates"}
            }

            relativeX = try cropOrigin.readWholeNumber(0)
            relativeY = try cropOrigin.readWholeNumber(1)
        }

        if cropSize.count
        {
            if cropSize.count != 2
            {
                fail InvalidFormatError{"DNG crop size needs two dimensions"}
            }

            cropWidth  = try cropSize.readWholeNumber(0)
            cropHeight = try cropSize.readWholeNumber(1)
        }

        if relativeX > right - left or
           cropWidth > right - left - relativeX or
           relativeY > bottom - top or
           cropHeight > bottom - top - relativeY
        {
            fail InvalidFormatError{"DNG crop exceeds the active area"}
        }

        if cropWidth < 2 or cropHeight < 2 or cropWidth & 1 or cropHeight & 1
        {
            fail UnsupportedFormatError{"DNG sensor preview needs an even crop at least two samples across"}
        }

        .width  = cropWidth / 2
        .height = cropHeight / 2
        .cropX  = left + relativeX
        .cropY  = top + relativeY
        try .readBayerPattern(sensor, relativeX & 1, relativeY & 1)
    }

    mtd readBayerPattern(sensor: const *DngSensorIfd, phaseX, phaseY: u32) fail
    {
        let repeatDim = try sensor.field(33421)
        let pattern   = try sensor.field(33422)
        let plane     = try sensor.field(50710)
        if repeatDim.count != 2 or
           pattern.count != 4 or
           try repeatDim.readInteger(0) != 2 or
           try repeatDim.readInteger(1) != 2 or
           try sensor.integer(50711, 1) != 1
        {
            fail UnsupportedFormatError{"DNG sensor preview needs a rectangular 2×2 Bayer mosaic"}
        }

        if plane.count and
           (plane.count != 3 or
            try plane.readInteger(0) != 0 or
            try plane.readInteger(1) != 1 or
            try plane.readInteger(2) != 2)
        {
            fail UnsupportedFormatError{"DNG sensor preview needs RGB camera planes"}
        }

        let blackLevels = try sensor.field(50714)
        let blackRepeat = try sensor.field(50713)
        if (blackLevels.count and blackLevels.count != 1 and blackLevels.count != 4) or
           (blackLevels.count == 4 and
            (blackRepeat.count != 2 or try blackRepeat.readInteger(0) != 2 or try blackRepeat.readInteger(1) != 2))
        {
            fail UnsupportedFormatError{"DNG sensor preview needs shared or 2×2 black levels"}
        }

        let limit = (1_u32 << .bits) - 1
        let white = try sensor.integer(50717, limit)
        if not white or white > 65535
        {
            fail InvalidFormatError{"DNG white level is out of range"}
        }

        var counts:         [3] u32
        var diagonalGreens: u32
        var highestBlack:   f32
        for index in 4_u32
        {
            let at      = (((index / 2 + phaseY) & 1) << 1) | ((index + phaseX) & 1)
            let channel = try pattern.readInteger(at)
            if channel >= 3
            {
                fail UnsupportedFormatError{"DNG sensor mosaic contains a non-RGB sample"}
            }

            switch channel
            {
            case 0:
                .channels[0] = index

            case 1:
                if counts[1] < 2
                {
                    .channels[1 + counts[1]] = index
                }

                diagonalGreens += (index & 1) ^ (index >> 1)

            case 2:
                .channels[3] = index
            }

            counts[channel] += 1
            if blackLevels.count
            {
                let value = try blackLevels.readNumber(blackLevels.count == 1 ? 0 : at)
                if value < 0 or value >= cast(f32, white)
                {
                    fail InvalidFormatError{"DNG black level is outside its sample range"}
                }

                .black[index] = value
                highestBlack  = Math.max(highestBlack, value)
            }
        }

        if counts[0] != 1 or counts[1] != 2 or counts[2] != 1 or diagonalGreens == 1
        {
            fail UnsupportedFormatError{"DNG sensor mosaic has no Bayer channel pattern"}
        }

        .inverseRange = 1.0 / (cast(f32, white) - highestBlack)
    }
}

private func readDngSensorStrips(reader: const *Reader, sensor: const *DngSensorIfd, layout: const *DngSensorPreview)->ByteRange fail
{
    const MaxStrips = 16_384_u32
    let rows = try sensor.integer(278, layout.rawHeight)
    if not rows
    {
        fail InvalidFormatError{"DNG rows per strip must be positive"}
    }

    if layout.compression == 7 and rows != layout.rawHeight
    {
        fail UnsupportedFormatError{"DNG lossless JPEG preview needs one full-height strip"}
    }

    let count = 1 + (layout.rawHeight - 1) / rows
    if count > MaxStrips
    {
        fail UnsupportedFormatError{"DNG sensor preview has too many strips"}
    }

    let offsets = try sensor.field(273)
    let lengths = try sensor.field(279)
    if offsets.count != count or lengths.count != count
    {
        fail InvalidFormatError{"DNG sensor strip tables do not cover the image"}
    }

    let offset = try offsets.readInteger(0)
    let length = try lengths.readInteger(0)
    if offset < reader.headerBytes or not length
    {
        fail InvalidFormatError{"DNG sensor strips have no valid byte range"}
    }

    let rowBytes = (cast(u64, layout.rawWidth) * layout.bits + 7) / 8
    let expected = rowBytes * layout.rawHeight
    if count == 1
    {
        discard try reader.checkedRange(offset, length)
        if layout.compression == 1 and length < expected
        {
            fail InvalidFormatError{"DNG sensor strip does not cover its declared rows"}
        }

        return {offset, length}
    }

    // Consecutive, tightly packed strips can use the same zero-copy raster as a single strip.
    discard try reader.checkedRange(offset, expected)
    let stripBytes = rowBytes * rows
    for index in count
    {
        let start = cast(u64, index) * stripBytes
        let bytes = Math.min(stripBytes, expected - start)
        if try offsets.readInteger(index) != offset + start or try lengths.readInteger(index) != bytes
        {
            fail UnsupportedFormatError{"DNG sensor preview needs contiguous uncompressed strips"}
        }
    }

    return {offset, expected}
}

internal func inspectDngSensorPreview(reader: const *Reader, profileDirectory, sensorDirectory, orientation: u32)->DngSensorPreview fail
{
    let profile = try DngSensorIfd.open(reader, profileDirectory)
    let sensor  = try DngSensorIfd.open(reader, sensorDirectory)
    if try sensor.integer(254) or
       try sensor.integer(262) != 32803 or
       try sensor.integer(277, 1) != 1 or
       try sensor.integer(284, 1) != 1 or
       try sensor.integer(266, 1) != 1 or
       try sensor.integer(339, 1) != 1
    {
        fail UnsupportedFormatError{"DNG sensor preview needs a chunky unsigned Bayer strip"}
    }

    // Camera data that requires these operations cannot use the simple calibrated preview.
    const Excluded = [324_u32, 325, 50715, 50716, 50974, 50975, 51008, 51009, 51022]
    for tag in Excluded
    {
        if (try sensor.field(tag)).count
        {
            fail UnsupportedFormatError{"DNG sensor layout or preprocessing is outside the preview reader"}
        }
    }

    var result: #returntype
    result.bits         = try sensor.integer(258)
    result.compression  = try sensor.integer(259, 1)
    result.orientation  = orientation
    result.littleEndian = reader.littleEndian
    if result.compression != 1 and result.compression != 7
    {
        fail UnsupportedFormatError{"DNG sensor compression is outside the preview reader"}
    }

    if result.bits < 8 or result.bits > 16
    {
        fail UnsupportedFormatError{"DNG sensor precision is outside the preview reader"}
    }

    if result.compression == 7
    {
        let version = try profile.field(50706)
        if version.kind != 1 or
           version.count != 4 or
           try version.readInteger(0) != 1 or
           not try version.readInteger(1)
        {
            fail UnsupportedFormatError{"DNG lossless JPEG preview needs version 1.1 or later"}
        }
    }

    try result.readGeometry(&sensor)
    result.data = try readDngSensorStrips(reader, &sensor, &result)

    let linearization = try sensor.field(50712)
    if linearization.count
    {
        if linearization.kind != 3 or linearization.count > 65536
        {
            fail UnsupportedFormatError{"DNG linearization needs at most 65536 unsigned short values"}
        }

        result.linearization = {linearization.data, cast(u64, linearization.count) * 2}
    }

    result.toSrgb = try dngCameraToSrgb(&profile)
    return result
}

private const DngSrgbSteps = 16_384_u32

private func makeDngSrgbRamp()->[DngSrgbSteps + 1] u8
{
    var result: #returntype
    for index in result.count
    {
        let linear = cast(f32, index) / cast(f32, DngSrgbSteps)
        result[index] = Color.fromLinear({linear, 0, 0, 1}).r
    }

    return result
}

// The ramp's half-step error remains below one unit of the output byte even at the sRGB toe.
private const DngSrgbRamp = #run makeDngSrgbRamp()

#[Swag.Inline]
private func dngDisplayChannel(linear: f32)->u8
{
    let index = cast(u32, Math.saturate(linear) * cast(f32, DngSrgbSteps) + 0.5)
    return DngSrgbRamp[index]
}

private enum DngSampleLayout
{
    Reconstructed
    Byte
    WordLittleEndian
    WordBigEndian
    Packed
}

private struct DngRaster
{
    layout:        const *DngSensorPreview
    bytes:         const [..] u8
    words:         const [..] u16?
    linearization: const [..] u8?
}

private impl DngRaster
{
    #[Swag.Inline]
    mtd(Storage: DngSampleLayout, Linearize: bool) const normalized(index: u64, black, inverseRange: f32)->f32
    {
        var sample: u32
        #static switch Storage
        {
        case .Byte:
            sample = .bytes[index]

        case .WordLittleEndian:
            let source = .bytes.buffer + index * 2
            sample = cast(u32, source[0]) | cast(u32, source[1]) << 8

        case .WordBigEndian:
            let source = .bytes.buffer + index * 2
            sample = cast(u32, source[0]) << 8 | cast(u32, source[1])

        case .Packed:

            // At least nine bits span two bytes. Read a third only if this sample crosses it.
            let source = .bytes.buffer + index / 8
            let extent = cast(u32, index & 7) + .layout.bits
            let prefix = cast(u32, source[0]) << 8 | cast(u32, source[1])
            let value  = extent <= 16 ? prefix >> (16 - extent) : (prefix << 8 | source[2]) >> (24 - extent)
            sample = value & ((1_u32 << .layout.bits) - 1)

        default:
            sample = (unwrap .words)[index]
        }

        #static if Linearize
        {
            let table = unwrap .linearization
            let entry = Math.min(cast(u64, sample), table.count / 2 - 1)
            sample = Tiff.rd16(table.buffer + entry * 2, .layout.littleEndian)
        }

        return Math.saturate((cast(f32, sample) - black) * inverseRange)
    }

    mtd(Storage: DngSampleLayout, Linearize: bool, Reduced: bool) const renderRows(destination: *Image, start, end: u32, rasterStep: u32 = 1)
    {
        let layout      = .layout
        let redPhase    = layout.channels[0]
        let greenPhase1 = layout.channels[1]
        let greenPhase2 = layout.channels[2]
        let bluePhase   = layout.channels[3]
        let rowStride   = cast(u64, destination.rowStride)
        var pitch       = cast(u64, layout.rawWidth)
        var sampleStep  = 1_u32
        #static if Storage == .Packed
        {
            sampleStep = layout.bits
            pitch      = ((pitch * sampleStep + 7) / 8) * 8
        }

        let pixelBase = destination.pixels.storage()
        let rows      = cast(u32, destination.height)
        let columns   = cast(u32, destination.width)
        let advance   = cast(u64, 2 * sampleStep) * (Reduced ? rasterStep : 1)

        // The cropped mosaic phase and per-phase black are constant over the image.
        let redOffset    = cast(u64, redPhase >> 1) * pitch + (redPhase & 1) * sampleStep
        let greenOffset1 = cast(u64, greenPhase1 >> 1) * pitch + (greenPhase1 & 1) * sampleStep
        let greenOffset2 = cast(u64, greenPhase2 >> 1) * pitch + (greenPhase2 & 1) * sampleStep
        let blueOffset   = cast(u64, bluePhase >> 1) * pitch + (bluePhase & 1) * sampleStep
        let redBlack     = layout.black[redPhase]
        let greenBlack1  = layout.black[greenPhase1]
        let greenBlack2  = layout.black[greenPhase2]
        let blueBlack    = layout.black[bluePhase]
        let inverse      = layout.inverseRange
        let transform    = &layout.toSrgb
        for row in start until end
        {
            var sourceRow = row
            #static if Reduced
            {
                sourceRow = row * rasterStep
                sourceRow += Math.min(rasterStep, layout.height - sourceRow) / 2
            }

            var pixel  = pixelBase + cast(u64, rows - row - 1) * rowStride
            var source = (cast(u64, sourceRow) * 2 + layout.cropY) * pitch + cast(u64, layout.cropX) * sampleStep
            for column in columns
            {
                var cell = source
                #static if Reduced
                {
                    let width = Math.min(rasterStep, layout.width - column * rasterStep)
                    cell += cast(u64, width / 2) * 2 * sampleStep
                }

                let red    = .normalized!{Storage, Linearize}(cell + redOffset, redBlack, inverse)
                let green1 = .normalized!{Storage, Linearize}(cell + greenOffset1, greenBlack1, inverse)
                let green2 = .normalized!{Storage, Linearize}(cell + greenOffset2, greenBlack2, inverse)
                let blue   = .normalized!{Storage, Linearize}(cell + blueOffset, blueBlack, inverse)
                let linear = transform.transformVector({red, (green1 + green2) * 0.5, blue})
                pixel[0] = dngDisplayChannel(linear.x)
                pixel[1] = dngDisplayChannel(linear.y)
                pixel[2] = dngDisplayChannel(linear.z)
                source   += advance
                pixel    += 3
            }
        }
    }

    mtd(Storage: DngSampleLayout, Linearize: bool) const render(destination: *Image, rasterStep: u32)
    {
        const BandRows = 32_u32
        let height = cast(u32, destination.height)
        if rasterStep > 1
        {
            .renderRows!{Storage, Linearize, true}(destination, 0, height, rasterStep)
            return
        }

        if destination.byteCount >= 3 * 1024 * 1024 and height > BandRows and Swag.workerCount() >= 2
        {
            // Each worker reads complete Bayer blocks and owns whole destination rows.
            let source = me
            let bands  = (height + BandRows - 1) / BandRows
            parallel for |source, destination, height| band in bands
            {
                let start = cast(u32, band) * BandRows
                source.renderRows!{Storage, Linearize, false}(destination, start, Math.min(height, start + BandRows))
            }
        }
        else
        {
            .renderRows!{Storage, Linearize, false}(destination, 0, height)
        }
    }

    mtd(Storage: DngSampleLayout) const develop(destination: *Image, rasterStep: u32 = 1)
    {
        if .linearization
        {
            .render!{Storage, true}(destination, rasterStep)
        }
        else
        {
            .render!{Storage, false}(destination, rasterStep)
        }
    }

    mtd(Storage: DngSampleLayout) const developPreview(destination: *Image, rasterStep: u32, progress: SensorPreviewProgress)
    {
        let layout = .layout
        let area   = cast(u64, layout.width) * layout.height
        if let publish = progress.onReady where progress.side and
                                                rasterStep == 1 and
                                                area >= progress.minFullPixels and
                                                not Swag.isCancelled()
        {
            let step = Math.max(layout.width, layout.height) / progress.side
            if step > 1
            {
                var preview: Image
                preview.init(cast(s32, (layout.width + step - 1) / step), cast(s32, (layout.height + step - 1) / step), .RGB8)
                preview.allocPixels()
                .develop!{Storage}(&preview, step)
                publish(&preview, layout.orientation ? layout.orientation : 1)
            }
        }

        destination.allocPixels()
        .develop!{Storage}(destination, rasterStep)
    }
}

internal func decodeDngSensorPreview(bytes: const [..] u8, candidate: const *DngSensorPreview, options: DecodeOptions, rasterSide: u32 = 0, progress: SensorPreviewProgress = {})->Image fail
{
    let longest    = Math.max(candidate.width, candidate.height)
    let rasterStep = rasterSide and candidate.compression == 1 ? Math.max(longest / rasterSide, 1_u32) : 1_u32
    let width      = cast(s32, (candidate.width + rasterStep - 1) / rasterStep)
    let height     = cast(s32, (candidate.height + rasterStep - 1) / rasterStep)
    try options.checkImage(width, height, .RGB8)
    var result: #returntype
    result.init(width, height, .RGB8)
    if not options.decodePixels
    {
        return result
    }

    let data   = candidate.data
    var raster = DngRaster{layout: candidate, bytes: bytes[data.offset until data.offset + data.length]}
    let table  = candidate.linearization
    if table.length
    {
        raster.linearization = bytes[table.offset until table.offset + table.length]
    }

    if candidate.compression == 7
    {
        let count = cast(u64, candidate.rawWidth) * candidate.rawHeight
        if options.maxDecodedBytes and count > options.maxDecodedBytes / 2
        {
            fail UnsupportedFormatError{"DNG sensor samples exceed the decoded byte limit"}
        }

        let samples = try decodeDngLosslessJpeg(raster.bytes, count, candidate.bits, candidate.rawWidth)
        raster.words = samples.toSlice()
        raster.developPreview!{DngSampleLayout.Reconstructed}(&result, 1, progress)
    }
    else
    {
        if candidate.bits == 8
        {
            raster.developPreview!{DngSampleLayout.Byte}(&result, rasterStep, progress)
        }
        else if candidate.bits != 16
        {
            raster.developPreview!{DngSampleLayout.Packed}(&result, rasterStep, progress)
        }
        else if candidate.littleEndian
        {
            raster.developPreview!{DngSampleLayout.WordLittleEndian}(&result, rasterStep, progress)
        }
        else
        {
            raster.developPreview!{DngSampleLayout.WordBigEndian}(&result, rasterStep, progress)
        }
    }

    return result
}
