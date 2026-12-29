#global namespace Cook

using Core, Swag

// Compression used when publishing asset packs to a shared cook tier.
//
// Readers detect the stored codec independently of the writer setting. They can
// read ranges through the shared tier, or install a standard pack locally.
public enum SharedCompression: u32
{
    None = 0    // Publishes a standard pack that can be read in place.
    Lz4  = 1    // Publishes independent LZ4 blocks for fast transfers.
    Zstd = 2    // Publishes independent Zstandard frames.
}

internal const SharedBlockBytes = 4 * 1024 * 1024
private const SharedReadBytes = 1024 * 1024_u64
private const LegacySharedPackMagic = "PRSMCK01"
private const SharedPackMagic = "PRSMCK02"
private const SharedPackHeaderBytes = SharedPackMagic.count + #sizeof(u32) + #sizeof(u64)
private const SharedBlockHeaderBytes = #sizeof(u32)

// The versioned envelope stores the codec and decoded size in little-endian order.
// The footer stores a byte offset for each block. Each block gives its stored size. A size equal to the expected decoded size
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

private func writeSharedPackHeader(file: *File.FileStream, codec: SharedCompression, size: u64) fail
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

private func writeSharedPackBlock(file: *File.FileStream, codec: SharedCompression, bytes: [..] const u8) fail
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

internal struct SharedPackWriter
{
    codec: SharedCompression
    offsets: Array!{u8}
}

internal impl SharedPackWriter
{
    mtd open(file: *File.FileStream, codec: SharedCompression, size: u64) fail
    {
        .codec = codec
        try writeSharedPackHeader(file, codec, size)
    }

    mtd append(file: *File.FileStream, bytes: [..] const u8) fail
    {
        if .codec != .None
        {
            let at = .offsets.count
            let offset = try file.position()
            .offsets.resizeUninitialized(at + #sizeof(u64))
            Math.writeLittleEndian(.offsets.toSlice(), at, offset)
        }

        try writeSharedPackBlock(file, .codec, bytes)
    }

    mtd finish(file: *File.FileStream) fail
    {
        if .offsets.count
        {
            try file.writeAll(.offsets.toSlice())
        }
    }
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
    decoded: Array!{u8}
    decodedBlock: u64 = Swag.U64.Max
    offsets: Array!{u64}
    length: u64
    footer: u64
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

        result.length = length
        result.size = length
        result.storedRemaining = length
        var header: [SharedPackHeaderBytes] u8
        if length >= SharedPackMagic.count
        {
            try readSharedBytes(ref result.file, header[until SharedPackMagic.count])
            let magic = header[until SharedPackMagic.count]
            let indexed = magic == cast([..] const u8, SharedPackMagic)
            if indexed or magic == cast([..] const u8, LegacySharedPackMagic)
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
                if indexed
                {
                    if blocks > result.storedRemaining / (#sizeof(u64) + SharedBlockHeaderBytes + 1)
                    {
                        fail Errors.InvalidFormatError{}
                    }

                    result.length -= blocks * #sizeof(u64)
                    result.footer = result.length
                    result.storedRemaining = result.length - SharedPackHeaderBytes
                }
                else if blocks > result.storedRemaining / (SharedBlockHeaderBytes + 1)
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

    // Existing envelopes have independently compressed blocks. Discover their
    // offsets by reading the length fields, without reading skipped payloads.
    mtd readRange(offset: u64, output: [..] u8, progress: maybe *AtomicValue!{u64} = null) fail
    {
        if offset > .size or output.count > .size - offset
        {
            fail Errors.InvalidFormatError{}
        }

        if .codec == .None
        {
            try .file.seek(.Begin, offset)
            try readSharedBytes(ref .file, output, progress)
            return
        }

        var done = 0_u64
        while done < output.count
        {
            let at = offset + done
            let block = at / SharedBlockBytes
            let skip = at % SharedBlockBytes
            if block != .decodedBlock
            {
                let position = try .blockOffset(block)
                .remaining = .size - block * SharedBlockBytes
                .storedRemaining = .length - position
                .decoded.resizeUninitialized(Math.min(.remaining, SharedBlockBytes))
                try .file.seek(.Begin, position)
                try .readBlock(.decoded.toSlice(), progress)
                .decodedBlock = block
            }

            let count = Math.min(.decoded.count - skip, output.count - done)
            Slice.copy(output[done until done + count], .decoded.toSlice()[skip until skip + count])
            done += count
        }
    }

    private mtd blockOffset(block: u64)->u64 fail
    {
        if .footer
        {
            var entry: [#sizeof(u64)] u8
            if not try .file.readExactAt(.footer + block * entry.count, entry)
            {
                fail Errors.InvalidFormatError{}
            }

            let offset = Math.readLittleEndian!{u64}(entry, 0)
            if offset < SharedPackHeaderBytes or offset >= .length
            {
                fail Errors.InvalidFormatError{}
            }
            return offset
        }

        if .offsets.isEmpty()
        {
            .offsets.add(SharedPackHeaderBytes)
        }

        while block >= .offsets.count
        {
            let prior = .offsets.back()
            var header: [SharedBlockHeaderBytes] u8
            if prior > .length or .length - prior < header.count or
               not try .file.readExactAt(prior, header)
            {
                fail Errors.InvalidFormatError{}
            }

            let size = cast(u64, Math.readLittleEndian!{u32}(header, 0))
            if not size or size > SharedBlockBytes or size > .length - prior - header.count
            {
                fail Errors.InvalidFormatError{}
            }

            .offsets.add(prior + header.count + size)
        }

        return .offsets[block]
    }

    mtd readBlock(output: [..] u8, progress: maybe *AtomicValue!{u64} = null) fail
    {
        if .codec == .None
        {
            try readSharedBytes(ref .file, output, progress)
            .remaining -= output.count
            return
        }

        var header: [SharedBlockHeaderBytes] u8
        if .storedRemaining < header.count
        {
            fail Errors.InvalidFormatError{}
        }
        try readSharedBytes(ref .file, header, progress)
        .storedRemaining -= header.count
        let stored = cast(u64, Math.readLittleEndian!{u32}(header, 0))
        if not stored or stored > output.count or stored > .storedRemaining
        {
            fail Errors.InvalidFormatError{}
        }

        if stored == output.count
        {
            try readSharedBytes(ref .file, output, progress)
        }
        else
        {
            .encoded.resizeUninitialized(stored)
            try readSharedBytes(ref .file, .encoded.toSlice(), progress)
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

private func readSharedBytes(file: *File.FileStream, bytes: [..] u8, progress: maybe *AtomicValue!{u64} = null) fail
{
    if not progress
    {
        if not try file.readExact(bytes)
        {
            fail Errors.InvalidFormatError{}
        }

        return
    }

    // Report completed reads before the transport block is ready to copy or decode.
    var offset = 0_u64
    while offset < bytes.count
    {
        let end = offset + Math.min(bytes.count - offset, SharedReadBytes)
        let count = try file.read(bytes[offset until end])
        if not count
        {
            fail Errors.InvalidFormatError{}
        }

        offset += count
        discard progress.add(count)
    }
}
