#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

const ExpectedSensor: [16] u16 = [128, 132, 100, 147, 140, 80, 130, 135, 85, 96, 134, 176, 75, 141, 100, 122]

func tinyLosslessJpeg(predictor: u8)->Array!{u8}
{
    const Header: [60] u8 = [
        0xFF, 0xD8, 0xFF, 0xC4, 0x00, 0x24, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x11, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
        0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10,
        0xFF, 0xC3, 0x00, 0x0B, 0x08, 0x00, 0x04, 0x00,
        0x04, 0x01, 0x00, 0x11, 0x00, 0xFF, 0xDA, 0x00,
        0x08, 0x01, 0x00, 0x00]
    const Lengths = [20, 20, 21, 21, 20, 20, 21]
    const Payloads: [7] [21] u8 = [
        [0x00, 0xE1, 0x9F, 0x35, 0xE4, 0xC3, 0x06, 0x6C, 0x87, 0x4C, 0x41, 0x2C, 0xD3, 0x1A, 0xA2, 0x29, 0xE1, 0x19, 0x62, 0xDB, 0],
        [0x00, 0xE1, 0x9F, 0x35, 0xE4, 0xC3, 0x16, 0x5F, 0x10, 0xCC, 0x41, 0x60, 0x38, 0x6A, 0x48, 0xA6, 0xB4, 0xCE, 0x98, 0x9F, 0],
        [0x00, 0xE1, 0x9F, 0x35, 0xE4, 0xC3, 0x1E, 0x24, 0xD1, 0x98, 0x83, 0x26, 0x6D, 0x8D, 0x71, 0x14, 0xDC, 0x0E, 0x10, 0xFF, 0x00],
        [0x00, 0xE1, 0x9F, 0x35, 0xE4, 0xC3, 0xBF, 0x3D, 0x23, 0x2A, 0x62, 0x0F, 0x1C, 0x86, 0x69, 0x48, 0xA6, 0xDC, 0xEC, 0x0A, 0xBF],
        [0x00, 0xE1, 0x9F, 0x35, 0xE4, 0xC3, 0x02, 0x78, 0x45, 0x69, 0x88, 0x35, 0x24, 0xD3, 0x50, 0x45, 0x37, 0xA6, 0x0C, 0x3F, 0],
        [0x00, 0xE1, 0x9F, 0x35, 0xE4, 0xC3, 0x0A, 0x6E, 0x0A, 0x43, 0x10, 0x6B, 0x06, 0xCD, 0x39, 0x14, 0xD9, 0x18, 0x73, 0x35, 0],
        [0x00, 0xE1, 0x9F, 0x35, 0xE4, 0xC3, 0x0E, 0x6A, 0x04, 0x18, 0x82, 0x71, 0x6A, 0x6A, 0x88, 0xA6, 0xE0, 0xCD, 0x15, 0xFF, 0x00]]

    let index = predictor - 1
    var result: #returntype
    result.add(Header)
    result.add([predictor, 0_u8, 0_u8])
    result.add(Payloads[index][0 until Lengths[index]])
    result.add([0xFF_u8, 0xD9_u8])
    return #move result
}

// Uneven band sizes and position-dependent samples check that each row is written exactly once.
#[Swag.TestTag("stress")]
#test
{
    const Width  = 1025_u32
    const Height = 1027_u32
    let fixture = makeSensorDng(true)
    var reader  = Raw.Reader{bytes: fixture.toSlice(), littleEndian: true}
    var layout  = expect Raw.inspectDngSensorPreview(ref reader, 8, 8, 6)
    layout.width        = Width
    layout.height       = Height
    layout.rawWidth     = 2 * Width
    layout.rawHeight    = 2 * Height
    layout.bits         = 8
    layout.inverseRange = 1.0 / 255.0
    layout.data         = {0, 4_u64 * Width * Height}

    var bytes: Array!{u8}
    bytes.resize(layout.data.length)
    for ref byte, index in bytes
    {
        deref byte = cast(u8, (index ^ (index / layout.rawWidth)) & 255)
    }

    let partitioned = expect Raw.decodeDngSensorPreview(bytes.toSlice(), ref layout, {})
    var start: u32

    // Each slice stays below the parallel threshold and starts at its original Bayer row.
    for rows in [31_u32, 481, 515]
    {
        layout.cropY  = 2 * start
        layout.height = rows
        let serial = expect Raw.decodeDngSensorPreview(bytes.toSlice(), ref layout, {})
        let offset = cast(u64, Height - start - rows) * cast(u64, partitioned.rowStride)
        Swag.require(Memory.compare(partitioned.pixels.storage() + offset, serial.pixels.storage(), serial.byteCount) == 0)
        start += rows
    }
}

