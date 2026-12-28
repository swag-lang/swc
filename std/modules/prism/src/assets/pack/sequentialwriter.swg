#global internal
#global namespace Streaming.Pack

using Core, Core.Math, Core.Errors

// Spool compressed payloads as resources arrive. Only the index grows in memory.
#[Swag.NoCopy]
struct SequentialWriter
{
    staged:    File.StagedFile
    payload:   File.FileStream
    sections:  Array!{SectionEntry}
    resources: Array!{ResourceEntry}
    parts:     Array!{Range}
    chunks:    Array!{ChunkEntry}
    strings:   Array!{u8}
    failed:    bool
}

impl SequentialWriter
{
    func create(path: string)->SequentialWriter fail
    {
        let target = try Path.absolute(path)
        if let directory = Path.directoryName(target) where directory.count
        {
            try Directory.create(directory, true)
        }

        var writer: #returntype
        writer.staged  = File.stage(target)
        writer.payload = try File.open(writer.staged.path.toString(), .CreateNew, .ReadWrite, .Zero)
        return writer
    }

    mtd opDrop() => .payload.close()

    private mtd const indexSize()->u64
    {
        return HeaderSize + .sections.count * #sizeof(SectionEntry) + .resources.count * #sizeof(ResourceEntry) +
               .parts.count * #sizeof(Range) + .chunks.count * #sizeof(ChunkEntry) + .strings.count
    }

    // The caller supplies distinct names and contiguous sections in increasing kind order.
    mtd add(kind: u32, name: string, bytes: [..] const u8, descriptor: [..] const u8 = []) fail
    {
        if .failed or not .payload.canWrite or not bytes.count
        {
            fail BadParameterError{"the sequential pack writer cannot add a resource"}
        }

        let newSection = .sections.isEmpty() or .sections.backPtr().kind < kind
        let chunkCount = (bytes.count - 1) / ChunkSize + 1
        let extra      = #sizeof(ResourceEntry) + #sizeof(Range) + (newSection ? #sizeof(SectionEntry) : 0)
        if name.count > Swag.U32.Max or
           descriptor.count > Swag.U32.Max or
           chunkCount > Swag.U32.Max / #sizeof(ChunkEntry) or
           .indexSize() + name.count + descriptor.count + chunkCount * #sizeof(ChunkEntry) + extra > Swag.U32.Max
        {
            fail BadParameterError{"the sequential pack index exceeds its format limit"}
        }

        if newSection
        {
            .sections.add({kind: kind, firstResource: cast(u32, .resources.count)})
        }

        Swag.assert(.sections.backPtr().kind == kind)
        .sections.backPtr().resourceCount += 1
        .resources.add({nameOffset: cast(u32, .strings.count), nameSize: cast(u32, name.count),
                        descriptorOffset: cast(u32, .strings.count + name.count), descriptorSize: cast(u32, descriptor.count),
                        firstPart: cast(u32, .parts.count),
                        partCount: 1, firstChunk: cast(u32, .chunks.count), chunkCount: cast(u32, chunkCount), size: bytes.count})
        .parts.add({0, bytes.count})
        .strings.add(cast([..] const u8, name))
        .strings.add(descriptor)

        .failed = true
        try .payload.seek(.End, 0)
        for index in chunkCount
        {
            let start = index * ChunkSize
            let input = bytes[start until Math.min(start + ChunkSize, bytes.count)]
            var chunk:   ChunkEntry
            var encoded: Array!{u8}
            storePackChunk(ref chunk, ref encoded, input, false)
            try .payload.writeAll(encoded.isEmpty() ? input : encoded.toSlice())
            .chunks.add(chunk)
        }

        .failed = false
    }

    mtd publish(producer, key: u64) fail
    {
        if .failed or not .payload.canWrite or .resources.isEmpty()
        {
            fail BadParameterError{"the sequential pack writer has no complete pack to publish"}
        }

        let size = .indexSize()
        var at   = alignPackChunk(size)
        for ref chunk in .chunks
        {
            chunk.fileOffset = at
            at = alignPackChunk(at + chunk.storedSize)
        }

        var index: Array!{u8}
        index.reserve(size)
        index.resize(HeaderSize)
        index.add(cast([..] const u8, .sections.toSlice()))
        index.add(cast([..] const u8, .resources.toSlice()))
        index.add(cast([..] const u8, .parts.toSlice()))
        index.add(cast([..] const u8, .chunks.toSlice()))
        index.add(.strings.toSlice())
        let header = Header{magic: Magic, version: Version, indexSize: cast(u32, size), producer, key,
                            sectionCount: cast(u32, .sections.count), resourceCount: cast(u32, .resources.count),
                            partCount: cast(u32, .parts.count), chunkCount: cast(u32, .chunks.count),
                            stringsSize: cast(u32, .strings.count), indexHash: Hash.xxHash64(index.toSlice()[HeaderSize to])}
        Memory.copy(index.storage(), ref header, HeaderSize)

        var staged = File.stage(.staged.target.toString())
        var output = try File.open(staged.path.toString(), .CreateNew, .Write, .Zero)
        try output.writeAll(index.toSlice())
        try .payload.seek(.Begin, 0)
        var buffer: [ChunkSize] u8
        for chunk in .chunks
        {
            let bytes = buffer[until chunk.storedSize]
            if not try .payload.readExact(bytes)
            {
                fail InvalidFormatError{"the sequential pack spool was truncated"}
            }

            try output.writeAllAt(chunk.fileOffset, bytes)
        }

        try output.flush()
        output.close()
        try staged.commit(durable: false)
        .payload.close()
    }
}
