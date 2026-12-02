//! Format: HEIF generic compression for uncompressed image items.
//! Supported: One Deflate or zlib stream containing a complete image item.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors

private const DeflateCompressionId = boxType("defl")
private const ZlibCompressionId = boxType("zlib")

func readUncompressedCompression(stream: *ByteStream)->u32 fail
{
    let version = try stream.readBigEndian!{u32}()
    let kind    = try stream.readBigEndian!{u32}()
    let unit    = try stream.readNative!{u8}()
    if version or unit > 1 or (kind != DeflateCompressionId and kind != ZlibCompressionId)
    {
        fail UnsupportedFormatError{"HEIF uses an unsupported compression method or image unit"}
    }
    if stream.remainingBytes().count
    {
        fail InvalidFormatError{"HEIF compression configuration has extra fields"}
    }
    return kind
}

// Early uncompressed files used `icbr`; zero ranges describe a single whole stream.
func readWholeItemLegacyRanges(stream: *ByteStream) fail
{
    let version = try stream.readBigEndian!{u32}()
    let count   = try stream.readBigEndian!{u32}()
    if version or count
    {
        fail UnsupportedFormatError{"HEIF uses an unsupported set of legacy compressed ranges"}
    }
    if stream.remainingBytes().count
    {
        fail InvalidFormatError{"HEIF legacy compressed ranges have extra fields"}
    }
}

func readUncompressedExtent(stream: *ByteStream)->Extent fail
{
    let version = try stream.readBigEndian!{u32}()
    let codes   = try stream.readNative!{u8}()
    let units   = try stream.readBigEndian!{u32}()
    let offsetWidth = codes >> 5
    let sizeWidth = (codes >> 2) & 7
    if version or units != 1 or (codes & 3) != 0 or offsetWidth > 4 or sizeWidth > 4
    {
        fail UnsupportedFormatError{"HEIF supports a single indexed compressed image unit"}
    }

    const OffsetBytes: [5] u32 = [0, 2, 3, 4, 8]
    const SizeBytes: [5] u32 = [1, 2, 3, 4, 8]
    let offset = try readSized(stream, OffsetBytes[offsetWidth])
    let size   = try readSized(stream, SizeBytes[sizeWidth])
    if not size or stream.remainingBytes().count
    {
        fail InvalidFormatError{"HEIF compressed image index has incomplete or extra fields"}
    }
    return {offset, size}
}

func expandUncompressedPayload(result: *Array!{u8}, input: const [..] u8, compression: u32, size: u64) fail
{
    if compression == DeflateCompressionId
    {
        var inflater: Compress.Inflate
        result.reserve(size)
        try inflater.decompress(result, input, maxOutputSize: size)
    }
    else
    {
        var zlib: Compress.ZLib
        try zlib.decompress(result, input, hintSize: size, maxOutputSize: size)
    }
}
