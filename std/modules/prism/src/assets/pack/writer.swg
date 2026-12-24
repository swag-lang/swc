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
        kind:       u32                         // Section kind.
        name:       String                      // Unique name within the pack.
        parts:      [..] const ([..] const u8) = []     // Ordered payload slices.
        descriptor: [..] const u8      = []     // Optional bytes stored in the index.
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
    rawPrefixParts: u64             // Zero for ordinary storage, otherwise the parts read together before the individual raw parts.
}

private struct ChunkInput
{
    bytes: [..] const u8
    raw:   bool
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
    mtd finish()->Array!{u8} => .finishReserved(null)

    // The compressed size is exact only after laying out the chunks. Let a bounded
    // destination charge that size before allocating the final contiguous file.
    internal mtd finishReserved(reserve: maybe func||(u64)->bool)->Array!{u8}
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
        entries.reserve(.resources.count)
        parts.reserve(partCount)
        strings.reserve(stringSize)
        for index in .resources.count
        {
            let resource = ref .resources[ordered ? index : order[index]]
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
                                      size: resource.bytes.count}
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
                    inputs.add({resource.bytes.toSlice()[chunkStart until offset], raw})
                    chunkStart = offset
                }

                offset += size
                while offset - chunkStart > ChunkSize
                {
                    inputs.add({resource.bytes.toSlice()[chunkStart until chunkStart + ChunkSize], raw})
                    chunkStart += ChunkSize
                }
            }

            if offset > chunkStart
            {
                inputs.add({resource.bytes.toSlice()[chunkStart until offset], raw})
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
            storeChunk(ref table[i], ref encoded[i], sources[i])
        }

        // Compute final offsets before copying the tables. Even a pack with
        // thousands of small clusters needs only one copy of each table.
        let sectionBytes  = Swag.makeSlice(cast([*] const u8, sections.storage()), sections.count * #sizeof(SectionEntry))
        let resourceBytes = Swag.makeSlice(cast([*] const u8, entries.storage()), entries.count * #sizeof(ResourceEntry))
        let partBytes     = Swag.makeSlice(cast([*] const u8, parts.storage()), parts.count * #sizeof(Range))
        let chunkBytes    = Swag.makeSlice(cast([*] const u8, chunks.storage()), chunks.count * #sizeof(ChunkEntry))
        let indexSize     = HeaderSize + sectionBytes.count + resourceBytes.count + partBytes.count + chunkBytes.count + strings.count
        var position      = alignUp(indexSize)
        for ref chunk in chunks
        {
            chunk.fileOffset = position
            position         = alignUp(position + chunk.storedSize)
        }

        let fileSize = chunks.count ? chunks.backPtr().fileOffset + chunks.backPtr().storedSize : indexSize
        if reserve and not reserve(fileSize)
        {
            return {}
        }

        var result: #returntype
        result.reserve(fileSize)
        result.resize(HeaderSize)
        result.add(sectionBytes)
        result.add(resourceBytes)
        result.add(partBytes)
        result.add(chunkBytes)
        result.add(strings.toSlice())
        let header = Header{magic: Magic,
                            version: Version,
                            indexSize: cast(u32, indexSize),
                            producer: .producer,
                            key: .key,
                            sectionCount: cast(u32, sections.count),
                            resourceCount: cast(u32, entries.count),
                            partCount: cast(u32, parts.count),
                            chunkCount: cast(u32, chunks.count),
                            stringsSize: cast(u32, strings.count),
                            indexHash: Hash.xxHash64(result.toSlice()[HeaderSize to])}

        Memory.copy(result.storage(), ref header, HeaderSize)
        if chunks.count < 32
        {
            for chunk, i in chunks
            {
                result.resize(chunk.fileOffset)
                result.add(payloads[i].isEmpty() ? sources[i].bytes : payloads[i].toSlice())
            }

            return result
        }

        // Each worker owns a chunk and its leading alignment gap. The
        // final chunk ends exactly at the file size without trailing padding.
        for chunk in chunks
        {
            let size = chunk.fileOffset + chunk.storedSize - result.count
            discard result.emplaceAddress(cast(u32, size))
        }

        let output = result.storage()
        parallel for |table, encoded, sources, output, indexSize| i in chunks.count
        {
            let start  = i ? table[i - 1].fileOffset + table[i - 1].storedSize : indexSize
            let offset = table[i].fileOffset
            Memory.set(output + start, 0, offset - start)
            let bytes = encoded[i].isEmpty() ? sources[i].bytes : encoded[i].toSlice()
            Memory.copy(output + offset, bytes.buffer, bytes.count)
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

private impl Writer
{
    // Returns `position` rounded up to the next chunk boundary.
    func alignUp(position: u64)->u64 => (position + Alignment - 1) & ~(Alignment - 1)

    // Keep an encoded buffer only when it saves space. Raw chunks borrow
    // the original resource bytes for both hashing and assembly.
    func storeChunk(chunk: *ChunkEntry, payload: *Array!{u8}, input: ChunkInput)
    {
        let bytes = input.bytes
        chunk.outputSize = cast(u32, bytes.count)
        if not input.raw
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
}
