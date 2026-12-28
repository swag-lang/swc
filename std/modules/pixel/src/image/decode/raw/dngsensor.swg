//! Format: Camera samples in a DNG without a rendered preview.
//! Supported: Uncompressed and lossless JPEG strips and tiles of calibrated 2×2 Bayer data.
//! Role: Produces a half-resolution, camera-calibrated sRGB preview.

#global namespace Raw
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

internal struct DngSensorPreview
{
    data, linearization:       ByteRange
    blocks:                    DngSensorBlocks
    strips:                    Array!{u32}
    stripRows:                 u32
    stripBytes:                u64
    width, height:             u32
    rawWidth, rawHeight, bits, compression: u32
    cropX, cropY, orientation: u32
    activeLeft, activeTop, activeWidth, activeHeight: u32
    channels:                  [4] u32
    black:                     [4] f32
    inverseRange:              f32
    toSrgb:                    Math.Matrix3x3
    colorProfile:              DngColorProfile
    operations:                Array!{DngStage3Operation}
    littleEndian:              bool
    rafPacked:                 bool
    panasonicPacked:           bool
}

private impl DngSensorPreview
{
    mtd readGeometry(sensor: *const DngSensorIfd) fail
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

        .activeLeft   = left
        .activeTop    = top
        .activeWidth  = right - left
        .activeHeight = bottom - top
        .width        = cropWidth / 2
        .height       = cropHeight / 2
        .cropX        = left + relativeX
        .cropY        = top + relativeY
        try .readBayerPattern(sensor, relativeX & 1, relativeY & 1)
    }

    mtd readBayerPattern(sensor: *const DngSensorIfd, phaseX, phaseY: u32) fail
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
            (blackRepeat.count != 2 or
             try blackRepeat.readInteger(0) != 2 or
             try blackRepeat.readInteger(1) != 2))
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

private func readDngSensorStrips(reader: *const Reader, sensor: *const DngSensorIfd, layout: *DngSensorPreview)->ByteRange fail
{
    const MaxStrips = 16_384_u32
    let rows = try sensor.integer(278, layout.rawHeight)
    if not rows
    {
        fail InvalidFormatError{"DNG rows per strip must be positive"}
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

    if layout.compression == 7
    {
        layout.blocks = try readDngSensorBlocks(reader, offsets, lengths, rows)
        return {}
    }

    let stripBytes = rowBytes * rows
    var contiguous = true
    var encodedBytes: u64
    for index in count
    {
        let start    = cast(u64, index) * stripBytes
        let needed   = Math.min(stripBytes, expected - start)
        let position = try offsets.readInteger(index)
        let size     = try lengths.readInteger(index)
        if position < reader.headerBytes or size < needed
        {
            fail InvalidFormatError{"DNG sensor strip does not cover its declared rows"}
        }

        discard try reader.checkedRange(position, size)
        contiguous   = contiguous and position == offset + start and size == needed
        encodedBytes += size
    }

    // Consecutive, tightly packed strips use the same raster as a single strip.
    if contiguous
    {
        return {offset, expected}
    }

    layout.stripRows  = rows
    layout.stripBytes = encodedBytes
    layout.strips.resize(count)
    for index in count
    {
        layout.strips[index] = try offsets.readInteger(index)
    }

    return {}
}

internal func inspectDngSensorPreview(reader: *const Reader, profileDirectory, sensorDirectory, orientation: u32)->DngSensorPreview fail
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
    const Excluded = [50715_u32, 50716, 50974, 50975, 51008, 51009]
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

    try result.readGeometry(ref sensor)
    result.operations = try readDngStage3Operations(try sensor.field(51022))
    let tileOffsets = try sensor.field(324)
    let tileLengths = try sensor.field(325)
    if tileOffsets.kind or tileLengths.kind
    {
        result.blocks = try readDngSensorTiles(reader, ref sensor, tileOffsets, tileLengths, result.rawWidth, result.rawHeight, result.compression, result.bits)
    }
    else
    {
        result.data = try readDngSensorStrips(reader, ref sensor, ref result)
    }

    let linearization = try sensor.field(50712)
    if linearization.count
    {
        if linearization.kind != 3 or linearization.count > 65536
        {
            fail UnsupportedFormatError{"DNG linearization needs at most 65536 unsigned short values"}
        }

        result.linearization = {linearization.data, cast(u64, linearization.count) * 2}
    }

    result.toSrgb = try dngCameraToSrgb(ref profile, ref result.colorProfile)
    return #move result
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
internal func dngDisplayChannel(linear: f32)->u8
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
    RafWord14
    PanasonicC7
}

private struct DngBayerColorCache
{
    key:    u32
    packed: u32
}

private struct DngRaster
{
    #[Swag.View]
    layout:        *const DngSensorPreview
    bytes:         [..] const u8
    words:         maybe [..] const u16
    linearization: maybe [..] const u8
    byteTable:     [..] const f32 = []
}

private struct DngTileRow
{
    firstTile:   u32
    offsetBytes: u64
}

#[Swag.Inline]
private func dngBayerLanes(samples: Math.Simd.U32x4, black, inverse: Math.Simd.F32x4)->Math.Simd.F32x4
{
    using Math.Simd

    // The sample occupies the low mantissa bits of an exactly representable float.
    let value = cast #bit(F32x4, (samples | splat(0x4B00_0000_u32))) - splat(8388608_f32)
    return Math.saturate((value - black) * inverse)
}

