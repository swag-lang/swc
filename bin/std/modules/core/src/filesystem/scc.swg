#global public
#global namespace Scc

using Core.Errors, Core.Serialization

// Current major version of the Swag Chunk Container envelope.
const FormatMajor = 1_u16

// Current backward-compatible revision of the Swag Chunk Container envelope.
const FormatMinor = 0_u16

// Number of bytes before the TagBin-encoded SCC header.
const PrefixSize = 32_u64

private const Magic = "SWAGSCC\0"

// Describes the representation stored in a metadata value.
enum MetadataKind
{
    Text         // UTF-8 text in `textValue`.
    Signed       // Signed integer in `signedValue`.
    Unsigned     // Unsigned integer in `unsignedValue`.
    Float        // Floating-point number in `floatValue`.
    Boolean      // Boolean in `booleanValue`.
    Bytes        // Opaque bytes in `bytesValue`.
}

// Stores one typed metadata value.
struct MetadataValue
{
    public
    {
        kind:          MetadataKind     // Selects which value field is meaningful.
        textValue:     String           // UTF-8 value used by `Text`.
        signedValue:   s64              // Integer value used by `Signed`.
        unsignedValue: u64              // Integer value used by `Unsigned`.
        floatValue:    f64              // Floating-point value used by `Float`.
        booleanValue:  bool             // Boolean value used by `Boolean`.
        bytesValue:    Array!{u8}       // Opaque value used by `Bytes`.
    }
}

// Associates a qualified metadata name with a typed value.
struct Property
{
    public
    {
        name:  String            // Profile-qualified property name.
        value: MetadataValue     // Typed property value.
    }
}

// Describes one node in the manifest's virtual hierarchy.
enum EntryKind
{
    Directory     // A virtual directory that can own other entries.
    File          // A virtual file represented by one or more chunks.
}

// Maps a virtual file or directory to the chunks that represent it.
struct Entry
{
    public
    {
        id:            Guid128              // Stable identity of this virtual entry.
        parentId:      Guid128              // Parent directory identity, or null for a root entry.
        kind:          EntryKind            // Whether this entry is a directory or file.
        name:          String               // Display name inside the virtual hierarchy.
        tags:          Array!{String}       // Entry-local search tags.
        primaryChunk:  Guid128              // Preferred payload chunk, or null for a directory.
        variantChunks: Array!{Guid128}      // Alternative or supplemental payload chunks.
        properties:    Array!{Property}     // Profile-specific entry metadata.
    }
}

// Contains inexpensive information available without reading any chunk payload.
struct Manifest
{
    public
    {
        version:        u32 = 1              // Version of this generic manifest schema.
        profileVersion: u32                  // Version interpreted by the container profile.
        name:           String               // Container display name.
        description:    String               // Optional human-readable description.
        createdAt:      Time.DateTime        // Original creation time when known.
        modifiedAt:     Time.DateTime        // Last logical modification time when known.
        tags:           Array!{String}       // Search tags available from the header alone.
        entries:        Array!{Entry}        // Virtual files and directories exposed by the container.
        properties:     Array!{Property}     // Generic or profile-qualified metadata.
        profileData:    Array!{u8}           // Small profile header decoded without reading a chunk.
    }
}

// Controls how a reader treats a chunk.
#[Swag.EnumFlags]
enum ChunkFlags
{
    None = 0            // No optional behavior.
    Required            // The owning profile needs this chunk to open the document.
    Metadata            // The payload describes other content.
    Streamable          // The payload format permits progressive processing.
    PreserveUnknown     // Editors preserve the stored bytes when they do not understand the chunk.
}

