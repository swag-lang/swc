#global public
#global namespace Streaming.Pack

using Swag, Core, Prism.Streaming

// Builds a pack in memory: its resources, grouped by section, then its chunked payload.
//
// Each resource is given whole, as its parts. A part that does not fit in the chunk being filled
// starts a new chunk, so a range made of whole parts reads only its own chunks, while small parts,
// such as the tail of a texture, share one. Each chunk is stored as Zstandard when that makes it
// smaller, as it is otherwise.
struct Writer
{
    producer:  u64
    key:       u64
    resources: Array!{WriterResource}
    names:     HashTable!{String, u32}
}

// A named resource for [[Prism.Streaming.Pack.Writer.addBatch]]. The caller
// keeps the parts and descriptor alive until the call returns.
struct ResourceInput
{
    public
    {
        kind:       u32        // Section kind.
        name:       String     // Unique name within the pack.
        parts:      [..] const ([..] const u8) = []     // Ordered payload slices.
        descriptor: [..] const u8 = []     // Optional bytes stored in the index.

        // The writer reads the parts where the caller holds them instead of copying them. The
        // caller then keeps them unchanged until the pack is finished.
        borrow: bool = false
    }
}

#[Swag.NoDoc]
struct WriterResource
{
    kind:           u32
    name:           String
    descriptor:     Array!{u8}
    parts:          Array!{u64}     // Size of each part.
    bytes:          Array!{u8}      // The parts, one after the other.
    borrowed:       Array!{#type [..] const u8}     // The parts whose bytes stay with the caller, instead of `bytes`.
    rawPrefixParts: u64             // Zero for ordinary storage, otherwise the parts read together before the individual raw parts.
}

internal struct ChunkInput
{
    bytes: [..] const u8
    raw:   bool
}

// A finalized layout. Chunks stored as raw bytes still borrow the writer's resource storage.
#[Swag.NoDoc]
internal struct PreparedPack
{
    producer:  u64
    key:       u64
    size:      u64
    indexSize: u64
    sections:  Array!{SectionEntry}
    resources: Array!{ResourceEntry}
    parts:     Array!{Range}
    chunks:    Array!{ChunkEntry}
    strings:   Array!{u8}
    inputs:    Array!{ChunkInput}
    payloads:  Array!{Array!{u8}}
    stitched:  Array!{Array!{u8}}     // Chunks made of several borrowed parts, joined for the layout.
}

impl Writer
{
    // Creates a writer of a pack made by `producer`, whose content has `key`.
    //
    // `producer` identifies what wrote the pack and the layout of its resources, `key` the inputs
    // its content was computed from; a reader checks both.
    func create(producer, key: u64)->Writer => {producer: producer, key: key}

    // Adds resource `name` of section `kind`, made of `parts` in order, described by
    // `descriptor`.
    //
    // The descriptor is stored in the index, so that a reader plans its reads of the parts from the
    // index alone, as the dimensions and format of a texture let it choose its levels. Names are
    // unique in a pack; adding a name again replaces its resource.
    mtd add(kind: u32, name: string, parts: [..] const ([..] const u8), descriptor: [..] const u8 = [])
    {
        var resource = prepare(kind, name, parts, descriptor, true)
        .storeResource(ref resource)
    }

    // Stores upload-ready bytes. The first parts form one read, and each later part starts its own read.
    internal mtd addRaw(kind: u32, name: string, parts: [..] const ([..] const u8), descriptor: [..] const u8, prefixParts: u64)
    {
        Swag.assert(prefixParts > 0 and prefixParts <= parts.count)
        var resource = prepare(kind, name, parts, descriptor, true)
        resource.rawPrefixParts = prefixParts
        .storeResource(ref resource)
    }

    // As [[add]] for parts that stay with the caller, unchanged until the pack is finished, so that
    // a large cooked resource is not held a second time by its writer.
    internal mtd addBorrowed(kind: u32, name: string, parts: [..] const ([..] const u8), descriptor: [..] const u8 = [])
    {
        var resource = borrow(kind, name, parts, descriptor)
        .storeResource(ref resource)
    }

    // As [[addRaw]] for parts that stay with the caller, as [[addBorrowed]] keeps them.
    internal mtd addRawBorrowed(kind: u32, name: string, parts: [..] const ([..] const u8), descriptor: [..] const u8, prefixParts: u64)
    {
        Swag.assert(prefixParts > 0 and prefixParts <= parts.count)
        var resource = borrow(kind, name, parts, descriptor)
        resource.rawPrefixParts = prefixParts
        .storeResource(ref resource)
    }