#[Swag.Inline]
internal func dngDisplayIndices(linear: Math.Simd.F32x4)->Math.Simd.S32x4
{
    using Math.Simd
    return truncateToS32(Math.saturate(linear) * splat(cast(f32, DngSrgbSteps)) + splat(0.5_f32))
}

#[Swag.Inline]
internal func writeDngDisplayPixel(pixel: [..] u8, red, green, blue: s32)
{
    pixel[0] = DngSrgbRamp[red]
    pixel[1] = DngSrgbRamp[green]
    pixel[2] = DngSrgbRamp[blue]
}

#[Swag.Inline]
private func dngPackedBayerPairs!{Bits: u32}(source: [..] const u8, at: u64)->Math.Simd.U32x4
{
    using Math.Simd

    // Eight samples occupy exactly twelve or fourteen bytes, even at the end of a row.
    let head = Slice.loadAt!{u64}(source, at)
    var tail = cast(u64, Slice.loadAt!{u32}(source, at + 8))
    #static if Bits == 14
    {
        tail |= cast(u64, Slice.loadAt!{u16}(source, at + 12)) << 32
    }

    let bytes = cast #bit(U8x16, cast(U64x2, [head, tail]))
    #static if Bits == 12
    {
        const Positions = cast(U8x16, [2_u8, 1, 0, 128, 5, 4, 3, 128, 8, 7, 6, 128, 11, 10, 9, 128])
        return cast #bit(U32x4, shuffle(bytes, Positions))
    }
    else
    {
        const Positions = cast(U8x16, [3_u8, 2, 1, 0, 6, 5, 4, 3, 10, 9, 8, 7, 13, 12, 11, 10])
        const EvenPairs = cast(U32x4, [0xFFFF_FFFF_u32, 0, 0xFFFF_FFFF, 0])
        let windows = cast #bit(U32x4, shuffle(bytes, Positions))

        // A 28-bit pair alternates between the high and low 28 bits of its window.
        return select(EvenPairs, windows >> 4, windows & splat(0x0FFF_FFFF_u32))
    }
}

#[Swag.Inline]
private func dngHalfRatePacked12BayerPairs(source: [..] const u8, at: u64)->Math.Simd.U32x4
{
    using Math.Simd

    // Four reduced columns use pairs 1, 3, 5 and 7 from exactly 24 bytes.
    let low  = Slice.loadAt!{U8x16}(source, at)
    let high = Slice.loadAt!{U8x16}(source, at + 8)
    const LowPositions  = cast(U8x16, [5_u8, 4, 3, 128, 11, 10, 9, 128, 128, 128, 128, 128, 128, 128, 128, 128])
    const HighPositions = cast(U8x16, [128_u8, 128, 128, 128, 128, 128, 128, 128, 9, 8, 7, 128, 15, 14, 13, 128])
    return cast #bit(U32x4, shuffle(low, LowPositions) | shuffle(high, HighPositions))
}

private impl DngRaster
{
    #[Swag.Inline]
    mtd const tileRow(row: u32)->DngTileRow
    {
        let blocks = ref .layout.blocks
        return {row / blocks.rows * blocks.tilesAcross, cast(u64, row % blocks.rows) * blocks.tileRowBytes}
    }

    #[Swag.Inline]
    mtd const tileSample!{Storage: DngSampleLayout}(row: DngTileRow, tileColumn, column: u32)->u64
    {
        let offset = .layout.blocks.ranges[row.firstTile + tileColumn].offset + row.offsetBytes
        #static if Storage == .Packed
        {
            return offset * 8 + cast(u64, column) * .layout.bits
        }
        else if Storage == .Byte
        {
            return offset + column
        }
        else
        {
            return offset + cast(u64, column) * 2
        }
    }

    mtd const readTiledBayer!{Storage: DngSampleLayout, Linearize: bool}(top, bottom: DngTileRow, x: u32)->Math.Vector3
    {
        let layout    = .layout
        let width     = layout.blocks.tileWidth
        let leftTile  = x / width
        let left      = x % width
        let crosses   = left + 1 == width
        let rightTile = crosses ? leftTile + 1 : leftTile
        let right     = crosses ? 0_u32 : left + 1
        let samples   = [.tileSample!{Storage}(top, leftTile, left), .tileSample!{Storage}(top, rightTile, right),
                         .tileSample!{Storage}(bottom, leftTile, left), .tileSample!{Storage}(bottom, rightTile, right)]

        let red   = layout.channels[0]
        let first = layout.channels[1]
        let other = layout.channels[2]
        let blue  = layout.channels[3]
        let scale = layout.inverseRange
        let r     = .normalized!{Storage, Linearize}(samples[red], red, layout.black[red], scale)
        let g1    = .normalized!{Storage, Linearize}(samples[first], first, layout.black[first], scale)
        let g2    = .normalized!{Storage, Linearize}(samples[other], other, layout.black[other], scale)
        let b     = .normalized!{Storage, Linearize}(samples[blue], blue, layout.black[blue], scale)
        return {r, (g1 + g2) * 0.5, b}
    }

