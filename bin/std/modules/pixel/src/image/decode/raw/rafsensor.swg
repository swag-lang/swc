//! Format: Fujifilm XF10 RAF uncompressed 14-bit Bayer data.
//! Role: Develops a half-resolution calibrated preview directly from the packed strip.

#global namespace Raw

using Swag, Core, Core.Errors

// Fujifilm XF10 calibration is documented by RawSpeed's cameras.xml profile.
private const RafXf10D65 = Math.Matrix3x3{m: [[1.1673, -0.3988, -0.0771],
                                              [-0.4760, 1.2058, 0.1417],
                                              [-0.1041, 0.2166, 0.5569]]}
private const RafXf10White = 16_383_u32

internal func hasRafSensorProfile(bytes: [..] const u8)->bool
{
    const Model = "XF10\0"
    return bytes.count >= 108 and Memory.compare(bytes.buffer + 28, Model.buffer, Model.count) == 0
}

private func readRafSensorSection(bytes: [..] const u8, header: u32)->ByteRange fail
{
    let offset = cast(u64, Tiff.rd32(bytes.buffer + header, false))
    let length = cast(u64, Tiff.rd32(bytes.buffer + header + 4, false))
    if offset < 108 or offset > bytes.count or length > bytes.count - offset
    {
        fail InvalidFormatError{"Fujifilm RAF sensor section exceeds the file"}
    }

    return {offset, length}
}

private func readRafCrop(bytes: [..] const u8, layout: *DngSensorPreview) fail
{
    if bytes.count < 4
    {
        fail InvalidFormatError{"Fujifilm RAF metadata table is truncated"}
    }

    let count = Tiff.rd32(bytes.buffer, false)
    if count > 1024
    {
        fail UnsupportedFormatError{"Fujifilm RAF has too many metadata fields"}
    }

    var offset = 4_u64
    var width, height:      u32
    var origin, full, crop: bool
    for count
    {
        if bytes.count - offset < 4
        {
            fail InvalidFormatError{"Fujifilm RAF metadata entry is truncated"}
        }

        let source = bytes.buffer + offset
        let tag    = Tiff.rd16(source, false)
        let size   = Tiff.rd16(source + 2, false)
        offset += 4
        if size > bytes.count - offset
        {
            fail InvalidFormatError{"Fujifilm RAF metadata value is truncated"}
        }

        if tag == 0x0100 or tag == 0x0110 or tag == 0x0111
        {
            if size != 4
            {
                fail InvalidFormatError{"Fujifilm RAF geometry field needs two words"}
            }

            let y = Tiff.rd16(source + 4, false)
            let x = Tiff.rd16(source + 6, false)
            switch tag
            {
            case 0x0100:
                if full or x != layout.rawWidth or y != layout.rawHeight
                {
                    fail InvalidFormatError{"Fujifilm RAF full size differs from the sensor strip"}
                }

                full = true

            case 0x0110:
                if origin
                {
                    fail InvalidFormatError{"Fujifilm RAF repeats its crop origin"}
                }

                layout.cropX = x
                layout.cropY = y
                origin       = true

            case 0x0111:
                if crop
                {
                    fail InvalidFormatError{"Fujifilm RAF repeats its crop size"}
                }

                width  = x
                height = y
                crop   = true
            }
        }

        offset += size
    }

    if not full or not origin or not crop
    {
        fail UnsupportedFormatError{"Fujifilm RAF sensor needs a complete recorded crop"}
    }

    if width < 2 or
       height < 2 or
       width & 1 or
       height & 1 or
       layout.cropX > layout.rawWidth or
       layout.cropY > layout.rawHeight or
       width > layout.rawWidth - layout.cropX or
       height > layout.rawHeight - layout.cropY
    {
        fail InvalidFormatError{"Fujifilm RAF crop exceeds the recorded Bayer mosaic"}
    }

    layout.width  = width / 2
    layout.height = height / 2
    let phase = (layout.cropX & 1) | ((layout.cropY & 1) << 1)
    layout.channels = [phase, phase ^ 1, phase ^ 2, phase ^ 3]
}

private func readRafRawDirectory(reader: *const Reader, root: *const DngSensorIfd)->u32 fail
{
    for index in root.count
    {
        let entry = root.first + cast(u64, index) * 12
        if reader.read16(entry) == 0xF000
        {
            if reader.read16(entry + 2) != 13 or reader.read32(entry + 4) != 1
            {
                fail InvalidFormatError{"Fujifilm RAF sensor offset needs one TIFF directory"}
            }

            return reader.read32(entry + 8)
        }
    }

    fail UnsupportedFormatError{"Fujifilm RAF has no sensor directory"}
}

private func readRafOrientation(bytes: [..] const u8)->u32
{
    let offset = cast(u64, Tiff.rd32(bytes.buffer + 84, false))
    let length = cast(u64, Tiff.rd32(bytes.buffer + 88, false))
    if offset < 108 or offset > bytes.count or length > bytes.count - offset
    {
        return 0
    }

    let jpeg   = bytes[offset until offset + length]
    let header = catch inspectJpeg(jpeg, keepExifFromIncomplete: true) { return 0 }
    let exif   = header.exif
    if not exif.length
    {
        return 0
    }

    let orientation = catch readTiffOrientation(jpeg[exif.offset until exif.offset + exif.length]) { return 0 }
    return orientation
}