// Describes one independently addressable payload.
struct ChunkInfo
{
    public readonly
    {
        id:              Guid128        // Stable chunk identity.
        typeId:          Guid128        // Payload format or schema identity.
        roleId:          Guid128        // Profile-defined semantic role.
        codecId:         Guid128        // Compression codec, or null for stored bytes.
        schemaVersion:   u32 = 1        // Version of the payload schema.
        flags:           ChunkFlags     // Requirements and preservation hints.
        offset:          u64            // Absolute payload offset in the file.
        storedSize:      u64            // Number of bytes present on disk.
        decodedSize:     u64            // Number of bytes returned by the codec.
        storedChecksum:  u32            // CRC-32 of the stored bytes.
        decodedChecksum: u32            // CRC-32 of the decoded bytes.
    }
}

// Sets resource limits applied before allocation or decompression.
struct ReadLimits
{
    public
    {
        maxHeaderSize:     u64 = 64 * 1024 * 1024            // Largest encoded header accepted.
        maxChunkCount:     u64 = 1_000_000                   // Largest chunk directory accepted.
        maxStoredChunk:    u64 = 16 * 1024 * 1024 * 1024     // Largest stored payload accepted.
        maxDecodedChunk:   u64 = 16 * 1024 * 1024 * 1024     // Largest decoded payload accepted.
        maxExpansionRatio: u64 = 65_536                      // Largest decoded-to-stored ratio accepted.
    }
}

// Supplies compression and decompression for a custom codec identifier.
//
// A registered codec is borrowed and must outlive every reader or writer that stores it.
interface ICodec
{
    // Returns the stable identifier written into SCC chunk entries.
    mtd id()->Guid128

    // Encodes one complete payload into owned stored bytes.
    mtd encode(source: const [..] u8)->Array!{u8} fail

    // Decodes one complete payload and returns exactly `decodedSize` bytes.
    mtd decode(source: const [..] u8, decodedSize: u64)->Array!{u8} fail
}

// Options used when adding a chunk.
struct ChunkOptions
{
    public
    {
        id:            Guid128        // Requested identity, or null to generate one.
        typeId:        Guid128        // Payload format or schema identity.
        roleId:        Guid128        // Profile-defined semantic role.
        codecId:       Guid128        // Registered codec, or null for no compression.
        schemaVersion: u32 = 1        // Version of the payload schema.
        flags:         ChunkFlags     // Requirements and preservation hints.
        alignment:     u32 = 8        // Payload alignment; zero is treated as one.
    }
}

#[Serialization.Version(1)]
#[Serialization.Schema("core.scc.header")]
internal struct Header
{
    containerKind:    Guid128
    containerId:      Guid128
    generation:       u64 = 1
    declaredFileSize: u64
    manifest:         Manifest
    chunks:           Array!{ChunkInfo}
}

// Records the payload positions of one uncompressed field in a shaped section.
internal struct HeaderFieldCapture
{
    plan:      const *Plan?
    index:     u64
    positions: Array!{ConcatBufferPosition}
}

internal struct PendingChunk
{
    info:      ChunkInfo
    alignment: u32
    bytes:     Array!{u8}
}

// Builds a new SCC file from independently encoded chunks.
#[Swag.NoCopy]
struct Writer
{
    private
    {
        header:       Header
        chunks:       Array!{PendingChunk}
        chunkIndices: HashTable!{Guid128, u64}
        codecs:       Array!{ICodec}
    }
}

// Owns an open SCC file and reads chunks on demand.
#[Swag.NoCopy]
struct Reader
{
    private
    {
        stream:       File.FileStream
        header:       Header
        chunkIndices: HashTable!{Guid128, u64}
        codecs:       Array!{ICodec}
    }
}

private func writeU16(buffer: *Array!{u8}, value: u16)
{
    buffer.add(Math.byteAt(value, 0))
    buffer.add(Math.byteAt(value, 1))
}

private func writeU32(buffer: *Array!{u8}, value: u32)
{
    for i in 4
    {
        buffer.add(Math.byteAt(value, i))
    }
}

