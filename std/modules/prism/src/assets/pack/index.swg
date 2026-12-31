#global #[Swag.StrictSafety]
#global public
#global namespace Streaming.Pack

using Swag, Core, Prism.Streaming

// The header and tables of a pack, parsed from the start of its file.
//
// A loader reads the first [[Prism.Streaming.Pack.HeaderSize]] bytes, asks
// [[Prism.Streaming.Pack.Index.indexSize]] how many bytes the index needs, reads them, and parses
// them; [[Prism.Streaming.Pack.Index.load]] does it at once from a file.
struct Index
{
    public readonly
    {
        producer: u64     // Identity of what wrote the pack.
        key:      u64     // Key of its content.
    }

    sections:    Array!{SectionEntry}
    resources:   Array!{ResourceEntry}
    parts:       Array!{Range}
    chunks:      Array!{ChunkEntry}
    compact:     bool           // Local compact files store consecutive chunks without device padding.
    chunkStarts: Array!{u64}     // Offset of each chunk in its resource.
    strings:     Array!{u8}
    byName:      Array!{u32}     // One-based resource indices. Names stay in the immutable string table.
}

impl Index
{
    // Returns how many bytes from the start of the file hold the index, given at least its first
    // [[Prism.Streaming.Pack.HeaderSize]] bytes.
    //
    // Fails with [[Core.Errors.InvalidFormatError]] when `prefix` is shorter or is not a pack, and
    // with [[Core.Errors.UnsupportedFormatError]] when the pack has another format version.
    func indexSize(prefix: [..] const u8)->u64 fail
    {
        if prefix.count < HeaderSize
        {
            fail Errors.InvalidFormatError{"the pack header is truncated"}
        }

        let header = readRaw!{Header}(prefix, 0)
        if header.magic != Magic
        {
            fail Errors.InvalidFormatError{"the file is not a pack"}
        }

        if header.version != Version
        {
            fail Errors.UnsupportedFormatError{"the pack has another format version"}
        }

        return header.indexSize
    }

    // Parses the index from a prefix of a pack holding at least
    // [[Prism.Streaming.Pack.Index.indexSize]] bytes.
    //
    // Fails when the header, a table or the hash of the index is not valid; the payload is not
    // read, each chunk is checked against its hash when it is read.
    func parse(prefix: [..] const u8)->Index fail
    {
        let size = try indexSize(prefix)
        if prefix.count < size
        {
            fail Errors.InvalidFormatError{"the pack index is truncated"}
        }

        let header = readRaw!{Header}(prefix, 0)
        let tables = cast(u64, header.sectionCount) * #sizeof(SectionEntry) +
                     cast(u64, header.resourceCount) * #sizeof(ResourceEntry) +
                     cast(u64, header.partCount) * #sizeof(Range) +
                     cast(u64, header.chunkCount) * #sizeof(ChunkEntry)
        if HeaderSize + tables + header.stringsSize != size
        {
            fail Errors.InvalidFormatError{"the pack tables do not match the index size"}
        }

        let index = prefix[HeaderSize until size]
        if Hash.xxHash64(index) != header.indexHash
        {
            fail Errors.InvalidFormatError{"the pack index is damaged"}
        }

        var result: #returntype
        result.producer = header.producer
        result.key      = header.key
        result.compact  = header.reserved == CompactPackMarker
        // The validated table sizes are exact. These arrays live as long as the mounted pack.
        result.sections.reserve(header.sectionCount)
        result.resources.reserve(header.resourceCount)
        result.parts.reserve(header.partCount)
        result.chunks.reserve(header.chunkCount)
        var offset = 0_u64
        for _ in header.sectionCount
        {
            result.sections.add(readRaw!{SectionEntry}(index, offset))
            offset += #sizeof(SectionEntry)
        }

        for _ in header.resourceCount
        {
            result.resources.add(readRaw!{ResourceEntry}(index, offset))
            offset += #sizeof(ResourceEntry)
        }

        for _ in header.partCount
        {
            result.parts.add(readRaw!{Range}(index, offset))
            offset += #sizeof(Range)
        }

        for _ in header.chunkCount
        {
            result.chunks.add(readRaw!{ChunkEntry}(index, offset))
            offset += #sizeof(ChunkEntry)
        }

        result.strings.add(index[offset to])
        try result.validate(size)
        return result
    }

    // Reads and parses the index of the pack file `path`.
    func load(path: string)->Index fail
    {
        let bytes = try readPrefix(path)
        return try parse(bytes.toSlice())
    }

