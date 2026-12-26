//! Format: Nikon NEF and NRW sensor mosaics.
//! Supported: Nikon packed, classic Huffman and High Efficiency NEF, and word-packed COOLPIX P1000 and P7100 NRW.
//! Role: Unpacks the stored sensor samples and their CFA layout.

#global #[Swag.StrictSafety]
#global namespace Raw

using Swag, Core, Core.Errors

// Owns Nikon Bayer samples in their stored or camera-linearized numeric range.
public struct NikonSensor
{
    public
    {
        width, height: s32             // Stored sensor dimensions, including any border samples.
        bits:          u32             // Number of bits per stored sample.
        orientation:   u32             // EXIF orientation. The samples retain their stored orientation.
        cfa:           [4] u8          // Top-left, top-right, bottom-left and bottom-right: 0 red, 1 green, 2 blue.
        samples:       Array!{u16}     // Native-endian unsigned values, top row first.
    }
}

// Loads a supported NEF or NRW sensor mosaic from its TIFF strips.
// Compressed NEF samples use the camera linearization in the maker note or codestream.
// A request with `decodePixels: false` returns the sensor dimensions and CFA without allocating samples.
public func loadNikonSensor(fileName: string, options: DecodeOptions = {})->NikonSensor fail
{
    const Format: ImageFormat = {"Nikon sensor", ".nef;.nrw"}
    if not Format.matches(fileName)
    {
        fail UnsupportedFormatError{"no matching Nikon sensor decoder"}
    }

    var file = try File.MappedFile.open(fileName)
    let size = try file.size()
    try checkInputSize(size, options)
    let region = try file.map(0, size)
    return try decodeNikonSensor(region.bytes(), options)
}

internal struct NikonDecodeCancelledError
{
    using base: Swag.BaseError
}

private enum NikonPacking
{
    Word12
    Little12
    Little14
}

private struct NikonStrip
{
    input:   [..] const u8
    rowSize: u64
    rows:    u32
}

private struct NikonNoteCompression
{
    kind:         u32
    curve:        [..] const u8 = []
    littleEndian: bool
}

internal func readNikonMakerNote(reader: *Reader, root: *const Directory)->Reader fail
    where result from reader
{
    let exif = try reader.scalar(root.exifDirectory)
    if not exif
    {
        return Reader{bytes: []}
    }

    let directory = try reader.readDirectory(exif)
    let entry     = directory.makerNote
    if not entry or reader.read16(entry + 2) != 7
    {
        return Reader{bytes: []}
    }

    const Signature: [7] u8 = ['N', 'i', 'k', 'o', 'n', 0, 2]
    let field = try reader.entryData(entry, 1)
    if field.count < Signature.count or not Slice.equals(reader.bytes[field.offset until field.offset + Signature.count], Signature)
    {
        return Reader{bytes: []}
    }

    if field.count < 18
    {
        fail InvalidFormatError{"Nikon sensor maker note is truncated"}
    }

    let start  = field.offset + 10
    let bytes  = reader.bytes[start until field.offset + field.count]
    let little = bytes[0] == 'I' and bytes[1] == 'I'
    var note   = Reader{bytes: bytes, littleEndian: little}
    if (not little and (bytes[0] != 'M' or bytes[1] != 'M')) or note.read16(2) != 42
    {
        fail InvalidFormatError{"Nikon sensor maker note has an invalid TIFF header"}
    }

    return #move note
}

internal func nikonCompressionKind(fields: *const DngSensorIfd)->u32 fail
{
    var kind = try fields.integer(0x0093)
    if not kind
    {
        // Newer Nikon bodies place the compression value inside a private binary field.
        let format = try fields.field(0x0051)
        if format.kind == 7 and format.count >= 12
        {
            kind = Tiff.rd16(fields.reader.bytes.buffer + format.data + 10, true)
        }
    }

    return kind
}

