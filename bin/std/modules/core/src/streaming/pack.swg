#global public
#global namespace Streaming

using Swag

/*
A pack is one versioned file of cooked resources, read in byte ranges by a streaming loader.

It holds a header (magic, format version, the identity of its producer and the key of its
content), a table of sections, each a kind of resource chosen by the producer, a table of
resources, each a named run of parts (the levels of a texture, the ranges of a buffer) with a
small descriptor its producer reads before any part (the format and size of a texture), and a
payload cut in chunks. A chunk holds at most [[Core.Streaming.Pack.ChunkSize]] bytes of a resource
once decompressed, starts on a [[Core.Streaming.Pack.Alignment]] boundary of the file, and is
decompressed alone, so that any range of a resource is read and decompressed chunk by chunk, on
the CPU or by a storage stack that decompresses in hardware. The table of chunks gives each one's
file offset, stored and output sizes, codec and hash.

[[Core.Streaming.PackWriter]] writes a pack, [[Core.Streaming.PackIndex]] parses its header and
tables, and [[Core.Streaming.PackSource]] serves its resources to a [[Core.Streaming.Loader]] as
an [[Core.Streaming.ISource]]: the resource of a read is the name of a resource of the pack, and
its range counts the bytes of that resource once decompressed.

```swag
var writer = Streaming.PackWriter.create(producer: 1, key: 42)
let levels: [2] [..] const u8 = ["small", "larger level"]
writer.add(kind: 1, name: "texture", parts: levels)
let bytes = writer.finish()

var memory: Streaming.MemorySource
memory.add("pack", bytes.toSlice())
var source: Streaming.PackSource
source.open(expect Streaming.PackIndex.parse(bytes.toSlice()), "pack", ref memory)
let level = expect source.readResource("texture")
Swag.assert(cast(string, level.toSlice()) == "smalllarger level")
```

The format is little-endian. A reader treats a pack of another format version, producer or key
as absent; the producer folds the version of its own layout into its identity.
*/
namespace Pack
{
    // Identifies a pack: "SWAGPACK" read as a little-endian u64.
    const Magic = 0x4B43415047415753_u64

    // Version of the layout of the header, tables and chunks; a reader refuses another.
    const Version = 1_u32

    // Most bytes of a resource one chunk holds once decompressed.
    const ChunkSize = 64 * 1024_u32

    // Boundary every chunk starts on, in bytes from the start of the file.
    const Alignment = 4096_u64

    // Bytes of the header, at the start of the file, that give the size of the index.
    const HeaderSize = 64_u64

    // What [[Core.Streaming.PackIndex.find]] returns for a name the pack does not hold.
    const NoResource = Swag.U32.Max
}

// One byte range of a resource of a pack, counted once decompressed.
struct PackRange
{
    public
    {
        offset: u64     // First byte, from the start of the resource.
        size:   u64     // Bytes of the range.
    }
}

// One chunk of a pack, as [[Core.Streaming.PackIndex.chunk]] describes it.
struct PackChunk
{
    public
    {
        fileOffset: u64       // First byte of the chunk in the file, a multiple of [[Core.Streaming.Pack.Alignment]].
        storedSize: u32       // Bytes of the chunk in the file.
        outputSize: u32       // Bytes of the chunk once decompressed, at most [[Core.Streaming.Pack.ChunkSize]].
        codec:      Codec     // Storage of the chunk.
        start:      u64       // First byte of the chunk in its resource, once decompressed.
    }
}

// Header of a pack, as stored at the start of its file.
#[Swag.NoDoc]
struct PackHeader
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
struct PackSectionEntry
{
    kind:          u32
    firstResource: u32
    resourceCount: u32
    reserved:      u32
}

#[Swag.NoDoc]
struct PackResourceEntry
{
    nameOffset:       u32
    nameSize:         u32
    descriptorOffset: u32
    descriptorSize:   u32
    firstPart:  u32
    partCount:  u32
    firstChunk: u32
    chunkCount: u32
    size:       u64     // Bytes of the resource once decompressed.
}