private func readU32(buffer: const [..] u8, offset: u64)->u32
{
    var result: u32
    for i in 4
    {
        result |= cast(u32, buffer[offset + cast(u64, i)]) << (i * 8)
    }

    return result
}

private func alignUp(value: u64, alignment: u32)->u64 fail
{
    let effective = alignment ? cast(u64, alignment) : 1
    let remainder = value % effective
    if remainder
    {
        let adjustment = effective - remainder
        if value > Swag.U64.Max - adjustment
        {
            fail OverflowError{"SCC chunk alignment exceeds the addressable file size"}
        }

        return value + adjustment
    }

    return value
}

// Returns the identifier for an uncompressed chunk.
func noCodecId()->Guid128 => {}

// Returns the predefined zlib/Deflate codec identifier.
func deflateCodecId()->Guid128
{
    func makeId(text: string)->Guid128
    {
        var result: Guid128
        let valid = Guid128.tryParse(text, &result)
        Swag.assert(valid)
        return result
    }

    return makeId("21bf86c9-55f7-4c90-a454-2f070a0f6e9b")
}

private func findCodec(codecs: Array!{ICodec}, id: Guid128)->ICodec?
{
    for codec in codecs where codec.id() == id
    {
        return codec
    }

    return null
}

private func validateManifest(manifest: const *Manifest, chunkIndices: const *HashTable!{Guid128, u64}) fail
{
    let count = manifest.entries.count
    if not count
    {
        return
    }

    var entryIndices: HashTable!{Guid128, u64}
    entryIndices.reserve(count * 2)
    for &entry, index in manifest.entries
    {
        if entry.id.isNull() or entryIndices.contains(entry.id)
        {
            fail InvalidFormatError{"SCC virtual entry identifiers must be non-null and unique"}
        }

        if entry.parentId == entry.id
        {
            fail InvalidFormatError{"SCC virtual entry cannot be its own parent"}
        }

        entryIndices.add(entry.id, index)
        if not entry.primaryChunk.isNull() and not chunkIndices.contains(entry.primaryChunk)
        {
            fail InvalidFormatError{"SCC virtual entry references an unknown primary chunk"}
        }

        for chunkId in entry.variantChunks where not chunkIndices.contains(chunkId)
        {
            fail InvalidFormatError{"SCC virtual entry references an unknown variant chunk"}
        }
    }

    const NoParent = Swag.U64.Max
    var parents: Array!{u64}
    parents.reserve(count)
    for &entry in manifest.entries
    {
        if entry.parentId.isNull()
        {
            parents.add(NoParent)
            continue
        }

        let parent = entryIndices.tryFind(entry.parentId)
        if not parent
        {
            fail InvalidFormatError{"SCC virtual entry references an unknown parent"}
        }

        if manifest.entries[parent.value].kind != .Directory
        {
            fail InvalidFormatError{"SCC virtual entry parent must be a directory"}
        }

        parents.add(parent.value)
    }

    // Only the current chain is marked Visiting. Completed ancestors need no further checks.
    const Visiting = 1_u8
    const Complete = 2_u8
    var state: Array!{u8}
    state.resize(count)
    for index in count
    {
        var current = index
        while current != NoParent and not state[current]
        {
            state[current] = Visiting
            current        = parents[current]
        }

        if current != NoParent and state[current] == Visiting
        {
            fail InvalidFormatError{"SCC virtual directory hierarchy contains a cycle"}
        }

        current = index
        while current != NoParent and state[current] == Visiting
        {
            state[current] = Complete
            current        = parents[current]
        }
    }
}

impl Writer
{
    // Initializes this writer as an empty container for `containerKind`.
    mtd initialize(containerKind: Guid128)
    {
        Swag.assert(not containerKind.isNull())
        .header = {}
        .chunks.clear()
        .chunkIndices.clear()
        .header.containerKind = containerKind
        .header.containerId   = Guid128.random()
    }

    // Returns the persistent identity assigned to this container.
    mtd const id()->Guid128 => .header.containerId