private func nikonCompression(reader: *Reader, root: *const Directory)->NikonNoteCompression fail
{
    var result: NikonNoteCompression
    var note = try readNikonMakerNote(reader, root)
    if not note.bytes.count
    {
        return result
    }

    let fields = try DngSensorIfd.open(ref note, note.read32(4))
    let kind   = try nikonCompressionKind(ref fields)

    result.kind         = kind
    result.littleEndian = note.littleEndian
    if kind == 1 or kind == 3 or kind == 4
    {
        var entry = try fields.field(0x0096)
        if not entry.count
        {
            entry = try fields.field(0x008C)
        }

        if entry.count and (entry.kind == 1 or entry.kind == 7)
        {
            result.curve = note.bytes[entry.data until entry.data + entry.count]
        }
    }

    return result
}

private func isNikonCfa(reader: *const Reader, info: *const Directory)->bool fail
{
    return try reader.scalar(info.photometric) == 32803 and not try reader.scalar(info.subfileType)
}

internal func findNikonCfa(reader: *Reader, root: *const Directory)->u32 fail
{
    if try isNikonCfa(reader, root)
    {
        return reader.read32(4)
    }

    let offsets = try reader.values(root.subDirectories)
    if offsets.count > 1024
    {
        fail UnsupportedFormatError{"Nikon sensor SubIFD count exceeds the reader limit"}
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
        if try isNikonCfa(reader, ref info)
        {
            if selected
            {
                fail UnsupportedFormatError{"Nikon file has multiple full-resolution mosaics"}
            }

            selected = address
        }
    }

    if not selected
    {
        fail UnsupportedFormatError{"Nikon file has no full-resolution sensor mosaic"}
    }

    return selected
}

#[Swag.Inline]
private func unpackNikonBlock!{Mode: NikonPacking}(bytes: Math.Simd.U8x16)->Math.Simd.U16x8
{
    using Math.Simd

    #static if Mode == NikonPacking.Little14
    {
        const Order        = cast(U8x16, [0_u8, 1, 2, 3, 3, 4, 5, 6, 7, 8, 9, 10, 10, 11, 12, 13])
        const AlignedPairs = cast(U32x4, [0xFFFF_FFFF_u32, 0, 0xFFFF_FFFF, 0])
        let windows = cast #bit(U32x4, shuffle(bytes, Order))
        let packed  = select(AlignedPairs, windows, windows >> 4)
        let result  = (packed & splat(0x0000_3FFF_u32)) | ((packed << 2) & splat(0x3FFF_0000_u32))
        return cast #bit(U16x8, result)
    }
    else if Mode == NikonPacking.Word12
    {
        // Nikon stores each group as three little-endian words containing MSB-first samples.
        const Order = cast(U8x16, [1_u8, 2, 3, 128, 6, 7, 0, 128, 11, 4, 5, 128, 8, 9, 10, 128])
        let windows = cast #bit(U32x4, shuffle(bytes, Order))
        let result  = (windows >> 12) | ((windows & splat(0x0000_0FFF_u32)) << 16)
        return cast #bit(U16x8, result)
    }
    else
    {
        const Order = cast(U8x16, [0_u8, 1, 2, 128, 3, 4, 5, 128, 6, 7, 8, 128, 9, 10, 11, 128])
        let windows = cast #bit(U32x4, shuffle(bytes, Order))
        let result  = (windows & splat(0x0000_0FFF_u32)) | ((windows << 4) & splat(0x0FFF_0000_u32))
        return cast #bit(U16x8, result)
    }
}