    private func borrow(kind: u32, name: string, parts: [..] const ([..] const u8), descriptor: [..] const u8)->WriterResource
    {
        var resource = WriterResource{kind: kind, name: String.from(name)}
        resource.descriptor.add(descriptor)
        resource.parts.reserve(parts.count)
        resource.borrowed.reserve(parts.count)
        for part in parts
        {
            resource.parts.add(part.count)
            resource.borrowed.add(part)
        }

        return resource
    }

    // Copies the resources of `inputs` in parallel and registers them in input
    // order. As with repeated calls to [[Prism.Streaming.Pack.Writer.add]],
    // the last occurrence of a name replaces its earlier content.
    mtd addBatch(inputs: [..] const ResourceInput)
    {
        var pending: Array!{WriterResource}
        pending.resize(inputs.count)
        let output = pending.storage()
        parallel for |inputs, output| index in inputs.count
        {
            let input = ref inputs[index]
            if input.borrow
            {
                output[index] = borrow(input.kind, input.name.toString(), input.parts, input.descriptor)
                continue
            }

            output[index] = prepare(input.kind, input.name.toString(), input.parts, input.descriptor, false)
        }

        for ref resource in pending
        {
            .storeResource(resource)
        }
    }

    private func prepare(kind: u32, name: string, parts: [..] const ([..] const u8), descriptor: [..] const u8, split: bool)->WriterResource
    {
        var resource = WriterResource{kind: kind, name: String.from(name)}
        resource.descriptor.add(descriptor)

        // A cluster page or mip chain already knows the size of every part.
        // Allocate its contiguous payload once before copying the first slice.
        if parts.count > 1
        {
            var total = 0_u64
            for part in parts
            {
                total += part.count
            }

            resource.parts.reserve(parts.count)
            resource.bytes.reserve(total)
        }

        for part in parts
        {
            resource.parts.add(part.count)

            // A single mesh level or large mip can dominate the chain.
            // Batched resources already have outer parallelism.
            const Run = 256_u64 * 1024
            if not split or part.count < 4 * Run or part.count > Swag.U32.Max
            {
                resource.bytes.add(part)
                continue
            }

            let output = resource.bytes.emplaceAddress(cast(u32, part.count))
            parallel for |part, output| run in (part.count + Run - 1) / Run
            {
                let first = run * Run
                Memory.copy(output + first, part.buffer + first, Math.min(Run, part.count - first))
            }
        }

        return resource
    }

