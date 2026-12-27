#global namespace Cook

using Core, Swag

// Compression used when publishing asset packs to a shared cook tier.
//
// Readers detect the stored codec independently of the writer setting. A compressed
// hit needs a writable local tier and a successful copy there before it can be streamed.
public enum SharedCompression: u32
{
    None = 0    // Publishes a standard pack that can be read in place.
    Lz4  = 1    // Publishes independent LZ4 blocks for fast transfers.
    Zstd = 2    // Publishes independent Zstandard frames.
}

internal const SharedBlockBytes = 4 * 1024 * 1024
private const SharedPackMagic = "PRSMCK01"
private const SharedPackHeaderBytes = SharedPackMagic.count + #sizeof(u32) + #sizeof(u64)
private const SharedBlockHeaderBytes = #sizeof(u32)

// The versioned envelope stores the codec and decoded size in little-endian order.
// Each block gives its stored size. A size equal to the expected decoded size
// means the block is raw. Leave existing wire identifiers assigned to their codecs.
internal func sharedCompression(id: u32)->SharedCompression fail
{
    switch id
    {
    case cast(u32, SharedCompression.None): return .None
    case cast(u32, SharedCompression.Lz4):  return .Lz4
    case cast(u32, SharedCompression.Zstd): return .Zstd
    }
    fail Errors.UnsupportedFormatError{}
}

internal func writeSharedPackHeader(file: *File.FileStream, codec: SharedCompression, size: u64) fail
{
    if codec == .None
    {
        return
    }
    var header: [SharedPackHeaderBytes] u8
    Slice.copy(header[until SharedPackMagic.count], SharedPackMagic)
    Math.writeLittleEndian(header, SharedPackMagic.count, cast(u32, codec))
    Math.writeLittleEndian(header, SharedPackMagic.count + #sizeof(u32), size)
    try file.writeAll(header)
}

internal func writeSharedPackBlock(file: *File.FileStream, codec: SharedCompression, bytes: [..] const u8) fail
{
    var encoded: Array!{u8}
    switch codec
    {
    case .None:
        try file.writeAll(bytes)
        return
    case .Lz4:  encoded = try Compress.Lz4.compressFastest(bytes)
    case .Zstd: encoded = Compress.Zstd.compress(bytes)
    }

    let stored = encoded.count and encoded.count < bytes.count ? encoded.toSlice() : bytes
    var header: [SharedBlockHeaderBytes] u8
    Math.writeLittleEndian(header, 0, cast(u32, stored.count))
    try file.writeAll(header)
    try file.writeAll(stored)
}

#[Swag.NoCopy]
internal struct SharedPackReader
{
    file: File.FileStream
    codec: SharedCompression
    size: u64
    remaining: u64
    storedRemaining: u64
    encoded: Array!{u8}
}

internal impl SharedPackReader
{
    func open(path: string)->SharedPackReader fail
    {
        var result: #returntype
        result.file = try File.open(path, .Open, .Read, .Read | .Delete)
        let length = try result.file.size()
        if not length
        {
            fail Errors.InvalidFormatError{}
        }

        result.size = length
        result.storedRemaining = length
        var header: [SharedPackHeaderBytes] u8
        if length >= SharedPackMagic.count
        {
            try readSharedBytes(ref result.file, header[until SharedPackMagic.count])
            if header[until SharedPackMagic.count] == cast([..] const u8, SharedPackMagic)
            {
                if length < SharedPackHeaderBytes
                {
                    fail Errors.InvalidFormatError{}
                }
                try readSharedBytes(ref result.file, header[SharedPackMagic.count to])
                result.codec = try sharedCompression(Math.readLittleEndian!{u32}(header, SharedPackMagic.count))
                result.size = Math.readLittleEndian!{u64}(header, SharedPackMagic.count + #sizeof(u32))
                if result.codec == .None or not result.size
                {
                    fail Errors.InvalidFormatError{}
                }

                result.storedRemaining -= SharedPackHeaderBytes
                let blocks = (result.size - 1) / SharedBlockBytes + 1
                if blocks > result.storedRemaining / (SharedBlockHeaderBytes + 1)
                {
                    fail Errors.InvalidFormatError{}
                }
            }
            else
            {
                try result.file.seek(.Begin, 0)
            }
        }
        result.remaining = result.size
        return #move result
    }

    mtd readBlock(output: [..] u8) fail
    {
        if .codec == .None
        {
            try readSharedBytes(ref .file, output)
            .remaining -= output.count
            return
        }

        var header: [SharedBlockHeaderBytes] u8
        if .storedRemaining < header.count
        {
            fail Errors.InvalidFormatError{}
        }
        try readSharedBytes(ref .file, header)
        .storedRemaining -= header.count
        let stored = cast(u64, Math.readLittleEndian!{u32}(header, 0))
        if not stored or stored > output.count or stored > .storedRemaining
        {
            fail Errors.InvalidFormatError{}
        }

        if stored == output.count
        {
            try readSharedBytes(ref .file, output)
        }
        else
        {
            .encoded.resizeUninitialized(stored)
            try readSharedBytes(ref .file, .encoded.toSlice())
            switch .codec
            {
            case .None:
                fail Errors.InvalidFormatError{}
            case .Lz4:
                try Compress.Lz4.decompressInto(output, .encoded.toSlice())
            case .Zstd:
                if try Compress.Zstd.decompressInto(output, .encoded.toSlice()) != output.count
                {
                    fail Errors.InvalidFormatError{}
                }
            }
        }

        .remaining -= output.count
        .storedRemaining -= stored
        if not .remaining and .storedRemaining
        {
            fail Errors.InvalidFormatError{}
        }
    }
}

private func readSharedBytes(file: *File.FileStream, bytes: [..] u8) fail
{
    if not try file.readExact(bytes)
    {
        fail Errors.InvalidFormatError{}
    }
}