    // Returns mutable header metadata to populate before saving.
    mtd manifest()->*Manifest => &.header.manifest

    // Replaces the persistent identity and generation when rewriting an existing container.
    mtd setIdentity(id: Guid128, generation: u64)
    {
        .header.containerId = id
        .header.generation  = generation
    }

    // Registers a borrowed custom chunk codec.
    mtd registerCodec(codec: ICodec)
    {
        Swag.assert(not codec.id().isNull())
        Swag.assert(codec.id() != deflateCodecId())
        for current in .codecs
        {
            Swag.assert(current.id() != codec.id())
        }

        .codecs.add(codec)
    }

    // Adds an independently addressable payload and returns its stable chunk identifier.
    mtd addChunk(source: const [..] u8, options: ChunkOptions)->Guid128 fail
    {
        func encodePayload(codecs: Array!{ICodec}, codecId: Guid128, source: const [..] u8)->Array!{u8} fail
        {
            if codecId.isNull()
            {
                var result: #returntype
                result.add(source)
                return result
            }

            if codecId == deflateCodecId()
            {
                var codec: Core.Compress.ZLib
                return try codec.compress(source, .BestSpeed)
            }

            let codec = findCodec(codecs, codecId)
            if not codec
            {
                fail UnsupportedFormatError{"SCC has no encoder for the selected chunk codec"}
            }

            return try codec.encode(source)
        }

        var id = options.id
        if id.isNull()
        {
            id = Guid128.random()
        }

        if .chunkIndices.contains(id)
        {
            fail BadParameterError{"SCC chunk identifiers must be unique"}
        }

        var pending: PendingChunk
        pending.info.id              = id
        pending.info.typeId          = options.typeId
        pending.info.roleId          = options.roleId
        pending.info.codecId         = options.codecId
        pending.info.schemaVersion   = options.schemaVersion
        pending.info.flags           = options.flags
        pending.info.decodedSize     = source.count
        pending.info.decodedChecksum = Hash.Crc32.compute(source)
        pending.alignment            = options.alignment ? options.alignment : 1
        pending.bytes                = try encodePayload(.codecs, options.codecId, source)
        pending.info.storedSize      = pending.bytes.count
        pending.info.storedChecksum  = options.codecId.isNull() ? pending.info.decodedChecksum : Hash.Crc32.compute(pending.bytes.toSlice())
        .chunkIndices.add(id, .chunks.count)
        .chunks.add(#move pending)
        return id
    }

    // Adds a chunk's stored bytes without decoding or recompressing them.
    //
    // `source` is the owned result of [[Core.Scc.Reader.readStoredChunk]] or equivalent stored
    // bytes. The stored size and checksum must match `info`; the writer copies the bytes and
    // assigns a new offset on [[Core.Scc.Writer.saveAtomic]]. All other chunk metadata,
    // including an unknown codec identifier, is preserved.
    mtd addStoredChunk(source: const [..] u8, info: const *ChunkInfo) fail
    {
        if info.id.isNull()
        {
            fail BadParameterError{"SCC stored chunk needs an identifier"}
        }

        if .chunkIndices.contains(info.id)
        {
            fail BadParameterError{"SCC chunk identifiers must be unique"}
        }

        if source.count != info.storedSize
        {
            fail BadParameterError{"SCC stored chunk size does not match its directory entry"}
        }

        if Hash.Crc32.compute(source) != info.storedChecksum
        {
            fail InvalidFormatError{"SCC stored chunk checksum does not match its bytes"}
        }

        var pending: PendingChunk
        pending.info      = info[]
        pending.alignment = 8
        pending.bytes.add(source)
        .chunkIndices.add(info.id, .chunks.count)
        .chunks.add(#move pending)
    }

    private func prepareHeaderCapture(capture: *HeaderFieldCapture, type: typeinfo, key: string, count: u64) fail
    {
        let plan  = try Serialization.planFor(assume cast(const *Swag.TypeInfoStruct, type))
        let field = plan.keyToIndex.tryFind(key)
        if field and
           not plan.fields[field.value].compressed and
           plan.fields[field.value].value.pointedType == u64
        {
            capture.plan  = plan
            capture.index = field.value
            capture.positions.reserve(count)
        }
    }

    // Writes the complete container to a temporary peer and atomically replaces `fileName`.
    //
    // Fails if the container identity is null or its generation is zero.
    mtd saveAtomic(fileName: string) fail
    {
        func writeU64(buffer: *Array!{u8}, value: u64)
        {
            for i in 8
            {
                buffer.add(Math.byteAt(value, i))
            }
        }

        if .header.containerId.isNull() or not .header.generation
        {
            fail BadParameterError{"SCC container identity and generation must be non-null"}
        }

        .header.chunks.clear()
        .header.chunks.reserve(.chunks.count)
        for &chunk in .chunks
        {
            .header.chunks.add(chunk.info)
        }

        try validateManifest(&.header.manifest, &.chunkIndices)

        var headerBytes: ConcatBuffer
        var patches:     [2] HeaderFieldCapture
        var encoder:     Encoder!{Write.TagBin}
        try prepareHeaderCapture(&patches[0], Header, "declaredFileSize", 1)
        if .chunks.count
        {
            try prepareHeaderCapture(&patches[1], ChunkInfo, "offset", .chunks.count)
        }

        headerBytes.setBucketSize(16 * 1024)
        scope
        {
            encoder.serializer.setU64FieldPositionCallback(func|&patches|(plan: const *Plan, field: u64, position: ConcatBufferPosition)
            {
                for &capture in patches
                {
                    if capture.plan == plan and capture.index == field
                    {
                        capture.positions.add(position)
                        break
                    }
                }
            })
            defer encoder.serializer.setU64FieldPositionCallback(null)
            try encoder.writeAll(&headerBytes, .header)
        }

        let firstHeaderSize = headerBytes.count()
        if firstHeaderSize > Swag.U64.Max - PrefixSize
        {
            fail OverflowError{"SCC header exceeds the addressable file size"}
        }

        let headerEnd  = PrefixSize + firstHeaderSize
        var dataOffset = try alignUp(headerEnd, 8)
        for i in .chunks.count
        {
            dataOffset = try alignUp(dataOffset, .chunks[i].alignment)
            if .chunks[i].info.storedSize > Swag.U64.Max - dataOffset
            {
                fail OverflowError{"SCC chunk layout exceeds the addressable file size"}
            }

            .chunks[i].info.offset   = dataOffset
            .header.chunks[i].offset = dataOffset
            dataOffset += .chunks[i].info.storedSize
        }

        .header.declaredFileSize = dataOffset

        // The size and offsets are fixed-width u64s, so replacing them keeps the encoded layout.
        if patches[0].positions.count == 1 and patches[1].positions.count == .chunks.count
        {
            let end = headerBytes.position()
            headerBytes.setPosition(patches[0].positions[0])
            headerBytes.addNative(.header.declaredFileSize)
            for position, index in patches[1].positions
            {
                headerBytes.setPosition(position)
                headerBytes.addNative(.chunks[index].info.offset)
            }

            headerBytes.setPosition(end)
        }
        else
        {
            headerBytes.clear()
            try encoder.writeAll(&headerBytes, .header)
        }

        let headerSize = headerBytes.count()
        if headerSize > Swag.U64.Max - PrefixSize
        {
            fail OverflowError{"SCC header exceeds the addressable file size"}
        }

        let finalHeaderEnd  = PrefixSize + headerSize
        let firstDataOffset = .chunks.isEmpty() ? try alignUp(finalHeaderEnd, 8) : .chunks[0].info.offset
        if finalHeaderEnd > firstDataOffset
        {
            fail OverflowError{"SCC header grew after chunk offsets were assigned"}
        }

        var checksum: Hash.Crc32
        for bucket in headerBytes where bucket.count
        {
            checksum.update(Swag.makeSlice(unwrap bucket.data, bucket.count))
        }

        var prefix: Array!{u8}
        prefix.add(cast(const [..] u8, Magic))
        writeU16(&prefix, FormatMajor)
        writeU16(&prefix, FormatMinor)
        writeU32(&prefix, 0)
        writeU64(&prefix, headerSize)
        writeU32(&prefix, checksum.value())
        writeU32(&prefix, 0)
        Swag.assert(prefix.count == PrefixSize)

        let temporary     = Format.toString("%.scc-tmp-%", fileName, Guid64.random())
        var ownsTemporary = false
        defer
        {
            if ownsTemporary
            {
                discard catch File.delete(temporary)
            }
        }

        var output = try File.open(temporary, .CreateNew, .Write, .Delete)
        ownsTemporary = true
        try output.writeAll(prefix.toSlice())
        try output.writeBuckets(&headerBytes)

        var spans: [File.WriteSpanBatchSize] File.WriteSpan
        var spanCount = 0_u64
        var position  = finalHeaderEnd
        for &chunk in .chunks where chunk.bytes.count
        {
            if position < chunk.info.offset
            {
                if spanCount
                {
                    try output.writeSpans(spans[until spanCount])
                    spanCount = 0
                }

                try output.padNewFile(position, chunk.info.offset, final: false)
            }

            spans[spanCount] = chunk.bytes.toSlice()
            spanCount        += 1
            if spanCount == spans.count
            {
                try output.writeSpans(spans)
                spanCount = 0
            }

            position = chunk.info.offset + chunk.bytes.count
        }

        if spanCount
        {
            try output.writeSpans(spans[until spanCount])
        }

        if position < .header.declaredFileSize
        {
            try output.padNewFile(position, .header.declaredFileSize, final: true)
        }

        try output.flush()
        try output.closeChecked()
        try File.move(fileName, temporary)
        ownsTemporary = false
    }
}

impl Reader
{
    // Initializes this reader and reads only the SCC prefix and header.
    //
    // A failed initialization leaves the previous file and metadata available.
    mtd initialize(fileName: string, limits: ReadLimits = {}) fail
    {
        func readU16(buffer: const [..] u8, offset: u64)->u16 => Math.make16(buffer[offset + 1], buffer[offset])

        func readU64(buffer: const [..] u8, offset: u64)->u64
        {
            var result: u64
            for i in 8
            {
                result |= cast(u64, buffer[offset + cast(u64, i)]) << (i * 8)
            }

            return result
        }

        func decodeHeader(bytes: const [..] u8)->Header fail
        {
            var decoder: Decoder!{Read.TagBin}
            let decoded = try decoder.readAll!{Header}(bytes)
            defer Memory.delete(decoded)
            return #move decoded[]
        }

        var stream = try File.openRead(fileName)

        var prefix: [PrefixSize] u8
        if not (try stream.readExact(prefix))
        {
            fail InvalidFormatError{"SCC prefix is truncated"}
        }

        if Swag.memcmp(&prefix[0], Magic.buffer, Magic.count) != 0
        {
            fail InvalidFormatError{"file does not contain an SCC signature"}
        }

        if readU32(prefix, 12) or readU32(prefix, 28)
        {
            fail UnsupportedFormatError{"SCC prefix contains unsupported flags"}
        }

        let major = readU16(prefix, 8)
        if major != FormatMajor
        {
            fail InvalidVersion{wantedVersion: FormatMajor, foundVersion: major}
        }

        let headerSize = readU64(prefix, 16)
        if headerSize > limits.maxHeaderSize
        {
            fail OverflowError{"SCC header exceeds the configured size limit"}
        }

        let fileSize = try stream.size()
        if fileSize < PrefixSize or headerSize > fileSize - PrefixSize
        {
            fail InvalidFormatError{"SCC header runs past the end of the file"}
        }

        var headerBytes: Array!{u8}
        headerBytes.resize(headerSize)
        if not (try stream.readExact(headerBytes.toSlice()))
        {
            fail InvalidFormatError{"SCC header is truncated"}
        }

        if Hash.Crc32.compute(headerBytes.toSlice()) != readU32(prefix, 24)
        {
            fail InvalidFormatError{"SCC header checksum does not match its bytes"}
        }

        var header = try decodeHeader(headerBytes.toSlice())
        if header.manifest.version > 1
        {
            fail InvalidVersion{wantedVersion: 1, foundVersion: header.manifest.version}
        }

        if header.containerKind.isNull() or header.containerId.isNull() or not header.generation
        {
            fail InvalidFormatError{"SCC header identities and generation must be non-null"}
        }

        if header.chunks.count > limits.maxChunkCount
        {
            fail OverflowError{"SCC chunk count exceeds the configured limit"}
        }

        if header.declaredFileSize != fileSize
        {
            fail InvalidFormatError{"SCC declared size does not match the file size"}
        }

        var chunkIndices: HashTable!{Guid128, u64}
        chunkIndices.reserve(header.chunks.count * 2)
        var previousEnd = PrefixSize + headerSize
        for &chunk, index in header.chunks
        {
            if chunk.id.isNull() or chunkIndices.contains(chunk.id)
            {
                fail InvalidFormatError{"SCC chunk identifiers must be non-null and unique"}
            }

            chunkIndices.add(chunk.id, index)
            if chunk.storedSize > limits.maxStoredChunk or chunk.decodedSize > limits.maxDecodedChunk
            {
                fail OverflowError{"SCC chunk exceeds the configured size limit"}
            }

            if chunk.offset < PrefixSize + headerSize or
               chunk.offset > fileSize or
               chunk.storedSize > fileSize - chunk.offset
            {
                fail InvalidFormatError{"SCC chunk range runs outside the file"}
            }

            if chunk.offset < previousEnd
            {
                fail InvalidFormatError{"SCC chunk ranges overlap or are not ordered"}
            }

            previousEnd = chunk.offset + chunk.storedSize
            if chunk.codecId.isNull() and chunk.decodedSize != chunk.storedSize
            {
                fail InvalidFormatError{"an uncompressed SCC chunk has different stored and decoded sizes"}
            }

            if not chunk.storedSize and chunk.decodedSize
            {
                fail OverflowError{"SCC chunk expansion ratio exceeds the configured limit"}
            }

            if chunk.storedSize
            {
                let quotient  = chunk.decodedSize / chunk.storedSize
                let remainder = chunk.decodedSize % chunk.storedSize
                if quotient > limits.maxExpansionRatio or (quotient == limits.maxExpansionRatio and remainder)
                {
                    fail OverflowError{"SCC chunk expansion ratio exceeds the configured limit"}
                }
            }
        }

        try validateManifest(&header.manifest, &chunkIndices)
        .stream.close()
        .stream       = #move stream
        .header       = #move header
        .chunkIndices = #move chunkIndices
    }

    // Closes the underlying file while keeping the decoded header available.
    mtd close()
    {
        .stream.close()
    }

    // Releases the underlying file when the reader leaves scope.
    mtd opDrop()
    {
        .close()
    }

    // Registers a borrowed custom chunk codec.
    mtd registerCodec(codec: ICodec)
    {
        Swag.assert(not codec.id().isNull())
        Swag.assert(codec.id() != deflateCodecId())
        for current in .codecs
        {
            Swag.assert(current.id() != codec.id())
        }

        .codecs.add(codec)
    }

    // Returns the container profile identifier.
    mtd const kind()->Guid128 => .header.containerKind

    // Returns the persistent container identity.
    mtd const id()->Guid128 => .header.containerId

    // Returns the container generation.
    mtd const generation()->u64 => .header.generation

    // Returns borrowed metadata valid until the next successful initialization or destruction.
    mtd const manifest()->const *Manifest => &.header.manifest

    // Returns borrowed chunk entries valid until the next successful initialization or destruction.
    mtd const chunks()->const [..] ChunkInfo => .header.chunks.toSlice()

    // Finds a chunk by identifier, or returns `null` when it is absent.
    mtd const findChunk(id: Guid128)->const *ChunkInfo?
    {
        let found = .chunkIndices.tryFind(id)
        if not found
        {
            return null
        }

        return .header.chunks.storage() + found.value
    }

    // Finds the first chunk carrying `roleId`, or returns `null` when it is absent.
    mtd const findRole(roleId: Guid128)->const *ChunkInfo?
    {
        for chunk in .header.chunks where chunk.roleId == roleId
        {
            return chunk
        }

        return null
    }

    // Reads stored bytes without requiring the chunk codec.
    mtd readStoredChunk(id: Guid128)->Array!{u8} fail
    {
        let info = .findChunk(id)
        if not info
        {
            fail BadParameterError{"SCC has no chunk with this identifier"}
        }

        return try .readStoredPayload(info)
    }

    private mtd readStoredPayload(info: const *ChunkInfo)->Array!{u8} fail
    {
        if not .stream.isOpen()
        {
            fail BadParameterError{"SCC reader has no open file"}
        }

        // A successful positioned read fills the whole buffer.
        var result: #returntype
        result.reserve(info.storedSize)
        result.count = info.storedSize
        if not (try .stream.readFileRange(info.offset, result.toSlice()))
        {
            fail InvalidFormatError{"SCC chunk payload is truncated"}
        }

        if Hash.Crc32.compute(result.toSlice()) != info.storedChecksum
        {
            fail InvalidFormatError{"SCC stored chunk checksum does not match its bytes"}
        }

        return result
    }

    // Reads, verifies, and decompresses one chunk into owned bytes.
    mtd readChunk(id: Guid128)->Array!{u8} fail
    {
        func decodePayload(codecs: Array!{ICodec}, info: const *ChunkInfo, source: const [..] u8)->Array!{u8} fail
        {
            if info.codecId == deflateCodecId()
            {
                var codec: Core.Compress.ZLib
                return try codec.decompress(source, hintSize: info.decodedSize, maxOutputSize: info.decodedSize)
            }

            let codec = findCodec(codecs, info.codecId)
            if not codec
            {
                fail UnsupportedFormatError{"SCC has no decoder for this chunk codec"}
            }

            return try codec.decode(source, info.decodedSize)
        }

        let info = .findChunk(id)
        if not info
        {
            fail BadParameterError{"SCC has no chunk with this identifier"}
        }

        let stored = try .readStoredPayload(info)
        if info.codecId.isNull()
        {
            // A stored chunk uses the same bytes for both representations.
            if info.storedChecksum != info.decodedChecksum
            {
                fail InvalidFormatError{"SCC decoded chunk checksum does not match its bytes"}
            }

            return stored
        }

        let result = try decodePayload(.codecs, info, stored.toSlice())
        if result.count != info.decodedSize
        {
            fail InvalidFormatError{"SCC codec returned a different decoded size"}
        }

        if Hash.Crc32.compute(result.toSlice()) != info.decodedChecksum
        {
            fail InvalidFormatError{"SCC decoded chunk checksum does not match its bytes"}
        }

        return result
    }
}

// Returns whether `fileName` begins with the SCC signature.
func hasSignature(fileName: string)->bool fail
{
    var stream = try File.openRead(fileName)
    var magic: [8] u8
    if not (try stream.readExact(magic))
    {
        return false
    }

    return Swag.memcmp(&magic[0], Magic.buffer, Magic.count) == 0
}
