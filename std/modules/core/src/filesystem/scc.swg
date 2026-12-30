#global #[Swag.StrictSafety]
#global public
#global namespace Scc

using Core.Errors, Core.Serialization

// Current major version of the Swag Chunk Container envelope.
const FormatMajor = 2_u16

// Current backward-compatible revision of the Swag Chunk Container envelope.
const FormatMinor = 1_u16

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
        tagBinUnknownFields: Array!{Serialization.UnknownField}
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
        tagBinUnknownFields: Array!{Serialization.UnknownField}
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
        tagBinUnknownFields: Array!{Serialization.UnknownField}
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
        tagBinUnknownFields: Array!{Serialization.UnknownField}

        #[Serialization.NoSerialize]
        tagBinCreatedAtUnknownFields: Array!{Serialization.UnknownField}

        #[Serialization.NoSerialize]
        tagBinModifiedAtUnknownFields: Array!{Serialization.UnknownField}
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
    Mutable             // The payload owner protects in-place edits with its own checksums.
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
        tagBinUnknownFields: Array!{Serialization.UnknownField}
    }
}

// Sets resource limits applied before allocation or decompression.
struct ReadLimits
{
    public
    {
        maxHeaderSize:     u64 = 64 * 1024 * 1024              // Largest encoded header accepted.
        maxChunkCount:     u64 = 1_000_000                     // Largest chunk directory accepted.
        maxStoredChunk:    u64 = 1024 * 1024 * 1024 * 1024     // Largest stored payload accepted.
        maxDecodedChunk:   u64 = 1024 * 1024 * 1024 * 1024     // Largest decoded payload accepted.
        maxExpansionRatio: u64 = 65_536                        // Largest decoded-to-stored ratio accepted.
    }
}