    internal func readPrefix(path: string, limit = Swag.U64.Max)->Array!{u8} fail
    {
        // A publisher may still hold the rename handle when the pack becomes visible.
        var stream = try File.open(path, .Open, .Read, .Read | .Delete)
        var header: [HeaderSize] u8
        if not try stream.readExactAt(0, header)
        {
            fail Errors.InvalidFormatError{"the pack header is truncated"}
        }

        let size = try indexSize(header)
        if size > limit
        {
            fail Errors.InvalidFormatError{"the pack index exceeds its size limit"}
        }

        var bytes: Array!{u8}
        bytes.resize(size)
        if not try stream.readExactAt(0, bytes.toSlice())
        {
            fail Errors.InvalidFormatError{"the pack index is truncated"}
        }

        return #move bytes
    }

    // Returns the number of sections.
    mtd const sectionCount()->u32 => cast(u32, .sections.count)

    // Returns the kind of section `section`, as its producer chose it.
    mtd const sectionKind(section: u32)->u32 => .sections[section].kind

    // Returns the resources of section `section`, as a range of resource indices.
    mtd const sectionResources(section: u32)->struct {first: u32, count: u32}
    {
        let entry = .sections[section]
        return {entry.firstResource, entry.resourceCount}
    }

    // Returns the number of resources.
    mtd const resourceCount()->u32 => cast(u32, .resources.count)

    // Returns the index of resource `name`, or [[Prism.Streaming.Pack.NoResource]] when absent.
    mtd const find(name: string)->u32
    {
        if .byName.isEmpty()
        {
            return NoResource
        }

        let found = .byName[.nameSlot(name)]
        return found ? found - 1 : NoResource
    }

    private mtd const nameSlot(name: string)->u64
    {
        let mask = .byName.count - 1
        var slot = cast(u64, Hash.hash32(name)) & mask
        while .byName[slot] and .resourceName(.byName[slot] - 1) != name
        {
            slot = (slot + 1) & mask
        }

        return slot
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
    mtd const part(resource: u32, part: u32)->Range => .parts[.resources[resource].firstPart + part]

    // Returns the chunks of resource `resource`, as a range of chunk indices in resource order.
    mtd const resourceChunks(resource: u32)->struct {first: u32, count: u32}
    {
        let entry = .resources[resource]
        return {entry.firstChunk, entry.chunkCount}
    }

    // Finds the chunk containing a valid byte offset within a nonempty resource.
    internal mtd const chunkAt(entry: ResourceEntry, offset: u64)->u32
    {
        var first = entry.firstChunk
        var last  = first + entry.chunkCount - 1
        while first < last
        {
            let middle = first + (last - first + 1) / 2
            if .chunkStarts[middle] <= offset
            {
                first = middle
            }
            else
            {
                last = middle - 1
            }
        }

        return first
    }

    // Returns the number of chunks of the pack.
    mtd const chunkCount()->u32 => cast(u32, .chunks.count)

    // Returns where chunk `chunk` is stored and what it holds.
    mtd const chunk(chunk: u32)->Chunk
    {
        let entry = .chunks[chunk]
        return {entry.fileOffset, entry.storedSize, entry.outputSize, codecOf(entry.codec), .chunkStarts[chunk]}
    }

    // Returns the bytes of the file the pack spans.
    mtd const fileSize()->u64
    {
        if .chunks.isEmpty()
        {
            return HeaderSize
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

private impl Index
{
    // Returns the codec of a stored chunk, whose value `validate` has checked.
    internal func codecOf(value: u32)->Codec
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

        // The entire resource count is known. Keep an empty slot even if all names collide.
        var slots = 1_u64
        while slots < .resources.count * 2
        {
            slots *= 2
        }

        .byName.resize(slots)
        .chunkStarts.reserve(.chunks.count)
        var nextChunk = 0_u32
        var nextFile  = indexSize
        for entry, index in .resources
        {
            if entry.firstPart > .parts.count or
               entry.partCount > .parts.count - entry.firstPart or
               entry.firstChunk != nextChunk or
               entry.chunkCount > .chunks.count - entry.firstChunk or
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
                if stored.outputSize == 0 or
                   stored.outputSize > ChunkSize or
                   (.compact ? stored.fileOffset != nextFile : stored.fileOffset < nextFile or stored.fileOffset % Alignment) or
                   stored.codec > cast(u32, Codec.BcPack)
                {
                    fail Errors.InvalidFormatError{"a pack chunk is not valid"}
                }

                .chunkStarts.add(start)
                start    += stored.outputSize
                nextFile = stored.fileOffset + stored.storedSize
            }

            if start != entry.size
            {
                fail Errors.InvalidFormatError{"the chunks of a pack resource do not hold its size"}
            }

            nextChunk += entry.chunkCount
            let slot = .nameSlot(.resourceName(cast(u32, index)))
            .byName[slot] = cast(u32, index + 1)
        }

        if nextChunk != .chunks.count
        {
            fail Errors.InvalidFormatError{"a pack chunk belongs to no resource"}
        }
    }
}
