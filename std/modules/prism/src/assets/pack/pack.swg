#global public
#global namespace Streaming.Pack

using Swag, Core, Prism.Streaming

// Identifies a pack: "SWAGPACK" read as a little-endian u64.
const Magic = 0x4B43415047415753_u64

// Version of the layout of the header, tables and chunks; a reader refuses another.
const Version = 1_u32

// Most bytes of a resource one chunk holds once decompressed.
const ChunkSize = 64 * 1024_u32

// Boundary chunks of a standard pack start on, in bytes from the start of the file.
const Alignment = 4096_u64

// Bytes of the header, at the start of the file, that give the size of the index.
const HeaderSize = 64_u64

// What [[Prism.Streaming.Pack.Index.find]] returns for a name the pack does not hold.
const NoResource = Swag.U32.Max

// One byte range of a resource of a pack, counted once decompressed.
struct Range
{
    public
    {
        offset: u64     // First byte, from the start of the resource.
        size:   u64     // Bytes of the range.
    }
}

// One chunk of a pack, as [[Prism.Streaming.Pack.Index.chunk]] describes it.
struct Chunk
{
    public
    {
        fileOffset: u64       // First byte of the chunk in the file. Standard packs use [[Prism.Streaming.Pack.Alignment]].
        storedSize: u32       // Bytes of the chunk in the file.
        outputSize: u32       // Bytes of the chunk once decompressed, at most [[Prism.Streaming.Pack.ChunkSize]].
        codec:      Codec     // Storage of the chunk.
        start:      u64       // First byte of the chunk in its resource, once decompressed.
    }
}

// Header of a pack, as stored at the start of its file.
#[Swag.NoDoc]
struct Header
{
    magic:         u64
    version:       u32
    indexSize:     u32     // Bytes of the header, tables and strings.
    producer:      u64
    key:           u64
    sectionCount:  u32
    resourceCount: u32
    partCount:     u32
    chunkCount:    u32
    stringsSize:   u32     // Bytes of the names and descriptors of the resources.
    reserved:      u32
    indexHash:     u64     // xxHash64 of the tables and strings, after the header.
}

#[Swag.NoDoc]
struct SectionEntry
{
    kind:          u32
    firstResource: u32
    resourceCount: u32
    reserved:      u32
}

#[Swag.NoDoc]
struct ResourceEntry
{
    nameOffset:       u32
    nameSize:         u32
    descriptorOffset: u32
    descriptorSize:   u32
    firstPart:        u32
    partCount:        u32
    firstChunk:       u32
    chunkCount:       u32
    size:             u64     // Bytes of the resource once decompressed.
}

#[Swag.NoDoc]
struct ChunkEntry
{
    fileOffset: u64
    storedSize: u32
    outputSize: u32
    codec:      u32
    reserved:   u32
    hash:       u64     // xxHash64 of the stored bytes.
}

#assert(#sizeof(Header) == HeaderSize)
#assert(#sizeof(SectionEntry) == 16 and #sizeof(ResourceEntry) == 40 and #sizeof(ChunkEntry) == 32)

// Appends the bytes of `value` to `bytes`.
internal func appendRaw!{T}(bytes: *Array!{u8}, value: T)
{
    bytes.add(Swag.makeSlice(cast([*] const u8, ref value), #sizeof(T)))
}

// Reads a value of `T` from `bytes` at `offset`, which the caller has checked.
internal func readRaw!{T}(bytes: [..] const u8, offset: u64)->T
{
    var result: T
    Memory.copy(ref result, bytes.buffer + offset, #sizeof(T))
    return result
}
