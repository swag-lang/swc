#global internal
#global namespace Streaming.Pack

using Core, Swag, Prism.Streaming

// Only this representation is rewritten by the cache. Existing compressed chunks retain
// their codec and bytes. The reserved field records the raw chunks packed for local storage.
const CompactChunk = 1_u32
const CompactPackMarker = 0x504D4F43_u32

// Returns the largest index that is rewritten: a part of the memory of the machine, and 64 MiB at least.
func compactIndexLimit()->u64 => Hardware.memoryShare(64 * 1024 * 1024, 64)

func localRewriteIndexSize(source: string)->u64 fail
{
    var file = try File.open(source, .Open, .Read, .Read | .Delete)
    var header: [HeaderSize] u8
    if not try file.readExact(header)
    {
        fail Errors.InvalidFormatError{}
    }

    let size = try Index.indexSize(header)
    if size < HeaderSize or size > compactIndexLimit() or size > try file.size()
    {
        fail Errors.InvalidFormatError{}
    }
    return size
}

// Writes a second representation without assembling either complete pack in memory.
// Returns zero if the staged file would exceed the available space.
func rewriteLocalPack(source, destination: string, compact: bool, maxBytes, indexLimit: u64, cancelled: func||()->bool)->u64 fail
{
    var prefix = try Index.readPrefix(source, indexLimit)
    var index = try Index.parse(prefix.toSlice())
    if index.chunks.isEmpty() or index.compact == compact
    {
        return 0
    }

    var input = try File.open(source, .Open, .Read, .Read | .Delete)
    let sourceSize = try input.size()
    if index.fileSize() != sourceSize
    {
        fail Errors.InvalidFormatError{}
    }

    let maxSize = compact ? Math.min(maxBytes, sourceSize - sourceSize / 8) : maxBytes
    if prefix.count > maxSize
    {
        return 0
    }

    if not compact
    {
        var required = prefix.count
        for chunk in index.chunks
        {
            let size = chunk.reserved == CompactChunk ? chunk.outputSize : chunk.storedSize
            required = alignPackChunk(required) + size
            if required > maxSize
            {
                return 0
            }
        }
    }

    var output = try File.open(destination, .Create, .Write, .Zero)
    var inputBytes: Array!{u8}
    var decoded: Array!{u8}
    decoded.resize(ChunkSize)
    var position = prefix.count
    for ref chunk in index.chunks
    {
        if cancelled()
        {
            return 0
        }
        let chunkSize = cast(u64, chunk.storedSize)
        if not chunkSize or chunkSize > ChunkSize or chunk.fileOffset > sourceSize or
           chunkSize > sourceSize - chunk.fileOffset
        {
            fail Errors.InvalidFormatError{}
        }

        inputBytes.resizeUninitialized(chunkSize)
        if not try input.readExactAt(chunk.fileOffset, inputBytes.toSlice()) or
           Hash.xxHash64(inputBytes.toSlice()) != chunk.hash
        {
            fail Errors.InvalidFormatError{}
        }

        var stored: [..] const u8 = inputBytes.toSlice()
        var encoded: Array!{u8}
        if compact and chunk.codec == cast(u32, Codec.None) and not chunk.reserved
        {
            if chunk.storedSize != chunk.outputSize
            {
                fail Errors.InvalidFormatError{}
            }
            encoded = Compress.Zstd.compress(stored)
            if encoded.count < stored.count
            {
                chunk.codec = cast(u32, Codec.Zstd)
                chunk.reserved = CompactChunk
                stored = encoded.toSlice()
            }
        }
        else if not compact and chunk.reserved == CompactChunk
        {
            let bytes = decoded.toSlice()[until chunk.outputSize]
            if chunk.codec != cast(u32, Codec.Zstd) or
               try Compress.Zstd.decompressInto(bytes, stored) != bytes.count
            {
                fail Errors.InvalidFormatError{}
            }
            chunk.codec = cast(u32, Codec.None)
            chunk.reserved = 0
            stored = bytes
        }

        // A compact file uses buffered reads and does not need device-aligned holes.
        let start = compact ? position : alignPackChunk(position)
        if start > maxSize or stored.count > maxSize - start
        {
            return 0
        }
        try output.writeAllAt(start, stored)
        chunk.fileOffset = start
        chunk.storedSize = cast(u32, stored.count)
        chunk.hash = Hash.xxHash64(stored)
        position = start + stored.count
    }

    var header = readRaw!{Header}(prefix.toSlice(), 0)
    header.reserved = compact ? CompactPackMarker : 0
    let chunkOffset = HeaderSize + index.sections.count * #sizeof(SectionEntry) +
                      index.resources.count * #sizeof(ResourceEntry) + index.parts.count * #sizeof(Range)
    Memory.copy(prefix.storage() + chunkOffset, index.chunks.storage(), index.chunks.count * #sizeof(ChunkEntry))
    header.indexHash = Hash.xxHash64(prefix.toSlice()[HeaderSize to])
    Memory.copy(prefix.storage(), ref header, HeaderSize)
    try output.writeAllAt(0, prefix.toSlice())
    return position
}
