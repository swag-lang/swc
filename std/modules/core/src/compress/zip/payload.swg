#global #[Swag.StrictSafety]
#global namespace Compress.Zip
#global public

using Core.Errors

private const DeflateChunkLimit = 1032_u64     // Deflate cannot expand its input further.

// Checks the local header and the descriptor of `entry` against its directory record, and returns
// the offset of its payload in an archive of `fileSize` bytes.
func payloadOffset(read: ReadAt, fileSize: u64, entry: *const Entry)->u64 fail
{
    let limit = Math.min(fileSize, entry.directoryOffset)
    if entry.localOffset > limit or 30 > limit - entry.localOffset
    {
        fail ZipError.from(.LocalOutside)
    }

    var header: [30] u8
    if not (try read(entry.localOffset, header))
    {
        fail ZipError.from(.LocalTruncated)
    }

    if try readU32(header, 0) != LocalSignature
    {
        fail ZipError.from(.LocalSignature)
    }

    if (try readU16(header, 6)) != entry.flags or (try readU16(header, 8)) != entry.method
    {
        fail ZipError.from(.LocalMethodFlags)
    }

    let nameLength = cast(u64, try readU16(header, 26))
    let fieldsSize = nameLength + (try readU16(header, 28))
    let headerEnd  = entry.localOffset + 30
    if fieldsSize > limit - headerEnd
    {
        fail ZipError.from(.LocalFields)
    }

    let dataOffset = headerEnd + fieldsSize
    if entry.compressedSize > limit - dataOffset
    {
        fail ZipError.from(.PayloadOutside)
    }

    var fields: Array!{u8}
    fields.resize(fieldsSize)
    if fieldsSize and not (try read(headerEnd, fields.toSlice()))
    {
        fail ZipError.from(.LocalFields)
    }

    // The digest covers the stored name, whatever the caller shows for it.
    let digest = Hash.Sha256.compute(fields.toSlice()[until nameLength])
    if digest != entry.nameDigest
    {
        fail ZipError.from(.LocalName)
    }

    let descriptor = (entry.flags & FlagDescriptor) != 0
    if not matchesDirectory(try readU32(header, 14), entry.crc32, descriptor)
    {
        fail ZipError.from(.LocalCrc)
    }

    let sizes64 = try validateLocalSizes(header, fields.toSlice()[nameLength to], entry, descriptor)
    if descriptor
    {
        try validateDescriptor(read, entry, dataOffset + entry.compressedSize, limit, sizes64 or entry.sizes64)
    }

    return dataOffset
}

// Fails when `entry` is encrypted, or compressed by a method that [[Core.Compress.Zip.unpack]] does not read: it
// knows Deflate, bzip2, LZMA, Zstandard and xz.
func checkSupported(entry: *const Entry) fail
{
    if entry.flags & FlagEncrypted
    {
        fail ZipError.from(.Encrypted)
    }

    switch entry.method
    {
    case MethodStored, MethodDeflate, MethodBzip2, MethodLzma, MethodZstd, MethodXz: break
    default: fail ZipError.from(.Method, entry.method)
    }
}

// Unpacks the payload of `entry`, which starts at `offset`, after checking its size and checksum.
//
// The declared size bounds the memory used: check it against your own limit before the call.
func unpack(read: ReadAt, entry: *const Entry, offset: u64)->Array!{u8} fail
{
    try checkSupported(entry)
    if (entry.method == MethodStored and entry.uncompressedSize != entry.compressedSize) or
       (entry.method == MethodDeflate and entry.uncompressedSize / DeflateChunkLimit > entry.compressedSize)
    {
        fail ZipError.from(.SizeMismatch)
    }

    var result: #returntype

    // A stream written with a descriptor must end exactly where the directory says.
    if entry.method == MethodDeflate and entry.flags & FlagDescriptor
    {
        result.reserve(entry.uncompressedSize)
        let write = func|result = ref result|(bytes: [..] const u8) fail { result.add(bytes) }
        try inflate(read, entry, offset, write)
    }
    else
    {
        var packed: Array!{u8}
        packed.resize(entry.compressedSize)
        if entry.compressedSize and not (try read(offset, packed.toSlice()))
        {
            fail ZipError.from(.PayloadTruncated)
        }

        if entry.method == MethodStored
        {
            result = #move packed
        }
        else
        {
            // What each decoder answers to content that goes on past the declared size.
            let isUnsupported = entry.method == MethodDeflate or entry.method == MethodZstd
            var failure: Swag.Error
            result = catch decompress(entry.method, packed.toSlice(), entry.uncompressedSize) into failure orelse {}
            if isUnsupported ? failure.value() is UnsupportedFormatError : failure.value() is OverflowError
            {
                fail ZipError.from(.SizeMismatch)
            }

            try failure.raise()
        }
    }

    if result.count != entry.uncompressedSize
    {
        fail ZipError.from(.SizeMismatch)
    }

    if Hash.Crc32.compute(result.toSlice()) != entry.crc32
    {
        fail ZipError.from(.Checksum)
    }

    return result
}

// Decodes a payload compressed by `method`, which must not expand beyond `size` bytes.
private func decompress(method: u16, packed: [..] const u8, size: u64)->Array!{u8} fail
{
    switch method
    {
    case MethodBzip2:
        return try Compress.Bzip2.decompress(packed, size)

    case MethodZstd:
        return try Compress.Zstd.decompress(packed, size)

    case MethodXz:
        return try Compress.Xz.decompress(packed, size)

    case MethodLzma:

        // The version of the encoder, then the properties and their size.
        const PropertiesAt   = 4_u64
        const PropertiesSize = 5_u64
        if packed.count < PropertiesAt + PropertiesSize or try readU16(packed, 2) != PropertiesSize
        {
            fail InvalidFormatError{"ZIP LZMA payload has no coder properties"}
        }

        let properties = packed[PropertiesAt until PropertiesAt + PropertiesSize]
        return try Compress.Lzma.decompress(properties, packed[PropertiesAt + PropertiesSize to], size, size)

    default:
        var result:   #returntype
        var inflater: Compress.Inflate
        result.reserve(size)
        try inflater.decompress(ref result, packed, maxOutputSize: size)
        return result
    }
}

// Streams the Deflate payload of `entry` to `write`, and checks that it ends where declared.
//
// This checks neither the total size nor the checksum: the caller sees the bytes and owns both.
func inflate(read: ReadAt, entry: *const Entry, offset: u64, write: Compress.InflateWrite) fail
{
    var position  = offset
    var remaining = entry.compressedSize
    let input     = func|source = ref read, position = ref position, remaining = ref remaining|(bytes: [..] u8)->u64 fail
    {
        let count = Math.min(bytes.count, deref remaining)
        if count and not (try (deref source)(deref position, bytes[until count]))
        {
            fail ZipError.from(.PayloadTruncated)
        }

        deref position  += count
        deref remaining -= count
        return count
    }

    var failure: Swag.Error
    let consumed = catch Compress.Inflate.decompressStream(input, write, entry.uncompressedSize) into failure orelse 0
    if failure.value() is UnsupportedFormatError
    {
        fail ZipError.from(.SizeMismatch)
    }

    try failure.raise()
    if consumed != entry.compressedSize
    {
        fail ZipError.from(.PackedSize)
    }
}
