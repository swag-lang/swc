#global #[Swag.StrictSafety]
//! Format: HEIF generic compression for uncompressed image items.
//! Supported: Deflate and zlib streams for whole images, tiles, or rows.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Audio

private const DeflateCompressionId = boxType("defl")
private const ZlibCompressionId    = boxType("zlib")

enum UncompressedIndexKind
{
    Absent
    Relative
    Legacy
}

struct UncompressedIndex
{
    kind:        UncompressedIndexKind
    count:       u32
    offsetBytes: u32
    lengthBytes: u32
    records:     [..] const u8 = ""
}

struct UncompressedCompression
{
    method: u32
    unit:   u8
    legacyIndexRequired: bool
    index:  UncompressedIndex
}

func readUncompressedCompression(stream: *ByteStream)->UncompressedCompression fail
{
    let version = try stream.readBigEndian!{u32}()
    let method  = try stream.readBigEndian!{u32}()
    let flags   = try stream.readNative!{u8}()
    let unit    = flags & 0x7F
    if version or unit > 3 or (method != DeflateCompressionId and method != ZlibCompressionId)
    {
        fail UnsupportedFormatError{"HEIF uses an unsupported compression method or image unit"}
    }

    if stream.remainingBytes().count
    {
        fail InvalidFormatError{"HEIF compression configuration has extra fields"}
    }

    return {method, unit, (flags & 0x80) != 0}
}

func readUncompressedIndex(stream: *ByteStream, legacy: bool)->UncompressedIndex fail
{
    let version = try stream.readBigEndian!{u32}()
    if version
    {
        fail UnsupportedFormatError{"HEIF uses an unsupported compressed range index version"}
    }

    var result: UncompressedIndex
    if legacy
    {
        result.kind        = .Legacy
        result.offsetBytes = 4
        result.lengthBytes = 4
    }
    else
    {
        let codes      = try stream.readNative!{u8}()
        let offsetCode = codes >> 5
        let lengthCode = (codes >> 2) & 7
        if (codes & 3) != 0 or offsetCode > 4 or lengthCode > 4
        {
            fail UnsupportedFormatError{"HEIF uses unsupported compressed range index fields"}
        }

        const OffsetBytes: [5] u32 = [0, 2, 3, 4, 8]
        const LengthBytes: [5] u32 = [1, 2, 3, 4, 8]
        result.kind        = .Relative
        result.offsetBytes = OffsetBytes[offsetCode]
        result.lengthBytes = LengthBytes[lengthCode]
    }

    result.count   = try stream.readBigEndian!{u32}()
    result.records = stream.remainingBytes()
    if result.records.count != cast(u64, result.count) * (result.offsetBytes + result.lengthBytes) or
       (not legacy and not result.count)
    {
        fail InvalidFormatError{"HEIF compressed range index does not match its unit count"}
    }

    return result
}

impl Container
{
    mtd const legacyCompressedData(item: *const Item, index: *const UncompressedIndex)->struct {bytes: [..] const u8, origin: u64} fail
    {
        if item.construction or item.extents.count != 1
        {
            fail UnsupportedFormatError{"HEIF legacy compressed ranges require one file extent"}
        }

        // The draft icbr offsets are absolute. Existing row-compressed files can
        // contain an iloc offset that predates the addition of the larger index.
        var reader = ByteStream.openRead(index.records)
        let first  = try readSized(ref reader, index.offsetBytes)
        var source = ByteSource.openMemory(.bytes)
        while source.position() < .bytes.count
        {
            let box = try Mp4.readBox(ref source, .bytes.count)
            if box.kind == boxType("mdat") and first >= box.data and first < box.end
            {
                return {.bytes[box.data until box.end], box.data}
            }

            try source.seek(box.end)
        }

        fail InvalidFormatError{"HEIF legacy compressed ranges have no media data box"}
    }
}

func expandUncompressedPayload(result: *Array!{u8}, input: [..] const u8, origin: u64, compression: *const UncompressedCompression, units, unitSize: u64) fail
    where ends result.buffer
    where ends result
    where result apart from compression, input
{
    let index        = ref compression.index
    let indexedUnits = index.count ? cast(u64, index.count) : 1_u64
    if indexedUnits != units
    {
        fail InvalidFormatError{"HEIF compressed unit count does not match its image geometry"}
    }

    result.reserve(units * unitSize)
    var reader     = ByteStream.openRead(index.records)
    var nextOffset = 0_u64
    var inflater: Compress.Inflate
    var zlib:     Compress.ZLib
    for _ in units
    {
        try checkDecodeCancellation()
        var bytes = input
        if index.count
        {
            var offset = nextOffset
            if index.offsetBytes
            {
                let position = try readSized(ref reader, index.offsetBytes)
                if position < origin
                {
                    fail InvalidFormatError{"HEIF compressed range starts before its item"}
                }

                offset = position - origin
            }

            let length = try readSized(ref reader, index.lengthBytes)
            if not length or offset > input.count or length > input.count - offset
            {
                fail InvalidFormatError{"HEIF compressed range exceeds its item"}
            }

            nextOffset = offset + length
            bytes      = input[offset until nextOffset]
        }

        let expected = result.count + unitSize
        if compression.method == DeflateCompressionId
        {
            try inflater.decompress(result, bytes, maxOutputSize: unitSize)
        }
        else
        {
            try zlib.decompress(result, bytes, maxOutputSize: unitSize)
        }

        if result.count != expected
        {
            fail InvalidFormatError{"HEIF compressed unit does not match its image geometry"}
        }
    }
}