#[Swag.NoDoc]
struct PackChunkEntry
{
    fileOffset: u64
    storedSize: u32
    outputSize: u32
    codec:      u32
    reserved:   u32
    hash:       u64     // xxHash64 of the stored bytes.
}

#assert(#sizeof(PackHeader) == Pack.HeaderSize)
#assert(#sizeof(PackSectionEntry) == 16 and #sizeof(PackResourceEntry) == 40 and #sizeof(PackChunkEntry) == 32)

// Appends the bytes of `value` to `bytes`.
private func appendRaw!{T}(bytes: *Array!{u8}, value: T)
{
    bytes.add(Swag.makeSlice(cast([*] const u8, ref value), #sizeof(T)))
}

// Reads a value of `T` from `bytes` at `offset`, which the caller has checked.
private func readRaw!{T}(bytes: [..] const u8, offset: u64)->T
{
    var result: T
    Memory.copy(ref result, bytes.buffer + offset, #sizeof(T))
    return result
}

// Builds a pack in memory: its resources, grouped by section, then its chunked payload.
//
// Each resource is given whole, as its parts. A part that does not fit in the chunk being filled
// starts a new chunk, so a range made of whole parts reads only its own chunks, while small parts,
// such as the tail of a texture, share one. Each chunk is stored as Zstandard when that makes it
// smaller, as it is otherwise.
struct PackWriter
{
    producer:  u64
    key:       u64
    resources: Array!{PackWriterResource}
    names:     HashTable!{String, u32}
}

#[Swag.NoDoc]
struct PackWriterResource
{
    kind:       u32
    name:       String
    descriptor: Array!{u8}
    parts: Array!{u64}      // Size of each part.
    bytes: Array!{u8}       // The parts, one after the other.
}

impl PackWriter
{
    // Creates a writer of a pack made by `producer`, whose content has `key`.
    //
    // `producer` identifies what wrote the pack and the layout of its resources, `key` the inputs
    // its content was computed from; a reader checks both.
    func create(producer, key: u64)->PackWriter => {producer: producer, key: key}

    // Adds resource `name` of section `kind`, made of `parts` in order, described by
    // `descriptor`.
    //
    // The descriptor is stored in the index, so that a reader plans its reads of the parts from the
    // index alone, as the dimensions and format of a texture let it choose its levels. Names are
    // unique in a pack; adding a name again replaces its resource.
    mtd add(kind: u32, name: string, parts: [..] [..] const u8, descriptor: [..] const u8 = [])
    {
        var resource = PackWriterResource{kind: kind, name: String.from(name)}
        resource.descriptor.add(descriptor)
        for part in parts
        {
            resource.parts.add(part.count)
            resource.bytes.add(part)
        }

        if let found = .names.tryFind(name)
        {
            .resources[found.value] = #move resource
            return
        }

        .names.add(String.from(name), cast(u32, .resources.count))
        .resources.add(#move resource)
    }

    // Returns the bytes of the pack file.
    mtd finish()->Array!{u8}
    {
        // Sections follow their kinds in increasing order, and resources the order they were
        // added within a section.
        var order: Array!{u32}
        for index in .resources.count
        {
            order.add(cast(u32, index))
        }

        let resources = ref .resources
        order.sort(func|resources|(x, y: u32)->s32
        {
            let a = (deref resources)[x].kind
            let b = (deref resources)[y].kind
            return a != b ? (a < b ? -1 : 1) : x <=> y
        })

        var sections:  Array!{PackSectionEntry}
        var entries:   Array!{PackResourceEntry}
        var parts:     Array!{PackRange}
        var chunks:    Array!{PackChunkEntry}
        var payloads:  Array!{Array!{u8}}
        var strings:   Array!{u8}
        for index in order
        {
            let resource = ref .resources[index]
            if sections.isEmpty() or sections.backPtr().kind != resource.kind
            {
                sections.add({kind: resource.kind, firstResource: cast(u32, entries.count)})
            }

            sections.backPtr().resourceCount += 1
            var entry = PackResourceEntry{nameOffset: cast(u32, strings.count),
                                          nameSize: cast(u32, resource.name.count),
                                          descriptorOffset: cast(u32, strings.count + resource.name.count),
                                          descriptorSize: cast(u32, resource.descriptor.count),
                                          firstPart: cast(u32, parts.count),
                                          partCount: cast(u32, resource.parts.count),
                                          firstChunk: cast(u32, chunks.count),
                                          size: resource.bytes.count}
            strings.add(resource.name.toSlice())
            strings.add(resource.descriptor.toSlice())

            // Cut the resource in chunks; a part that does not fit in the open chunk starts one.
            var offset     = 0_u64
            var chunkStart = 0_u64
            for size in resource.parts
            {
                parts.add({offset, size})
                if offset - chunkStart + size > Pack.ChunkSize and offset > chunkStart
                {
                    addChunk(ref chunks, ref payloads, resource.bytes.toSlice()[chunkStart until offset])
                    chunkStart = offset
                }

                offset += size
                while offset - chunkStart > Pack.ChunkSize
                {
                    addChunk(ref chunks, ref payloads, resource.bytes.toSlice()[chunkStart until chunkStart + Pack.ChunkSize])
                    chunkStart += Pack.ChunkSize
                }
            }

            if offset > chunkStart
            {
                addChunk(ref chunks, ref payloads, resource.bytes.toSlice()[chunkStart until offset])
            }

            entry.chunkCount = cast(u32, chunks.count) - entry.firstChunk
            entries.add(entry)
        }

        // The index: header, tables, strings.
        var index: Array!{u8}
        for section in sections
        {
            appendRaw(ref index, deref section)
        }

        for entry in entries
        {
            appendRaw(ref index, deref entry)
        }

        for part in parts
        {
            appendRaw(ref index, deref part)
        }

        let chunkTable = index.count
        for chunk in chunks
        {
            appendRaw(ref index, deref chunk)
        }

        index.add(strings.toSlice())

        // Each chunk starts on a boundary after the index.
        let indexSize = Pack.HeaderSize + index.count
        var position  = alignUp(indexSize)
        for ref chunk, i in chunks
        {
            chunk.fileOffset = position
            Memory.copy(unwrap index.buffer + chunkTable + i * #sizeof(PackChunkEntry), chunk, #sizeof(PackChunkEntry))
            position = alignUp(position + chunk.storedSize)
        }

        let header = PackHeader{magic: Pack.Magic,
                                version: Pack.Version,
                                indexSize: cast(u32, indexSize),
                                producer: .producer,
                                key: .key,
                                sectionCount: cast(u32, sections.count),
                                resourceCount: cast(u32, entries.count),
                                partCount: cast(u32, parts.count),
                                chunkCount: cast(u32, chunks.count),
                                stringsSize: cast(u32, strings.count),
                                indexHash: Hash.xxHash64(index.toSlice())}

        var result: #returntype
        result.reserve(chunks.count ? chunks.backPtr().fileOffset + chunks.backPtr().storedSize : indexSize)
        appendRaw(ref result, header)
        result.add(index.toSlice())
        for chunk, i in chunks
        {
            result.resize(chunk.fileOffset)
            result.add(payloads[i].toSlice())
        }

        return result
    }

    // Writes the pack to the file `path`, replacing it.
    //
    // The pack is written to a temporary file of the same directory, then renamed, so that a
    // reader never sees it partly written.
    mtd save(path: string) fail
    {
        let bytes     = .finish()
        let temporary = Format.toString("%.%{X016}.tmp", path, Guid64.random().value)
        if let directory = Path.directoryName(path) where directory.count
        {
            try Directory.create(directory, true)
        }

        defer #fail catch File.delete(temporary)
        if try File.writeAllBytes(temporary, bytes.toSlice()) != bytes.count
        {
            fail Errors.InvalidFormatError{"the pack was not written whole"}
        }

        try File.move(path, temporary)
    }
}

private impl PackWriter
{
    // Returns `position` rounded up to the next chunk boundary.
    func alignUp(position: u64)->u64 => (position + Pack.Alignment - 1) & ~(Pack.Alignment - 1)

    // Stores `bytes` as one chunk, compressed when that makes it smaller.
    func addChunk(chunks: *Array!{PackChunkEntry}, payloads: *Array!{Array!{u8}}, bytes: [..] const u8)
    {
        var stored = Compress.Zstd.compress(bytes)
        var codec  = Codec.Zstd
        if stored.count >= bytes.count
        {
            stored.clear()
            stored.add(bytes)
            codec = .None
        }

        chunks.add({storedSize: cast(u32, stored.count), outputSize: cast(u32, bytes.count), codec: cast(u32, codec), hash: Hash.xxHash64(stored.toSlice())})
        payloads.add(#move stored)
    }
}

// The header and tables of a pack, parsed from the start of its file.
//
// A loader reads the first [[Core.Streaming.Pack.HeaderSize]] bytes, asks
// [[Core.Streaming.PackIndex.indexSize]] how many bytes the index needs, reads them, and parses
// them; [[Core.Streaming.PackIndex.load]] does it at once from a file.
struct PackIndex
{
    public readonly
    {
        producer: u64     // Identity of what wrote the pack.
        key:      u64     // Key of its content.
    }

    sections:    Array!{PackSectionEntry}
    resources:   Array!{PackResourceEntry}
    parts:       Array!{PackRange}
    chunks:      Array!{PackChunkEntry}
    chunkStarts: Array!{u64}                 // Offset of each chunk in its resource.
    strings:     Array!{u8}
    byName:      HashTable!{String, u32}
}

impl PackIndex
{
    // Returns how many bytes from the start of the file hold the index, given at least its first
    // [[Core.Streaming.Pack.HeaderSize]] bytes.
    //
    // Fails with [[Core.Errors.InvalidFormatError]] when `prefix` is shorter or is not a pack, and
    // with [[Core.Errors.UnsupportedFormatError]] when the pack has another format version.
    func indexSize(prefix: [..] const u8)->u64 fail
    {
        if prefix.count < Pack.HeaderSize
        {
            fail Errors.InvalidFormatError{"the pack header is truncated"}
        }

        let header = readRaw!{PackHeader}(prefix, 0)
        if header.magic != Pack.Magic
        {
            fail Errors.InvalidFormatError{"the file is not a pack"}
        }

        if header.version != Pack.Version
        {
            fail Errors.UnsupportedFormatError{"the pack has another format version"}
        }

        return header.indexSize
    }

    // Parses the index from a prefix of a pack holding at least
    // [[Core.Streaming.PackIndex.indexSize]] bytes.
    //
    // Fails when the header, a table or the hash of the index is not valid; the payload is not
    // read, each chunk is checked against its hash when it is read.
    func parse(prefix: [..] const u8)->PackIndex fail
    {
        let size = try indexSize(prefix)
        if prefix.count < size
        {
            fail Errors.InvalidFormatError{"the pack index is truncated"}
        }

        let header = readRaw!{PackHeader}(prefix, 0)
        let tables = cast(u64, header.sectionCount) * #sizeof(PackSectionEntry) +
                     cast(u64, header.resourceCount) * #sizeof(PackResourceEntry) +
                     cast(u64, header.partCount) * #sizeof(PackRange) +
                     cast(u64, header.chunkCount) * #sizeof(PackChunkEntry)
        if Pack.HeaderSize + tables + header.stringsSize != size
        {
            fail Errors.InvalidFormatError{"the pack tables do not match the index size"}
        }

        let index = prefix[Pack.HeaderSize until size]
        if Hash.xxHash64(index) != header.indexHash
        {
            fail Errors.InvalidFormatError{"the pack index is damaged"}
        }

        var result: #returntype
        result.producer = header.producer
        result.key      = header.key
        var offset = 0_u64
        for header.sectionCount
        {
            result.sections.add(readRaw!{PackSectionEntry}(index, offset))
            offset += #sizeof(PackSectionEntry)
        }

        for header.resourceCount
        {
            result.resources.add(readRaw!{PackResourceEntry}(index, offset))
            offset += #sizeof(PackResourceEntry)
        }

        for header.partCount
        {
            result.parts.add(readRaw!{PackRange}(index, offset))
            offset += #sizeof(PackRange)
        }

        for header.chunkCount
        {
            result.chunks.add(readRaw!{PackChunkEntry}(index, offset))
            offset += #sizeof(PackChunkEntry)
        }

        result.strings.add(index[offset to])
        try result.validate(size)
        return result
    }

    // Reads and parses the index of the pack file `path`.
    func load(path: string)->PackIndex fail
    {
        var stream = try File.openRead(path)
        var header: [Pack.HeaderSize] u8
        if not try stream.readExactAt(0, header)
        {
            fail Errors.InvalidFormatError{"the pack header is truncated"}
        }

        var bytes: Array!{u8}
        bytes.resize(try indexSize(header))
        if not try stream.readExactAt(0, bytes.toSlice())
        {
            fail Errors.InvalidFormatError{"the pack index is truncated"}
        }

        return try parse(bytes.toSlice())
    }

    // Returns the number of sections.
    mtd const sectionCount()->u32 => cast(u32, .sections.count)

    // Returns the kind of section `section`, as its producer chose it.
    mtd const sectionKind(section: u32)->u32 => .sections[section].kind

    // Returns the resources of section `section`, as a range of resource indices.
    mtd const sectionResources(section: u32)->{first: u32, count: u32}
    {
        let entry = .sections[section]
        return {entry.firstResource, entry.resourceCount}
    }

    // Returns the number of resources.
    mtd const resourceCount()->u32 => cast(u32, .resources.count)

    // Returns the index of resource `name`, or [[Core.Streaming.Pack.NoResource]] when the pack
    // has none of that name.
    mtd const find(name: string)->u32
    {
        let found = .byName.tryFind(name)
        return found ? found.value : Pack.NoResource
    }

    // Returns the name of resource `resource`.
    mtd const resourceName(resource: u32)->string
    {
        let entry = .resources[resource]
        return cast(string, .strings.toSlice()[entry.nameOffset until entry.nameOffset + entry.nameSize])
    }

    // Returns the descriptor of resource `resource`, as its producer wrote it; empty for none.
    mtd const descriptor(resource: u32)->[..] const u8
    {
        let entry = .resources[resource]
        return .strings.toSlice()[entry.descriptorOffset until entry.descriptorOffset + entry.descriptorSize]
    }

    // Returns the kind of the section of resource `resource`.
    mtd const resourceKind(resource: u32)->u32
    {
        for section in .sections where resource >= section.firstResource and resource - section.firstResource < section.resourceCount
        {
            return section.kind
        }

        return 0
    }

    // Returns the bytes of resource `resource` once decompressed.
    mtd const resourceSize(resource: u32)->u64 => .resources[resource].size

    // Returns the number of parts of resource `resource`.
    mtd const partCount(resource: u32)->u32 => .resources[resource].partCount

    // Returns where part `part` of resource `resource` lies in the resource.
    mtd const part(resource: u32, part: u32)->PackRange => .parts[.resources[resource].firstPart + part]

    // Returns the chunks of resource `resource`, as a range of chunk indices in resource order.
    mtd const resourceChunks(resource: u32)->{first: u32, count: u32}
    {
        let entry = .resources[resource]
        return {entry.firstChunk, entry.chunkCount}
    }

    // Returns the number of chunks of the pack.
    mtd const chunkCount()->u32 => cast(u32, .chunks.count)

    // Returns where chunk `chunk` is stored and what it holds.
    mtd const chunk(chunk: u32)->PackChunk
    {
        let entry = .chunks[chunk]
        return {entry.fileOffset, entry.storedSize, entry.outputSize, codecOf(entry.codec), .chunkStarts[chunk]}
    }

    // Returns the bytes of the file the pack spans.
    mtd const fileSize()->u64
    {
        if .chunks.isEmpty()
        {
            return Pack.HeaderSize
        }

        let last = .chunks.back()
        return last.fileOffset + last.storedSize
    }

    // Checks that `file` holds the whole pack this index was parsed from: its size, then the hash
    // of every chunk.
    //
    // Fails with [[Core.Errors.InvalidFormatError]] when the file is cut, longer than the pack, or
    // a chunk is damaged. Reading a range already checks the chunks it reads; a cache checks a
    // whole pack once before it copies it.
    mtd const verify(file: [..] const u8) fail
    {
        if file.count != .fileSize()
        {
            fail Errors.InvalidFormatError{"the pack file does not have the size of its index"}
        }

        for chunk in .chunks
        {
            if Hash.xxHash64(file[chunk.fileOffset until chunk.fileOffset + chunk.storedSize]) != chunk.hash
            {
                fail Errors.InvalidFormatError{"a pack chunk is damaged"}
            }
        }
    }
}

private impl PackIndex
{
    // Returns the codec of a stored chunk, whose value `validate` has checked.
    func codecOf(value: u32)->Codec
    {
        switch value
        {
        case 1:  return .Zstd
        case 2:  return .GDeflate
        case 3:  return .Kraken
        case 4:  return .BcPack
        default: return .None
        }
    }

    // Checks that every table entry lies within the others and the file, and indexes the names.
    mtd validate(indexSize: u64) fail
    {
        var nextResource = 0_u32
        for section in .sections
        {
            if section.firstResource != nextResource or section.resourceCount > .resources.count - section.firstResource
            {
                fail Errors.InvalidFormatError{"a pack section does not cover the resources in order"}
            }

            nextResource += section.resourceCount
        }

        if nextResource != .resources.count
        {
            fail Errors.InvalidFormatError{"a pack resource belongs to no section"}
        }

        var nextChunk = 0_u32
        var nextFile  = indexSize
        for entry, index in .resources
        {
            if entry.firstPart > .parts.count or entry.partCount > .parts.count - entry.firstPart or
               entry.firstChunk != nextChunk or entry.chunkCount > .chunks.count - entry.firstChunk or
               cast(u64, entry.nameOffset) + entry.nameSize > .strings.count or
               cast(u64, entry.descriptorOffset) + entry.descriptorSize > .strings.count
            {
                fail Errors.InvalidFormatError{"a pack resource lies outside its tables"}
            }

            for part in entry.firstPart until entry.firstPart + entry.partCount
            {
                let range = .parts[part]
                if range.offset > entry.size or range.size > entry.size - range.offset
                {
                    fail Errors.InvalidFormatError{"a pack part lies outside its resource"}
                }
            }

            var start = 0_u64
            for chunk in entry.firstChunk until entry.firstChunk + entry.chunkCount
            {
                let stored = .chunks[chunk]
                if stored.outputSize == 0 or stored.outputSize > Pack.ChunkSize or stored.fileOffset < nextFile or
                   stored.fileOffset % Pack.Alignment or stored.codec > cast(u32, Codec.BcPack)
                {
                    fail Errors.InvalidFormatError{"a pack chunk is not valid"}
                }

                .chunkStarts.add(start)
                start += stored.outputSize
                nextFile = stored.fileOffset + stored.storedSize
            }

            if start != entry.size
            {
                fail Errors.InvalidFormatError{"the chunks of a pack resource do not hold its size"}
            }

            nextChunk += entry.chunkCount
            .byName.add(String.from(.resourceName(cast(u32, index))), cast(u32, index))
        }

        if nextChunk != .chunks.count
        {
            fail Errors.InvalidFormatError{"a pack chunk belongs to no resource"}
        }
    }
}

// Serves the resources of one pack as an [[Core.Streaming.ISource]], reading its chunks through
// another source.
//
// The resource of a read is the name of a resource of the pack, its range counts bytes of that
// resource once decompressed, and its codec is `None`. Each batch becomes one batch of reads of
// the inner source, one read per range of consecutive chunks, into page-aligned staging memory the
// source keeps from one read to the next; as they complete, each chunk is checked against its hash
// and decompressed into the destination of its read, chunk by chunk, on the thread that completes
// it. Chunks start on [[Core.Streaming.Pack.Alignment]] boundaries, so an inner source that reads
// past the page cache can read them (see [[Core.Streaming.FileSourceOptions.direct]]). A read fails when its resource or range is not in the pack, a
// chunk is damaged, or its codec is one the CPU does not decompress (the codecs a platform
// storage stack decompresses in hardware).
//
// A source is opened in place, must not move once it has been given a read, and must outlive its
// reads: dropping it waits for them.
#[Swag.NoCopy]
struct PackSource
{
    index:    PackIndex
    path:     String
    inner:    maybe ISource
    queue:    CompletionQueue
    inFlight: AtomicValue!{u32}     // Reads given to the inner source and not yet completed.

    // Memory of the chunk reads, guarded by `mutex`: free blocks are kept up to the most bytes
    // that were in flight at once.
    mutex:         Mutex
    staging:       StagingArena
    stagingBytes:  u64
    stagingPeak:   u64
}

// One read of a [[Core.Streaming.PackSource]] and the read of its chunks.
#[Swag.NoDoc]
#[Swag.NoCopy]
struct PackRead
{
    stored:      Read
    outer:       maybe *Read
    completions: maybe *CompletionQueue
    firstChunk:  u32
    lastChunk:   u32
    block:       StagingBlock
}

impl PackSource
{
    // Serves the pack whose index is `index`, stored in resource `path` of `inner`, which must
    // outlive the source. Opens a source that has not been given a read yet.
    mtd open(index: PackIndex, path: string, inner: ISource)
    {
        .index = index
        .path  = String.from(path)
        .inner = inner
    }

    // Waits for the reads given to the inner source.
    mtd opDrop()
    {
        let source = me
        helpUntil(func|source|()->bool => source.inFlight.load() == 0 and source.queue.active.load() == 0)
    }

    // Returns the index of the pack.
    mtd const packIndex()->*const PackIndex => ref .index

    // Reads resource `name` whole, waiting for it.
    //
    // For callers that need a small resource now, such as a cache; a streaming owner reads through
    // a [[Core.Streaming.Loader]] instead.
    mtd readResource(name: string)->Array!{u8} fail
    {
        let found = .index.find(name)
        if found == Pack.NoResource
        {
            fail Errors.InvalidFormatError{"the pack has no such resource"}
        }

        var result: #returntype
        result.resize(.index.resourceSize(found))
        var read = Read{resource: String.from(name), size: result.count, outputSize: result.count, destination: result.toSlice()}
        var completions: CompletionQueue
        let reads: [1] *Read = [ref read]
        let source: ISource  = me
        source.submit(reads, ref completions)
        let queue = ref completions
        helpUntil(func|queue|()->bool
        {
            queue.mutex.lock()
            defer queue.mutex.unlock()
            return queue.reads.count != 0
        })
        helpUntil(func|queue|()->bool => queue.active.load() == 0)

        if read.failed
        {
            fail Errors.InvalidFormatError{"the pack resource could not be read"}
        }

        return result
    }
}

impl ISource for PackSource
{
    mtd impl decompresses(_: Codec)->bool => false

    mtd impl submit(reads: [..] *Read, completions: *CompletionQueue)
    {
        if not .queue.notify
        {
            let source = me
            .queue.notify = func|source|() { source.complete() }
        }

        var failed: Array!{*Read}
        var batch:  Array!{*Read}
        for read in reads
        {
            let resource = .index.find(read.resource)
            if resource == Pack.NoResource
            {
                read.setFailed("the pack has no such resource")
                failed.add(read)
                continue
            }

            let entry = .index.resources[resource]
            if read.codec != .None or read.offset > entry.size or read.size > entry.size - read.offset or not read.size or read.size > read.destination.count
            {
                read.setFailed("the range is outside the pack resource")
                failed.add(read)
                continue
            }

            // The chunks that hold the range, read as one span of the file.
            var first = entry.firstChunk
            var last  = entry.firstChunk + entry.chunkCount - 1
            while first < last and .index.chunkStarts[first + 1] <= read.offset
            {
                first += 1
            }

            while last > first and .index.chunkStarts[last] >= read.offset + read.size
            {
                last -= 1
            }

            let start = .index.chunks[first].fileOffset
            let end   = .index.chunks[last].fileOffset + .index.chunks[last].storedSize
            let job   = Memory.new!{PackRead}()
            job.outer       = read
            job.completions = completions
            job.firstChunk  = first
            job.lastChunk   = last
            job.block       = .takeStaging(end - start)
            with job.stored
            {
                .resource    = String.from(me.path)
                .offset      = start
                .size        = end - start
                .outputSize  = end - start
                .destination = job.block.bytes(job.block.capacity)
                .owner       = cast(*void, job)
            }

            batch.add(ref job.stored)
        }

        completions.push(failed.toSlice())
        if batch.count
        {
            discard .inFlight.add(cast(u32, batch.count))
            .inner!.submit(batch.toSlice(), ref .queue)
        }
    }
}

private impl PackSource
{
    // Returns a staging block for a span of `size` bytes.
    mtd takeStaging(size: u64)->StagingBlock
    {
        .mutex.lock()
        defer .mutex.unlock()
        let block = .staging.take(size)
        .stagingBytes += block.capacity
        .stagingPeak   = Math.max(.stagingPeak, .stagingBytes)
        return block
    }

    // Returns the staging block of a completed span.
    mtd giveStaging(block: StagingBlock)
    {
        .mutex.lock()
        defer .mutex.unlock()
        .stagingBytes -= block.capacity
        .staging.give(block)
        .staging.trim(.stagingPeak - .stagingBytes)
    }

    // Decompresses the chunk reads the inner source completed into their reads, and returns
    // those to their loaders.
    mtd complete()
    {
        var stored: Array!{*Read}
        .queue.take(ref stored)
        for read in stored
        {
            let job   = cast(*PackRead, unwrap read.owner)
            let outer = unwrap job.outer
            if read.failed
            {
                outer.setFailed(read.error)
            }
            else
            {
                catch .decompress(job) as e
                {
                    outer.setFailed(Errors.message(e))
                }
            }

            let outers: [1] *Read = [outer]
            let completions = unwrap job.completions
            .giveStaging(job.block)
            Memory.delete(job)
            discard .inFlight.sub(1)
            completions.push(outers)
        }
    }

    // Checks each chunk of a read and writes the part of it the read covers.
    mtd decompress(job: *PackRead) fail
    {
        let outer = unwrap job.outer
        let span  = .index.chunks[job.firstChunk].fileOffset
        let first = outer.offset
        let end   = outer.offset + outer.size
        var inflated: Array!{u8}
        for chunk in job.firstChunk to job.lastChunk
        {
            let entry  = .index.chunks[chunk]
            let bytes  = job.block.bytes(job.stored.size)[entry.fileOffset - span until entry.fileOffset - span + entry.storedSize]
            if Hash.xxHash64(bytes) != entry.hash
            {
                fail Errors.InvalidFormatError{"a pack chunk is damaged"}
            }

            // The part of the chunk the read covers, in the resource and in the chunk.
            let start = .index.chunkStarts[chunk]
            let low   = Math.max(start, first)
            let high  = Math.min(start + entry.outputSize, end)
            var target = outer.destination[low - first until high - first]
            switch PackIndex.codecOf(entry.codec)
            {
            case .None:
                if entry.storedSize != entry.outputSize
                {
                    fail Errors.InvalidFormatError{"a stored pack chunk does not have its output size"}
                }

                Memory.copy(target.buffer, bytes.buffer + (low - start), target.count)

            case .Zstd:
                if low == start and high == start + entry.outputSize
                {
                    if try Compress.Zstd.decompressInto(target, bytes) != target.count
                    {
                        fail Errors.InvalidFormatError{"a pack chunk does not have its output size"}
                    }
                }
                else
                {
                    inflated = try Compress.Zstd.decompress(bytes, entry.outputSize)
                    if inflated.count != entry.outputSize
                    {
                        fail Errors.InvalidFormatError{"a pack chunk does not have its output size"}
                    }

                    Memory.copy(target.buffer, unwrap inflated.buffer + (low - start), target.count)
                }

            default:
                fail Errors.UnsupportedFormatError{"the pack chunk codec is decompressed only by a platform storage stack"}
            }
        }
    }
}