    private mtd storeResource(resource: *WriterResource)
    {
        let name = resource.name.toString()
        if let found = .names.tryFind(name)
        {
            .resources[found.value] = #move deref resource
            return
        }

        .names.add(String.from(name), cast(u32, .resources.count))
        .resources.add(#move deref resource)
    }

    // Returns the bytes of the pack file.
    mtd finish()->Array!{u8}
    {
        let pack = .prepare()
        return pack.toBytes()
    }

    internal mtd const prepare()->PreparedPack
        where result from me
    {
        // Sections follow their kinds in increasing order, and resources the order they were
        // added within a section.
        // A batch of mesh clusters is already in section order. Inspect
        // the final kinds because replacing a resource can change its kind.
        var order: Array!{u32}
        var previous   = 0_u32
        var ordered    = true
        var partCount  = 0_u64
        var stringSize = 0_u64
        for resource in .resources
        {
            ordered    = ordered and previous <= resource.kind
            previous   = resource.kind
            partCount  += resource.parts.count
            stringSize += resource.name.count + resource.descriptor.count
        }

        if not ordered
        {
            order.reserve(.resources.count)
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
        }

        var sections: Array!{SectionEntry}
        var entries:  Array!{ResourceEntry}
        var parts:    Array!{Range}
        var inputs:   Array!{ChunkInput}
        var strings:  Array!{u8}
        var stitched: Array!{Array!{u8}}
        entries.reserve(.resources.count)
        parts.reserve(partCount)
        strings.reserve(stringSize)
        for index in .resources.count
        {
            let resource = ref .resources[ordered ? index : order[index]]
            var total    = resource.bytes.count
            for part in resource.borrowed
            {
                total += part.count
            }

            if sections.isEmpty() or sections.backPtr().kind != resource.kind
            {
                sections.add({kind: resource.kind, firstResource: cast(u32, entries.count)})
            }

            sections.backPtr().resourceCount += 1
            var entry = ResourceEntry{nameOffset: cast(u32, strings.count),
                                      nameSize: cast(u32, resource.name.count),
                                      descriptorOffset: cast(u32, strings.count + resource.name.count),
                                      descriptorSize: cast(u32, resource.descriptor.count),
                                      firstPart: cast(u32, parts.count),
                                      partCount: cast(u32, resource.parts.count),
                                      firstChunk: cast(u32, inputs.count),
                                      size: total}
            strings.add(resource.name.toSlice())
            strings.add(resource.descriptor.toSlice())

            // Raw ranges start on their own chunk; only full chunks can precede another
            // chunk within the same raw range, keeping its bytes contiguous in the file.
            let raw        = resource.rawPrefixParts != 0
            var offset     = 0_u64
            var chunkStart = 0_u64
            for size, partIndex in resource.parts
            {
                parts.add({offset, size})
                let newRange = raw ? partIndex >= resource.rawPrefixParts : offset - chunkStart + size > ChunkSize
                if newRange and offset > chunkStart
                {
                    inputs.add({chunkBytes(resource, chunkStart, offset, ref stitched), raw})
                    chunkStart = offset
                }

                offset += size
                while offset - chunkStart > ChunkSize
                {
                    inputs.add({chunkBytes(resource, chunkStart, chunkStart + ChunkSize, ref stitched), raw})
                    chunkStart += ChunkSize
                }
            }

            if offset > chunkStart
            {
                inputs.add({chunkBytes(resource, chunkStart, offset, ref stitched), raw})
            }

            entry.chunkCount = cast(u32, inputs.count) - entry.firstChunk
            entries.add(entry)
        }

        // Resource storage stays fixed until assembly. Assign slots before
        // compression so worker completion order cannot change the file.
        var chunks:   Array!{ChunkEntry}
        var payloads: Array!{Array!{u8}}
        chunks.resize(inputs.count)
        payloads.resize(inputs.count)
        let sources = inputs.toSlice()
        let table   = chunks.storage()
        let encoded = payloads.storage()
        parallel for |sources, table, encoded| i in inputs.count
        {
            storePackChunk(ref table[i], ref encoded[i], sources[i].bytes, sources[i].raw)
        }

        // Compute final offsets from exact stored sizes before admitting the file to its destination.
        let indexSize = HeaderSize + sections.count * #sizeof(SectionEntry) + entries.count * #sizeof(ResourceEntry) +
                        parts.count * #sizeof(Range) + chunks.count * #sizeof(ChunkEntry) + strings.count
        var position = alignPackChunk(indexSize)
        for ref chunk in chunks
        {
            chunk.fileOffset = position
            position         = alignPackChunk(position + chunk.storedSize)
        }

        let size = chunks.count ? chunks.backPtr().fileOffset + chunks.backPtr().storedSize : indexSize
        return {producer: .producer, key: .key, size: size, indexSize: indexSize,
                sections: #move sections, resources: #move entries, parts: #move parts,
                chunks: #move chunks, strings: #move strings, inputs: #move inputs, payloads: #move payloads,
                stitched: #move stitched}
    }

    // Returns the bytes from `first` to `end` of `resource`. A range over several borrowed parts is
    // joined in `stitched`, which the layout keeps.
    private func chunkBytes(resource: *const WriterResource, first, end: u64, stitched: *Array!{Array!{u8}})->[..] const u8
    {
        if resource.borrowed.isEmpty()
        {
            return resource.bytes.toSlice()[first until end]
        }

        var joined: Array!{u8}
        var offset = 0_u64
        for part in resource.borrowed
        {
            let next = offset + part.count
            if next > first and offset < end
            {
                if offset <= first and end <= next
                {
                    return part[first - offset until end - offset]
                }

                if joined.isEmpty()
                {
                    joined.reserve(end - first)
                }

                joined.add(part[Math.max(first, offset) - offset until Math.min(end, next) - offset])
            }

            offset = next
        }

        stitched.add(#move joined)
        return stitched.backPtr().toSlice()
    }

    // Writes the pack to the file `path`, replacing it.
    //
    // The pack is written to a temporary file of the same directory, then renamed, so that a
    // reader never sees it partly written.
    mtd save(path: string) fail
    {
        let pack = .prepare()
        if let directory = Path.directoryName(path) where directory.count
        {
            try Directory.create(directory, true)
        }

        var staged = File.stage(path)
        try pack.writeFile(staged.path.toString())

        // A pack is cooked again when it is lost or damaged: its index is hashed.
        try staged.commit(durable: false)
    }
}

internal impl PreparedPack
{
    private mtd const appendIndex(bytes: *Array!{u8})
    {
        appendPackIndex(bytes, .indexSize, .producer, .key, .sections.toSlice(), .resources.toSlice(),
                        .parts.toSlice(), .chunks.toSlice(), .strings.toSlice())
    }

    private mtd const chunkData(index: u64)->[..] const u8
        where result from me
    {
        let payload = ref .payloads[index]
        return payload.isEmpty() ? .inputs[index].bytes : payload.toSlice()
    }

    mtd const toBytes()->Array!{u8}
    {
        var result: #returntype
        result.reserve(.size)
        .appendIndex(ref result)
        if .chunks.count < 32
        {
            for ref chunk, i in .chunks
            {
                result.resize(chunk.fileOffset)
                result.add(.chunkData(i))
            }

            return result
        }

        // Each worker owns a chunk and its leading alignment gap. The
        // final chunk ends exactly at the file size without trailing padding.
        for ref chunk in .chunks
        {
            let size = chunk.fileOffset + chunk.storedSize - result.count
            discard result.emplaceAddress(cast(u32, size))
        }

        let table     = .chunks.storage()
        let encoded   = .payloads.storage()
        let sources   = .inputs.toSlice()
        let output    = result.storage()
        let indexSize = .indexSize
        parallel for |table, encoded, sources, output, indexSize| i in .chunks.count
        {
            let start  = i ? table[i - 1].fileOffset + table[i - 1].storedSize : indexSize
            let offset = table[i].fileOffset
            Memory.set(output + start, 0, offset - start)
            let bytes = encoded[i].isEmpty() ? sources[i].bytes : encoded[i].toSlice()
            Memory.copy(output + offset, bytes.buffer, bytes.count)
        }

        return result
    }

    // Write the same index, alignment gaps and chunks without a contiguous copy of the pack.
    mtd const writeFile(path: string) fail
    {
        var index: Array!{u8}
        index.reserve(.indexSize)
        .appendIndex(ref index)

        var spans: Array!{#type [..] const u8}
        spans.reserve(1 + .chunks.count * 2)
        spans.add(index.toSlice())
        var padding: [Alignment] u8
        var position = .indexSize
        for ref chunk, i in .chunks
        {
            if chunk.fileOffset > position
            {
                spans.add(padding[until chunk.fileOffset - position])
            }

            spans.add(.chunkData(i))
            position = chunk.fileOffset + chunk.storedSize
        }

        try File.writeAllSpans(path, spans.toSlice())
    }
}

// Appends to `bytes` the header and the tables of a pack, which make its index of `indexSize` bytes.
internal func appendPackIndex(bytes: *Array!{u8}, indexSize: u64, producer, key: u64, sections: [..] const SectionEntry,
                              resources: [..] const ResourceEntry, parts: [..] const Range,
                              chunks: [..] const ChunkEntry, strings: [..] const u8)
{
    bytes.resize(HeaderSize)
    bytes.add(cast([..] const u8, sections))
    bytes.add(cast([..] const u8, resources))
    bytes.add(cast([..] const u8, parts))
    bytes.add(cast([..] const u8, chunks))
    bytes.add(strings)
    let header = Header{magic: Magic,
                        version: Version,
                        indexSize: cast(u32, indexSize),
                        producer: producer,
                        key: key,
                        sectionCount: cast(u32, sections.count),
                        resourceCount: cast(u32, resources.count),
                        partCount: cast(u32, parts.count),
                        chunkCount: cast(u32, chunks.count),
                        stringsSize: cast(u32, strings.count),
                        indexHash: Hash.xxHash64(bytes.toSlice()[HeaderSize to])}
    Memory.copy(bytes.storage(), ref header, HeaderSize)
}

// Returns `position` rounded up to the next chunk boundary.
internal func alignPackChunk(position: u64)->u64 => (position + Alignment - 1) & ~(Alignment - 1)

// Keep an encoded buffer only when it saves space. Raw chunks borrow
// the original resource bytes for both hashing and assembly.
internal func storePackChunk(chunk: *ChunkEntry, payload: *Array!{u8}, bytes: [..] const u8, raw: bool)
{
    chunk.outputSize = cast(u32, bytes.count)
    if not raw
    {
        var stored = Compress.Zstd.compress(bytes)
        if stored.count < bytes.count
        {
            chunk.storedSize = cast(u32, stored.count)
            chunk.codec      = cast(u32, Codec.Zstd)
            chunk.hash       = Hash.xxHash64(stored.toSlice())
            deref payload    = #move stored
            return
        }
    }

    chunk.storedSize = chunk.outputSize
    chunk.codec      = cast(u32, Codec.None)
    chunk.hash       = Hash.xxHash64(bytes)
}