    mtd const renderTiledRows!{Storage: DngSampleLayout, Linearize: bool, Reduced: bool, Profiled: bool}(output: [..] u8, start, end, columns, rasterStep: u32)
    {
        let layout    = .layout
        let rowStride = output.count / cast(u64, Math.max(end - start, 1))
        for row in start until end
        {
            let offsetY = row * rasterStep
            let sourceY = offsetY + Math.min(rasterStep, layout.height - offsetY) / 2
            let y       = layout.cropY + 2 * sourceY
            let top     = .tileRow(y)
            let bottom  = .tileRow(y + 1)
            var pixel   = cast(u64, end - row - 1) * rowStride
            var col: u32
            while col < columns
            {
                var sourceX = col
                #static if Reduced
                {
                    let offsetX = col * rasterStep
                    sourceX = offsetX + Math.min(rasterStep, layout.width - offsetX) / 2
                }

                let x = layout.cropX + 2 * sourceX
                #static if not Linearize and not Reduced and not Profiled and Storage != .Byte
                {
                    let tileWidth  = layout.blocks.tileWidth
                    let tileColumn = x / tileWidth
                    let localX     = x % tileWidth
                    var grouped    = Math.min(columns - col, (tileWidth - localX) / 2) & ~3_u32
                    if grouped
                    {
                        let tileTop    = .tileSample!{Storage}(top, tileColumn, localX)
                        let tileBottom = .tileSample!{Storage}(bottom, tileColumn, localX)
                        #static if Storage == .Packed
                        {
                            if (tileTop | tileBottom) & 7
                            {
                                grouped = 0
                            }
                            else if layout.bits == 12
                            {
                                .renderGroups!{Storage, 12, false}(output[pixel until pixel + cast(u64, grouped) * 3], tileTop, tileBottom, grouped)
                            }
                            else if layout.bits == 14
                            {
                                .renderGroups!{Storage, 14, false}(output[pixel until pixel + cast(u64, grouped) * 3], tileTop, tileBottom, grouped)
                            }
                            else
                            {
                                grouped = 0
                            }
                        }
                        else
                        {
                            .renderGroups!{Storage, 0, false}(output[pixel until pixel + cast(u64, grouped) * 3], tileTop, tileBottom, grouped)
                        }

                        if grouped
                        {
                            col   += grouped
                            pixel += cast(u64, grouped) * 3
                            continue
                        }
                    }
                }

                let camera = .readTiledBayer!{Storage, Linearize}(top, bottom, x)
                let linear = Profiled ? layout.colorProfile.render(camera) : layout.toSrgb.transformVector(camera)
                output[pixel]     = dngDisplayChannel(linear.x)
                output[pixel + 1] = dngDisplayChannel(linear.y)
                output[pixel + 2] = dngDisplayChannel(linear.z)
                pixel             += 3
                col               += 1
            }
        }
    }

    #[Swag.Inline]
    mtd const rowPosition!{Storage: DngSampleLayout}(row, pitch: u64)->u64
    {
        #static if Storage != .Reconstructed
        {
            if .layout.stripRows
            {
                let rows   = .layout.stripRows
                let offset = cast(u64, .layout.strips[row / rows])
                return (Storage == .Packed or Storage == .RafWord14 ? offset * 8 : offset) + (row % rows) * pitch
            }
        }

        return row * pitch
    }

    #[Swag.Inline]
    mtd const loadBayerPairs!{Storage: DngSampleLayout, PackedBits: u32, HalfRate: bool}(source, group: u64)->Math.Simd.U32x4
    {
        using Math.Simd
        #static if HalfRate
        {
            return dngHalfRatePacked12BayerPairs(.bytes, (source >> 3) + group * 24)
        }
        else if Storage == .Packed
        {
            return dngPackedBayerPairs!{PackedBits}(.bytes, (source >> 3) + group * PackedBits)
        }
        else if Storage == .RafWord14
        {
            return readRaf14BayerPairs(.bytes, (source >> 3) + group * 14)
        }
        else
        {
            #static if Storage == .Reconstructed
            {
                var pairs = Slice.loadAt!{U16x8}(unwrap .words, source + group * 8)
            }
            else
            {
                var pairs = Slice.loadAt!{U16x8}(.bytes, source + group * 16)
            }

            #static if Storage == .WordBigEndian
            {
                pairs = Math.byteSwap(pairs)
            }

            return cast #bit(U32x4, pairs)
        }
    }

