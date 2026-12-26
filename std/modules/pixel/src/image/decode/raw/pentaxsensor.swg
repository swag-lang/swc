//! Format: Pentax Electronic File TIFF containers with Huffman-coded Bayer data.
//! Role: Exposes the original single-shot sensor mosaic and its orientation.

#global namespace Raw

using Swag, Core, Core.Errors

// Owns unscaled Pentax photosites, including the stored sensor borders.
public struct PentaxSensor
{
    public
    {
        width, height: s32             // Stored sensor dimensions.
        bits:          u32             // Nominal precision from the raw IFD.
        orientation:   u32             // EXIF orientation. Samples retain their stored orientation.
        cfa:           [4] u8          // Top-left, top-right, bottom-left and bottom-right: 0 red, 1 green, 2 blue.
        samples:       Array!{u16}     // Native-endian unsigned values, top row first.
    }
}

// Loads a supported Bayer sensor from a Pentax PEF file.
// A request with `decodePixels: false` returns the sensor dimensions and CFA without allocating samples.
public func loadPentaxSensor(fileName: string, options: DecodeOptions = {})->PentaxSensor fail
{
    const Format: ImageFormat = {"Pentax sensor", ".pef"}
    if not Format.matches(fileName)
    {
        fail UnsupportedFormatError{"no matching Pentax sensor decoder"}
    }

    var file = try File.MappedFile.open(fileName)
    let size = try file.size()
    try checkInputSize(size, options)
    let region = try file.map(0, size)
    return try decodePentaxSensor(region.bytes(), options)
}

internal struct PentaxDecodeCancelledError
{
    using base: Swag.BaseError
}

internal struct PentaxSensorLayout
{
    data, codebook:   ByteRange
    width, height, bits, orientation: u32
    cfa: [4] u8
    noteLittleEndian: bool
}

internal func isPentaxPef(reader: *const Reader, root: *const Directory)->bool fail
{
    return not root.dngVersion and Utf8.startsWith(try readTiffRawText(reader, root.make), "PENTAX", .Latin1NoCase)
}

internal func readPentaxSensorNote(reader: *Reader, root: *const Directory)->Reader fail
    where result from reader
{
    var entry = root.makerNote
    if not entry
    {
        let exif = try reader.scalar(root.exifDirectory)
        if exif
        {
            let directory = try reader.readDirectory(exif)
            entry = directory.makerNote
        }
    }

    if not entry or reader.read16(entry + 2) != 7
    {
        fail UnsupportedFormatError{"Pentax PEF needs an AOC maker note"}
    }

    const Signature: [4] u8 = ['A', 'O', 'C', 0]
    let field = try reader.entryData(entry, 1)
    if field.count < 6 or field.offset > Swag.U32.Max - 6
    {
        fail InvalidFormatError{"Pentax PEF maker note header is truncated"}
    }

    let signature = reader.bytes.buffer + field.offset
    if Memory.compare(signature, Signature.buffer, Signature.count)
    {
        fail UnsupportedFormatError{"Pentax PEF maker note has an unsupported signature"}
    }

    let little = signature[4] == 'I' and signature[5] == 'I'
    if not little and (signature[4] != 'M' or signature[5] != 'M')
    {
        fail InvalidFormatError{"Pentax PEF maker note has an invalid byte order"}
    }

    // Like the note's JPEG pointers, its out-of-line fields use absolute TIFF offsets.
    let offset = cast(u32, field.offset)
    return {bytes: reader.bytes[0 until field.offset + field.count], littleEndian: little, headerBytes: offset}
}

internal func inspectPentaxSensor(reader: *Reader, root: *const Directory)->PentaxSensorLayout fail
{
    if not try isPentaxPef(reader, root) or
       try reader.scalar(root.photometric) != 32803 or
       try reader.scalar(root.subfileType) or
       try reader.scalar(root.compression) != 65535
    {
        fail UnsupportedFormatError{"Pentax PEF needs a single-shot Huffman Bayer sensor"}
    }

    let fields = try DngSensorIfd.open(reader, reader.read32(4))
    let width  = try fields.integer(256)
    let height = try fields.integer(257)
    let bits   = try fields.integer(258)
    let rows   = try fields.integer(278)
    if width < 2 or height < 2 or width > Swag.S32.Max or height > Swag.S32.Max
    {
        fail InvalidFormatError{"Pentax PEF sensor dimensions are out of range"}
    }

    if (bits != 12 and bits != 14) or
       try fields.integer(277, 1) != 1 or
       try fields.integer(284, 1) != 1 or
       try fields.integer(317, 1) != 1 or
       try fields.integer(339, 1) != 1
    {
        fail UnsupportedFormatError{"Pentax PEF needs unsigned 12- or 14-bit Bayer samples"}
    }

    let offset  = try fields.integer(273)
    let length  = try fields.integer(279)
    let minimum = (cast(u64, width) * height + 7) / 8
    if rows < height or offset < reader.headerBytes or length < minimum
    {
        fail InvalidFormatError{"Pentax PEF needs a valid full-height sensor strip"}
    }

    discard try reader.checkedRange(offset, length)

    let note     = try readPentaxSensorNote(reader, root)
    let settings = try DngSensorIfd.open(ref note, note.headerBytes + 6)
    let table    = try settings.field(0x0220)
    if table.kind != 7 or table.count < 14
    {
        fail InvalidFormatError{"Pentax PEF maker note has no complete Huffman codebook"}
    }

    var cfa: [4] u8
    if (try fields.field(33421)).count or (try fields.field(33422)).count
    {
        cfa = try readTiffBayerPattern(ref fields)
    }
    else
    {
        switch try readTiffRawText(reader, root.model)
        {
        case "PENTAX K10D": cfa = [0_u8, 1, 1, 2]
        case "PENTAX K-5":  cfa = [2_u8, 1, 1, 0]
        default: fail UnsupportedFormatError{"Pentax PEF has no verified Bayer phase order"}
        }
    }

    let orientation = try reader.orientationOf(deref root)
    return {data: {offset, length}, codebook: {table.data, table.count}, width, height, bits,
            orientation: orientation ? orientation : 1, cfa, noteLittleEndian: note.littleEndian}
}

internal func unpackPentaxSensor(bytes: [..] const u8, layout: *const PentaxSensorLayout, target: [*] u16) fail
{
    let data = layout.data
    let book = layout.codebook
    try unpackPentaxHuffman(bytes[data.offset until data.offset + data.length],
                            bytes[book.offset until book.offset + book.length],
                            layout.noteLittleEndian,
                            layout.width,
                            layout.height,
                            layout.bits,
                            target)
}

internal func decodePentaxSensor(bytes: [..] const u8, options: DecodeOptions)->PentaxSensor fail
{
    try checkInputSize(bytes.count, options)
    var reader = Reader{bytes: bytes}
    let root   = try reader.readExifRoot()
    let layout = try inspectPentaxSensor(ref reader, ref root)
    let width  = cast(s32, layout.width)
    let height = cast(s32, layout.height)
    try options.checkImage(width, height, .Gray16)
    var result = PentaxSensor{width, height, bits: layout.bits, orientation: layout.orientation, cfa: layout.cfa}
    if options.decodePixels
    {
        let count = cast(u64, layout.width) * layout.height
        result.samples.reserve(count)
        try unpackPentaxSensor(bytes, ref layout, result.samples.storage())
        result.samples.resizeUninitialized(count)
    }

    return #move result
}