#test
{
    // Same asymmetric sensor samples encoded with each of the seven SOF3 predictors.
    for predictor in 1_u8 to 7_u8
    {
        let source  = tinyLosslessJpeg(predictor)
        let samples = expect Raw.decodeDngLosslessJpeg(source.toSlice(), ExpectedSensor.count, 8)
        Swag.require(samples.count == ExpectedSensor.count)
        Swag.require(Memory.compare(samples.storage(), ExpectedSensor.buffer, #sizeof(ExpectedSensor)) == 0)
    }
}

#test
{
    var source = tinyLosslessJpeg(6)
    source[73] = 0xFF
    source[74] = 0xD0     // Restart markers need an interval and have no place in this scan.
    var rejected = false
    discard catch Raw.decodeDngLosslessJpeg(source.toSlice(), ExpectedSensor.count, 8) as e
    {
        Swag.require(e is InvalidFormatError)
        rejected = true
    }

    Swag.require(rejected)
}

const SensorData   = 512_u32
const SensorMatrix = 384_u32

func writeSensorValue(bytes: [..] u8, pos, size: u64, value: u32, littleEndian: bool)
{
    for index in size
    {
        let shift = (littleEndian ? index : size - index - 1) * 8
        bytes[pos + index] = cast(u8, (value >> shift) & 255)
    }
}

func writeSensorField(bytes: [..] u8, index: u32, field: [4] u32, littleEndian: bool)
{
    let pos = 8 + 2 + cast(u64, index) * 12
    writeSensorValue(bytes, pos, 2, field[0], littleEndian)
    writeSensorValue(bytes, pos + 2, 2, field[1], littleEndian)
    writeSensorValue(bytes, pos + 4, 4, field[2], littleEndian)
    let size = field[1] == 3 and field[2] == 1 ? 2 : 4
    writeSensorValue(bytes, pos + 8, size, field[3], littleEndian)
}

func makeSensorDng(littleEndian: bool, encoded: maybe [..] const u8 = null, opcodes = false, colorMatrixOnly = false, sampleBits = 16_u32)->Array!{u8}
{
    const AsShotNeutral = 456_u32
    const Ifd = 8_u32
    var result: #returntype
    result.resize(SensorData)
    let header = result.toSlice()
    header[0] = littleEndian ? 0x49_u8 : 0x4D_u8
    header[1] = header[0]
    writeSensorValue(header, 2, 2, 42, littleEndian)
    writeSensorValue(header, 4, 4, Ifd, littleEndian)
    let version               = littleEndian ? 0x00000401_u32 : 0x01040000_u32
    let pattern               = littleEndian ? 0x02010100_u32 : 0x00010102_u32
    let depth                 = encoded ? 8_u32 : sampleBits
    let compression           = encoded ? 7_u32 : 1_u32
    let rowBytes              = (4 * depth + 7) / 8
    let payloadSize           = encoded ? cast(u32, encoded.count) : 4 * rowBytes
    let neutral: [4] u32      = [50728, 5, 3, AsShotNeutral]
    let forward: [4] u32      = [50964, 10, 9, SensorMatrix]
    let color:   [4] u32      = [50721, 10, 9, SensorMatrix]
    var fields:  [17] [4] u32 = [
        [254, 4, 1, 0], [256, 4, 1, 4], [257, 4, 1, 4], [258, 3, 1, depth],
        [259, 3, 1, compression], [262, 3, 1, 32803], [273, 4, 1, SensorData], [274, 3, 1, 6],
        [277, 3, 1, 1], [278, 4, 1, 4], [279, 4, 1, payloadSize], [33421, 3, 2, 0x00020002],
        [33422, 1, 4, pattern], [50706, 1, 4, version], colorMatrixOnly ? color : neutral,
        colorMatrixOnly ? neutral : forward, [51022, 7, 20, SensorData + payloadSize]]
    let count = cast(u32, fields.count) - (opcodes ? 0 : 1)
    writeSensorValue(header, Ifd, 2, count, littleEndian)
    for index in count
    {
        writeSensorField(header, index, fields[index], littleEndian)
    }

    // Camera primaries equivalent to linear sRGB adapted to D50. Neutral gain is one.
    const Forward: [9] s32 = [4360747, 3850649, 1430804, 2225045, 7168786, 606169, 139322, 971045, 7141733]
    const Inverse: [9] s32 = [31338562, -16168666, -4906146, -9787684, 19161414, 334540, 719453, -2289914, 14052427]
    for index in 9
    {
        let pos       = SensorMatrix + index * 8
        let numerator = colorMatrixOnly ? Inverse[index] : Forward[index]
        writeSensorValue(header, pos, 4, cast #bit(u32, numerator), littleEndian)
        writeSensorValue(header, pos + 4, 4, 10_000_000, littleEndian)
    }

    for index in 3
    {
        let pos = AsShotNeutral + index * 8
        writeSensorValue(header, pos, 4, 1, littleEndian)
        writeSensorValue(header, pos + 4, 4, 1, littleEndian)
    }

    if encoded
    {
        result.add(encoded)
    }
    else
    {
        let full = (1_u32 << depth) - 1
        const Mosaic = [true, false, false, true, false, false, true, false,
                        false, false, true, true, false, true, true, true]
        result.resize(SensorData + payloadSize)
        let bytes = result.toSlice()
        for saturated, index in Mosaic
        {
            if not saturated
            {
                continue
            }

            if depth == 16
            {
                writeSensorValue(bytes, SensorData + index * 2, 2, full, littleEndian)
            }
            else
            {
                let row    = index / 4
                let column = index % 4
                for bit in depth
                {
                    let at = column * depth + bit
                    bytes[SensorData + row * rowBytes + at / 8] |= cast(u8, 0x80_u32 >> (at % 8))
                }
            }
        }
    }

    if opcodes
    {
        // A well-formed list containing one unknown required operation.
        result.add([0_u8, 0, 0, 1, 0, 0, 0, 99, 1, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    return #move result
}

// Separate ranges can store strips out of order, with padding and unaligned word samples.
#test
{
    const Offsets = 480_u32
    const Lengths = 496_u32
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-dng-strips-%.dng", Guid128.random()))
    defer discard catch File.delete(fileName)
    for littleEndian in [true, false]
    {
        for depth in [8_u32, 12, 14, 16]
        {
            var fixture = makeSensorDng(littleEndian, sampleBits: depth)
            expect File.writeAllBytes(fileName, fixture.toSlice())
            let full     = expect Raw.loadPreview(fileName)
            let rowBytes = (4 * depth + 7) / 8
            let source   = fixture.toSlice()[SensorData until SensorData + 4 * rowBytes]
            var payload: [32] u8
            Memory.copy(payload.buffer, source.buffer, source.count)
            fixture.resize(SensorData + 49)

            let bytes = fixture.toSlice()
            writeSensorField(bytes, 6, [273, 4, 4, Offsets], littleEndian)
            writeSensorField(bytes, 9, [278, 4, 1, 1], littleEndian)
            writeSensorField(bytes, 10, [279, 4, 4, Lengths], littleEndian)
            for row in 4
            {
                let offset = SensorData + (3 - row) * 12 + 1
                writeSensorValue(bytes, Offsets + row * 4, 4, offset, littleEndian)
                writeSensorValue(bytes, Lengths + row * 4, 4, rowBytes + 1, littleEndian)
                Memory.copy(fixture.storage() + offset, payload.buffer + row * rowBytes, rowBytes)
            }

            expect File.writeAllBytes(fileName, bytes)
            let separated = expect Raw.loadPreview(fileName)
            Swag.require(separated.image.width == full.image.width and separated.image.height == full.image.height)
            Swag.require(Memory.compare(separated.image.pixels.storage(), full.image.pixels.storage(), full.image.byteCount) == 0)

            // Truncated strips must also be rejected during a geometry-only probe.
            writeSensorValue(bytes, Lengths + 4, 4, rowBytes - 1, littleEndian)
            var rejected = false
            expect File.writeAllBytes(fileName, bytes)
            discard catch Raw.loadPreview(fileName, {decodePixels: false}) as e
            {
                Swag.require(e is InvalidFormatError)
                rejected = true
            }

            Swag.require(rejected)
        }
    }
}

// A compressed Bayer strip delivers its reduced pixels while retaining the full preview.
#test
{
    let encoded  = tinyLosslessJpeg(1)
    let fixture  = makeSensorDng(true, encoded.toSlice())
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-dng-progress-%.dng", Guid128.random()))
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, fixture.toSlice())

    var small: Image
    var orientation, deliveries: u32
    let progress = Raw.SensorPreviewProgress{side: 1, onReady: func|ref small, ref orientation, ref deliveries|(image: *Image, sourceOrientation: u32)
    {
        small       = #move deref image
        orientation = sourceOrientation
        deliveries  += 1
    }}

    let header = expect Raw.loadPreviewWithProgress(fileName, progress, {decodePixels: false})
    Swag.require(header.image.pixels.isEmpty() and deliveries == 0)
    let full = expect Raw.loadPreviewWithProgress(fileName, progress)
    Swag.require(deliveries == 1 and orientation == 6 and full.orientation == 6)
    Swag.require(full.format == .Developed and full.image.width == 2 and full.image.height == 2)
    Swag.require(small.width == 1 and small.height == 1)
    Swag.require(Memory.compare(small.pixels.storage(), full.image.pixels.storage() + 3, 3) == 0)

    let reduced = expect Raw.loadPreview(fileName, {maxPixels: 1}, rasterSide: 1)
    Swag.require(reduced.image.width == 1 and reduced.image.height == 1)
    Swag.require(Memory.compare(small.pixels.storage(), reduced.image.pixels.storage(), 3) == 0)

    var error: Swag.Error
    discard catch Raw.loadPreview(fileName, {maxDecodedBytes: 16}, rasterSide: 1) into error
    Swag.require(error.value() is UnsupportedFormatError)
}

#test
{
    for colorOnly in [true, false]
    {
        for littleEndian in [true, false]
        {
            let fixture = makeSensorDng(littleEndian, colorMatrixOnly: colorOnly)
            let bytes   = fixture.toSlice()
            var reader  = Raw.Reader{bytes: bytes, littleEndian: littleEndian}
            let layout  = expect Raw.inspectDngSensorPreview(ref reader, 8, 8, 6)
            Swag.require(layout.width == 2 and
                         layout.height == 2 and
                         layout.orientation == 6 and
                         layout.data.length == 32)
            let image = expect Raw.decodeDngSensorPreview(bytes, ref layout, {})
            const BottomUpColors: [12] u8 = [0, 0, 255, 255, 255, 255, 255, 0, 0, 0, 255, 0]
            Swag.require(image.pixelFormat == .RGB8 and image.pixels.count == BottomUpColors.count)
            Swag.require(Memory.compare(image.pixels.storage(), BottomUpColors.buffer, BottomUpColors.count) == 0)
        }
    }
}

#test
{
    // Independent lossless JPEG strips with a partial last strip.
    const FirstStrip: [66] u8 = [
        0xFF, 0xD8, 0xFF, 0xC3, 0x00, 0x0B, 0x08, 0x00, 0x03, 0x00, 0x04, 0x01,
        0x01, 0x11, 0x00, 0xFF, 0xC4, 0x00, 0x18, 0x00, 0x00, 0x03, 0x01, 0x01,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x04, 0x06, 0x07, 0x00, 0x03, 0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00,
        0x04, 0x00, 0x00, 0xDD, 0x17, 0xDB, 0xCC, 0x9F, 0xD4, 0x95, 0x52, 0x28,
        0xE1, 0xB2, 0xFF, 0x00, 0xFF, 0xD9]
    const LastStrip: [55] u8 = [
        0xFF, 0xD8, 0xFF, 0xC3, 0x00, 0x0B, 0x08, 0x00, 0x01, 0x00, 0x04, 0x01,
        0x01, 0x11, 0x00, 0xFF, 0xC4, 0x00, 0x16, 0x00, 0x01, 0x01, 0x01, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x06, 0x05, 0x07, 0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x04, 0x00,
        0x00, 0x15, 0xA1, 0x16, 0xAD, 0xFF, 0xD9]

    // Place the streams in reverse file order. The table still defines top-to-bottom rows.
    const StripOffsets = 336_u32
    const StripLengths = 344_u32
    var fixture = makeSensorDng(true, LastStrip)
    fixture.add(FirstStrip)
    let bytes = fixture.toSlice()
    writeSensorField(bytes, 6, [273, 4, 2, StripOffsets], true)
    writeSensorField(bytes, 9, [278, 4, 1, 3], true)
    writeSensorField(bytes, 10, [279, 4, 2, StripLengths], true)
    writeSensorValue(bytes, StripOffsets, 4, SensorData + LastStrip.count, true)
    writeSensorValue(bytes, StripOffsets + 4, 4, SensorData, true)
    writeSensorValue(bytes, StripLengths, 4, FirstStrip.count, true)
    writeSensorValue(bytes, StripLengths + 4, 4, LastStrip.count, true)

    var reader = Raw.Reader{bytes: bytes, littleEndian: true}
    let layout = expect Raw.inspectDngSensorPreview(ref reader, 8, 8, 6)
    let words  = expect Raw.decodeDngLosslessBlocks(bytes, ref layout, ExpectedSensor.count)
    Swag.require(layout.blocks.encodedBytes == FirstStrip.count + LastStrip.count)
    Swag.require(Memory.compare(words.storage(), ExpectedSensor.buffer, #sizeof(ExpectedSensor)) == 0)

    let singleStrip = tinyLosslessJpeg(4)
    let single      = makeSensorDng(true, singleStrip.toSlice())
    let fileName    = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-dng-strips-%.dng", Guid128.random()))
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, single.toSlice())
    let expected = expect Raw.loadPreview(fileName)
    expect File.writeAllBytes(fileName, bytes)
    let actual = expect Raw.loadPreview(fileName)
    Swag.require(actual.image.width == expected.image.width and actual.image.height == expected.image.height)
    Swag.require(Memory.compare(actual.image.pixels.storage(), expected.image.pixels.storage(), expected.image.byteCount) == 0)
}

#test
{
    // Four 4×4 JPEG tiles cover a 6×6 sensor and have padding on the right and bottom.
    const TileOffsets = 336_u32
    const TileLengths = 352_u32
    let encoded = tinyLosslessJpeg(1)
    var fixture = makeSensorDng(true, encoded.toSlice())
    let bytes   = fixture.toSlice()
    writeSensorValue(bytes, 8, 2, 17, true)
    writeSensorField(bytes, 1, [256, 4, 1, 6], true)
    writeSensorField(bytes, 2, [257, 4, 1, 6], true)
    writeSensorField(bytes, 6, [322, 4, 1, 4], true)
    writeSensorField(bytes, 9, [323, 4, 1, 4], true)
    writeSensorField(bytes, 10, [324, 4, 4, TileOffsets], true)
    writeSensorField(bytes, 16, [325, 4, 4, TileLengths], true)
    for index in 4
    {
        writeSensorValue(bytes, TileOffsets + 4 * index, 4, SensorData, true)
        writeSensorValue(bytes, TileLengths + 4 * index, 4, cast(u32, encoded.count), true)
    }

    var reader = Raw.Reader{bytes: bytes, littleEndian: true}
    let layout = expect Raw.inspectDngSensorPreview(ref reader, 8, 8, 6)
    let mosaic = expect Raw.decodeDngLosslessBlocks(bytes, ref layout, 36)
    for y in 6
    {
        for x in 6
        {
            Swag.require(mosaic[y * 6 + x] == ExpectedSensor[(y % 4) * 4 + x % 4])
        }
    }

    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-dng-tiles-%.dng", Guid128.random()))
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes)
    let preview = expect Raw.loadPreview(fileName)
    Swag.require(preview.image.width == 3 and preview.image.height == 3)

    // At full sensor width the first tile can write directly, while the last needs bottom clipping.
    writeSensorField(bytes, 1, [256, 4, 1, 4], true)
    writeSensorField(bytes, 10, [324, 4, 2, TileOffsets], true)
    writeSensorField(bytes, 16, [325, 4, 2, TileLengths], true)
    let fullWidth = expect Raw.inspectDngSensorPreview(ref reader, 8, 8, 6)
    let words     = expect Raw.decodeDngLosslessBlocks(bytes, ref fullWidth, 24)
    for y in 6
    {
        let expected = ExpectedSensor.buffer + (y % 4) * 4
        Swag.require(Memory.compare(words.storage() + y * 4, expected, 4 * #sizeof(u16)) == 0)
    }
}

#test
{
    // Both axes cross 3×3 tile boundaries. The trailing tiles include padded rows and columns.
    const TileOffsets = 336_u32
    const TileLengths = 352_u32
    for littleEndian in [true, false]
    {
        for bits in [8_u32, 12, 16]
        {
            var reference      = makeSensorDng(littleEndian, sampleBits: bits)
            var tiled          = makeSensorDng(littleEndian, sampleBits: bits)
            let rowBytes       = (3 * bits + 7) / 8
            let sourceRowBytes = (4 * bits + 7) / 8
            let tileBytes      = 3 * rowBytes
            tiled.resize(SensorData + 4 * tileBytes)
            let bytes = tiled.toSlice()
            let referenceBytes = reference.toSlice()
            Memory.clear(tiled.storage() + SensorData, 4 * tileBytes)
            Memory.clear(reference.storage() + SensorData, 4 * sourceRowBytes)
            writeSensorValue(bytes, 8, 2, 17, littleEndian)
            writeSensorField(bytes, 6, [322, 4, 1, 3], littleEndian)
            writeSensorField(bytes, 9, [323, 4, 1, 3], littleEndian)
            writeSensorField(bytes, 10, [324, 4, 4, TileOffsets], littleEndian)
            writeSensorField(bytes, 16, [325, 4, 4, TileLengths], littleEndian)
            for index in 4
            {
                writeSensorValue(bytes, TileOffsets + 4 * index, 4, SensorData + (3 - index) * tileBytes, littleEndian)
                writeSensorValue(bytes, TileLengths + 4 * index, 4, tileBytes, littleEndian)
            }

            for value, index in ExpectedSensor
            {
                let y           = index / 4
                let x           = index % 4
                let tile        = y / 3 * 2 + x / 3
                let start       = SensorData + (3 - tile) * tileBytes + y % 3 * rowBytes
                let col         = x % 3
                let sourceStart = SensorData + y * sourceRowBytes
                let sample      = cast(u32, value) << (bits - 8)
                if bits == 16
                {
                    writeSensorValue(referenceBytes, sourceStart + 2 * x, 2, sample, littleEndian)
                    writeSensorValue(bytes, start + 2 * col, 2, sample, littleEndian)
                }
                else
                {
                    for bit in bits where (sample >> (bits - 1 - bit)) & 1
                    {
                        let at       = col * bits + bit
                        let sourceAt = x * bits + bit
                        bytes[start + at / 8] |= cast(u8, 0x80_u32 >> (at % 8))
                        referenceBytes[sourceStart + sourceAt / 8] |= cast(u8, 0x80_u32 >> (sourceAt % 8))
                    }
                }
            }

            var sourceReader = Raw.Reader{bytes: reference.toSlice(), littleEndian: littleEndian}
            var tiledReader  = Raw.Reader{bytes: bytes, littleEndian: littleEndian}
            var source       = expect Raw.inspectDngSensorPreview(ref sourceReader, 8, 8, 6)
            var layout       = expect Raw.inspectDngSensorPreview(ref tiledReader, 8, 8, 6)
            Swag.require(layout.blocks.encodedBytes == 4 * tileBytes)
            for side in [0_u32, 1]
            {
                let expected = expect Raw.decodeDngSensorPreview(reference.toSlice(), ref source, {}, rasterSide: side)
                let actual   = expect Raw.decodeDngSensorPreview(bytes, ref layout, {}, rasterSide: side)
                Swag.require(actual.width == expected.width and actual.height == expected.height)
                Swag.require(Memory.compare(actual.pixels.storage(), expected.pixels.storage(), expected.byteCount) == 0)
            }

            if bits == 16 and littleEndian
            {
                var operation: Raw.DngStage3Operation
                operation.id = 1
                operation.warp.centerX = 0.5
                operation.warp.centerY = 0.5
                for plane in 3
                {
                    operation.warp.coefficients[plane][0] = 0.5
                }

                source.operations.add(operation)
                layout.operations.add(operation)
                let expected = expect Raw.decodeDngSensorPreview(reference.toSlice(), ref source, {})
                let actual   = expect Raw.decodeDngSensorPreview(bytes, ref layout, {})
                Swag.require(Memory.compare(actual.pixels.storage(), expected.pixels.storage(), expected.byteCount) == 0)
            }
        }
    }
}

#test
{
    // Two contiguous uncompressed strips, with one row in the final strip.
    const StripOffsets = 336_u32
    const StripLengths = 344_u32
    for littleEndian in [true, false]
    {
        var fixture = makeSensorDng(littleEndian)
        let bytes   = fixture.toSlice()
        var reader  = Raw.Reader{bytes: bytes, littleEndian: littleEndian}
        let single  = expect Raw.inspectDngSensorPreview(ref reader, 8, 8, 6)
        writeSensorField(bytes, 6, [273, 4, 2, StripOffsets], littleEndian)
        writeSensorField(bytes, 9, [278, 4, 1, 3], littleEndian)
        writeSensorField(bytes, 10, [279, 4, 2, StripLengths], littleEndian)
        writeSensorValue(bytes, StripOffsets, 4, SensorData, littleEndian)
        writeSensorValue(bytes, StripOffsets + 4, 4, SensorData + 24, littleEndian)
        writeSensorValue(bytes, StripLengths, 4, 24, littleEndian)
        writeSensorValue(bytes, StripLengths + 4, 4, 8, littleEndian)

        let strips = expect Raw.inspectDngSensorPreview(ref reader, 8, 8, 6)
        Swag.require(strips.data.offset == single.data.offset and strips.data.length == single.data.length)
        let expected = expect Raw.decodeDngSensorPreview(bytes, ref single, {})
        let actual   = expect Raw.decodeDngSensorPreview(bytes, ref strips, {})
        Swag.require(actual.byteCount == expected.byteCount)
        Swag.require(Memory.compare(actual.pixels.storage(), expected.pixels.storage(), expected.byteCount) == 0)

        writeSensorValue(bytes, StripOffsets + 4, 4, SensorData + 25, littleEndian)
        var rejected = false
        discard catch Raw.inspectDngSensorPreview(ref reader, 8, 8, 6) as e
        {
            Swag.require(e is InvalidFormatError)
            rejected = true
        }

        Swag.require(rejected)
    }
}

#test
{
    // Reject oversized strip tables before reading their lists.
    var fixture = makeSensorDng(true)
    let bytes   = fixture.toSlice()
    writeSensorField(bytes, 2, [257, 4, 1, 16_386], true)
    writeSensorField(bytes, 9, [278, 4, 1, 1], true)
    var reader   = Raw.Reader{bytes: bytes, littleEndian: true}
    var rejected = false
    discard catch Raw.inspectDngSensorPreview(ref reader, 8, 8, 6) as e
    {
        Swag.require(e is UnsupportedFormatError)
        rejected = true
    }

    Swag.require(rejected)
}

#test
{
    // Diagonal minus-seven over minus-seven is an exact one in a signed rational.
    const Calibration = 256_u32
    var fixture = makeSensorDng(true, colorMatrixOnly: true)
    let bytes   = fixture.toSlice()
    writeSensorValue(bytes, 8, 2, 17, true)
    writeSensorField(bytes, 16, [50723, 10, 9, Calibration], true)
    let denominator = cast #bit(u32, -7_s32)
    for index in 9
    {
        let at = Calibration + index * 8
        writeSensorValue(bytes, at, 4, index % 4 ? 0_u32 : denominator, true)
        writeSensorValue(bytes, at + 4, 4, denominator, true)
    }

    var reader = Raw.Reader{bytes: bytes, littleEndian: true}
    discard expect Raw.inspectDngSensorPreview(ref reader, 8, 8, 6)

    // This fraction rounds to 1.0 at f32 precision but is not an identity coefficient.
    writeSensorValue(bytes, Calibration, 4, 2_147_483_646, true)
    writeSensorValue(bytes, Calibration + 4, 4, 2_147_483_647, true)
    var rejected = false
    discard catch Raw.inspectDngSensorPreview(ref reader, 8, 8, 6) as e
    {
        Swag.require(e is UnsupportedFormatError)
        rejected = true
    }

    Swag.require(rejected)
}

#test
{
    // TIFF byte order never reverses the order of packed DNG samples within each row.
    for bits in 9_u32 to 15_u32
    {
        for littleEndian in [true, false]
        {
            let fixture = makeSensorDng(littleEndian, sampleBits: bits)
            let bytes   = fixture.toSlice()
            var reader  = Raw.Reader{bytes: bytes, littleEndian: littleEndian}
            let layout  = expect Raw.inspectDngSensorPreview(ref reader, 8, 8, 6)
            let image   = expect Raw.decodeDngSensorPreview(bytes, ref layout, {})
            const BottomUpColors: [12] u8 = [0, 0, 255, 255, 255, 255, 255, 0, 0, 0, 255, 0]
            Swag.require(layout.data.length == ((4 * bits + 7) / 8) * 4)
            Swag.require(image.pixelFormat == .RGB8 and image.pixels.count == BottomUpColors.count)
            Swag.require(Memory.compare(image.pixels.storage(), BottomUpColors.buffer, BottomUpColors.count) == 0)
        }
    }
}

#test
{
    // Four 36-bit rows need 20 bytes due to the byte-aligned start of each row.
    var fixture = makeSensorDng(true, sampleBits: 9)
    writeSensorValue(fixture.toSlice(), 8 + 2 + 10 * 12 + 8, 4, 18, true)
    var reader   = Raw.Reader{bytes: fixture.toSlice(), littleEndian: true}
    var rejected = false
    discard catch Raw.inspectDngSensorPreview(ref reader, 8, 8, 6) as e
    {
        Swag.require(e is InvalidFormatError)
        rejected = true
    }

    Swag.require(rejected)
}

#test
{
    let fixture = makeSensorDng(true)
    var reader  = Raw.Reader{bytes: fixture.toSlice(), littleEndian: true}
    var layout  = expect Raw.inspectDngSensorPreview(ref reader, 8, 8, 6)
    layout.rawWidth  = 24
    layout.rawHeight = 18
    layout.cropX     = 2
    layout.cropY     = 2
    layout.width     = 11
    layout.height    = 8
    var mosaic: [24 * 18 * 2] u8
    layout.data = {0, mosaic.count}
    for index in mosaic.count / 2
    {
        writeSensorValue(mosaic, index * 2, 2, cast(u32, index * 149 + 100), true)
    }

    let full    = expect Raw.decodeDngSensorPreview(mosaic, ref layout, {})
    let reduced = expect Raw.decodeDngSensorPreview(mosaic, ref layout, {maxPixels: 6}, rasterSide: 2)
    Swag.require(reduced.width == 3 and reduced.height == 2)

    // The full-size Bayer image is bottom-up. The final row and column use partial cells.
    for y, row in [2_u64, 6_u64]
    {
        for x, column in [2_u64, 7_u64, 10_u64]
        {
            let source = full.pixels.storage() + (7 - y) * cast(u64, full.rowStride) + 3 * x
            let target = reduced.pixels.storage() + (1 - row) * cast(u64, reduced.rowStride) + 3 * column
            Swag.require(Memory.compare(source, target, 3) == 0)
        }
    }

    layout.width = 1
    let narrow = expect Raw.decodeDngSensorPreview(mosaic, ref layout, {}, rasterSide: 2)
    Swag.require(narrow.width == 1 and narrow.height == 2)
    Swag.require(Memory.compare(narrow.pixels.storage(), full.pixels.storage() + full.rowStride, 3) == 0)
}

#test
{
    // A header-only preview does not decode the strip, even if its entropy is truncated.
    let broken: [4] u8 = [0xFF, 0xD8, 0xFF, 0xD9]
    let fixture        = makeSensorDng(true, broken)
    let bytes          = fixture.toSlice()
    var reader         = Raw.Reader{bytes: bytes, littleEndian: true}
    let layout         = expect Raw.inspectDngSensorPreview(ref reader, 8, 8, 6)
    let geometry       = expect Raw.decodeDngSensorPreview(bytes, ref layout, {decodePixels: false})
    Swag.require(geometry.width == 2 and geometry.height == 2 and geometry.pixels.isEmpty())

    var bounded = false
    discard catch Raw.decodeDngSensorPreview(bytes, ref layout, {maxPixels: 1}) as e
    {
        Swag.require(e is UnsupportedFormatError)
        bounded = true
    }

    Swag.require(bounded)
    var rejected = false
    discard catch Raw.decodeDngSensorPreview(bytes, ref layout, {}) as e
    {
        Swag.require(e is InvalidFormatError)
        rejected = true
    }

    Swag.require(rejected)
}

#test
{
    let fixture  = makeSensorDng(true, opcodes: true)
    var reader   = Raw.Reader{bytes: fixture.toSlice(), littleEndian: true}
    var rejected = false
    discard catch Raw.inspectDngSensorPreview(ref reader, 8, 8, 6) as e
    {
        Swag.require(e is UnsupportedFormatError)
        rejected = true
    }

    Swag.require(rejected)
}

#test
{
    let fixture  = makeSensorDng(true)
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-dng-developed-%.dng", Guid128.random()))
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, fixture.toSlice())

    let preview = expect Raw.loadPreview(fileName)
    Swag.require(preview.format == .Developed and preview.orientation == 6 and preview.encodedBytes == 32)
    let geometry = expect Raw.loadPreview(fileName, {decodePixels: false, decodeMetadata: false}, preferredSide: 320)
    Swag.require(geometry.format == .Developed and geometry.image.pixels.isEmpty())
    Swag.require(geometry.image.width == preview.image.width and geometry.image.height == preview.image.height)

    let reducedGeometry = expect Raw.loadPreview(fileName, {decodePixels: false, decodeMetadata: false}, rasterSide: 1)
    Swag.require(reducedGeometry.format == .Developed and
                 reducedGeometry.orientation == 6 and
                 reducedGeometry.image.pixels.isEmpty())
    Swag.require(reducedGeometry.image.width == 1 and reducedGeometry.image.height == 1)
    let reduced = expect Raw.loadPreview(fileName, {maxPixels: 1}, rasterSide: 1)
    Swag.require(reduced.orientation == 6 and reduced.encodedBytes == preview.encodedBytes)
    Swag.require(reduced.image.width == 1 and reduced.image.height == 1 and reduced.image.pixels.count == 3)
    Swag.require(Memory.compare(reduced.image.pixels.storage(), preview.image.pixels.storage() + 3, 3) == 0)
}

#test
{
    var fixture = makeSensorDng(true, colorMatrixOnly: true)
    for index in 9
    {
        writeSensorValue(fixture.toSlice(), SensorMatrix + index * 8, 4, 0, true)
    }

    var reader   = Raw.Reader{bytes: fixture.toSlice(), littleEndian: true}
    var rejected = false
    discard catch Raw.inspectDngSensorPreview(ref reader, 8, 8, 6) as e
    {
        Swag.require(e is InvalidFormatError)
        rejected = true
    }

    Swag.require(rejected)
}

// A linearization table with identity entries keeps the reference on the scalar path.
#test
{
    const RawWidth   = 21_u32
    const RawHeight  = 13_u32
    const Samples    = RawWidth * RawHeight
    const TableBytes = 512_u32

    for littleEndian in [true, false]
    {
        let fixture = makeSensorDng(littleEndian)
        var reader  = Raw.Reader{bytes: fixture.toSlice(), littleEndian: littleEndian}
        var layout  = expect Raw.inspectDngSensorPreview(ref reader, 8, 8, 6)
        layout.width          = 9
        layout.height         = 5
        layout.rawWidth       = RawWidth
        layout.rawHeight      = RawHeight
        layout.cropX          = 1
        layout.cropY          = 1
        layout.inverseRange   = 1.0 / 190.0
        layout.black          = [12.5_f32, 24.0, 5.75, 43.25]
        layout.toSrgb.m[0, 1] = -0.27
        layout.toSrgb.m[1, 2] = 0.19
        layout.toSrgb.m[2, 0] = 0.33
        layout.data           = {0, 2 * Samples}

        var bytes: [2 * Samples + TableBytes] u8
        for index in Samples
        {
            writeSensorValue(bytes, index * 2, 2, (index * 167 + index / RawWidth * 53) & 255, littleEndian)
        }

        for entry in 256_u32
        {
            writeSensorValue(bytes, 2 * Samples + 2 * entry, 2, entry, littleEndian)
        }

        // The odd crop and width leave a scalar tail after two complete SIMD groups.
        for phase in 4_u32
        {
            layout.channels      = [phase, phase ^ 1, phase ^ 2, phase ^ 3]
            layout.linearization = {}
            let actual = expect Raw.decodeDngSensorPreview(bytes, ref layout, {})
            layout.linearization = {2 * Samples, TableBytes}
            let expected = expect Raw.decodeDngSensorPreview(bytes, ref layout, {})
            Swag.require(actual.byteCount == expected.byteCount)
            Swag.require(Memory.compare(actual.pixels.storage(), expected.pixels.storage(), actual.byteCount) == 0)
        }
    }
}

// The two packed precisions match their word raster at aligned and unaligned crop origins.
#test
{
    const RawWidth  = 22_u32
    const RawHeight = 10_u32
    const Samples   = RawWidth * RawHeight
    let fixture = makeSensorDng(true)
    var reader  = Raw.Reader{bytes: fixture.toSlice(), littleEndian: true}
    var layout  = expect Raw.inspectDngSensorPreview(ref reader, 8, 8, 6)
    layout.rawWidth       = RawWidth
    layout.rawHeight      = RawHeight
    layout.height         = RawHeight / 2
    layout.black          = [12.5_f32, 24.0, 5.75, 43.25]
    layout.toSrgb.m[0, 1] = -0.27
    layout.toSrgb.m[1, 2] = 0.19

    for bits in [12_u32, 14]
    {
        let rowBytes = (RawWidth * bits + 7) / 8
        let limit    = (1_u32 << bits) - 1
        var packed, words: [2 * Samples] u8
        for row in RawHeight
        {
            for column in RawWidth
            {
                let index  = row * RawWidth + column
                let sample = ((index * 197 + row * 313) ^ (column * 1403)) & limit
                writeSensorValue(words, index * 2, 2, sample, true)
                for bit in bits
                {
                    let at   = column * bits + bit
                    let mask = ((sample >> (bits - 1 - bit)) & 1) << (7 - (at % 8))
                    packed[row * rowBytes + at / 8] |= cast(u8, mask)
                }
            }
        }

        layout.inverseRange = 1.0 / (cast(f32, limit) - 43.25)
        layout.bits         = bits
        layout.data         = {0, RawHeight * rowBytes}
        var reference = layout
        reference.bits = 16
        reference.data = {0, 2 * Samples}
        for crop in [0_u32, 1, 4]
        {
            layout.cropX    = crop
            reference.cropX = crop

            // Cover the last packed group with and without a scalar tail.
            for width in [8_u32, 9]
            {
                layout.width    = width
                reference.width = width

                // Half-rate previews at side four use complete pairs and one trailing partial cell.
                for side in [0_u32, 4]
                {
                    let actual   = expect Raw.decodeDngSensorPreview(packed, ref layout, {}, rasterSide: side)
                    let expected = expect Raw.decodeDngSensorPreview(words, ref reference, {}, rasterSide: side)
                    Swag.require(actual.byteCount == expected.byteCount)
                    Swag.require(Memory.compare(actual.pixels.storage(), expected.pixels.storage(), actual.byteCount) == 0)
                }
            }
        }
    }
}

#test
{
    // Interpolate two hue maps before applying a natural cubic tone curve.
    const Dimensions = 80_u32
    const FirstMap   = 92_u32
    const SecondMap  = 116_u32
    const Curve      = 140_u32
    for littleEndian in [true, false]
    {
        var bytes: [164] u8
        writeSensorValue(bytes, 8, 2, 4, littleEndian)
        writeSensorField(bytes, 0, [50937, 4, 3, Dimensions], littleEndian)
        writeSensorField(bytes, 1, [50938, 11, 6, FirstMap], littleEndian)
        writeSensorField(bytes, 2, [50939, 11, 6, SecondMap], littleEndian)
        writeSensorField(bytes, 3, [50940, 11, 6, Curve], littleEndian)
        for value, index in [1_u32, 2, 1]
        {
            writeSensorValue(bytes, Dimensions + 4 * index, 4, value, littleEndian)
        }

        for value, index in [0.0_f32, 1, 1, 60, 1, 1]
        {
            writeSensorValue(bytes, FirstMap + 4 * index, 4, cast #bit (u32, value), littleEndian)
        }

        for value, index in [0.0_f32, 1, 1, -60, 1, 1]
        {
            writeSensorValue(bytes, SecondMap + 4 * index, 4, cast #bit (u32, value), littleEndian)
        }

        for value, index in [0.0_f32, 0, 0.5, 0.25, 1, 1]
        {
            writeSensorValue(bytes, Curve + 4 * index, 4, cast #bit (u32, value), littleEndian)
        }

        var reader   = Raw.Reader{bytes: bytes, littleEndian: littleEndian}
        let fields   = expect Raw.DngSensorIfd.open(ref reader, 8)
        let identity = Math.Matrix3x3.createIdentity()
        var profile: Raw.DngColorProfile
        expect Raw.prepareDngColorProfile(ref fields, ref profile, identity, identity, {1, 1, 1}, 0.25, 1, true)
        profile.toWorking = identity
        profile.toSrgb    = identity
        let pixel = profile.render({0.5, 0, 0})
        Swag.require(Math.isEqualEpsilon(pixel.x, 0.25, 0.000002))
        Swag.require(Math.isEqualEpsilon(pixel.y, 0.125, 0.000002))
        Swag.require(Math.isEqualEpsilon(pixel.z, 0, 0.000002))

        // The middle knot now repeats the first knot's x position.
        writeSensorValue(bytes, Curve + 8, 4, 0, littleEndian)
        var error: Swag.Error
        catch Raw.prepareDngColorProfile(ref fields, ref profile, identity, identity, {1, 1, 1}, 0.25, 1, true) into error
        Swag.require(error.value() is InvalidFormatError)
    }
}