    mtd const renderGroupedRow!{Storage: DngSampleLayout, OddRed: bool, PackedBits: u32, HalfRate: bool}(pixel: [..] u8, redSource, blueSource: u64, columns: u32)
    {
        using Math.Simd
        const FieldBits = PackedBits ? PackedBits : 16

        // Packed samples are in MSB-first order. Native words put the left sample low.
        const RedHigh = PackedBits ? not OddRed : OddRed
        let layout         = .layout
        let redPhase       = layout.channels[0]
        let bluePhase      = layout.channels[3]
        let redBlack       = splat(layout.black[redPhase])
        let blueBlack      = splat(layout.black[bluePhase])
        let greenRedBlack  = splat(layout.black[redPhase ^ 1])
        let greenBlueBlack = splat(layout.black[bluePhase ^ 1])
        let inverse        = splat(layout.inverseRange)
        let matrix         = ref layout.toSrgb
        let mask           = splat((1_u32 << FieldBits) - 1)

        for group in columns / 4
        {
            // Each pair holds one color and the green sample in the same row.
            let redPair   = .loadBayerPairs!{Storage, PackedBits, HalfRate}(redSource, group)
            let bluePair  = .loadBayerPairs!{Storage, PackedBits, HalfRate}(blueSource, group)
            let red       = dngBayerLanes(RedHigh ? redPair >> FieldBits : redPair & mask, redBlack, inverse)
            let blue      = dngBayerLanes(RedHigh ? bluePair & mask : bluePair >> FieldBits, blueBlack, inverse)
            let greenRed  = dngBayerLanes(RedHigh ? redPair & mask : redPair >> FieldBits, greenRedBlack, inverse)
            let greenBlue = dngBayerLanes(RedHigh ? bluePair >> FieldBits : bluePair & mask, greenBlueBlack, inverse)
            let green     = (greenRed + greenBlue) * splat(0.5_f32)
            let r         = dngDisplayIndices(splat(matrix.m[0, 0]) * red + splat(matrix.m[1, 0]) * green + splat(matrix.m[2, 0]) * blue)
            let g         = dngDisplayIndices(splat(matrix.m[0, 1]) * red + splat(matrix.m[1, 1]) * green + splat(matrix.m[2, 1]) * blue)
            let b         = dngDisplayIndices(splat(matrix.m[0, 2]) * red + splat(matrix.m[1, 2]) * green + splat(matrix.m[2, 2]) * blue)
            let target    = pixel[cast(u64, group) * 12 until cast(u64, group) * 12 + 12]
            writeDngDisplayPixel(target[until 3], r[0], g[0], b[0])
            writeDngDisplayPixel(target[3 until 6], r[1], g[1], b[1])
            writeDngDisplayPixel(target[6 until 9], r[2], g[2], b[2])
            writeDngDisplayPixel(target[9 until 12], r[3], g[3], b[3])
        }
    }

    mtd const renderGroups!{Storage: DngSampleLayout, PackedBits: u32, HalfRate: bool}(pixel: [..] u8, top, bottom: u64, columns: u32)
    {
        let redPhase = .layout.channels[0]
        let redLine  = redPhase >> 1 ? bottom : top
        let blueLine = .layout.channels[3] >> 1 ? bottom : top
        if redPhase & 1
        {
            .renderGroupedRow!{Storage, true, PackedBits, HalfRate}(pixel, redLine, blueLine, columns)
        }
        else
        {
            .renderGroupedRow!{Storage, false, PackedBits, HalfRate}(pixel, redLine, blueLine, columns)
        }
    }

    #[Swag.Inline]
    mtd const normalized!{Storage: DngSampleLayout, Linearize: bool}(index: u64, phase: u32, black, inverseRange: f32)->f32
    {
        #static if Storage == .Byte and Linearize
        {
            return .byteTable[256 * phase + .bytes[index]]
        }

        var sample: u32
        #static switch Storage
        {
        case .Byte:
            sample = .bytes[index]

        case .WordLittleEndian:
            sample = Math.littleEndianToNative(Slice.loadAt!{u16}(.bytes, index))

        case .WordBigEndian:
            sample = Math.bigEndianToNative(Slice.loadAt!{u16}(.bytes, index))

        case .RafWord14:
            sample = readRafPacked!{14}(.bytes, index)

        case .PanasonicC7:
            sample = readPanasonicC7Sample(.bytes, index)

        case .Packed:

            // At least nine bits span two bytes. Read a third only if this sample crosses it.
            let source = index / 8
            let extent = cast(u32, index & 7) + .layout.bits
            let prefix = cast(u32, Math.bigEndianToNative(Slice.loadAt!{u16}(.bytes, source)))
            let value  = extent <= 16 ? prefix >> (16 - extent) : (prefix << 8 | .bytes[source + 2]) >> (24 - extent)
            sample = value & ((1_u32 << .layout.bits) - 1)

        default:
            sample = (unwrap .words)[index]
        }

        #static if Linearize
        {
            let table = unwrap .linearization
            let entry = Math.min(cast(u64, sample), table.count / 2 - 1)
            sample = Tiff.rd16(table, entry * 2, .layout.littleEndian)
        }

        return Math.saturate((cast(f32, sample) - black) * inverseRange)
    }

