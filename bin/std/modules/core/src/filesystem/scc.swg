#global public
#global namespace Scc

using Core.Errors, Core.Serialization

// Current major version of the Swag Chunk Container envelope.
const FormatMajor = 2_u16

// Previous container format retained for reading existing files.
const FormatMajorV1 = 1_u16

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

    private
    {
        #[Serialization.NoSerialize]
        tagBin2UnknownFields: Array!{Serialization.UnknownField}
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

    private
    {
        #[Serialization.NoSerialize]
        tagBin2UnknownFields: Array!{Serialization.UnknownField}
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

    private
    {
        #[Serialization.NoSerialize]
        tagBin2UnknownFields: Array!{Serialization.UnknownField}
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

    private
    {
        #[Serialization.NoSerialize]
        tagBin2UnknownFields: Array!{Serialization.UnknownField}

        #[Serialization.NoSerialize]
        tagBin2CreatedAtUnknownFields: Array!{Serialization.UnknownField}

        #[Serialization.NoSerialize]
        tagBin2ModifiedAtUnknownFields: Array!{Serialization.UnknownField}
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

    private
    {
        #[Serialization.NoSerialize]
        tagBin2UnknownFields: Array!{Serialization.UnknownField}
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

// Resource limits applied before a writer accepts chunks or emits a header.
// Defaults match the corresponding Reader limits so default output is readable by default.
struct WriteLimits
{
    public
    {
        maxHeaderSize:     u64 = 64 * 1024 * 1024
        maxChunkCount:     u64 = 1_000_000
        maxStoredChunk:    u64 = 16 * 1024 * 1024 * 1024
        maxDecodedChunk:   u64 = 16 * 1024 * 1024 * 1024
        maxExpansionRatio: u64 = 65_536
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
    mtd encode(source: [..] const u8)->Array!{u8} fail

    // Decodes one complete payload and returns exactly `decodedSize` bytes.
    mtd decode(source: [..] const u8, decodedSize: u64)->Array!{u8} fail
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

    #[Serialization.NoSerialize]
    tagBin2UnknownFields: Array!{Serialization.UnknownField}
}

// Stable TagBin2 identities for the SCC header graph. These are deliberately kept here rather
// than attached to the in-memory structs: the TagBin v1 schema remains unchanged.
private func sccV2TypeId(text: string)->Guid128 => expect Guid128.parse(text)

private const SccV2HeaderTypeId   = "1f1b3f84-608d-4c64-94cf-8095b9df0001"
private const SccV2ManifestTypeId = "1f1b3f84-608d-4c64-94cf-8095b9df0002"
private const SccV2EntryTypeId    = "1f1b3f84-608d-4c64-94cf-8095b9df0003"
private const SccV2PropertyTypeId = "1f1b3f84-608d-4c64-94cf-8095b9df0004"
private const SccV2MetadataTypeId = "1f1b3f84-608d-4c64-94cf-8095b9df0005"
private const SccV2ChunkTypeId    = "1f1b3f84-608d-4c64-94cf-8095b9df0006"
private const SccV2DateTimeTypeId = "1f1b3f84-608d-4c64-94cf-8095b9df0007"

private func sccV2Bytes(value: [..] const u8)->Value => Value.fromBytes(value)

private func sccV2Text(value: String)->Value fail => try Value.fromText(value.toString())

private func sccV2Guid(value: Guid128)->Value => sccV2Bytes(cast([..] const u8, value.bytes))

private func sccV2Add(record: *Value, id: u32, value: Value) fail
{
    try record.reserveRecordFields(record.count() + 1)
    var owned = value

    // ReleaseSafe rejects a zero-length dynamic payload whose null backing store overlaps
    // the destination record during the move. Give empty values independent backing first.
    if owned.kind == .Text
    {
        if owned.textValue.count == 0
        {
            owned.textValue.reserve(1)
        }
    }
    else if owned.kind == .Bytes
    {
        if owned.bytesValue.count == 0
        {
            owned.bytesValue.reserve(1)
        }
    }
    else if owned.kind == .Array
    {
        if owned.items.count == 0
        {
            owned.items.reserve(1)
        }
    }

    try record.addFieldMove(id, #move owned)
}

private func sccV2Append(array: *Value, value: Value) fail
{
    var owned = value
    try array.appendMove(#move owned)
}

private func sccV2AppendUnknownFields(record: *Value, fields: [..] const Serialization.UnknownField) fail
{
    for ref unknown in fields
    {
        if unknown.ownsStringView
        {
            continue
        }

        if record.hasField(unknown.id)
        {
            fail SerializationError{"SCC TagBin2 unknown field collides with a known field"}
        }

        try record.addField(unknown.id, unknown.value)
    }
}

private func sccV2CaptureUnknownFields(value: *const Value, knownIds: [..] const u32)->Array!{Serialization.UnknownField} fail
{
    var result: Array!{Serialization.UnknownField}
    let fields = try value.recordFields()
    for ref field in fields
    {
        var known = false
        for id in knownIds
        {
            if field.id == id
            {
                known = true
                break
            }
        }

        if not known
        {
            result.add({id: field.id, value: field.value})
        }
    }

    return result
}

private func sccV2EncodeDateTime(value: Time.DateTime, unknownFields: [..] const Serialization.UnknownField)->Value fail
{
    var result = try Value.record(sccV2TypeId(SccV2DateTimeTypeId), 1)
    try sccV2Add(ref result, 1, Value.fromU64(value.year))
    try sccV2Add(ref result, 2, Value.fromU64(value.month))
    try sccV2Add(ref result, 3, Value.fromU64(value.day))
    try sccV2Add(ref result, 4, Value.fromU64(value.hour))
    try sccV2Add(ref result, 5, Value.fromU64(value.minute))
    try sccV2Add(ref result, 6, Value.fromU64(value.second))
    try sccV2Add(ref result, 7, Value.fromU64(value.millisecond))
    try sccV2AppendUnknownFields(ref result, unknownFields)
    return result
}

private func sccV2EncodeMetadata(value: *const MetadataValue)->Value fail
{
    var result = try Value.record(sccV2TypeId(SccV2MetadataTypeId), 1)
    try sccV2Add(ref result, 1, Value.fromU64(cast(u64, value.kind)))
    try sccV2Add(ref result, 2, try sccV2Text(value.textValue))
    try sccV2Add(ref result, 3, Value.fromS64(value.signedValue))
    try sccV2Add(ref result, 4, Value.fromU64(value.unsignedValue))
    try sccV2Add(ref result, 5, Value.fromF64(value.floatValue))
    try sccV2Add(ref result, 6, Value.fromBool(value.booleanValue))
    try sccV2Add(ref result, 7, sccV2Bytes(value.bytesValue.toSlice()))
    try sccV2AppendUnknownFields(ref result, value.tagBin2UnknownFields.toSlice())
    return result
}

private func sccV2EncodeProperty(value: *const Property)->Value fail
{
    var result = try Value.record(sccV2TypeId(SccV2PropertyTypeId), 1)
    try sccV2Add(ref result, 1, try sccV2Text(value.name))
    try sccV2Add(ref result, 2, try sccV2EncodeMetadata(ref value.value))
    try sccV2AppendUnknownFields(ref result, value.tagBin2UnknownFields.toSlice())
    return result
}

private func sccV2EncodeEntry(value: *const Entry)->Value fail
{
    var result = try Value.record(sccV2TypeId(SccV2EntryTypeId), 1)
    try sccV2Add(ref result, 1, sccV2Guid(value.id))
    try sccV2Add(ref result, 2, sccV2Guid(value.parentId))
    try sccV2Add(ref result, 3, Value.fromU64(cast(u64, value.kind)))
    try sccV2Add(ref result, 4, try sccV2Text(value.name))

    var tags = Value.array()
    for tag in value.tags
    {
        try sccV2Append(ref tags, try sccV2Text(tag))
    }

    try sccV2Add(ref result, 5, tags)
    try sccV2Add(ref result, 6, sccV2Guid(value.primaryChunk))

    var variants = Value.array()
    for variant in value.variantChunks
    {
        try sccV2Append(ref variants, sccV2Guid(variant))
    }

    try sccV2Add(ref result, 7, variants)

    var properties = Value.array()
    for ref property in value.properties
    {
        try sccV2Append(ref properties, try sccV2EncodeProperty(property))
    }

    try sccV2Add(ref result, 8, properties)
    try sccV2AppendUnknownFields(ref result, value.tagBin2UnknownFields.toSlice())
    return result
}

private func sccV2EncodeManifest(value: *const Manifest)->Value fail
{
    var result = try Value.record(sccV2TypeId(SccV2ManifestTypeId), 1)
    try sccV2Add(ref result, 1, Value.fromU64(value.version))
    try sccV2Add(ref result, 2, Value.fromU64(value.profileVersion))
    try sccV2Add(ref result, 3, try sccV2Text(value.name))
    try sccV2Add(ref result, 4, try sccV2Text(value.description))
    try sccV2Add(ref result, 5, try sccV2EncodeDateTime(value.createdAt, value.tagBin2CreatedAtUnknownFields.toSlice()))
    try sccV2Add(ref result, 6, try sccV2EncodeDateTime(value.modifiedAt, value.tagBin2ModifiedAtUnknownFields.toSlice()))

    var tags = Value.array()
    for tag in value.tags
    {
        try sccV2Append(ref tags, try sccV2Text(tag))
    }

    try sccV2Add(ref result, 7, tags)

    var entries = Value.array()
    for ref entry in value.entries
    {
        try sccV2Append(ref entries, try sccV2EncodeEntry(entry))
    }

    try sccV2Add(ref result, 8, entries)

    var properties = Value.array()
    for ref property in value.properties
    {
        try sccV2Append(ref properties, try sccV2EncodeProperty(property))
    }

    try sccV2Add(ref result, 9, properties)
    try sccV2Add(ref result, 10, sccV2Bytes(value.profileData.toSlice()))
    try sccV2AppendUnknownFields(ref result, value.tagBin2UnknownFields.toSlice())
    return result
}

private func sccV2EncodeChunk(value: *const ChunkInfo)->Value fail
{
    var result = try Value.record(sccV2TypeId(SccV2ChunkTypeId), 1)
    try sccV2Add(ref result, 1, sccV2Guid(value.id))
    try sccV2Add(ref result, 2, sccV2Guid(value.typeId))
    try sccV2Add(ref result, 3, sccV2Guid(value.roleId))
    try sccV2Add(ref result, 4, sccV2Guid(value.codecId))
    try sccV2Add(ref result, 5, Value.fromU64(value.schemaVersion))
    try sccV2Add(ref result, 6, Value.fromU64(cast(u64, value.flags)))
    try sccV2Add(ref result, 7, Value.fromU64(value.offset))
    try sccV2Add(ref result, 8, Value.fromU64(value.storedSize))
    try sccV2Add(ref result, 9, Value.fromU64(value.decodedSize))
    try sccV2Add(ref result, 10, Value.fromU64(value.storedChecksum))
    try sccV2Add(ref result, 11, Value.fromU64(value.decodedChecksum))
    try sccV2AppendUnknownFields(ref result, value.tagBin2UnknownFields.toSlice())
    return result
}

private func sccV2EncodeHeader(value: *const Header)->Array!{u8} fail
{
    var result = try Value.record(sccV2TypeId(SccV2HeaderTypeId), 1)
    try sccV2Add(ref result, 1, sccV2Guid(value.containerKind))
    try sccV2Add(ref result, 2, sccV2Guid(value.containerId))
    try sccV2Add(ref result, 3, Value.fromU64(value.generation))
    try sccV2Add(ref result, 4, Value.fromU64(value.declaredFileSize))
    try sccV2Add(ref result, 5, try sccV2EncodeManifest(ref value.manifest))

    var chunks = Value.array()
    for ref chunk in value.chunks
    {
        try sccV2Append(ref chunks, try sccV2EncodeChunk(chunk))
    }

    try sccV2Add(ref result, 6, chunks)
    try sccV2AppendUnknownFields(ref result, value.tagBin2UnknownFields.toSlice())
    return try TagBin2.encode(ref result)
}

private func sccV2RequireRecord(value: *const Value, typeIdText: string)->u32 fail
{
    if value.valueKind() != .Record or
       try value.getTypeId() != sccV2TypeId(typeIdText)
    {
        fail InvalidFormatError{"SCC TagBin2 header contains a record with the wrong type ID"}
    }

    let version = try value.getSchemaVersion()

    // This SCC v2 reader implements schema 1 for every record; later record schemas
    // require an explicit migration policy rather than silently decoding a partial shape.
    if version != 1
    {
        fail InvalidVersion{wantedVersion: 1, foundVersion: version}
    }

    return version
}

private func sccV2Field(value: *const Value, id: u32)->*const Value fail
{
    let field = value.findField(id)
    if not field
    {
        fail InvalidFormatError{"SCC TagBin2 header is missing a required field"}
    }

    return field
}

private func sccV2U64(value: *const Value)->u64 fail => try value.asU64()

private func sccV2U32(value: *const Value)->u32 fail
{
    let result = try value.asU64()
    if result > Swag.U32.Max
    {
        fail InvalidFormatError{"SCC TagBin2 integer does not fit u32"}
    }

    return cast(u32, result)
}

private func sccV2U16(value: *const Value)->u16 fail
{
    let result = try value.asU64()
    if result > Swag.U16.Max
    {
        fail InvalidFormatError{"SCC TagBin2 integer does not fit u16"}
    }

    return cast(u16, result)
}

private func sccV2TextValue(value: *const Value)->String fail => try value.asText()

private func sccV2BytesValue(value: *const Value)->Array!{u8} fail
{
    if value.valueKind() != .Bytes
    {
        fail InvalidFormatError{"SCC TagBin2 header field is not a byte string"}
    }

    return try value.asBytes()
}

private func sccV2DecodeGuid(value: *const Value)->Guid128 fail
{
    let bytes = try sccV2BytesValue(value)
    if bytes.count != 16
    {
        fail InvalidFormatError{"SCC TagBin2 GUID must contain 16 bytes"}
    }

    var result: Guid128
    for ref byte, index in result.bytes
    {
        deref byte = bytes[index]
    }

    return result
}

private func sccV2DecodeDateTime(value: *const Value, unknownFields: *Array!{Serialization.UnknownField})->Time.DateTime fail
{
    discard try sccV2RequireRecord(value, SccV2DateTimeTypeId)
    deref unknownFields = try sccV2CaptureUnknownFields(value, [1_u32, 2, 3, 4, 5, 6, 7])
    return Time.DateTime{
        year: try sccV2U16(try sccV2Field(value, 1)),
        month: try sccV2U16(try sccV2Field(value, 2)),
        day: try sccV2U16(try sccV2Field(value, 3)),
        hour: try sccV2U16(try sccV2Field(value, 4)),
        minute: try sccV2U16(try sccV2Field(value, 5)),
        second: try sccV2U16(try sccV2Field(value, 6)),
        millisecond: try sccV2U16(try sccV2Field(value, 7))}
}

private func sccV2DecodeMetadata(value: *const Value)->MetadataValue fail
{
    discard try sccV2RequireRecord(value, SccV2MetadataTypeId)
    let kind = try sccV2U64(try sccV2Field(value, 1))
    if kind > cast(u64, MetadataKind.Bytes)
    {
        fail InvalidFormatError{"SCC TagBin2 metadata kind is invalid"}
    }

    var metadataKind: MetadataKind
    switch kind
    {
    case 0: metadataKind = .Text
    case 1: metadataKind = .Signed
    case 2: metadataKind = .Unsigned
    case 3: metadataKind = .Float
    case 4: metadataKind = .Boolean
    case 5: metadataKind = .Bytes
    }

    var bytes  = try sccV2BytesValue(try sccV2Field(value, 7))
    var text   = try sccV2TextValue(try sccV2Field(value, 2))
    var result = MetadataValue{
        kind: metadataKind,
        textValue: #move text,
        signedValue: try (sccV2Field(value, 3)).asS64(),
        unsignedValue: try sccV2U64(try sccV2Field(value, 4)),
        floatValue: try (sccV2Field(value, 5)).asF64(),
        booleanValue: try (sccV2Field(value, 6)).asBool(),
        bytesValue: #move bytes}
    result.tagBin2UnknownFields = try sccV2CaptureUnknownFields(value, [1_u32, 2, 3, 4, 5, 6, 7])
    return result
}

private func sccV2DecodeProperty(value: *const Value)->Property fail
{
    discard try sccV2RequireRecord(value, SccV2PropertyTypeId)
    var name     = try sccV2TextValue(try sccV2Field(value, 1))
    let metadata = try sccV2DecodeMetadata(try sccV2Field(value, 2))
    var result   = Property{name: #move name, value: metadata}
    result.tagBin2UnknownFields = try sccV2CaptureUnknownFields(value, [1_u32, 2])
    return result
}

private func sccV2DecodeEntry(value: *const Value)->Entry fail
{
    discard try sccV2RequireRecord(value, SccV2EntryTypeId)
    let rawKind = try sccV2U64(try sccV2Field(value, 3))
    if rawKind > cast(u64, EntryKind.File)
    {
        fail InvalidFormatError{"SCC TagBin2 entry kind is invalid"}
    }

    let entryKind = rawKind == 0 ? EntryKind.Directory : EntryKind.File

    var name      = try sccV2TextValue(try sccV2Field(value, 4))
    var tags: Array!{String}
    let tagValues = try (sccV2Field(value, 5)).arrayItems()
    for ref tag in tagValues
    {
        tags.add(try tag.asText())
    }

    var variants: Array!{Guid128}
    let variantValues = try (sccV2Field(value, 7)).arrayItems()
    for ref variant in variantValues
    {
        variants.add(try sccV2DecodeGuid(variant))
    }

    var properties: Array!{Property}
    let propertyValues = try (sccV2Field(value, 8)).arrayItems()
    for ref property in propertyValues
    {
        properties.add(try sccV2DecodeProperty(property))
    }

    var result = Entry{
        id: try sccV2DecodeGuid(try sccV2Field(value, 1)),
        parentId: try sccV2DecodeGuid(try sccV2Field(value, 2)),
        kind: entryKind,
        name: #move name,
        tags: tags,
        primaryChunk: try sccV2DecodeGuid(try sccV2Field(value, 6)),
        variantChunks: variants,
        properties: properties}
    result.tagBin2UnknownFields = try sccV2CaptureUnknownFields(value, [1_u32, 2, 3, 4, 5, 6, 7, 8])
    return result
}

private func sccV2DecodeManifest(value: *const Value)->Manifest fail
{
    discard try sccV2RequireRecord(value, SccV2ManifestTypeId)
    var name        = try sccV2TextValue(try sccV2Field(value, 3))
    var description = try sccV2TextValue(try sccV2Field(value, 4))

    var tags: Array!{String}
    let tagValues = try (sccV2Field(value, 7)).arrayItems()
    for ref tag in tagValues
    {
        tags.add(try tag.asText())
    }

    var entries: Array!{Entry}
    let entryValues = try (sccV2Field(value, 8)).arrayItems()
    for ref entry in entryValues
    {
        entries.add(try sccV2DecodeEntry(entry))
    }

    var properties: Array!{Property}
    let propertyValues = try (sccV2Field(value, 9)).arrayItems()
    for ref property in propertyValues
    {
        properties.add(try sccV2DecodeProperty(property))
    }

    var profileData = try sccV2BytesValue(try sccV2Field(value, 10))
    var createdAtUnknownFields:  Array!{Serialization.UnknownField}
    var modifiedAtUnknownFields: Array!{Serialization.UnknownField}
    var createdAt   = try sccV2DecodeDateTime(try sccV2Field(value, 5), ref createdAtUnknownFields)
    var modifiedAt  = try sccV2DecodeDateTime(try sccV2Field(value, 6), ref modifiedAtUnknownFields)
    var result      = Manifest{
        version: try sccV2U32(try sccV2Field(value, 1)),
        profileVersion: try sccV2U32(try sccV2Field(value, 2)),
        name: #move name,
        description: #move description,
        createdAt: #move createdAt,
        modifiedAt: #move modifiedAt,
        tags: tags,
        entries: entries,
        properties: properties,
        profileData: #move profileData}
    result.tagBin2UnknownFields = try sccV2CaptureUnknownFields(value, [1_u32, 2, 3, 4, 5, 6, 7, 8, 9, 10])
    result.tagBin2CreatedAtUnknownFields  = #move createdAtUnknownFields
    result.tagBin2ModifiedAtUnknownFields = #move modifiedAtUnknownFields
    return result
}

private func sccV2DecodeChunk(value: *const Value)->ChunkInfo fail
{
    discard try sccV2RequireRecord(value, SccV2ChunkTypeId)
    let rawFlags = try sccV2U64(try sccV2Field(value, 6))
    if rawFlags > 0xF
    {
        fail InvalidFormatError{"SCC TagBin2 chunk flags contain unsupported bits"}
    }

    var result = ChunkInfo{
        id: try sccV2DecodeGuid(try sccV2Field(value, 1)),
        typeId: try sccV2DecodeGuid(try sccV2Field(value, 2)),
        roleId: try sccV2DecodeGuid(try sccV2Field(value, 3)),
        codecId: try sccV2DecodeGuid(try sccV2Field(value, 4)),
        schemaVersion: try sccV2U32(try sccV2Field(value, 5)),
        flags: cast(ChunkFlags, rawFlags),
        offset: try sccV2U64(try sccV2Field(value, 7)),
        storedSize: try sccV2U64(try sccV2Field(value, 8)),
        decodedSize: try sccV2U64(try sccV2Field(value, 9)),
        storedChecksum: try sccV2U32(try sccV2Field(value, 10)),
        decodedChecksum: try sccV2U32(try sccV2Field(value, 11))}
    result.tagBin2UnknownFields = try sccV2CaptureUnknownFields(value, [1_u32, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11])
    return result
}

private func sccV2DecodeHeader(bytes: [..] const u8)->Header fail
{
    var value = try TagBin2.decode(bytes)
    discard try sccV2RequireRecord(ref value, SccV2HeaderTypeId)
    var chunks: Array!{ChunkInfo}
    let chunkValues = try (sccV2Field(ref value, 6)).arrayItems()
    for ref chunk in chunkValues
    {
        chunks.add(try sccV2DecodeChunk(chunk))
    }

    let manifest = try sccV2DecodeManifest(try sccV2Field(ref value, 5))
    var result   = Header{
        containerKind: try sccV2DecodeGuid(try sccV2Field(ref value, 1)),
        containerId: try sccV2DecodeGuid(try sccV2Field(ref value, 2)),
        generation: try sccV2U64(try sccV2Field(ref value, 3)),
        declaredFileSize: try sccV2U64(try sccV2Field(ref value, 4)),
        manifest: manifest,
        chunks: chunks}
    result.tagBin2UnknownFields = try sccV2CaptureUnknownFields(ref value, [1_u32, 2, 3, 4, 5, 6])
    return result
}

// Records the payload positions of one uncompressed field in a shaped section.
internal struct HeaderFieldCapture
{
    plan:      maybe *const Plan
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
        formatMajor:  u16 = FormatMajor
        limits:       WriteLimits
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
        formatMajor:  u16 = FormatMajorV1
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

private func readU32(buffer: [..] const u8, offset: u64)->u32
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
        let valid = Guid128.tryParse(text, ref result)
        Swag.assert(valid)
        return result
    }

    return makeId("21bf86c9-55f7-4c90-a454-2f070a0f6e9b")
}

private func findCodec(codecs: Array!{ICodec}, id: Guid128)->maybe ICodec
{
    for codec in codecs where codec.id() == id
    {
        return codec
    }

    return null
}

private func validateManifest(manifest: *const Manifest, chunkIndices: *const HashTable!{Guid128, u64}) fail
{
    let count = manifest.entries.count
    if not count
    {
        return
    }

    var entryIndices: HashTable!{Guid128, u64}
    entryIndices.reserve(count * 2)
    for ref entry, index in manifest.entries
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
    for ref entry in manifest.entries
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
    mtd initialize(containerKind: Guid128, limits: WriteLimits = {})
    {
        Swag.assert(not containerKind.isNull())
        .header = {}
        .chunks.clear()
        .chunkIndices.clear()
        .header.containerKind = containerKind
        .header.containerId   = Guid128.random()
        .formatMajor          = FormatMajor
        .limits               = limits
    }

    // Selects the SCC envelope major version written by saveAtomic.
    // Version 1 is retained for compatibility fixtures and legacy consumers.
    mtd setFormatVersion(major: u16) fail
    {
        if major != FormatMajorV1 and major != FormatMajor
        {
            fail InvalidVersion{wantedVersion: FormatMajor, foundVersion: major}
        }

        .formatMajor = major
    }

    // Returns the persistent identity assigned to this container.
    mtd const id()->Guid128 => .header.containerId

    // Returns mutable header metadata to populate before saving.
    mtd manifest()->*Manifest => ref .header.manifest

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
    mtd addChunk(source: [..] const u8, options: ChunkOptions)->Guid128 fail
    {
        func encodePayload(codecs: Array!{ICodec}, codecId: Guid128, source: [..] const u8)->Array!{u8} fail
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

        if .chunks.count >= .limits.maxChunkCount
        {
            fail OverflowError{"SCC writer chunk count exceeds its configured limit"}
        }

        if source.count > .limits.maxDecodedChunk
        {
            fail OverflowError{"SCC decoded chunk exceeds the writer size limit"}
        }

        if options.codecId.isNull() and source.count > .limits.maxStoredChunk
        {
            fail OverflowError{"SCC stored chunk exceeds the writer size limit"}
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
        if pending.info.storedSize > .limits.maxStoredChunk
        {
            fail OverflowError{"SCC stored chunk exceeds the writer size limit"}
        }

        if not pending.info.storedSize and pending.info.decodedSize
        {
            fail OverflowError{"SCC chunk expansion ratio exceeds the writer limit"}
        }

        if pending.info.storedSize
        {
            let quotient  = pending.info.decodedSize / pending.info.storedSize
            let remainder = pending.info.decodedSize % pending.info.storedSize
            if quotient > .limits.maxExpansionRatio or (quotient == .limits.maxExpansionRatio and remainder)
            {
                fail OverflowError{"SCC chunk expansion ratio exceeds the writer limit"}
            }
        }

        pending.info.storedChecksum = options.codecId.isNull() ? pending.info.decodedChecksum : Hash.Crc32.compute(pending.bytes.toSlice())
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
    mtd addStoredChunk(source: [..] const u8, info: *const ChunkInfo) fail
    {
        if .chunks.count >= .limits.maxChunkCount
        {
            fail OverflowError{"SCC writer chunk count exceeds its configured limit"}
        }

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

        if info.storedSize > .limits.maxStoredChunk or info.decodedSize > .limits.maxDecodedChunk
        {
            fail OverflowError{"SCC chunk exceeds the writer size limit"}
        }

        if not info.storedSize and info.decodedSize
        {
            fail OverflowError{"SCC chunk expansion ratio exceeds the writer limit"}
        }

        if info.storedSize
        {
            let quotient  = info.decodedSize / info.storedSize
            let remainder = info.decodedSize % info.storedSize
            if quotient > .limits.maxExpansionRatio or (quotient == .limits.maxExpansionRatio and remainder)
            {
                fail OverflowError{"SCC chunk expansion ratio exceeds the writer limit"}
            }
        }

        if Hash.Crc32.compute(source) != info.storedChecksum
        {
            fail InvalidFormatError{"SCC stored chunk checksum does not match its bytes"}
        }

        var pending: PendingChunk
        pending.info      = deref info
        pending.alignment = 8
        pending.bytes.add(source)
        .chunkIndices.add(info.id, .chunks.count)
        .chunks.add(#move pending)
    }

    private func prepareHeaderCapture(capture: *HeaderFieldCapture, type: typeinfo, key: string, count: u64) fail
    {
        let plan  = try Serialization.planFor(assume cast(*const Swag.TypeInfoStruct, type))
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
        for ref chunk in .chunks
        {
            .header.chunks.add(chunk.info)
        }

        try validateManifest(ref .header.manifest, ref .chunkIndices)

        if .chunks.count > .limits.maxChunkCount
        {
            fail OverflowError{"SCC writer chunk count exceeds its configured limit"}
        }

        var headerBytes: ConcatBuffer
        headerBytes.setBucketSize(16 * 1024)
        if .formatMajor == FormatMajorV1
        {
            var patches: [2] HeaderFieldCapture
            var encoder: Encoder!{Write.TagBin}
            try prepareHeaderCapture(ref patches[0], Header, "declaredFileSize", 1)
            if .chunks.count
            {
                try prepareHeaderCapture(ref patches[1], ChunkInfo, "offset", .chunks.count)
            }

            scope
            {
                encoder.serializer.setU64FieldPositionCallback(func|ref patches|(plan: *const Plan, field: u64, position: ConcatBufferPosition)
                {
                    for ref capture in patches
                    {
                        if capture.plan == plan and capture.index == field
                        {
                            capture.positions.add(position)
                            break
                        }
                    }
                })
                defer encoder.serializer.setU64FieldPositionCallback(null)
                try encoder.writeAll(ref headerBytes, .header)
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
                try encoder.writeAll(ref headerBytes, .header)
            }
        }
        else
        {
            var stable = false
            if .chunks.count > (Swag.U64.Max - 1) / 9 - 1
            {
                fail OverflowError{"SCC fixed-point iteration bound overflows"}
            }

            // Each offset and the declared size can cross at most nine additional
            // u64-varint widths. In the slowest cascade one value crosses per pass,
            // followed by a final stable pass.
            let maxIterations = (.chunks.count + 1) * 9 + 1
            for maxIterations
            {
                let encoded = try sccV2EncodeHeader(ref .header)
                headerBytes.clear()
                headerBytes.addBytes(encoded.toSlice())
                if headerBytes.count() > Swag.U64.Max - PrefixSize
                {
                    fail OverflowError{"SCC header exceeds the addressable file size"}
                }

                if headerBytes.count() > .limits.maxHeaderSize
                {
                    fail OverflowError{"SCC header exceeds the writer size limit"}
                }

                var changed    = false
                var dataOffset = try alignUp(PrefixSize + headerBytes.count(), 8)
                for i in .chunks.count
                {
                    dataOffset = try alignUp(dataOffset, .chunks[i].alignment)
                    if .chunks[i].info.storedSize > Swag.U64.Max - dataOffset
                    {
                        fail OverflowError{"SCC chunk layout exceeds the addressable file size"}
                    }

                    if .chunks[i].info.offset != dataOffset or .header.chunks[i].offset != dataOffset
                    {
                        changed = true
                    }

                    .chunks[i].info.offset   = dataOffset
                    .header.chunks[i].offset = dataOffset
                    dataOffset += .chunks[i].info.storedSize
                }

                if .header.declaredFileSize != dataOffset
                {
                    changed = true
                    .header.declaredFileSize = dataOffset
                }

                if not changed
                {
                    stable = true
                    break
                }
            }

            if not stable
            {
                fail SerializationError{"SCC TagBin2 header layout did not reach a stable offset encoding"}
            }
        }

        let headerSize = headerBytes.count()
        if headerSize > .limits.maxHeaderSize
        {
            fail OverflowError{"SCC header exceeds the writer size limit"}
        }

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
        prefix.add(cast([..] const u8, Magic))
        writeU16(ref prefix, .formatMajor)
        writeU16(ref prefix, FormatMinor)
        writeU32(ref prefix, 0)
        writeU64(ref prefix, headerSize)
        writeU32(ref prefix, checksum.value())
        writeU32(ref prefix, 0)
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
        try output.writeBuckets(ref headerBytes)

        var spans: [File.WriteSpanBatchSize] File.WriteSpan
        var spanCount = 0_u64
        var position  = finalHeaderEnd
        for ref chunk in .chunks where chunk.bytes.count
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
        func readU16(buffer: [..] const u8, offset: u64)->u16 => Math.make16(buffer[offset + 1], buffer[offset])

        func readU64(buffer: [..] const u8, offset: u64)->u64
        {
            var result: u64
            for i in 8
            {
                result |= cast(u64, buffer[offset + cast(u64, i)]) << (i * 8)
            }

            return result
        }

        func decodeHeaderV1(bytes: [..] const u8)->Header fail
        {
            var decoder: Decoder!{Read.TagBin}
            let decoded = try decoder.readAll!{Header}(bytes)
            defer Memory.delete(decoded)
            return #move deref decoded
        }

        var stream = try File.openRead(fileName)

        var prefix: [PrefixSize] u8
        if not (try stream.readExact(prefix))
        {
            fail InvalidFormatError{"SCC prefix is truncated"}
        }

        if Swag.memcmp(ref prefix[0], Magic.buffer, Magic.count) != 0
        {
            fail InvalidFormatError{"file does not contain an SCC signature"}
        }

        if readU32(prefix, 12) or readU32(prefix, 28)
        {
            fail UnsupportedFormatError{"SCC prefix contains unsupported flags"}
        }

        let major = readU16(prefix, 8)
        if major != FormatMajorV1 and major != FormatMajor
        {
            fail InvalidVersion{wantedVersion: FormatMajor, foundVersion: major}
        }

        let minor = readU16(prefix, 10)
        if minor > FormatMinor
        {
            fail InvalidVersion{wantedVersion: FormatMinor, foundVersion: minor}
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

        var header: Header
        if major == FormatMajorV1
        {
            header = try decodeHeaderV1(headerBytes.toSlice())
        }
        else
        {
            header = try sccV2DecodeHeader(headerBytes.toSlice())
        }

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
        for ref chunk, index in header.chunks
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

        try validateManifest(ref header.manifest, ref chunkIndices)
        .stream.close()
        .stream       = #move stream
        .header       = #move header
        .chunkIndices = #move chunkIndices
        .formatMajor  = major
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
    mtd const manifest()->*const Manifest => ref .header.manifest

    // Returns borrowed chunk entries valid until the next successful initialization or destruction.
    mtd const chunks()->[..] const ChunkInfo => .header.chunks.toSlice()

    // Finds a chunk by identifier, or returns `null` when it is absent.
    mtd const findChunk(id: Guid128)->maybe *const ChunkInfo
    {
        let found = .chunkIndices.tryFind(id)
        if not found
        {
            return null
        }

        return .header.chunks.storage() + found.value
    }

    // Finds the first chunk carrying `roleId`, or returns `null` when it is absent.
    mtd const findRole(roleId: Guid128)->maybe *const ChunkInfo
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

    private mtd readStoredPayload(info: *const ChunkInfo)->Array!{u8} fail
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
        func decodePayload(codecs: Array!{ICodec}, info: *const ChunkInfo, source: [..] const u8)->Array!{u8} fail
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

impl Writer
{
    // Copies the decoded metadata and format version for a read/edit/write operation.
    // Payload chunks must still be supplied with addStoredChunk or addChunk.
    mtd copyHeaderFrom(reader: *const Reader)
    {
        .header = reader.header
        .chunks.clear()
        .chunkIndices.clear()
        .formatMajor = reader.formatMajor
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

    return Swag.memcmp(ref magic[0], Magic.buffer, Magic.count) == 0
}
