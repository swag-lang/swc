#global #[Swag.Proven(.BoundCheck)]
//! Format: Epson ERF sensor mosaics.
//! Supported: CFA SubIFDs with twelve-bit samples in sixteen-byte groups.
//! Role: Unpacks the native sample values and preserves their spatial layout.

#global namespace Raw

using Swag, Core, Core.Errors

// Owns the samples of an Epson ERF Bayer mosaic.
public struct EpsonSensor
{
    public
    {
        width, height: s32             // Stored sample dimensions, including any border samples.
        bits:          u32             // Number of bits per stored sample.
        orientation:   u32             // EXIF orientation. The samples retain their stored orientation.
        cfa:           [4] u8          // Top-left, top-right, bottom-left and bottom-right: 0 red, 1 green, 2 blue.
        samples:       Array!{u16}     // Native-endian unsigned values in row order, starting at the top.
    }
}

// Loads a twelve-bit sensor mosaic from an Epson ERF file.
//
// The returned value owns the stored sensor samples. The geometry includes optical
// border samples. With `decodePixels: false`, the result describes the same mosaic
// without allocating samples. File and image limits in [[Pixel.DecodeOptions]] apply.
//
// Fails with a file access error, `InvalidFormatError` for malformed data, or
// `UnsupportedFormatError` for unsupported storage or limits.
public func loadEpsonSensor(fileName: string, options: DecodeOptions = {})->EpsonSensor fail
{
    const Format: ImageFormat = {"Epson sensor", ".erf"}
    if not Format.matches(fileName)
    {
        fail UnsupportedFormatError{"no matching Epson sensor decoder"}
    }

    var file = try File.MappedFile.open(fileName)
    let size = try file.size()
    try checkInputSize(size, options)
    let region = try file.map(0, size)
    return try decodeEpsonSensor(region.bytes(), options)
}

private struct EpsonSensorCancelledError
{
    using base: Swag.BaseError
}

private func readEpsonCfaPattern(fields: *const DngSensorIfd)->[4] u8 fail
{
    let repeat  = try fields.field(33421)
    let pattern = try fields.field(33422)
    if repeat.kind != 3 or
       repeat.count != 2 or
       pattern.kind != 1 or
       pattern.count != 4 or
       try repeat.readInteger(0) != 2 or
       try repeat.readInteger(1) != 2
    {
        fail UnsupportedFormatError{"Epson sensor needs a 2×2 Bayer mosaic"}
    }

    var cfa: [4] u8
    for index in 4_u32
    {
        cfa[index] = cast(u8, try pattern.readInteger(index))
    }

    if cfa != [0_u8, 1, 1, 2] and
       cfa != [1_u8, 0, 2, 1] and
       cfa != [1_u8, 2, 0, 1] and
       cfa != [2_u8, 1, 1, 0]
    {
        fail UnsupportedFormatError{"Epson sensor has no RGB Bayer channel pattern"}
    }

    return cfa
}

private func findEpsonCfa(reader: *Reader, root: *const Directory)->u32 fail
{
    let offsets = try reader.values(root.subDirectories)
    if offsets.count > 1024
    {
        fail UnsupportedFormatError{"Epson sensor SubIFDs exceed the reader limit"}
    }

    var selected: u32
    for index in offsets.count
    {
        let address = reader.valueAt(offsets, index)
        if not address or address == selected
        {
            continue
        }

        let info = try reader.readDirectory(address)
        if try reader.scalar(info.photometric) == 32803 and not try reader.scalar(info.subfileType)
        {
            if selected
            {
                fail UnsupportedFormatError{"Epson file has multiple full-resolution mosaics"}
            }

            selected = address
        }
    }

    if not selected
    {
        fail UnsupportedFormatError{"Epson file has no sensor mosaic"}
    }

    return selected
}

#[Swag.Inline]
private func unpackEpsonPair(packed: u32)->u32
{
    return (packed >> 12) | ((packed & 0xFFF) << 16)
}