private func unpackNikonStrip!{Mode: NikonPacking}(result: [..] u16, strip: *const NikonStrip, width: u64) fail
{
    using Math.Simd

    const GroupBytes = Mode == NikonPacking.Little14 ? 14_u64 : 12_u64
    for y in cast(u64, strip.rows)
    {
        if Swag.isCancelled()
        {
            fail NikonDecodeCancelledError{"Nikon sensor decoding was cancelled"}
        }

        let row    = strip.input[y * strip.rowSize to]
        let target = result[y * width until (y + 1) * width]
        var source: u64
        var x:      u64
        while width - x >= 16
        {
            Slice.storeAt(target, x, unpackNikonBlock!{Mode}(Slice.loadAt!{U8x16}(row, source)))
            source += GroupBytes
            x      += 8
        }

        // The last group occupies twelve or fourteen bytes without any guaranteed padding.
        if width - x >= 8
        {
            let head = Slice.loadAt!{u64}(row, source)
            var tail = cast(u64, Slice.loadAt!{u32}(row, source + 8))
            #static if Mode == NikonPacking.Little14
            {
                tail |= cast(u64, Slice.loadAt!{u16}(row, source + 12)) << 32
            }

            let bytes = cast #bit(U8x16, cast(U64x2, [head, tail]))
            Slice.storeAt(target, x, unpackNikonBlock!{Mode}(bytes))
            x += 8
        }

        #static if Mode != NikonPacking.Word12
        {
            const Bits = Mode == NikonPacking.Little14 ? 14_u64 : 12_u64
            const Mask = (1_u32 << Bits) - 1
            for at in x until width
            {
                let start = at * Bits
                let shift = start & 7
                let src   = row[start >> 3 to]
                var value = cast(u32, src[0]) | cast(u32, src[1]) << 8
                if shift + Bits > 16
                {
                    value |= cast(u32, src[2]) << 16
                }

                target[at] = cast(u16, (value >> shift) & Mask)
            }
        }
    }
}