// Resource limits applied before a writer accepts chunks or emits a header.
//
// Defaults match the corresponding Reader limits so default output is readable by default.
struct WriteLimits
{
    public
    {
        maxHeaderSize:     u64 = 64 * 1024 * 1024              // Largest encoded header emitted.
        maxChunkCount:     u64 = 1_000_000                     // Largest chunk directory emitted.
        maxStoredChunk:    u64 = 1024 * 1024 * 1024 * 1024     // Largest stored payload accepted.
        maxDecodedChunk:   u64 = 1024 * 1024 * 1024 * 1024     // Largest decoded payload accepted.
        maxExpansionRatio: u64 = 65_536                        // Largest decoded-to-stored ratio accepted.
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
internal struct Header
{
    containerKind:    Guid128
    containerId:      Guid128
    generation:       u64 = 1
    declaredFileSize: u64
    manifest:         Manifest
    chunks:           Array!{ChunkInfo}

    #[Serialization.NoSerialize]
    tagBinUnknownFields: Array!{Serialization.UnknownField}
}

// Stable TagBin identities for SCC header records, separate from the in-memory structs.
private func tagBinTypeId(text: string)->Guid128 => expect Guid128.parse(text)

private const SccHeaderTypeId   = "1f1b3f84-608d-4c64-94cf-8095b9df0001"
private const SccManifestTypeId = "1f1b3f84-608d-4c64-94cf-8095b9df0002"
private const SccEntryTypeId    = "1f1b3f84-608d-4c64-94cf-8095b9df0003"
private const SccPropertyTypeId = "1f1b3f84-608d-4c64-94cf-8095b9df0004"
private const SccMetadataTypeId = "1f1b3f84-608d-4c64-94cf-8095b9df0005"
private const SccChunkTypeId    = "1f1b3f84-608d-4c64-94cf-8095b9df0006"
private const SccDateTimeTypeId = "1f1b3f84-608d-4c64-94cf-8095b9df0007"

private func tagBinBytes(value: [..] const u8)->Value => Value.fromBytes(value)

private func tagBinText(value: String)->Value fail => try Value.fromText(value.toString())

private func tagBinTexts(values: Array!{String})->Value fail
{
    var result = Value.array()
    for value in values
    {
        try result.appendMove(try tagBinText(value))
    }

    return result
}

private func tagBinGuid(value: Guid128)->Value => tagBinBytes(cast([..] const u8, value.bytes))

private func tagBinAppendUnknownFields(record: *Value, fields: [..] const Serialization.UnknownField) fail
{
    for ref unknown in fields
    {
        if unknown.ownsStringView
        {
            continue
        }

        if record.hasField(unknown.id)
        {
            fail SerializationError{"SCC TagBin unknown field collides with a known field"}
        }

        try record.addField(unknown.id, unknown.value)
    }
}

// Returns the fields of a record that a newer writer added after `lastKnownId`.
private func tagBinCaptureUnknownFields(value: *const Value, lastKnownId: u32)->Array!{Serialization.UnknownField} fail
{
    var result: #returntype
    let fields = try value.recordFields()
    for ref field in fields where not field.id or field.id > lastKnownId
    {
        result.add({id: field.id, value: field.value})
    }

    return result
}

private func tagBinEncodeDateTime(value: Time.DateTime, unknownFields: [..] const Serialization.UnknownField)->Value fail
{
    var result = try Value.record(tagBinTypeId(SccDateTimeTypeId), 1)
    try result.addFieldMove(1, Value.fromU64(value.year))
    try result.addFieldMove(2, Value.fromU64(value.month))
    try result.addFieldMove(3, Value.fromU64(value.day))
    try result.addFieldMove(4, Value.fromU64(value.hour))
    try result.addFieldMove(5, Value.fromU64(value.minute))
    try result.addFieldMove(6, Value.fromU64(value.second))
    try result.addFieldMove(7, Value.fromU64(value.millisecond))
    try tagBinAppendUnknownFields(ref result, unknownFields)
    return result
}

private func tagBinEncodeMetadata(value: *const MetadataValue)->Value fail
{
    var result = try Value.record(tagBinTypeId(SccMetadataTypeId), 1)
    try result.addFieldMove(1, Value.fromU64(cast(u64, value.kind)))
    try result.addFieldMove(2, try tagBinText(value.textValue))
    try result.addFieldMove(3, Value.fromS64(value.signedValue))
    try result.addFieldMove(4, Value.fromU64(value.unsignedValue))
    try result.addFieldMove(5, Value.fromF64(value.floatValue))
    try result.addFieldMove(6, Value.fromBool(value.booleanValue))
    try result.addFieldMove(7, tagBinBytes(value.bytesValue.toSlice()))
    try tagBinAppendUnknownFields(ref result, value.tagBinUnknownFields.toSlice())
    return result
}

private func tagBinEncodeProperty(value: *const Property)->Value fail
{
    var result = try Value.record(tagBinTypeId(SccPropertyTypeId), 1)
    try result.addFieldMove(1, try tagBinText(value.name))
    try result.addFieldMove(2, try tagBinEncodeMetadata(ref value.value))
    try tagBinAppendUnknownFields(ref result, value.tagBinUnknownFields.toSlice())
    return result
}

private func tagBinEncodeProperties(values: Array!{Property})->Value fail
{
    var result = Value.array()
    for ref property in values
    {
        try result.appendMove(try tagBinEncodeProperty(property))
    }

    return result
}

private func tagBinEncodeEntry(value: *const Entry)->Value fail
{
    var result = try Value.record(tagBinTypeId(SccEntryTypeId), 1)
    try result.addFieldMove(1, tagBinGuid(value.id))
    try result.addFieldMove(2, tagBinGuid(value.parentId))
    try result.addFieldMove(3, Value.fromU64(cast(u64, value.kind)))
    try result.addFieldMove(4, try tagBinText(value.name))

    try result.addFieldMove(5, try tagBinTexts(value.tags))
    try result.addFieldMove(6, tagBinGuid(value.primaryChunk))

    var variants = Value.array()
    for variant in value.variantChunks
    {
        try variants.appendMove(tagBinGuid(variant))
    }

    try result.addFieldMove(7, #move variants)

    try result.addFieldMove(8, try tagBinEncodeProperties(value.properties))
    try tagBinAppendUnknownFields(ref result, value.tagBinUnknownFields.toSlice())
    return result
}

private func tagBinEncodeManifest(value: *const Manifest)->Value fail
{
    var result = try Value.record(tagBinTypeId(SccManifestTypeId), 1)
    try result.addFieldMove(1, Value.fromU64(value.version))
    try result.addFieldMove(2, Value.fromU64(value.profileVersion))
    try result.addFieldMove(3, try tagBinText(value.name))
    try result.addFieldMove(4, try tagBinText(value.description))
    try result.addFieldMove(5, try tagBinEncodeDateTime(value.createdAt, value.tagBinCreatedAtUnknownFields.toSlice()))
    try result.addFieldMove(6, try tagBinEncodeDateTime(value.modifiedAt, value.tagBinModifiedAtUnknownFields.toSlice()))

    try result.addFieldMove(7, try tagBinTexts(value.tags))

    var entries = Value.array()
    for ref entry in value.entries
    {
        try entries.appendMove(try tagBinEncodeEntry(entry))
    }

    try result.addFieldMove(8, #move entries)

    try result.addFieldMove(9, try tagBinEncodeProperties(value.properties))
    try result.addFieldMove(10, tagBinBytes(value.profileData.toSlice()))
    try tagBinAppendUnknownFields(ref result, value.tagBinUnknownFields.toSlice())
    return result
}

private func tagBinEncodeChunk(value: *const ChunkInfo)->Value fail
{
    var result = try Value.record(tagBinTypeId(SccChunkTypeId), 1)
    try result.addFieldMove(1, tagBinGuid(value.id))
    try result.addFieldMove(2, tagBinGuid(value.typeId))
    try result.addFieldMove(3, tagBinGuid(value.roleId))
    try result.addFieldMove(4, tagBinGuid(value.codecId))
    try result.addFieldMove(5, Value.fromU64(value.schemaVersion))
    try result.addFieldMove(6, Value.fromU64(cast(u64, value.flags)))
    try result.addFieldMove(7, Value.fromU64(value.offset))
    try result.addFieldMove(8, Value.fromU64(value.storedSize))
    try result.addFieldMove(9, Value.fromU64(value.decodedSize))
    try result.addFieldMove(10, Value.fromU64(value.storedChecksum))
    try result.addFieldMove(11, Value.fromU64(value.decodedChecksum))
    try tagBinAppendUnknownFields(ref result, value.tagBinUnknownFields.toSlice())
    return result
}

private func tagBinEncodeHeader(value: *const Header)->Array!{u8} fail
{
    var result = try Value.record(tagBinTypeId(SccHeaderTypeId), 1)
    try result.addFieldMove(1, tagBinGuid(value.containerKind))
    try result.addFieldMove(2, tagBinGuid(value.containerId))
    try result.addFieldMove(3, Value.fromU64(value.generation))
    try result.addFieldMove(4, Value.fromU64(value.declaredFileSize))
    try result.addFieldMove(5, try tagBinEncodeManifest(ref value.manifest))

    var chunks = Value.array()
    for ref chunk in value.chunks
    {
        try chunks.appendMove(try tagBinEncodeChunk(chunk))
    }

    try result.addFieldMove(6, #move chunks)
    try tagBinAppendUnknownFields(ref result, value.tagBinUnknownFields.toSlice())
    return try TagBin.encode(ref result)
}

private func tagBinRequireRecord(value: *const Value, typeIdText: string) fail
{
    if value.valueKind() != .Record or
       try value.getTypeId() != tagBinTypeId(typeIdText)
    {
        fail InvalidFormatError{"SCC TagBin header contains a record with the wrong type ID"}
    }

    let version = try value.getSchemaVersion()

    // This SCC v2 reader implements schema 1 for every record; later record schemas
    // require an explicit migration policy rather than silently decoding a partial shape.
    if version != 1
    {
        fail InvalidVersion{wantedVersion: 1, foundVersion: version}
    }
}

private func tagBinField(value: *const Value, id: u32)->*const Value fail
{
    let field = value.findField(id)
    if not field
    {
        fail InvalidFormatError{"SCC TagBin header is missing a required field"}
    }

    return field
}

private func tagBinU64(record: *const Value, id: u32)->u64 fail => try (tagBinField(record, id)).asU64()

private func tagBinInteger!{T}(record: *const Value, id: u32)->T fail
{
    let result = try tagBinU64(record, id)
    if result >> (#sizeof(T) * 8)
    {
        fail InvalidFormatError{"SCC TagBin integer does not fit its field"}
    }

    return cast(T, result)
}

private func tagBinTextValue(record: *const Value, id: u32)->String fail => try (tagBinField(record, id)).asText()

private func tagBinTextValues(record: *const Value, id: u32)->Array!{String} fail
{
    var result: #returntype
    let items = try (tagBinField(record, id)).arrayItems()
    for ref item in items
    {
        result.add(try item.asText())
    }

    return result
}

private func tagBinBytesValue(value: *const Value)->Array!{u8} fail
{
    if value.valueKind() != .Bytes
    {
        fail InvalidFormatError{"SCC TagBin header field is not a byte string"}
    }

    return try value.asBytes()
}

private func tagBinDecodeGuid(value: *const Value)->Guid128 fail
{
    let bytes = try tagBinBytesValue(value)
    if bytes.count != 16
    {
        fail InvalidFormatError{"SCC TagBin GUID must contain 16 bytes"}
    }

    return Guid128.fromBytes(bytes.toSlice())
}

private func tagBinDecodeDateTime(value: *const Value, unknownFields: *Array!{Serialization.UnknownField})->Time.DateTime fail
{
    try tagBinRequireRecord(value, SccDateTimeTypeId)
    deref unknownFields = try tagBinCaptureUnknownFields(value, 7)
    return Time.DateTime{
        year: try tagBinInteger!{u16}(value, 1),
        month: try tagBinInteger!{u16}(value, 2),
        day: try tagBinInteger!{u16}(value, 3),
        hour: try tagBinInteger!{u16}(value, 4),
        minute: try tagBinInteger!{u16}(value, 5),
        second: try tagBinInteger!{u16}(value, 6),
        millisecond: try tagBinInteger!{u16}(value, 7)}
}

private func tagBinDecodeMetadata(value: *const Value)->MetadataValue fail
{
    const Kinds: [?] MetadataKind = [.Text, .Signed, .Unsigned, .Float, .Boolean, .Bytes]

    try tagBinRequireRecord(value, SccMetadataTypeId)
    let kind = try tagBinU64(value, 1)
    if kind >= Kinds.count
    {
        fail InvalidFormatError{"SCC TagBin metadata kind is invalid"}
    }

    var bytes  = try tagBinBytesValue(try tagBinField(value, 7))
    var text   = try tagBinTextValue(value, 2)
    var result = MetadataValue{
        kind: Kinds[kind],
        textValue: #move text,
        signedValue: try (tagBinField(value, 3)).asS64(),
        unsignedValue: try tagBinU64(value, 4),
        floatValue: try (tagBinField(value, 5)).asF64(),
        booleanValue: try (tagBinField(value, 6)).asBool(),
        bytesValue: #move bytes}
    result.tagBinUnknownFields = try tagBinCaptureUnknownFields(value, 7)
    return result
}

private func tagBinDecodeProperty(value: *const Value)->Property fail
{
    try tagBinRequireRecord(value, SccPropertyTypeId)
    var name     = try tagBinTextValue(value, 1)
    let metadata = try tagBinDecodeMetadata(try tagBinField(value, 2))
    var result   = Property{name: #move name, value: metadata}
    result.tagBinUnknownFields = try tagBinCaptureUnknownFields(value, 2)
    return result
}

private func tagBinDecodeProperties(record: *const Value, id: u32)->Array!{Property} fail
{
    var result: #returntype
    let items = try (tagBinField(record, id)).arrayItems()
    for ref item in items
    {
        result.add(try tagBinDecodeProperty(item))
    }

    return result
}

private func tagBinDecodeEntry(value: *const Value)->Entry fail
{
    try tagBinRequireRecord(value, SccEntryTypeId)
    let rawKind = try tagBinU64(value, 3)
    if rawKind > cast(u64, EntryKind.File)
    {
        fail InvalidFormatError{"SCC TagBin entry kind is invalid"}
    }

    var name = try tagBinTextValue(value, 4)
    var variants: Array!{Guid128}
    let variantValues = try (tagBinField(value, 7)).arrayItems()
    for ref variant in variantValues
    {
        variants.add(try tagBinDecodeGuid(variant))
    }

    var result = Entry{
        id: try tagBinDecodeGuid(try tagBinField(value, 1)),
        parentId: try tagBinDecodeGuid(try tagBinField(value, 2)),
        kind: rawKind == 0 ? EntryKind.Directory : EntryKind.File,
        name: #move name,
        tags: try tagBinTextValues(value, 5),
        primaryChunk: try tagBinDecodeGuid(try tagBinField(value, 6)),
        variantChunks: variants,
        properties: try tagBinDecodeProperties(value, 8)}
    result.tagBinUnknownFields = try tagBinCaptureUnknownFields(value, 8)
    return result
}

private func tagBinDecodeManifest(value: *const Value)->Manifest fail
{
    try tagBinRequireRecord(value, SccManifestTypeId)
    var name        = try tagBinTextValue(value, 3)
    var description = try tagBinTextValue(value, 4)

    var entries: Array!{Entry}
    let entryValues = try (tagBinField(value, 8)).arrayItems()
    for ref entry in entryValues
    {
        entries.add(try tagBinDecodeEntry(entry))
    }

    var profileData = try tagBinBytesValue(try tagBinField(value, 10))
    var createdAtUnknownFields:  Array!{Serialization.UnknownField}
    var modifiedAtUnknownFields: Array!{Serialization.UnknownField}
    var createdAt   = try tagBinDecodeDateTime(try tagBinField(value, 5), ref createdAtUnknownFields)
    var modifiedAt  = try tagBinDecodeDateTime(try tagBinField(value, 6), ref modifiedAtUnknownFields)
    var result      = Manifest{
        version: try tagBinInteger!{u32}(value, 1),
        profileVersion: try tagBinInteger!{u32}(value, 2),
        name: #move name,
        description: #move description,
        createdAt: #move createdAt,
        modifiedAt: #move modifiedAt,
        tags: try tagBinTextValues(value, 7),
        entries: entries,
        properties: try tagBinDecodeProperties(value, 9),
        profileData: #move profileData}
    result.tagBinUnknownFields = try tagBinCaptureUnknownFields(value, 10)
    result.tagBinCreatedAtUnknownFields  = #move createdAtUnknownFields
    result.tagBinModifiedAtUnknownFields = #move modifiedAtUnknownFields
    return result
}

private func tagBinDecodeChunk(value: *const Value)->ChunkInfo fail
{
    try tagBinRequireRecord(value, SccChunkTypeId)
    let rawFlags = try tagBinU64(value, 6)
    if rawFlags > 0x1F
    {
        fail InvalidFormatError{"SCC TagBin chunk flags contain unsupported bits"}
    }

    var result = ChunkInfo{
        id: try tagBinDecodeGuid(try tagBinField(value, 1)),
        typeId: try tagBinDecodeGuid(try tagBinField(value, 2)),
        roleId: try tagBinDecodeGuid(try tagBinField(value, 3)),
        codecId: try tagBinDecodeGuid(try tagBinField(value, 4)),
        schemaVersion: try tagBinInteger!{u32}(value, 5),
        flags: cast(ChunkFlags, rawFlags),
        offset: try tagBinU64(value, 7),
        storedSize: try tagBinU64(value, 8),
        decodedSize: try tagBinU64(value, 9),
        storedChecksum: try tagBinInteger!{u32}(value, 10),
        decodedChecksum: try tagBinInteger!{u32}(value, 11)}
    result.tagBinUnknownFields = try tagBinCaptureUnknownFields(value, 11)
    return result
}

private func tagBinDecodeHeader(bytes: [..] const u8)->Header fail
{
    var value = try TagBin.decode(bytes)
    try tagBinRequireRecord(ref value, SccHeaderTypeId)
    var chunks: Array!{ChunkInfo}
    let chunkValues = try (tagBinField(ref value, 6)).arrayItems()
    for ref chunk in chunkValues
    {
        chunks.add(try tagBinDecodeChunk(chunk))
    }

    let manifest = try tagBinDecodeManifest(try tagBinField(ref value, 5))
    var result   = Header{
        containerKind: try tagBinDecodeGuid(try tagBinField(ref value, 1)),
        containerId: try tagBinDecodeGuid(try tagBinField(ref value, 2)),
        generation: try tagBinU64(ref value, 3),
        declaredFileSize: try tagBinU64(ref value, 4),
        manifest: manifest,
        chunks: chunks}
    result.tagBinUnknownFields = try tagBinCaptureUnknownFields(ref value, 6)
    return result
}

internal struct PendingChunk
{
    info:           ChunkInfo
    alignment:      u32
    bytes:          Array!{u8}
    sourceFile:     String
    sourceOffset:   u64
    sourceFileSize: u64
    sourceChecksum: u32
    patchOffset:    u64
    patchBytes:     Array!{u8}
    hasPatch:       bool
}

// Groups consecutive payloads so that the host writes them with one call.
private struct SpanBatch
{
    spans: [File.WriteSpanBatchSize] File.WriteSpan
    count: u64
}

private impl SpanBatch
{
    mtd add(output: *File.FileStream, bytes: [..] const u8) fail
    {
        .spans[.count] = bytes
        .count         += 1
        if .count == .spans.count
        {
            try .flush(output)
        }
    }

    mtd flush(output: *File.FileStream) fail
    {
        if .count
        {
            try output.writeSpans(.spans[until .count])
            .count = 0
        }
    }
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
        formatMajor:  u16
    }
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
func deflateCodecId()->Guid128 => tagBinTypeId("21bf86c9-55f7-4c90-a454-2f070a0f6e9b")

private func addCodec(codecs: *Array!{ICodec}, codec: ICodec)
{
    Swag.assert(not codec.id().isNull())
    Swag.assert(codec.id() != deflateCodecId())
    Swag.assert(not findCodec(deref codecs, codec.id()))
    codecs.add(codec)
}

private func findCodec(codecs: Array!{ICodec}, id: Guid128)->maybe ICodec
{
    for codec in codecs where codec.id() == id
    {
        return codec
    }

    return null
}

// Fails when `decoded` bytes are more than `maxRatio` times the `stored` ones.
private func checkExpansion(stored, decoded: u64, maxRatio: u64) fail
{
    var excessive = decoded != 0
    if stored
    {
        let ratio = decoded / stored
        excessive = ratio > maxRatio or (ratio == maxRatio and decoded % stored)
    }

    if excessive
    {
        fail OverflowError{"SCC chunk expansion ratio exceeds the configured limit"}
    }
}

// Fails when a mutable chunk is compressed or claims a checksum that later edits would break.
private func checkMutable(info: *const ChunkInfo) fail
{
    if info.flags.has(.Mutable) and
       (not info.codecId.isNull() or
        info.decodedSize != info.storedSize or
        info.storedChecksum or
        info.decodedChecksum)
    {
        fail InvalidFormatError{"SCC mutable chunk metadata is invalid"}
    }
}

// Overwrites the part of `block` that a patch covers; both offsets are relative to the chunk.
private func applyPatch(block: [..] u8, blockOffset: u64, patch: [..] const u8, patchOffset: u64)
{
    let start = Math.max(blockOffset, patchOffset)
    let end   = Math.min(blockOffset + block.count, patchOffset + patch.count)
    if start < end
    {
        Slice.copy(block[start - blockOffset until end - blockOffset], patch[start - patchOffset until end - patchOffset])
    }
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
        where ends .chunks
        where ends .chunkIndices
        where ends .header
    {
        Swag.assert(not containerKind.isNull())
        .header = {}
        .chunks.clear()
        .chunkIndices.clear()
        .header.containerKind = containerKind
        .header.containerId   = Guid128.random()
        .limits = limits
    }

    // Checks that `major` matches the SCC version written by [[Core.Scc.Writer.saveAtomic]].
    mtd setFormatVersion(major: u16) fail
    {
        if major != FormatMajor
        {
            fail InvalidVersion{wantedVersion: FormatMajor, foundVersion: major}
        }
    }

    // Returns the persistent identity assigned to this container.
    mtd const id()->Guid128 => .header.containerId

    // Returns mutable header metadata to populate before saving.
    mtd manifest()->*Manifest
        where result from .header => ref .header.manifest

    // Replaces the persistent identity and generation when rewriting an existing container.
    mtd setIdentity(id: Guid128, generation: u64)
    {
        .header.containerId = id
        .header.generation  = generation
    }

    // Registers a borrowed custom chunk codec.
    mtd registerCodec(codec: ICodec)->void
        where .codecs keeps codec
        where ends .codecs
        where .codecs apart from codec => addCodec(ref .codecs, codec)

    private mtd const checkNewChunk(id: Guid128) fail
    {
        if .chunks.count >= .limits.maxChunkCount
        {
            fail OverflowError{"SCC writer chunk count exceeds its configured limit"}
        }

        if .chunkIndices.contains(id)
        {
            fail BadParameterError{"SCC chunk identifiers must be unique"}
        }
    }

    private mtd const checkStoredSize(info: *const ChunkInfo) fail
    {
        if info.storedSize > .limits.maxStoredChunk or info.decodedSize > .limits.maxDecodedChunk
        {
            fail OverflowError{"SCC chunk exceeds the writer size limit"}
        }

        try checkExpansion(info.storedSize, info.decodedSize, .limits.maxExpansionRatio)
    }

    // Returns a chunk of an open reader that this writer can take.
    private mtd const openSource(reader: *const Reader, id: Guid128)->*const ChunkInfo fail
    {
        if not reader.stream.isOpen()
        {
            fail BadParameterError{"SCC source reader has no open file"}
        }

        let info = reader.findChunk(id)
        if not info
        {
            fail BadParameterError{"SCC reader has no chunk with this identifier"}
        }

        try .checkNewChunk(id)
        return info
    }

    // Returns a chunk described by `options`, under a new identifier when they give none.
    private mtd const preparePending(options: ChunkOptions)->PendingChunk fail
    {
        let id = options.id.isNull() ? Guid128.random() : options.id
        try .checkNewChunk(id)
        with var result: #returntype
        {
            .info.id            = id
            .info.typeId        = options.typeId
            .info.roleId        = options.roleId
            .info.codecId       = options.codecId
            .info.schemaVersion = options.schemaVersion
            .info.flags         = options.flags
            .alignment          = Math.max(options.alignment, 1)
        }

        return result
    }

    private mtd addPending(pending: #move PendingChunk)->Guid128
    {
        let id = pending.info.id
        .chunkIndices.add(id, .chunks.count)
        .chunks.add(#move pending)
        return id
    }

    // Adds an independently addressable payload and returns its stable chunk identifier.
    mtd addChunk(source: [..] const u8, options: ChunkOptions)->Guid128 fail
        where ends .chunks
        where ends .chunkIndices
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

        if source.count > .limits.maxDecodedChunk
        {
            fail OverflowError{"SCC decoded chunk exceeds the writer size limit"}
        }

        if options.codecId.isNull() and source.count > .limits.maxStoredChunk
        {
            fail OverflowError{"SCC stored chunk exceeds the writer size limit"}
        }

        var pending = try .preparePending(options)
        pending.info.decodedSize = source.count
        if options.flags.has(.Mutable)
        {
            if not options.codecId.isNull()
            {
                fail BadParameterError{"SCC mutable chunks must be stored without a codec"}
            }

            pending.info.decodedChecksum = 0
        }
        else
        {
            pending.info.decodedChecksum = Hash.Crc32.compute(source)
        }

        pending.bytes = try encodePayload(.codecs, options.codecId, source)
        pending.info.storedSize = pending.bytes.count
        if pending.info.storedSize > .limits.maxStoredChunk
        {
            fail OverflowError{"SCC stored chunk exceeds the writer size limit"}
        }

        try checkExpansion(pending.info.storedSize, pending.info.decodedSize, .limits.maxExpansionRatio)

        pending.info.storedChecksum = options.flags.has(.Mutable) ? 0 :
                                      options.codecId.isNull() ? pending.info.decodedChecksum : Hash.Crc32.compute(pending.bytes.toSlice())
        return .addPending(#move pending)
    }

    // Restores the pending chunk list after a caller stages temporary metadata chunks.
    internal mtd truncateChunks(count: u64)
        where ends .chunks
    {
        Swag.assert(count <= .chunks.count)
        while .chunks.count > count
        {
            .chunkIndices.remove(.chunks[.chunks.count - 1].info.id)
            .chunks.removeBack()
        }
    }

    // Adds an uncompressed file as a chunk without loading the complete file into memory.
    //
    // The source is read in bounded blocks to compute its checksum, then copied in bounded
    // blocks when the container is saved. The source must remain unchanged until saveAtomic
    // completes; a changed source fails the save and leaves the destination untouched.
    mtd addChunkFromFile(fileName: string, options: ChunkOptions)->Guid128 fail
        where ends .chunks
        where ends .chunkIndices
    {
        if options.flags.has(.Mutable)
        {
            fail BadParameterError{"mutable SCC chunks must be supplied as bytes"}
        }

        if not options.codecId.isNull()
        {
            fail UnsupportedFormatError{"SCC file chunks do not support whole-payload compression"}
        }

        var source = try File.openRead(fileName)
        let size   = try source.size()
        if size > .limits.maxStoredChunk or size > .limits.maxDecodedChunk
        {
            fail OverflowError{"SCC file chunk exceeds the writer size limit"}
        }

        var checksum: Hash.Crc32
        var buffer:   [64 * 1024] u8
        var remaining = size
        while remaining
        {
            let count = Math.min(remaining, buffer.count)
            if not (try source.readExact(buffer[until count]))
            {
                fail InvalidFormatError{"SCC source file changed while its checksum was computed"}
            }

            checksum.update(buffer[until count])
            remaining -= count
        }

        if try source.read(buffer[until 1])
        {
            fail InvalidFormatError{"SCC source file changed while its checksum was computed"}
        }

        var pending = try .preparePending(options)
        pending.info.storedSize      = size
        pending.info.decodedSize     = size
        pending.info.storedChecksum  = checksum.value()
        pending.info.decodedChecksum = checksum.value()
        pending.sourceFile           = fileName
        pending.sourceFileSize       = size
        pending.sourceChecksum       = checksum.value()
        return .addPending(#move pending)
    }

    // Adds a chunk's stored bytes without decoding or recompressing them.
    //
    // `source` is the owned result of [[Core.Scc.Reader.readStoredChunk]] or equivalent stored
    // bytes. The stored size and checksum must match `info`; the writer copies the bytes and
    // assigns a new offset on [[Core.Scc.Writer.saveAtomic]]. All other chunk metadata,
    // including an unknown codec identifier, is preserved.
    mtd addStoredChunk(source: [..] const u8, info: *const ChunkInfo) fail
        where ends .chunks
        where ends .chunkIndices
    {
        if info.id.isNull()
        {
            fail BadParameterError{"SCC stored chunk needs an identifier"}
        }

        try .checkNewChunk(info.id)
        if source.count != info.storedSize
        {
            fail BadParameterError{"SCC stored chunk size does not match its directory entry"}
        }

        try .checkStoredSize(info)

        try checkMutable(info)

        if not info.flags.has(.Mutable) and Hash.Crc32.compute(source) != info.storedChecksum
        {
            fail InvalidFormatError{"SCC stored chunk checksum does not match its bytes"}
        }

        var pending: PendingChunk
        pending.info      = deref info
        pending.alignment = 8
        pending.bytes.add(source)
        pending.sourceChecksum = Hash.Crc32.compute(source)
        discard .addPending(#move pending)
    }

    // Copies a stored chunk from an open reader without decoding or buffering its payload.
    //
    // The source file must remain unchanged until `saveAtomic` completes. The stored bytes are
    // verified while copying, and all chunk metadata including an unknown codec is preserved.
    mtd addStoredChunkFrom(reader: *Reader, id: Guid128) fail
        where ends .chunks
        where ends .chunkIndices
    {
        let info = try .openSource(reader, id)
        try .checkStoredSize(info)

        var pending: PendingChunk
        pending.info           = deref info
        pending.alignment      = 8
        pending.sourceFile     = reader.stream.name
        pending.sourceOffset   = info.offset
        pending.sourceFileSize = try reader.stream.version().size()
        pending.sourceChecksum = info.storedChecksum
        if info.flags.has(.Mutable)
        {
            var checksum: Hash.Crc32
            var buffer:   [64 * 1024] u8
            var copied = 0_u64
            while copied < info.storedSize
            {
                let count = Math.min(info.storedSize - copied, buffer.count)
                if not (try reader.stream.readFileRange(info.offset + copied, buffer[until count]))
                {
                    fail InvalidFormatError{"SCC mutable chunk is truncated"}
                }

                checksum.update(buffer[until count])
                copied += count
            }

            pending.sourceChecksum = checksum.value()
        }

        discard .addPending(#move pending)
    }

    // Copies an uncompressed chunk and replaces a fixed range without buffering the full payload.
    //
    // The source CRC is checked before the writer accepts the pending chunk. The replacement
    // keeps the chunk size unchanged; `saveAtomic` checks the source again while copying and
    // verifies the patched bytes against the new checksum before publishing the container.
    mtd addPatchedChunkFrom(reader: *Reader, id: Guid128, offset: u64, replacement: [..] const u8) fail
        where ends .chunks
        where ends .chunkIndices
    {
        let info = try .openSource(reader, id)
        if not info.codecId.isNull() or info.decodedSize != info.storedSize
        {
            fail UnsupportedFormatError{"SCC range patching requires an uncompressed chunk"}
        }

        if info.flags.has(.Mutable)
        {
            fail BadParameterError{"SCC mutable chunks must use patchMutableChunk"}
        }

        if not replacement.count or
           offset > info.storedSize or
           replacement.count > info.storedSize - offset
        {
            fail BadParameterError{"SCC replacement range is empty or outside the chunk"}
        }

        if info.storedSize > .limits.maxStoredChunk or info.decodedSize > .limits.maxDecodedChunk
        {
            fail OverflowError{"SCC chunk exceeds the writer size limit"}
        }

        let sourceFileSize = try reader.stream.version().size()
        if info.offset > sourceFileSize or info.storedSize > sourceFileSize - info.offset
        {
            fail InvalidFormatError{"SCC source chunk range runs past the end of the file"}
        }

        var sourceChecksum:  Hash.Crc32
        var patchedChecksum: Hash.Crc32
        var buffer:          [64 * 1024] u8
        var copied = 0_u64
        while copied < info.storedSize
        {
            let count = Math.min(info.storedSize - copied, buffer.count)
            if not (try reader.stream.readFileRange(info.offset + copied, buffer[until count]))
            {
                fail InvalidFormatError{"SCC source chunk is truncated"}
            }

            sourceChecksum.update(buffer[until count])
            applyPatch(buffer[until count], copied, replacement, offset)

            patchedChecksum.update(buffer[until count])
            copied += count
        }

        if sourceChecksum.value() != info.storedChecksum
        {
            fail InvalidFormatError{"SCC source chunk checksum does not match its directory entry"}
        }

        var pending: PendingChunk
        pending.info                 = deref info
        pending.alignment            = 8
        pending.sourceFile           = reader.stream.name
        pending.sourceOffset         = info.offset
        pending.sourceFileSize       = sourceFileSize
        pending.sourceChecksum       = sourceChecksum.value()
        pending.info.storedChecksum  = patchedChecksum.value()
        pending.info.decodedChecksum = patchedChecksum.value()
        pending.patchOffset          = offset
        pending.patchBytes.add(replacement)
        pending.hasPatch = true
        discard .addPending(#move pending)
    }

    // Writes a complete SCC v2 container to a temporary peer and atomically replaces `fileName`.
    //
    // Fails if the container identity is null or its generation is zero.
    mtd saveAtomic(fileName: string) fail
        where ends .header.chunks
    {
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

        let headerBytes = try .layoutHeader()
        let headerSize  = headerBytes.count()
        let prefix      = .makePrefix(ref headerBytes)
        var staged      = File.stage(fileName)
        var output      = try File.open(staged.path.toString(), .CreateNew, .Write, .Delete)
        try output.writeAll(prefix)
        try output.writeBuckets(ref headerBytes)

        var batch: SpanBatch
        var position = PrefixSize + headerSize
        for ref chunk in .chunks
        {
            if position < chunk.info.offset
            {
                try batch.flush(ref output)
                try output.padNewFile(position, chunk.info.offset, final: false)
            }

            if not chunk.sourceFile.isEmpty()
            {
                try batch.flush(ref output)
                try copySourceChunk(ref output, chunk)
            }
            else if chunk.bytes.count
            {
                try batch.add(ref output, chunk.bytes.toSlice())
            }

            position = chunk.info.offset + chunk.info.storedSize
        }

        try batch.flush(ref output)
        if position < .header.declaredFileSize
        {
            try output.padNewFile(position, .header.declaredFileSize, final: false)
        }

        // A trailing empty chunk can leave the cursor at the declared size without extending
        // the file on platforms where seeking does not materialize it.
        try output.resize(.header.declaredFileSize)

        try output.closeChecked()
        try staged.commit()
    }

    // Assigns every chunk offset and returns the encoded header that holds them.
    //
    // The offsets depend on the header size, which depends on how many bytes the offsets take.
    // Encoding is repeated until both agree.
    private mtd layoutHeader()->ConcatBuffer fail
    {
        var result: #returntype
        result.setBucketSize(16 * 1024)
        if .chunks.count > (Swag.U64.Max - 1) / 9 - 1
        {
            fail OverflowError{"SCC fixed-point iteration bound overflows"}
        }

        // Each offset and the declared size can cross at most nine additional
        // u64-varint widths. In the slowest cascade one value crosses per pass,
        // followed by a final stable pass.
        let maxIterations = (.chunks.count + 1) * 9 + 1
        for _ in maxIterations
        {
            let encoded = try tagBinEncodeHeader(ref .header)
            if encoded.count > .limits.maxHeaderSize
            {
                fail OverflowError{"SCC header exceeds the writer size limit"}
            }

            if encoded.count > Swag.U64.Max - PrefixSize
            {
                fail OverflowError{"SCC header exceeds the addressable file size"}
            }

            if not try .placeChunks(PrefixSize + encoded.count)
            {
                result.addBytes(encoded.toSlice())
                return result
            }
        }

        fail SerializationError{"SCC TagBin header layout did not reach a stable offset encoding"}
    }

    // Places the chunks after a header that ends at `headerEnd`, and returns whether anything moved.
    private mtd placeChunks(headerEnd: u64)->bool fail
    {
        var changed = false
        var offset  = try alignUp(headerEnd, 8)
        for ref chunk, index in .chunks
        {
            offset = try alignUp(offset, chunk.alignment)
            if chunk.info.storedSize > Swag.U64.Max - offset
            {
                fail OverflowError{"SCC chunk layout exceeds the addressable file size"}
            }

            if chunk.info.offset != offset or .header.chunks[index].offset != offset
            {
                changed = true
            }

            chunk.info.offset = offset
            .header.chunks[index].offset = offset
            offset += chunk.info.storedSize
        }

        if .header.declaredFileSize != offset
        {
            changed = true
            .header.declaredFileSize = offset
        }

        return changed
    }

    // Builds the fixed bytes that precede the encoded header.
    private mtd const makePrefix(header: *const ConcatBuffer)->[PrefixSize] u8
    {
        var checksum: Hash.Crc32
        for bucket in header where bucket.count
        {
            checksum.update(bucket.bytes())
        }

        // Only a mutable chunk needs a reader that knows the current minor version.
        var minor = 0_u16
        for ref chunk in .chunks where chunk.info.flags.has(.Mutable)
        {
            minor = FormatMinor
            break
        }

        var result: #returntype
        Slice.copy(result[until Magic.count], Magic)
        Math.writeLittleEndian!{u16}(result, 8, FormatMajor)
        Math.writeLittleEndian!{u16}(result, 10, minor)
        Math.writeLittleEndian!{u64}(result, 16, header.count())
        Math.writeLittleEndian!{u32}(result, 24, checksum.value())
        return result
    }

    // Copies the source file range of `chunk`, with its patch, and checks that it did not change.
    private func copySourceChunk(output: *File.FileStream, chunk: *const PendingChunk) fail
    {
        var source     = try File.openRead(chunk.sourceFile.toString())
        let sourceSize = try source.size()
        if sourceSize != chunk.sourceFileSize or
           chunk.sourceOffset > sourceSize or
           chunk.info.storedSize > sourceSize - chunk.sourceOffset
        {
            fail InvalidFormatError{"SCC source file changed before the container was saved"}
        }

        try source.seek(.Begin, chunk.sourceOffset)
        var sourceChecksum: Hash.Crc32
        var copyChecksum:   Hash.Crc32
        var buffer:         [64 * 1024] u8
        var copied = 0_u64
        while copied < chunk.info.storedSize
        {
            let block = buffer[until Math.min(chunk.info.storedSize - copied, buffer.count)]
            if not (try source.readExact(block))
            {
                fail InvalidFormatError{"SCC source file changed while the container was saved"}
            }

            sourceChecksum.update(block)
            if chunk.hasPatch
            {
                applyPatch(block, copied, chunk.patchBytes.toSlice(), chunk.patchOffset)
            }

            copyChecksum.update(block)
            try output.writeAll(block)
            copied += block.count
        }

        // A mutable chunk stores no checksum of its own.
        let expectedCopy = chunk.info.flags.has(.Mutable) ? chunk.sourceChecksum : chunk.info.storedChecksum
        if sourceChecksum.value() != chunk.sourceChecksum or copyChecksum.value() != expectedCopy
        {
            fail InvalidFormatError{"SCC source file changed while the container was saved"}
        }
    }
}

impl Reader
{
    // Checks every chunk of a header that ends at `headerEnd`, and indexes them by identifier.
    private func indexChunks(chunks: [..] const ChunkInfo, headerEnd, fileSize: u64, minor: u16, limits: ReadLimits)->HashTable!{Guid128, u64} fail
    {
        var result: #returntype
        result.reserve(chunks.count * 2)
        var previousEnd = headerEnd
        for ref chunk, index in chunks
        {
            if minor == 0 and chunk.flags.has(.Mutable)
            {
                fail UnsupportedFormatError{"SCC mutable chunks require format minor version 1"}
            }

            if chunk.id.isNull() or result.contains(chunk.id)
            {
                fail InvalidFormatError{"SCC chunk identifiers must be non-null and unique"}
            }

            result.add(chunk.id, index)
            if chunk.storedSize > limits.maxStoredChunk or chunk.decodedSize > limits.maxDecodedChunk
            {
                fail OverflowError{"SCC chunk exceeds the configured size limit"}
            }

            if chunk.offset < headerEnd or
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

            try checkMutable(chunk)

            try checkExpansion(chunk.storedSize, chunk.decodedSize, limits.maxExpansionRatio)
        }

        return result
    }

    // Initializes this reader and reads only the SCC prefix and header.
    //
    // A failed initialization leaves the previous file and metadata available.
    mtd initialize(fileName: string, limits: ReadLimits = {}) fail
        where ends .chunkIndices
        where ends .header
        where ends .stream
    {
        var stream = try File.openRead(fileName)

        var prefix: [PrefixSize] u8
        if not (try stream.readExact(prefix))
        {
            fail InvalidFormatError{"SCC prefix is truncated"}
        }

        if not Slice.equals(prefix[until Magic.count], Magic)
        {
            fail InvalidFormatError{"file does not contain an SCC signature"}
        }

        if Math.readLittleEndian!{u32}(prefix, 12) or Math.readLittleEndian!{u32}(prefix, 28)
        {
            fail UnsupportedFormatError{"SCC prefix contains unsupported flags"}
        }

        let major = Math.readLittleEndian!{u16}(prefix, 8)
        if major != FormatMajor
        {
            fail InvalidVersion{wantedVersion: FormatMajor, foundVersion: major}
        }

        let minor = Math.readLittleEndian!{u16}(prefix, 10)
        if minor > FormatMinor
        {
            fail InvalidVersion{wantedVersion: FormatMinor, foundVersion: minor}
        }

        let headerSize = Math.readLittleEndian!{u64}(prefix, 16)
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

        if Hash.Crc32.compute(headerBytes.toSlice()) != Math.readLittleEndian!{u32}(prefix, 24)
        {
            fail InvalidFormatError{"SCC header checksum does not match its bytes"}
        }

        var header = try tagBinDecodeHeader(headerBytes.toSlice())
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

        var chunkIndices = try indexChunks(header.chunks.toSlice(), PrefixSize + headerSize, fileSize, minor, limits)
        try validateManifest(ref header.manifest, ref chunkIndices)
        .stream.close()
        .stream       = #move stream
        .header       = #move header
        .chunkIndices = #move chunkIndices
        .formatMajor  = major
    }

    // Closes the underlying file while keeping the decoded header available.
    mtd close()
        where ends .stream
    {
        .stream.close()
    }

    // Releases the underlying file when the reader leaves scope.
    mtd opDrop()
        where ends .stream
    {
        .close()
    }

    // Registers a borrowed custom chunk codec.
    mtd registerCodec(codec: ICodec)->void
        where .codecs keeps codec
        where ends .codecs
        where .codecs apart from codec => addCodec(ref .codecs, codec)

    // Returns the container profile identifier.
    mtd const kind()->Guid128 => .header.containerKind

    // Returns the envelope major version from the last successful initialization.
    mtd const formatVersion()->u16 => .formatMajor

    // Returns the persistent container identity.
    mtd const id()->Guid128 => .header.containerId

    // Returns the container generation.
    mtd const generation()->u64 => .header.generation

    // Returns borrowed metadata valid until the next successful initialization or destruction.
    mtd const manifest()->*const Manifest
        where result from .header => ref .header.manifest

    // Returns borrowed chunk entries valid until the next successful initialization or destruction.
    mtd const chunks()->[..] const ChunkInfo
        where result from .header => .header.chunks.toSlice()

    // Finds a chunk by identifier, or returns `null` when it is absent.
    mtd const findChunk(id: Guid128)->maybe *const ChunkInfo
        where result from .header
    {
        let found = .chunkIndices.tryFind(id)
        if not found
        {
            return null
        }

        return ref .header.chunks[found.value]
    }

    private mtd const requireChunk(id: Guid128)->*const ChunkInfo fail
        where result from .header
    {
        let info = .findChunk(id)
        if not info
        {
            fail BadParameterError{"SCC has no chunk with this identifier"}
        }

        return info
    }

    // Finds the first chunk carrying `roleId`, or returns `null` when it is absent.
    mtd const findRole(roleId: Guid128)->maybe *const ChunkInfo
        where result from .header
    {
        for chunk in .header.chunks where chunk.roleId == roleId
        {
            return chunk
        }

        return null
    }

    // Reads stored bytes without requiring the chunk codec.
    //
    // A mutable chunk has no SCC-wide checksum; its owning format must validate its own integrity data.
    mtd readStoredChunk(id: Guid128)->Array!{u8} fail
    {
        let info = try .requireChunk(id)
        return try .readStoredPayload(info)
    }

    // Reads a bounded range from an uncompressed chunk into caller-owned memory.
    //
    // `offset` is relative to the chunk. The returned count is zero at the end of the chunk;
    // otherwise it is the smaller of the destination size and remaining chunk bytes. Range
    // reads check file bounds but cannot verify the chunk-wide CRC without reading the full
    // chunk. Mutable chunks leave integrity validation to their owning format. Compressed chunks
    // must be decoded with [[Core.Scc.Reader.readChunk]].
    mtd readChunkRange(id: Guid128, offset: u64, destination: [..] u8)->u64 fail
    {
        let info = try .requireChunk(id)
        if not info.codecId.isNull()
        {
            fail UnsupportedFormatError{"SCC range reads require an uncompressed chunk"}
        }

        if offset > info.decodedSize
        {
            fail BadParameterError{"SCC chunk range starts past the end of the chunk"}
        }

        if not .stream.isOpen()
        {
            fail BadParameterError{"SCC reader has no open file"}
        }

        let count = Math.min(destination.count, info.decodedSize - offset)
        if not count
        {
            return 0
        }

        if not (try .stream.readFileRange(info.offset + offset, destination[until count]))
        {
            fail InvalidFormatError{"SCC chunk range is truncated"}
        }

        return count
    }

    private mtd readStoredPayload(info: *const ChunkInfo)->Array!{u8} fail
    {
        if not .stream.isOpen()
        {
            fail BadParameterError{"SCC reader has no open file"}
        }

        var result: #returntype
        #[Swag.Trusted("The positioned read fills all the bytes, or this function fails without giving them")]
        {
            discard result.emplaceSlice(info.storedSize)
        }

        if not (try .stream.readFileRange(info.offset, result.toSlice()))
        {
            fail InvalidFormatError{"SCC chunk payload is truncated"}
        }

        if not info.flags.has(.Mutable) and Hash.Crc32.compute(result.toSlice()) != info.storedChecksum
        {
            fail InvalidFormatError{"SCC stored chunk checksum does not match its bytes"}
        }

        return result
    }

    // Reads and decompresses one chunk into owned bytes.
    //
    // Mutable chunks have no SCC-wide checksum; their owning format must validate its own records.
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

        let info   = try .requireChunk(id)
        let stored = try .readStoredPayload(info)
        if info.codecId.isNull()
        {
            // A stored chunk uses the same bytes for both representations.
            if not info.flags.has(.Mutable) and info.storedChecksum != info.decodedChecksum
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

// Replaces a fixed byte range inside a mutable SCC chunk without rewriting other chunks or its header.
//
// The chunk owner must keep its own crash-safe integrity data in the mutable payload. This operation
// validates the file version before writing, writes exactly `replacement.count` bytes, and flushes them.
func patchMutableChunk(fileName: string,
                       id:          Guid128,
                       offset:      u64,
                       replacement: [..] const u8) fail
{
    if not replacement.count
    {
        fail BadParameterError{"SCC mutable chunk replacement cannot be empty"}
    }

    var reader: Reader
    try reader.initialize(fileName)
    let info = try reader.requireChunk(id)
    if not info.flags.has(.Mutable)
    {
        fail BadParameterError{"SCC chunk is not mutable"}
    }

    if offset > info.storedSize or replacement.count > info.storedSize - offset
    {
        fail BadParameterError{"SCC mutable chunk replacement runs past the chunk"}
    }

    let absoluteOffset = info.offset + offset
    let version        = try reader.stream.version()
    reader.close()

    var output = try File.open(fileName, .Open, .ReadWrite, .ReadWrite | .Delete)
    if not version.sameVersion(try output.version())
    {
        fail InvalidFormatError{"SCC file changed before its mutable chunk was patched"}
    }

    try output.writeAllAt(absoluteOffset, replacement)
    try output.flush()
    try output.closeChecked()
}

impl Writer
{
    // Copies decoded metadata for a read/edit/write operation. The writer emits an SCC v2 header.
    // Payload chunks must still be supplied with addStoredChunk or addChunk.
    mtd copyHeaderFrom(reader: *const Reader)
        where ends .chunkIndices
        where ends .chunks
        where ends .header
    {
        .header = reader.header
        .chunks.clear()
        .chunkIndices.clear()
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

    return Slice.equals(magic, Magic)
}
