#global #[Swag.StrictSafety]

//! Format: Canon CR2 TIFF containers with lossless JPEG Bayer samples.
//! Role: Exposes the stored sensor mosaic and its orientation.

#global namespace Raw

using Core, Core.Errors

// Owns unscaled Canon photosites, including the sensor borders.
public struct CanonSensor
{
    public
    {
        width, height: s32             // Stored sensor dimensions.
        bits:          u32             // Nominal precision from the lossless JPEG frame.
        orientation:   u32             // EXIF orientation. Samples retain their stored orientation.
        cfa:           [4] u8          // Top-left, top-right, bottom-left and bottom-right: 0 red, 1 green, 2 blue.
        samples:       Array!{u16}     // Native-endian unsigned values, top row first.
    }
}

// Loads a supported Bayer sensor from a Canon CR2 file.
// A request with `decodePixels: false` validates the frame header without allocating samples.
public func loadCanonSensor(fileName: string, options: DecodeOptions = {})->CanonSensor fail
{
    const Format: ImageFormat = {"Canon sensor", ".cr2"}
    if not Format.matches(fileName)
    {
        fail UnsupportedFormatError{"no matching Canon CR2 sensor decoder"}
    }

    var file = try File.MappedFile.open(fileName)
    let size = try file.size()
    try checkInputSize(size, options)
    let region = try file.map(0, size)
    return try decodeCanonSensor(region.bytes(), options)
}

internal struct CanonSensorLayout
{
    data:        ByteRange
    slices:      CanonSliceLayout
    orientation: u32
    cfa:         [4] u8
}

internal func readCanonCr2Note(reader: *Reader, root: *const Directory)->Reader fail
    where result from reader
{
    let exif = try reader.scalar(root.exifDirectory)
    if not exif
    {
        fail UnsupportedFormatError{"Canon CR2 needs an EXIF maker note for sensor geometry"}
    }

    let directory = try reader.readDirectory(exif)
    let entry     = directory.makerNote
    if not entry or reader.read16(entry + 2) != 7
    {
        fail UnsupportedFormatError{"Canon CR2 needs an EXIF maker note for sensor geometry"}
    }

    // Canon maker-note offsets in CR2 are relative to the TIFF header.
    let field = try reader.entryData(entry, 1)
    if field.count < 6
    {
        fail InvalidFormatError{"Canon CR2 maker note directory is truncated"}
    }

    return {bytes: reader.bytes[0 until field.offset + field.count], littleEndian: reader.littleEndian,
            headerBytes: cast(u32, field.offset)}
}

internal func inspectCanonSensor(reader: *Reader, root: *const Directory)->CanonSensorLayout fail
{
    let fields = try DngSensorIfd.open(reader, reader.read32(12))
    if try fields.integer(259) != 6 or try fields.integer(254) or try fields.integer(284, 1) != 1
    {
        fail UnsupportedFormatError{"Canon CR2 needs a single interleaved lossless JPEG sensor strip"}
    }

    let offset = try fields.integer(273)
    let length = try fields.integer(279)
    if offset < reader.headerBytes or not length
    {
        fail InvalidFormatError{"Canon CR2 sensor strip has an invalid offset or length"}
    }

    discard try reader.checkedRange(offset, length)

    let note       = try readCanonCr2Note(reader, root)
    let noteFields = try DngSensorIfd.open(ref note, note.headerBytes)
    let geometry   = try noteFields.field(0x00E0)
    if geometry.kind != 3 or geometry.count < 3
    {
        fail InvalidFormatError{"Canon CR2 is missing the stored sensor dimensions"}
    }

    let width  = try geometry.readInteger(1)
    let height = try geometry.readInteger(2)
    if width < 2 or
       height < 2 or
       try fields.integer(256, width) != width or
       try fields.integer(257, height) != height
    {
        fail InvalidFormatError{"Canon CR2 has inconsistent stored sensor dimensions"}
    }

    if width == 3984
    {
        fail UnsupportedFormatError{"Canon CR2 with shifted sensor columns is unsupported"}
    }

    var slices     = CanonSliceLayout{width, height, lastWidth: width}
    let sliceField = try fields.field(0xC640)
    if sliceField.kind
    {
        if sliceField.kind != 3 or sliceField.count != 3
        {
            fail InvalidFormatError{"Canon CR2 slice table needs three unsigned shorts"}
        }

        slices.fullCount = try sliceField.readInteger(0)
        if slices.fullCount
        {
            slices.fullWidth = try sliceField.readInteger(1)
            slices.lastWidth = try sliceField.readInteger(2)
        }
    }

    var cfa: [4] u8
    switch try fields.integer(0xC5E0)
    {
    case 1:  cfa = [0_u8, 1, 1, 2]
    case 2:  cfa = [2_u8, 1, 1, 0]
    case 3:  cfa = [1_u8, 2, 0, 1]
    case 4:  cfa = [1_u8, 0, 2, 1]
    default: fail UnsupportedFormatError{"Canon CR2 has no supported Bayer phase order"}
    }

    let orientation = try reader.orientationOf(deref root)
    return {data: {offset, length}, slices, orientation: orientation ? orientation : 1, cfa}
}

internal func readCanonSensorRoot(reader: *Reader)->Directory fail
{
    let bytes = reader.bytes
    if bytes.count < 16 or bytes[8] != 'C' or bytes[9] != 'R' or bytes[10] != 2 or bytes[11] != 0
    {
        fail UnsupportedFormatError{"Canon CR2 needs a version 2.0 TIFF header"}
    }

    reader.headerBytes = 16
    return try reader.readExifRoot()
}

internal func decodeCanonSensor(bytes: [..] const u8, options: DecodeOptions)->CanonSensor fail
{
    try checkInputSize(bytes.count, options)
    var reader = Reader{bytes: bytes}
    let root   = try readCanonSensorRoot(ref reader)
    let layout = try inspectCanonSensor(ref reader, ref root)
    let width  = cast(s32, layout.slices.width)
    let height = cast(s32, layout.slices.height)
    try options.checkImage(width, height, .Gray16)

    let image  = bytes[layout.data.offset until layout.data.offset + layout.data.length]
    var result = CanonSensor{width, height, orientation: layout.orientation, cfa: layout.cfa}
    result.bits = try inspectCanonLossless(image, ref layout.slices)
    if options.decodePixels
    {
        let count = cast(u64, layout.slices.width) * layout.slices.height
        result.samples.reserve(count)
        #[Swag.Trusted("'decodeCanonLossless' writes every sample, or it fails and the result is dropped")]
        {
            result.samples.resizeUninitialized(count)
        }

        discard try decodeCanonLossless(image, ref layout.slices, result.samples.toSlice().buffer)
    }

    return #move result
}