private func readRafCalibration(fields: *const DngSensorIfd, layout: *DngSensorPreview) fail
{
    let blacks  = try fields.field(0xF00A)
    let balance = try fields.field(0xF00E)
    if blacks.kind != 4 or blacks.count != 4 or balance.kind != 4 or balance.count != 3
    {
        fail UnsupportedFormatError{"Fujifilm RAF needs Bayer black levels and camera white balance"}
    }

    let phase = layout.channels[0]
    var highest: u32
    for index in 4_u32
    {
        let black = try blacks.readInteger(index ^ phase)
        if black >= RafXf10White
        {
            fail InvalidFormatError{"Fujifilm RAF black level meets or exceeds the white level"}
        }

        layout.black[index] = cast(f32, black)
        highest = Math.max(highest, black)
    }

    layout.inverseRange = 1.0 / cast(f32, RafXf10White - highest)

    let green = try balance.readInteger(0)
    let red   = try balance.readInteger(1)
    let blue  = try balance.readInteger(2)
    if not green or not red or not blue
    {
        fail InvalidFormatError{"Fujifilm RAF white balance has a zero component"}
    }

    let neutral = Math.Vector3{cast(f32, green) / cast(f32, red), 1.0, cast(f32, green) / cast(f32, blue)}
    if Math.min(neutral.x, neutral.z) < 0.001 or Math.max(neutral.x, neutral.z) > 4.0
    {
        fail InvalidFormatError{"Fujifilm RAF white balance is out of range"}
    }

    let cameraToXyz = try adaptDngColorMatrixToD50(RafXf10D65, neutral)
    layout.toSrgb = cameraXyzToSrgb(cameraToXyz, 1.0)
}

private func inspectRafSensor(bytes: [..] const u8)->DngSensorPreview fail
{
    let metadata = try readRafSensorSection(bytes, 92)
    let tiff     = try readRafSensorSection(bytes, 100)
    var reader   = Reader{bytes: bytes[tiff.offset until tiff.offset + tiff.length]}
    let image    = try reader.readExifRoot()
    let root     = try DngSensorIfd.open(ref reader, reader.read32(4))
    let raw      = try readRafRawDirectory(ref reader, ref root)
    let fields   = try DngSensorIfd.open(ref reader, raw)
    let width    = try fields.integer(0xF001)
    let height   = try fields.integer(0xF002)
    if not reader.littleEndian or
       width != 6016 or
       height != 4014 or
       try fields.integer(0xF003) != 14 or
       try fields.integer(0xF004) != 4 or
       try fields.integer(0xF006) != 1
    {
        fail UnsupportedFormatError{"Fujifilm RAF sensor does not use calibrated XF10 packed storage"}
    }

    let strip = try fields.integer(0xF007)
    let size  = try fields.integer(0xF008)
    if strip < reader.headerBytes or size != cast(u64, width) * height * 7 / 4
    {
        fail InvalidFormatError{"Fujifilm RAF strip does not cover the sensor"}
    }

    discard try reader.checkedRange(strip, size)
    var result = DngSensorPreview{rawWidth: width, rawHeight: height, bits: 14, compression: 1,
                                  data: {tiff.offset + strip, size}, rafPacked: true}
    try readRafCrop(bytes[metadata.offset until metadata.offset + metadata.length], ref result)
    try readRafCalibration(ref fields, ref result)
    result.orientation = readRafOrientation(bytes)
    if not result.orientation
    {
        result.orientation = try reader.orientationOf(image)
    }

    if not result.orientation
    {
        result.orientation = 1
    }

    return #move result
}

internal func developRafPreview(bytes: [..] const u8, options: DecodeOptions, rasterSide: u32, progress: SensorPreviewProgress)->Preview fail
{
    let layout = try inspectRafSensor(bytes)
    return {image: try decodeDngSensorPreview(bytes, ref layout, options, rasterSide, progress),
            orientation: layout.orientation, encodedBytes: layout.data.length, format: .Developed}
}

#[Swag.Inline]
internal func readRafPacked!{Bits: u32}(source: [*] const u8, bit: u64)->u32
{
    const Room = 32 - Bits
    const Mask = (1_u32 << Bits) - 1
    let word  = source + (bit >> 5) * 4
    let shift = cast(u32, bit & 31)
    let first = Tiff.rd32(word, true)
    if shift <= Room
    {
        return (first >> (Room - shift)) & Mask
    }

    let next = Tiff.rd32(word + 4, true)
    return ((first << #wrap (shift - Room)) | (next >> (32 + Room - shift))) & Mask
}

#[Swag.Inline]
internal func readRaf14BayerPairs(source: [*] const u8, offset: u64)->Math.Simd.U32x4
{
    using Math.Simd

    // Four 28-bit Bayer pairs start at either byte zero or byte two of a 32-bit word.
    // The sixteen-byte load starts on a strip word boundary and covers both layouts.
    const First     = cast(U8x16, [0_u8, 1, 2, 3, 5, 6, 7, 0, 9, 10, 11, 4, 14, 15, 8, 9])
    const Second    = cast(U8x16, [6_u8, 7, 0, 1, 11, 4, 5, 6, 15, 8, 9, 10, 12, 13, 14, 15])
    const EvenPairs = cast(U32x4, [0xFFFF_FFFF_u32, 0, 0xFFFF_FFFF, 0])
    let bytes   = load(source + (offset & ~3_u64))
    let windows = cast #bit(U32x4, shuffle(bytes, offset & 2 ? Second : First))
    return select(EvenPairs, windows >> 4, windows & splat(0x0FFF_FFFF_u32))
}