internal func decodeNikonSensor(bytes: [..] const u8, options: DecodeOptions)->NikonSensor fail
{
    try checkInputSize(bytes.count, options)
    var reader = Reader{bytes: bytes}
    let root   = try reader.readExifRoot()
    if not try reader.isRaw(root) or not reader.nikon
    {
        fail UnsupportedFormatError{"TIFF container has no supported Nikon sensor"}
    }

    let directory   = try findNikonCfa(ref reader, ref root)
    let fields      = try DngSensorIfd.open(ref reader, directory)
    let width       = try fields.integer(256)
    let height      = try fields.integer(257)
    let bits        = try fields.integer(258)
    let compression = try fields.integer(259)
    if not width or not height or width > Swag.S32.Max / 2 or height > Swag.S32.Max
    {
        fail InvalidFormatError{"Nikon sensor dimensions are out of range"}
    }

    if try fields.integer(277, 1) != 1 or
       try fields.integer(284, 1) != 1 or
       try fields.integer(317, 1) != 1 or
       try fields.integer(339, 1) != 1
    {
        fail UnsupportedFormatError{"Nikon sensor needs one unsigned sample per CFA pixel"}
    }

    var packing:    NikonPacking
    var alignment, groupSamples: u32
    var note:       NikonNoteCompression
    var compressed: bool
    let wordStorage = bits == 12 and compression == 1 and reader.littleEndian
    let model       = wordStorage ? try readTiffRawText(ref reader, root.model) : ""
    let p7100       = wordStorage and Latin1.compare(model, "COOLPIX P7100", ignoreCase: true) == 0
    if p7100 or (wordStorage and Latin1.compare(model, "COOLPIX P1000", ignoreCase: true) == 0)
    {
        packing      = .Word12
        alignment    = 1
        groupSamples = 8
    }
    else if compression == 34713
    {
        note = try nikonCompression(ref reader, ref root)
        if bits == 12 and note.kind == 6
        {
            packing      = .Little12
            alignment    = 16
            groupSamples = 2
        }
        else if bits == 14 and note.kind == 10
        {
            packing      = .Little14
            alignment    = 16
            groupSamples = 4
        }
        else if (note.kind == 1 or note.kind == 3 or note.kind == 4) and (bits == 12 or bits == 14)
        {
            if not note.curve.count
            {
                fail InvalidFormatError{"Nikon sensor linearization data is missing"}
            }

            compressed   = true
            groupSamples = 2
        }
        else if bits == 14 and (note.kind == 13 or note.kind == 14)
        {
            compressed   = true
            groupSamples = 2
        }
    }

    if not groupSamples or width % groupSamples
    {
        fail UnsupportedFormatError{"unsupported Nikon sensor packing"}
    }

    let pixelWidth  = cast(s32, width)
    let pixelHeight = cast(s32, height)
    try options.checkImage(pixelWidth, pixelHeight, .Gray16)
    let cfa         = try readTiffBayerPattern(ref fields)
    let orientation = try reader.orientationOf(root)
    var result      = NikonSensor{width: pixelWidth, height: pixelHeight, bits: bits, orientation: orientation ? orientation : 1, cfa: cfa}
    let rows        = try fields.integer(278, height)
    if not rows
    {
        fail InvalidFormatError{"Nikon sensor strip height is zero"}
    }

    let offsets  = try fields.field(273)
    let lengths  = try fields.field(279)
    let expected = 1 + (height - 1) / rows
    if offsets.count != expected or lengths.count != expected
    {
        fail InvalidFormatError{"Nikon sensor strip tables do not cover the image"}
    }

    let count = cast(u64, width) * height
    if compressed
    {
        if expected != 1
        {
            fail UnsupportedFormatError{"compressed Nikon mosaics require one full-height strip"}
        }

        let first = try offsets.readInteger(0)
        let size  = try lengths.readInteger(0)
        if first < reader.headerBytes or not size
        {
            fail InvalidFormatError{"Nikon compressed sensor strip has an invalid range"}
        }

        let source = try reader.checkedRange(first, size)
        let he     = note.kind == 13 or note.kind == 14
        if he and (cfa[0] != 0 or cfa[1] != 1 or cfa[2] != 1 or cfa[3] != 2)
        {
            fail UnsupportedFormatError{"Nikon HE codestream requires an RGGB Bayer mosaic"}
        }

        if options.decodePixels
        {
            result.samples.reserve(count)
            result.samples.resizeUninitialized(count)
            if he
            {
                try decodeNikonHe(result.samples.toSlice(), source, width, height)
            }
            else
            {
                try decodeNikonHuffman(result.samples.toSlice(), source, note.curve, width, height, bits, note.littleEndian)
            }
        }

        return #move result
    }

    if offsets.count > 65_536
    {
        fail UnsupportedFormatError{"Nikon sensor strip count exceeds the reader limit"}
    }

    let rowSize = Memory.align(cast(u64, width) * bits / 8, alignment)
    var strips: Array!{NikonStrip}
    strips.reserve(offsets.count)
    for index in offsets.count
    {
        let first   = try offsets.readInteger(index)
        let size    = try lengths.readInteger(index)
        let lines   = Math.min(rows, height - index * rows)
        let payload = rowSize * lines

        // The P7100 counts the opaque bytes up to the next sector in its one sensor strip.
        const SectorSize = 512_u32
        let sectorTail = p7100 and
                         expected == 1 and
                         first % SectorSize == 0 and
                         size == Memory.align(payload, SectorSize)
        if first < reader.headerBytes or (size != payload and not sectorTail)
        {
            fail InvalidFormatError{"Nikon sensor strip does not cover its declared rows"}
        }

        strips.add({try reader.checkedRange(first, size), rowSize, lines})
    }

    if options.decodePixels
    {
        var target = result.samples.emplaceSlice(count)
        for strip in strips
        {
            switch packing
            {
            case .Word12:   try unpackNikonStrip!{NikonPacking.Word12}(target, strip, width)
            case .Little12: try unpackNikonStrip!{NikonPacking.Little12}(target, strip, width)
            case .Little14: try unpackNikonStrip!{NikonPacking.Little14}(target, strip, width)
            }

            target = target[cast(u64, strip.rows) * width to]
        }
    }

    return #move result
}