private func unpackEpsonStrip(target: [*] u16, source: [*] const u8, width, rowCount: u32) fail
{
    using Math.Simd
    const FirstPairs = cast(U8x16, [2_u8, 1, 0, 128, 5, 4, 3, 128, 8, 7, 6, 128, 11, 10, 9, 128])
    let groups = width / 10
    for y in rowCount
    {
        if Swag.isCancelled()
        {
            fail EpsonSensorCancelledError{"Epson sensor decoding was cancelled"}
        }

        let rowInput  = source + cast(u64, y) * groups * 16
        let rowOutput = target + cast(u64, y) * width
        for group in groups
        {
            let input  = rowInput + cast(u64, group) * 16
            let output = rowOutput + cast(u64, group) * 10
            let packed = cast #bit(U32x4, shuffle(load(input), FirstPairs))
            let pairs  = (packed >> 12) | ((packed & splat(0xFFF_u32)) << 16)
            store(output, cast #bit(U16x8, pairs))

            // The sixteenth byte is padding after the last two samples.
            let tail = Math.bigEndianToNative(cast([*] const u32, input + 12)[0]) >> 8
            cast([*] u32, output + 8)[0] = unpackEpsonPair(tail)
        }
    }
}

internal func decodeEpsonSensor(bytes: [..] const u8, options: DecodeOptions)->EpsonSensor fail
{
    try checkInputSize(bytes.count, options)
    var reader = Reader{bytes: bytes}
    let root   = try reader.readExifRoot()
    if not try reader.isRaw(root) or not reader.epson
    {
        fail UnsupportedFormatError{"Epson sensor decoder needs an ERF container"}
    }

    let address = try findEpsonCfa(ref reader, ref root)
    let fields  = try DngSensorIfd.open(ref reader, address)
    if try fields.integer(259) != 32769 or
       try fields.integer(258) != 12 or
       try fields.integer(277, 1) != 1 or
       try fields.integer(284, 1) != 1 or
       try fields.integer(317, 1) != 1 or
       try fields.integer(339, 1) != 1
    {
        fail UnsupportedFormatError{"Epson sensor needs packed twelve-bit strips"}
    }

    let width  = try fields.integer(256)
    let height = try fields.integer(257)
    if not width or not height or width > Swag.S32.Max / 2 or height > Swag.S32.Max
    {
        fail InvalidFormatError{"Epson sensor dimensions are out of range"}
    }

    if width % 10
    {
        fail UnsupportedFormatError{"Epson sensor row needs complete ten-sample groups"}
    }

    try options.checkImage(cast(s32, width), cast(s32, height), .Gray16)
    let rows = try fields.integer(278, height)
    if not rows
    {
        fail InvalidFormatError{"Epson sensor rows per strip must be positive"}
    }

    let offsets = try fields.field(273)
    let lengths = try fields.field(279)
    let count   = (height - 1) / rows + 1
    if offsets.count != count or lengths.count != count
    {
        fail InvalidFormatError{"Epson sensor strips do not match the row geometry"}
    }

    if count > 65_536
    {
        fail UnsupportedFormatError{"Epson sensor strip count exceeds the reader limit"}
    }

    let orientation = try fields.integer(274)
    let inherited   = try reader.orientationOf(root)
    var result      = EpsonSensor{width: cast(s32, width), height: cast(s32, height), bits: 12,
                                  orientation: orientation and orientation <= 8 ? orientation : (inherited ? inherited : 1),
                                  cfa: try readEpsonCfaPattern(ref fields)}
    let rowBytes = cast(u64, width / 10) * 16
    for index in count
    {
        let first = try offsets.readInteger(index)
        let size  = try lengths.readInteger(index)
        let lines = Math.min(rows, height - index * rows)
        if first < reader.headerBytes or size != rowBytes * lines
        {
            fail InvalidFormatError{"Epson sensor strip does not cover its declared rows"}
        }

        discard try reader.checkedRange(first, size)
    }

    if options.decodePixels
    {
        let area = cast(u64, width) * height
        result.samples.reserve(area)
        result.samples.count = area
        var target = result.samples.storage()
        for index in count
        {
            let first = try offsets.readInteger(index)
            let lines = Math.min(rows, height - index * rows)
            try unpackEpsonStrip(target, reader.bytes.buffer + first, width, lines)
            target += cast(u64, lines) * width
        }
    }

    return #move result
}