    mtd const renderRows!{Storage: DngSampleLayout, Linearize: bool, Reduced: bool, Profiled: bool}(output: [..] u8, start, end, columns: u32, rasterStep: u32 = 1)
    {
        let layout = .layout
        #static if Storage != .Reconstructed and Storage != .RafWord14
        {
            if layout.blocks.tileRowBytes
            {
                .renderTiledRows!{Storage, Linearize, Reduced, Profiled}(output, start, end, columns, rasterStep)
                return
            }
        }

        let redPhase  = layout.channels[0]
        let bluePhase = layout.channels[3]
        #static if Storage == .RafWord14 and Reduced and not Linearize
        {
            let greenPhase1 = redPhase ^ 1
            let greenPhase2 = bluePhase ^ 1
            let redShift    = (1 - (redPhase & 1)) * 14
            let blueShift   = (1 - (bluePhase & 1)) * 14
        }
        else
        {
            let greenPhase1 = layout.channels[1]
            let greenPhase2 = layout.channels[2]
        }

        let rowStride  = output.count / cast(u64, Math.max(end - start, 1))
        var pitch      = cast(u64, layout.rawWidth)
        var sampleStep = 1_u32
        #static if Storage == .Packed or Storage == .RafWord14
        {
            sampleStep = layout.bits
            pitch      = ((pitch * sampleStep + 7) / 8) * 8
        }
        else if Storage == .WordLittleEndian or Storage == .WordBigEndian
        {
            sampleStep = 2
            pitch      *= 2
        }

        let advance = cast(u64, 2 * sampleStep) * (Reduced ? rasterStep : 1)

        let redBlack    = layout.black[redPhase]
        let greenBlack1 = layout.black[greenPhase1]
        let greenBlack2 = layout.black[greenPhase2]
        let blueBlack   = layout.black[bluePhase]
        let inverse     = layout.inverseRange
        let transform   = ref layout.toSrgb
        var cache:      Array!{DngBayerColorCache}
        var cacheShift: u32
        #static if Profiled and Storage == .Byte
        {
            let pixels = cast(u64, end - start) * columns
            if pixels >= 4096
            {
                // The four original bytes fully identify a Bayer block. Each band can reuse
                // exact rendered colors across neighboring pixels without sharing mutable state.
                let size = pixels >= 131_072 ? 65_536_u32 : 16_384_u32
                cacheShift = pixels >= 131_072 ? 16 : 18
                cache.resize(size)
            }
        }

        for row in start until end
        {
            var sourceRow = row
            #static if Reduced
            {
                sourceRow = row * rasterStep
                sourceRow += Math.min(rasterStep, layout.height - sourceRow) / 2
            }

            let line      = output[cast(u64, end - row - 1) * rowStride until cast(u64, end - row) * rowStride]
            var pixel     = 0_u64
            let y         = cast(u64, sourceRow) * 2 + layout.cropY
            let x         = cast(u64, layout.cropX) * sampleStep
            let top       = .rowPosition!{Storage}(y, pitch) + x
            let bottom    = .rowPosition!{Storage}(y + 1, pitch) + x
            let redOffset = (redPhase >> 1 ? bottom : top) + (redPhase & 1) * sampleStep
            #static if Storage != .RafWord14 or not Reduced or Linearize
            {
                let greenOffset1 = (greenPhase1 >> 1 ? bottom : top) + (greenPhase1 & 1) * sampleStep
                let greenOffset2 = (greenPhase2 >> 1 ? bottom : top) + (greenPhase2 & 1) * sampleStep
            }

            let blueOffset = (bluePhase >> 1 ? bottom : top) + (bluePhase & 1) * sampleStep
            var sampleOffset: u64
            var firstScalar:  u32
            #static if not Linearize and not Reduced and not Profiled
            {
                #static if Storage == .Packed
                {
                    if not ((top | bottom) & 7)
                    {
                        if sampleStep == 12
                        {
                            firstScalar = columns & ~3_u32
                            .renderGroups!{Storage, 12, false}(line, top, bottom, firstScalar)
                        }
                        else if sampleStep == 14
                        {
                            firstScalar = columns & ~3_u32
                            .renderGroups!{Storage, 14, false}(line, top, bottom, firstScalar)
                        }
                    }
                }
                else if Storage == .RafWord14
                {
                    if not ((top | bottom) & 15)
                    {
                        firstScalar = columns & ~3_u32
                        .renderGroups!{Storage, 14, false}(line, top, bottom, firstScalar)
                    }
                }
                else if Storage == .Reconstructed or
                        Storage == .WordLittleEndian or
                        Storage == .WordBigEndian
                {
                    firstScalar = columns & ~3_u32
                    .renderGroups!{Storage, 0, false}(line, top, bottom, firstScalar)
                }
            }
            else if not Linearize and not Profiled and Reduced and Storage == .Packed
            {
                if sampleStep == 12 and rasterStep == 2 and not ((top | bottom) & 7)
                {
                    // The last output column can cover only one cell.
                    firstScalar = (layout.width / 2) & ~3_u32
                    .renderGroups!{Storage, 12, true}(line, top, bottom, firstScalar)
                }
            }

            sampleOffset += cast(u64, firstScalar) * advance
            pixel        += cast(u64, firstScalar) * 3
            for column in firstScalar until columns
            {
                var cell = sampleOffset
                #static if Reduced
                {
                    let width = Math.min(rasterStep, layout.width - column * rasterStep)
                    cell += cast(u64, width / 2) * 2 * sampleStep
                }

                var cacheEntry: maybe *DngBayerColorCache
                #static if Profiled and Storage == .Byte
                {
                    if cache.count
                    {
                        var firstGreen  = cast(u32, .bytes[cell + greenOffset1])
                        var secondGreen = cast(u32, .bytes[cell + greenOffset2])
                        if greenBlack1 == greenBlack2 and firstGreen > secondGreen
                        {
                            swap(ref firstGreen, ref secondGreen)
                        }

                        let key = (cast(u32, .bytes[cell + redOffset]) << 24) | (cast(u32, .bytes[cell + blueOffset]) << 16) |
                                  (firstGreen << 8) | secondGreen
                        let index = (key * #wrap 0x9E3779B1_u32) >> cacheShift
                        let entry = ref cache[index]
                        if entry.packed and entry.key == key
                        {
                            line[pixel]     = cast(u8, entry.packed & 255)
                            line[pixel + 1] = cast(u8, (entry.packed >> 8) & 255)
                            line[pixel + 2] = cast(u8, (entry.packed >> 16) & 255)
                            sampleOffset    += advance
                            pixel           += 3
                            continue
                        }

                        entry.key  = key
                        cacheEntry = entry
                    }
                }

                #static if Storage == .PanasonicC7 and Reduced and not Linearize
                {
                    // The calibrated Panasonic C7 layout is RGGB.
                    const Mask = 0x3FFF_u32
                    let topPair    = readPanasonicC7Pair(.bytes, cell + top)
                    let bottomPair = readPanasonicC7Pair(.bytes, cell + bottom)
                    let red        = Math.saturate((cast(f32, topPair & Mask) - redBlack) * inverse)
                    let green1     = Math.saturate((cast(f32, topPair >> 14) - greenBlack1) * inverse)
                    let green2     = Math.saturate((cast(f32, bottomPair & Mask) - greenBlack2) * inverse)
                    let blue       = Math.saturate((cast(f32, bottomPair >> 14) - blueBlack) * inverse)
                }
                else if Storage == .RafWord14 and Reduced and not Linearize
                {
                    const Mask = 0x3FFF_u32
                    let redPair  = readRafPacked!{28}(.bytes, cell + redOffset - (redPhase & 1) * 14)
                    let bluePair = readRafPacked!{28}(.bytes, cell + blueOffset - (bluePhase & 1) * 14)
                    let red      = Math.saturate((cast(f32, (redPair >> redShift) & Mask) - redBlack) * inverse)
                    let green1   = Math.saturate((cast(f32, (redPair >> (redShift ^ 14)) & Mask) - greenBlack1) * inverse)
                    let green2   = Math.saturate((cast(f32, (bluePair >> (blueShift ^ 14)) & Mask) - greenBlack2) * inverse)
                    let blue     = Math.saturate((cast(f32, (bluePair >> blueShift) & Mask) - blueBlack) * inverse)
                }
                else
                {
                    let red    = .normalized!{Storage, Linearize}(cell + redOffset, redPhase, redBlack, inverse)
                    let green1 = .normalized!{Storage, Linearize}(cell + greenOffset1, greenPhase1, greenBlack1, inverse)
                    let green2 = .normalized!{Storage, Linearize}(cell + greenOffset2, greenPhase2, greenBlack2, inverse)
                    let blue   = .normalized!{Storage, Linearize}(cell + blueOffset, bluePhase, blueBlack, inverse)
                }

                let camera = Math.Vector3{red, (green1 + green2) * 0.5, blue}
                let linear = Profiled ? layout.colorProfile.render(camera) : transform.transformVector(camera)
                line[pixel]     = dngDisplayChannel(linear.x)
                line[pixel + 1] = dngDisplayChannel(linear.y)
                line[pixel + 2] = dngDisplayChannel(linear.z)
                #static if Profiled and Storage == .Byte
                {
                    if let entry = cacheEntry
                    {
                        entry.packed = 0x01000000_u32 |
                                       (cast(u32, line[pixel + 2]) << 16) |
                                       (cast(u32, line[pixel + 1]) << 8) |
                                       line[pixel]
                    }
                }

                sampleOffset += advance
                pixel        += 3
            }
        }
    }

    #[Swag.NoInline]
    mtd const renderReducedWordBands(destination: *Image, height, rasterStep, bandRows: u32)
    {
        // Each task uses the same sampling coordinates and owns whole destination rows.
        let source = me
        let width  = cast(u32, destination.width)
        let bands  = destination.storedBands(bandRows)
        parallel for |source, bands, width, height, rasterStep, bandRows| band in bands.count()
        {
            // An image stores its rows from the bottom, so the first part has the last rows.
            let end = height - cast(u32, band) * bandRows
            source.renderRows!{DngSampleLayout.WordLittleEndian, false, true, false}(bands[band], end - Math.min(end, bandRows), end, width,
                                                                                     rasterStep)
        }
    }

    mtd const render!{Storage: DngSampleLayout, Linearize: bool, Profiled: bool}(destination: *Image, rasterStep: u32)
    {
        const BandRows = 32_u32
        let height = cast(u32, destination.height)
        let width  = cast(u32, destination.width)
        if rasterStep > 1
        {
            #static if Storage == .WordLittleEndian and not Linearize and not Profiled
            {
                if destination.byteCount >= 3 * 1024 * 1024 and
                   height > BandRows and
                   Swag.workerCount() >= 2
                {
                    .renderReducedWordBands(destination, height, rasterStep, BandRows)
                    return
                }
            }

            .renderRows!{Storage, Linearize, true, Profiled}(destination.pixels.toSlice(), 0, height, width, rasterStep)
            return
        }

        const Threshold = Profiled ? 512 * 1024 : 3 * 1024 * 1024
        if destination.byteCount >= Threshold and height > BandRows and Swag.workerCount() >= 2
        {
            // Each worker reads complete Bayer blocks and owns whole destination rows.
            let source = me
            let bands  = destination.storedBands(BandRows)
            parallel for |source, bands, width, height| band in bands.count()
            {
                // An image stores its rows from the bottom, so the first part has the last rows.
                let end = height - cast(u32, band) * BandRows
                source.renderRows!{Storage, Linearize, false, Profiled}(bands[band], end - Math.min(end, BandRows), end, width)
            }
        }
        else
        {
            .renderRows!{Storage, Linearize, false, Profiled}(destination.pixels.toSlice(), 0, height, width)
        }
    }

    mtd const develop!{Storage: DngSampleLayout}(destination: *Image, rasterStep: u32 = 1)
    {
        if .layout.colorProfile.hasAdjustments()
        {
            if .linearization
            {
                .render!{Storage, true, true}(destination, rasterStep)
            }
            else
            {
                .render!{Storage, false, true}(destination, rasterStep)
            }
        }
        else if .linearization
        {
            .render!{Storage, true, false}(destination, rasterStep)
        }
        else
        {
            .render!{Storage, false, false}(destination, rasterStep)
        }
    }

    mtd const buildStage3!{Storage: DngSampleLayout, Linearize: bool}(grid: *DngStage3Grid) fail
    {
        let layout = .layout
        var pitch  = cast(u64, layout.rawWidth)
        var sampleStep: u32 = 1
        #static if Storage == .Packed or Storage == .RafWord14
        {
            sampleStep = layout.bits
            pitch      = ((pitch * sampleStep + 7) / 8) * 8
        }
        else if Storage == .WordLittleEndian or Storage == .WordBigEndian
        {
            sampleStep = 2
            pitch      *= 2
        }

        for row in grid.height
        {
            try Jpg.checkDecodeCancellation()
            let y      = layout.activeTop + grid.originY + 2 * row
            let x      = layout.activeLeft + grid.originX
            let target = grid.pixels.toSlice()[cast(u64, row) * grid.width until cast(u64, row + 1) * grid.width]
            #static if Storage != .Reconstructed and Storage != .RafWord14
            {
                if layout.blocks.tileRowBytes
                {
                    let tileTop    = .tileRow(y)
                    let tileBottom = .tileRow(y + 1)
                    for col in grid.width
                    {
                        target[col] = .readTiledBayer!{Storage, Linearize}(tileTop, tileBottom, x + 2 * col)
                    }

                    continue
                }
            }

            let top    = .rowPosition!{Storage}(y, pitch)
            let bottom = .rowPosition!{Storage}(y + 1, pitch)
            var channelOffsets: [4] u64
            for channel in 4
            {
                let phase = layout.channels[channel]
                channelOffsets[channel] = (phase >> 1 ? bottom : top) + (phase & 1) * sampleStep
            }

            var sampleStart = cast(u64, x) * sampleStep
            for col in grid.width
            {
                let r  = .normalized!{Storage, Linearize}(sampleStart + channelOffsets[0], layout.channels[0], layout.black[layout.channels[0]], layout.inverseRange)
                let g1 = .normalized!{Storage, Linearize}(sampleStart + channelOffsets[1], layout.channels[1], layout.black[layout.channels[1]], layout.inverseRange)
                let g2 = .normalized!{Storage, Linearize}(sampleStart + channelOffsets[2], layout.channels[2], layout.black[layout.channels[2]], layout.inverseRange)
                let b  = .normalized!{Storage, Linearize}(sampleStart + channelOffsets[3], layout.channels[3], layout.black[layout.channels[3]], layout.inverseRange)
                target[col] = {r, (g1 + g2) * 0.5, b}
                sampleStart += 2 * sampleStep
            }
        }
    }

    mtd const renderStage3(grid: *const DngStage3Grid, destination: *Image, rasterStep: u32) fail
    {
        let layout   = .layout
        let rows     = cast(u32, destination.height)
        let cols     = cast(u32, destination.width)
        let firstRow = (layout.cropY - layout.activeTop - grid.originY) / 2
        let firstCol = (layout.cropX - layout.activeLeft - grid.originX) / 2
        let profiled = layout.colorProfile.hasAdjustments()
        for row in rows
        {
            try Jpg.checkDecodeCancellation()
            let offsetY   = row * rasterStep
            let sourceRow = firstRow + offsetY + Math.min(rasterStep, layout.height - offsetY) / 2
            let source    = grid.pixels.toSlice()[cast(u64, sourceRow) * grid.width + firstCol until cast(u64, sourceRow + 1) * grid.width]
            let line      = destination.pixels.toSlice()[cast(u64, rows - row - 1) * cast(u64, destination.rowStride) until]
            var pixel     = 0_u64
            for col in cols
            {
                let offsetX = col * rasterStep
                let camera  = source[offsetX + Math.min(rasterStep, layout.width - offsetX) / 2]
                let color   = profiled ? layout.colorProfile.render(camera) : layout.toSrgb.transformVector(camera)
                line[pixel]     = dngDisplayChannel(color.x)
                line[pixel + 1] = dngDisplayChannel(color.y)
                line[pixel + 2] = dngDisplayChannel(color.z)
                pixel           += 3
            }
        }
    }

    mtd const developStage3!{Storage: DngSampleLayout}(destination: *Image, rasterStep: u32, progress: SensorPreviewProgress, maxDecodedBytes: u64) fail
    {
        let layout = .layout
        var grid: DngStage3Grid
        grid.originX      = (layout.cropX - layout.activeLeft) & 1
        grid.originY      = (layout.cropY - layout.activeTop) & 1
        grid.activeWidth  = layout.activeWidth
        grid.activeHeight = layout.activeHeight
        grid.width        = (grid.activeWidth - grid.originX) / 2
        grid.height       = (grid.activeHeight - grid.originY) / 2
        let count = cast(u64, grid.width) * grid.height
        if maxDecodedBytes and count > maxDecodedBytes / #sizeof(Math.Vector3)
        {
            fail UnsupportedFormatError{"DNG correction exceeds the decoded byte limit"}
        }

        grid.pixels.resize(count)
        if .linearization
        {
            try .buildStage3!{Storage, true}(ref grid)
        }
        else
        {
            try .buildStage3!{Storage, false}(ref grid)
        }

        try applyDngStage3(ref grid, layout.operations.toSlice(), maxDecodedBytes)

        let area = cast(u64, layout.width) * layout.height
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
                try .renderStage3(ref grid, ref preview, step)
                publish(ref preview, layout.orientation ? layout.orientation : 1)
            }
        }

        destination.allocPixels()
        try .renderStage3(ref grid, destination, rasterStep)
    }

    mtd const developPreview!{Storage: DngSampleLayout}(destination: *Image, rasterStep: u32, progress: SensorPreviewProgress, maxDecodedBytes: u64) fail
    {
        let layout = .layout
        if layout.operations.count
        {
            try .developStage3!{Storage}(destination, rasterStep, progress, maxDecodedBytes)
            return
        }

        let area = cast(u64, layout.width) * layout.height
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
                .develop!{Storage}(ref preview, step)
                publish(ref preview, layout.orientation ? layout.orientation : 1)
            }
        }

        destination.allocPixels()
        .develop!{Storage}(destination, rasterStep)
    }
}

internal func decodeDngSensorPreview(bytes: [..] const u8, candidate: *const DngSensorPreview, options: DecodeOptions, rasterSide: u32 = 0, progress: SensorPreviewProgress = {})->Image fail
{
    let longest    = Math.max(candidate.width, candidate.height)
    let rasterStep = rasterSide ? Math.max(longest / rasterSide, 1_u32) : 1_u32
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
    if candidate.stripRows or candidate.blocks.tileRowBytes
    {
        raster.bytes = bytes
    }

    let table = candidate.linearization
    var byteTable: Array!{f32}
    if table.length
    {
        let values = bytes[table.offset until table.offset + table.length]
        raster.linearization = values
        if candidate.compression == 1 and candidate.bits == 8
        {
            // Every encoded byte is reused across the raster. Decode the TIFF endianness and
            // normalize the four Bayer phases once instead of looking up each red or green sample.
            byteTable.resize(4 * 256)
            for index in 256
            {
                let offset = 2 * Math.min(index, values.count / 2 - 1)
                let sample = cast(f32, Tiff.rd16(values, offset, candidate.littleEndian))
                for phase in 4
                {
                    byteTable[phase * 256 + index] = Math.saturate((sample - candidate.black[phase]) * candidate.inverseRange)
                }
            }

            raster.byteTable = byteTable.toSlice()
        }
    }

    if candidate.compression == 7
    {
        let count    = cast(u64, candidate.rawWidth) * candidate.rawHeight
        let tileSize = cast(u64, candidate.blocks.tileWidth) * candidate.blocks.rows
        if options.maxDecodedBytes and Math.max(count, tileSize) > options.maxDecodedBytes / 2
        {
            fail UnsupportedFormatError{"DNG sensor samples exceed the decoded byte limit"}
        }

        // Transfer the selected CFA buffer directly. One raster can occupy tens of megabytes.
        var samples: Array!{u16}
        if candidate.blocks.ranges.isEmpty()
        {
            samples = try decodeDngLosslessJpeg(raster.bytes, count, candidate.bits, candidate.rawWidth)
        }
        else
        {
            samples = try decodeDngLosslessBlocks(bytes, candidate, count)
        }

        raster.words = samples.toSlice()
        try raster.developPreview!{DngSampleLayout.Reconstructed}(ref result, rasterStep, progress, options.maxDecodedBytes)
    }
    else
    {
        if candidate.bits == 8
        {
            try raster.developPreview!{DngSampleLayout.Byte}(ref result, rasterStep, progress, options.maxDecodedBytes)
        }
        else if candidate.panasonicPacked
        {
            try raster.developPreview!{DngSampleLayout.PanasonicC7}(ref result, rasterStep, progress, options.maxDecodedBytes)
        }
        else if candidate.rafPacked
        {
            try raster.developPreview!{DngSampleLayout.RafWord14}(ref result, rasterStep, progress, options.maxDecodedBytes)
        }
        else if candidate.bits != 16
        {
            try raster.developPreview!{DngSampleLayout.Packed}(ref result, rasterStep, progress, options.maxDecodedBytes)
        }
        else if candidate.littleEndian
        {
            try raster.developPreview!{DngSampleLayout.WordLittleEndian}(ref result, rasterStep, progress, options.maxDecodedBytes)
        }
        else
        {
            try raster.developPreview!{DngSampleLayout.WordBigEndian}(ref result, rasterStep, progress, options.maxDecodedBytes)
        }
    }

    return result
}
