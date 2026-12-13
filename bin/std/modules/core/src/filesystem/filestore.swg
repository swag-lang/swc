#global public
#global namespace FileStore

using Core.Errors, Core.Serialization

// Name of the rebuildable catalogue file stored at the collection root.
const DatabaseFileName = "catalog.sfs"

// Extension used by every GUID-named item.
const ItemExtension = ".scc"

private const ItemKindId               = "b7830000-76a8-43b0-b789-549f1eac0001"
private const UserInfoTypeId           = "b7830000-76a8-43b0-b789-549f1eac0002"
private const UserInfoRoleId           = "b7830000-76a8-43b0-b789-549f1eac0003"
private const ReferencesTypeId         = "b7830000-76a8-43b0-b789-549f1eac0005"
private const ReferencesRoleId         = "b7830000-76a8-43b0-b789-549f1eac0006"
private const IndexedPropertyTypeId    = "b7830000-76a8-43b0-b789-549f1eac0106"
private const ReferenceStoreMagic      = "SWGREF1\0"
private const ReferenceStoreVersion    = 1_u32
private const ReferenceStoreHeaderSize = 20_u64
private const ReferenceSlotSize        = 64_u64
private const ReferencePairSize        = ReferenceSlotSize * 2
private const ReferenceSlotActive      = 1_u8
private const ReferenceSlotRemoved     = 2_u8
private const MaximumReferenceSlots    = 1_000_000_u64

// Indexed property value kinds. The kind and its matching value field form one logical value.
const PropertyText     = 1_u8
const PropertySigned   = 2_u8
const PropertyUnsigned = 3_u8
const PropertyFloat    = 4_u8
const PropertyBoolean  = 5_u8

private func storeId(text: string)->Guid128 => expect Guid128.parse(text)

// Identifies a reference stored inside one item payload.
#[Serialization.TagBinTypeId("b7830000-76a8-43b0-b789-549f1eac0101")]
#[Serialization.Version(1)]
struct Reference
{
    public
    {
        #[Serialization.TagBinFieldId(1)]
        targetId: Guid128     // GUID of the referenced item.
        #[Serialization.TagBinFieldId(2)]
        chunkId: Guid128     // Payload chunk that contains the reference.
        #[Serialization.TagBinFieldId(3)]
        byteOffset: u64     // Byte offset of the GUID field within the uncompressed payload.
    }

    private
    {
        #[Serialization.NoSerialize]
        slotIndex: u64
        #[Serialization.NoSerialize]
        slotSequence: u64
        #[Serialization.NoSerialize]
        slotCopy: u8
    }
}

// Stores the name and searchable metadata shown to users.
#[Serialization.TagBinTypeId("b7830000-76a8-43b0-b789-549f1eac0102")]
#[Serialization.Version(2)]
struct UserInfo
{
    public
    {
        #[Serialization.TagBinFieldId(1)]
        id: Guid128     // Immutable physical identity of the item.
        #[Serialization.TagBinFieldId(2)]
        name: String     // User-facing name.
        #[Serialization.TagBinFieldId(3)]
        parentId: Guid128     // Parent folder item, or null for the virtual root.
        #[Serialization.TagBinFieldId(4)]
        tags: Array!{String}     // Search terms attached to this item.
        #[Serialization.TagBinFieldId(5)]
        indexData: Array!{u8}     // Type-specific compact data owned by the item format.
        #[Serialization.TagBinFieldId(6)]
        properties: Array!{IndexedProperty}     // Typed values selected for catalogue search.
        #[Serialization.TagBinFieldId(7)]
        isFolder: bool     // Whether this item represents a virtual folder.
    }
}

// Stores one typed value selected for database-style metadata queries.
#[Serialization.TagBinTypeId("b7830000-76a8-43b0-b789-549f1eac0106")]
#[Serialization.Version(1)]
struct IndexedProperty
{
    public
    {
        #[Serialization.TagBinFieldId(1)]
        name: String     // Stable property name used by metadata queries.
        #[Serialization.TagBinFieldId(2)]
        kind: u8     // One of the Property* constants.
        #[Serialization.TagBinFieldId(3)]
        textValue: String     // Value used by PropertyText.
        #[Serialization.TagBinFieldId(4)]
        signedValue: s64     // Value used by PropertySigned.
        #[Serialization.TagBinFieldId(5)]
        unsignedValue: u64     // Value used by PropertyUnsigned.
        #[Serialization.TagBinFieldId(6)]
        floatValue: f64     // Value used by PropertyFloat.
        #[Serialization.TagBinFieldId(7)]
        booleanValue: bool     // Value used by PropertyBoolean.
    }
}

private struct ReferenceSlotValue
{
    present:   bool
    valid:     bool
    sequence:  u64
    state:     u8
    reference: Reference
}

private struct DecodedReferenceStore
{
    capacity:     u64
    nextSlot:     u64
    nextSequence: u64
    nextCopy:     u8
    references:   Array!{Reference}
}

private func storeWriteU32(bytes: *Array!{u8}, value: u32)
{
    for index in 4
    {
        bytes.add(Math.byteAt(value, index))
    }
}

private func storeWriteU64(bytes: *Array!{u8}, value: u64)
{
    for index in 8
    {
        bytes.add(Math.byteAt(value, index))
    }
}

private func storeReadU32(bytes: [..] const u8, offset: u64)->u32
{
    var value: u32
    for index in 4
    {
        value |= cast(u32, bytes[offset + index]) << (index * 8)
    }

    return value
}

private func storeReadU64(bytes: [..] const u8, offset: u64)->u64
{
    var value: u64
    for index in 8
    {
        value |= cast(u64, bytes[offset + index]) << (index * 8)
    }

    return value
}

private func encodeReferenceSlot(reference: *const Reference, sequence: u64, state: u8)->Array!{u8} fail
{
    if not sequence or
       (state != ReferenceSlotActive and state != ReferenceSlotRemoved) or
       reference.targetId.isNull() or
       reference.chunkId.isNull()
    {
        fail BadParameterError{"File Store reference slot is invalid"}
    }

    var bytes: Array!{u8}
    storeWriteU64(ref bytes, sequence)
    bytes.add(state)
    for 7
    {
        bytes.add(0_u8)
    }

    bytes.add(cast([..] const u8, reference.targetId.bytes))
    bytes.add(cast([..] const u8, reference.chunkId.bytes))
    storeWriteU64(ref bytes, reference.byteOffset)
    storeWriteU32(ref bytes, Hash.Crc32.compute(bytes.toSlice()))
    storeWriteU32(ref bytes, 0)
    Swag.assert(bytes.count == ReferenceSlotSize)
    return bytes
}

private func decodeReferenceSlot(bytes: [..] const u8)->ReferenceSlotValue fail
{
    if bytes.count != ReferenceSlotSize
    {
        fail InvalidFormatError{"File Store reference slot has an invalid size"}
    }

    var result: ReferenceSlotValue
    var allZero = true
    for byte in bytes
    {
        if byte
        {
            allZero = false
            break
        }
    }

    if allZero
    {
        return result
    }

    result.present  = true
    result.sequence = storeReadU64(bytes, 0)
    result.state    = bytes[8]
    if not result.sequence or
       (result.state != ReferenceSlotActive and result.state != ReferenceSlotRemoved) or
       storeReadU32(bytes, 56) != Hash.Crc32.compute(bytes[until 56]) or
       storeReadU32(bytes, 60) != 0
    {
        return result
    }

    for index in 7
    {
        if bytes[9 + index]
        {
            return result
        }
    }

    for index in 16
    {
        result.reference.targetId.bytes[index] = bytes[16 + index]
        result.reference.chunkId.bytes[index]  = bytes[32 + index]
    }

    result.reference.byteOffset = storeReadU64(bytes, 48)
    if result.reference.targetId.isNull() or
       result.reference.chunkId.isNull() or
       result.reference.byteOffset > Swag.U64.Max - 16
    {
        return result
    }

    result.valid = true
    return result
}

private func encodeReferenceStore(references: [..] const Reference,
                                  minimumCapacity = 0_u64)->Array!{u8} fail
{
    var nextSlot = 0_u64
    for reference in references
    {
        if reference.slotIndex == Swag.U64.Max
        {
            fail OverflowError{"File Store reference slot index exceeds the supported range"}
        }

        nextSlot = Math.max(nextSlot, reference.slotIndex + 1)
    }

    var capacity: u64
    if nextSlot
    {
        capacity = 4
        while capacity < nextSlot
        {
            if capacity > MaximumReferenceSlots / 2
            {
                fail OverflowError{"File Store reference store exceeds its slot limit"}
            }

            capacity *= 2
        }
    }

    while capacity < minimumCapacity
    {
        if capacity > MaximumReferenceSlots / 2
        {
            fail OverflowError{"File Store reference store exceeds its slot limit"}
        }

        capacity = capacity ? capacity * 2 : 4
    }

    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, ReferenceStoreMagic))
    storeWriteU32(ref bytes, ReferenceStoreVersion)
    storeWriteU32(ref bytes, cast(u32, capacity))
    storeWriteU32(ref bytes, Hash.Crc32.compute(bytes.toSlice()))
    bytes.resize(ReferenceStoreHeaderSize + capacity * ReferencePairSize)
    for reference in references
    {
        let slot   = try encodeReferenceSlot(reference, 1, ReferenceSlotActive)
        let offset = ReferenceStoreHeaderSize + reference.slotIndex * ReferencePairSize
        Swag.memcpy(ref bytes[offset], ref slot[0], ReferenceSlotSize)
    }

    return bytes
}

private func decodeReferenceStore(bytes: [..] const u8)->DecodedReferenceStore fail
{
    if bytes.count < ReferenceStoreHeaderSize or
       not Slice.equals(bytes[until 8], ReferenceStoreMagic)
    {
        fail InvalidFormatError{"File Store reference store header is invalid"}
    }

    let version = storeReadU32(bytes, 8)
    if version != ReferenceStoreVersion
    {
        fail InvalidVersion{wantedVersion: ReferenceStoreVersion, foundVersion: version}
    }

    let capacity = cast(u64, storeReadU32(bytes, 12))
    if capacity > MaximumReferenceSlots or
       Hash.Crc32.compute(bytes[until 16]) != storeReadU32(bytes, 16)
    {
        fail InvalidFormatError{"File Store reference store checksum or capacity is invalid"}
    }

    if capacity > (Swag.U64.Max - ReferenceStoreHeaderSize) / ReferencePairSize or
       bytes.count != ReferenceStoreHeaderSize + capacity * ReferencePairSize
    {
        fail InvalidFormatError{"File Store reference store length does not match its capacity"}
    }

    var result: DecodedReferenceStore
    result.capacity = capacity
    result.nextSlot = Swag.U64.Max
    for slot in capacity
    {
        let offset = ReferenceStoreHeaderSize + slot * ReferencePairSize
        let first  = try decodeReferenceSlot(bytes[offset until offset + ReferenceSlotSize])
        let second = try decodeReferenceSlot(bytes[offset + ReferenceSlotSize until offset + ReferencePairSize])

        if not first.valid and not second.valid
        {
            // The first publication of an empty slot can tear. Its unused copy is still zero.
            if first.present and second.present
            {
                fail InvalidFormatError{"File Store reference slot copies are both corrupt"}
            }

            if result.nextSlot == Swag.U64.Max
            {
                result.nextSlot     = slot
                result.nextSequence = 0
                result.nextCopy     = 0
            }

            continue
        }

        var current     = first
        var currentCopy = 0_u8
        if not first.valid or (second.valid and second.sequence > first.sequence)
        {
            current     = second
            currentCopy = 1
        }
        else if second.valid and
                second.sequence == first.sequence and
                (second.state != first.state or
                 second.reference.targetId != first.reference.targetId or
                 second.reference.chunkId != first.reference.chunkId or
                 second.reference.byteOffset != first.reference.byteOffset)
        {
            fail InvalidFormatError{"File Store reference slot copies conflict"}
        }

        if current.state == ReferenceSlotActive
        {
            current.reference.slotIndex    = slot
            current.reference.slotSequence = current.sequence
            current.reference.slotCopy     = currentCopy
            result.references.add(current.reference)
        }
        else if result.nextSlot == Swag.U64.Max
        {
            result.nextSlot     = slot
            result.nextSequence = current.sequence
            result.nextCopy     = currentCopy
        }
    }

    if result.nextSlot == Swag.U64.Max
    {
        result.nextSlot = capacity
    }

    return result
}

// Describes an item summary stored in the catalogue.
#[Serialization.TagBinTypeId("b7830000-76a8-43b0-b789-549f1eac0103")]
#[Serialization.Version(1)]
struct CatalogEntry
{
    public
    {
        #[Serialization.TagBinFieldId(1)]
        info: UserInfo
        #[Serialization.TagBinFieldId(2)]
        references: Array!{Reference}
        #[Serialization.TagBinFieldId(3)]
        versionToken: String
    }
}

// Describes one immediate virtual child returned by a catalog folder query.
struct VirtualChild
{
    public
    {
        name:     String      // Display name of the file or virtual subfolder.
        id:       Guid128     // Stable GUID of the file or folder item.
        isFolder: bool        // Whether this item represents a virtual folder.
    }
}

// Returns the stable physical path for `id` under the File Store root.
func itemPath(root: string, id: Guid128)->String fail
{
    if id.isNull()
    {
        fail BadParameterError{"File Store item GUID cannot be null"}
    }

    if not root.count
    {
        fail BadParameterError{"File Store root cannot be empty"}
    }

    let text = id.toString()
    return Path.combine(root,
                        "objects",
                        text[until 1],
                        text[1 until 2],
                        Format.toString("%.scc", text))
}

private func catalogPath(root: string)->String => Path.combine(root, DatabaseFileName)

internal func validateInfo(info: *const UserInfo) fail
{
    if info.id.isNull()
    {
        fail BadParameterError{"File Store item GUID cannot be null"}
    }

    if info.name.isEmpty() or not Utf8.isValid(info.name.toString())
    {
        fail InvalidFormatError{"File Store item name must be nonempty valid UTF-8"}
    }

    if info.parentId == info.id
    {
        fail BadParameterError{"File Store item cannot be its own parent folder"}
    }

    if info.isFolder and info.indexData.count
    {
        fail BadParameterError{"Folder items cannot carry type-specific payload data"}
    }

    if info.name.indexOf("/") != Swag.U64.Max or info.name.indexOf("\\") != Swag.U64.Max
    {
        fail BadParameterError{"File Store item name cannot contain a path separator"}
    }

    for tag in info.tags
    {
        if tag.isEmpty() or not Utf8.isValid(tag.toString())
        {
            fail BadParameterError{"File Store tags must be nonempty valid UTF-8"}
        }
    }

    for property in info.properties
    {
        if property.name.isEmpty() or not Utf8.isValid(property.name.toString())
        {
            fail BadParameterError{"File Store property names must be nonempty valid UTF-8"}
        }

        if property.kind != PropertyText and
           property.kind != PropertySigned and
           property.kind != PropertyUnsigned and
           property.kind != PropertyFloat and
           property.kind != PropertyBoolean
        {
            fail BadParameterError{"File Store property kind is invalid"}
        }

        if property.kind == PropertyText and not Utf8.isValid(property.textValue.toString())
        {
            fail InvalidFormatError{"File Store text properties must be valid UTF-8"}
        }
    }
}

private func storeAddField(record: *Serialization.Value, id: u32, value: #move Serialization.Value) fail
{
    try record.addFieldMove(id, #move value)
}

private func storeRequiredField(record: *const Serialization.Value, id: u32)->*const Serialization.Value fail
{
    let field = record.findField(id)
    if not field
    {
        fail InvalidFormatError{"File Store user-info record is missing a required field"}
    }

    return field
}

private func storeEncodeUserInfo(info: *const UserInfo)->Array!{u8} fail
{
    var record = try Serialization.Value.record(storeId(UserInfoTypeId), 2)
    try storeAddField(ref record, 1, Serialization.Value.fromBytes(cast([..] const u8, info.id.bytes)))
    try storeAddField(ref record, 2, Serialization.Value.fromText(info.name.toString()))
    try storeAddField(ref record, 3, Serialization.Value.fromBytes(cast([..] const u8, info.parentId.bytes)))

    var tags = Serialization.Value.array()
    for tag in info.tags
    {
        try tags.appendMove(Serialization.Value.fromText(tag.toString()))
    }

    try storeAddField(ref record, 4, #move tags)
    try storeAddField(ref record, 5, Serialization.Value.fromBytes(info.indexData.toSlice()))

    var properties = Serialization.Value.array()
    for ref property in info.properties
    {
        var item = try Serialization.Value.record(storeId(IndexedPropertyTypeId), 1)
        try storeAddField(ref item, 1, Serialization.Value.fromText(property.name.toString()))
        try storeAddField(ref item, 2, Serialization.Value.fromU64(property.kind))
        try storeAddField(ref item, 3, Serialization.Value.fromText(property.textValue.toString()))
        try storeAddField(ref item, 4, Serialization.Value.fromS64(property.signedValue))
        try storeAddField(ref item, 5, Serialization.Value.fromU64(property.unsignedValue))
        try storeAddField(ref item, 6, Serialization.Value.fromF64(property.floatValue))
        try storeAddField(ref item, 7, Serialization.Value.fromBool(property.booleanValue))
        try properties.appendMove(#move item)
    }

    try storeAddField(ref record, 6, #move properties)
    try storeAddField(ref record, 7, Serialization.Value.fromBool(info.isFolder))
    return try Serialization.TagBin.encode(ref record)
}

private func storeDecodeUserInfo(bytes: [..] const u8)->UserInfo fail
{
    let record = try Serialization.TagBin.decode(bytes)
    if try record.getTypeId() != storeId(UserInfoTypeId) or try record.getSchemaVersion() != 2
    {
        fail InvalidFormatError{"File Store user-info record has an unsupported type or version"}
    }

    var result: UserInfo
    let idBytes     = try storeRequiredField(ref record, 1).asBytes()
    let parentBytes = try storeRequiredField(ref record, 3).asBytes()
    if idBytes.count != 16 or parentBytes.count != 16
    {
        fail InvalidFormatError{"File Store user-info GUID must contain 16 bytes"}
    }

    for index in 16
    {
        result.id.bytes[index]       = idBytes[index]
        result.parentId.bytes[index] = parentBytes[index]
    }

    result.name      = try storeRequiredField(ref record, 2).asText()
    result.indexData = try storeRequiredField(ref record, 5).asBytes()
    result.isFolder  = try storeRequiredField(ref record, 7).asBool()
    let tags = try storeRequiredField(ref record, 4).arrayItems()
    for ref tag in tags
    {
        var text = try tag.asText()
        result.tags.add(#move text)
    }

    let properties = try storeRequiredField(ref record, 6).arrayItems()
    for ref item in properties
    {
        if try item.getTypeId() != storeId(IndexedPropertyTypeId)
        {
            fail InvalidFormatError{"File Store indexed property has an invalid type"}
        }

        var property: IndexedProperty
        property.name = try storeRequiredField(item, 1).asText()
        let kind = try storeRequiredField(item, 2).asU64()
        if kind > Swag.U8.Max
        {
            fail InvalidFormatError{"File Store indexed property kind is out of range"}
        }

        property.kind          = cast(u8, kind)
        property.textValue     = try storeRequiredField(item, 3).asText()
        property.signedValue   = try storeRequiredField(item, 4).asS64()
        property.unsignedValue = try storeRequiredField(item, 5).asU64()
        property.floatValue    = try storeRequiredField(item, 6).asF64()
        property.booleanValue  = try storeRequiredField(item, 7).asBool()
        result.properties.add(property)
    }

    return result
}

// Builds an SCC item with independent payload, reference, and user-info chunks.
#[Swag.NoCopy]
struct Writer
{
    private
    {
        writer:            Scc.Writer
        info:              UserInfo
        referenceItems:    Array!{Reference}
        payloadIds:        HashSet!{Guid128}
        plainPayloadIds:   HashSet!{Guid128}
        mutablePayloadIds: HashSet!{Guid128}
        initialized:       bool
    }
}

impl Writer
{
    // Starts a new item with a stable GUID. A null GUID is generated once and retained by the writer.
    mtd initialize(info: #move UserInfo)
    {
        .info = #move info
        if .info.id.isNull()
        {
            .info.id = Guid128.random()
        }

        .writer.initialize(storeId(ItemKindId))
        .writer.setIdentity(.info.id, 1)
        .writer.manifest().name = .info.name
        .writer.manifest().tags = .info.tags
        .referenceItems.clear()
        .payloadIds.clear()
        .plainPayloadIds.clear()
        .mutablePayloadIds.clear()
        .initialized = true
    }

    // Returns the immutable item GUID assigned by `initialize`.
    mtd const id()->Guid128 => .info.id

    // Adds an independently stored payload and returns its stable chunk ID.
    mtd addChunk(source: [..] const u8, options: Scc.ChunkOptions)->Guid128 fail
    {
        if not .initialized
        {
            fail BadParameterError{"File Store writer is not initialized"}
        }

        if .info.isFolder
        {
            fail BadParameterError{"Folder items cannot contain payload chunks"}
        }

        if options.roleId == storeId(UserInfoRoleId) or options.roleId == storeId(ReferencesRoleId)
        {
            fail BadParameterError{"File Store payload cannot use a reserved metadata role"}
        }

        let id = try .writer.addChunk(source, options)
        .payloadIds.add(id)
        if options.codecId.isNull()
        {
            .plainPayloadIds.add(id)
        }

        if options.flags.has(.Mutable)
        {
            .mutablePayloadIds.add(id)
        }

        return id
    }

    // Records a GUID reference at a byte offset inside an uncompressed payload chunk.
    mtd addReference(reference: Reference, payloadBytes: [..] const u8) fail
    {
        if not .initialized or
           .info.isFolder or
           reference.targetId.isNull() or
           reference.chunkId.isNull()
        {
            fail BadParameterError{"File Store reference needs an initialized writer and non-null IDs"}
        }

        if not .payloadIds.contains(reference.chunkId)
        {
            fail BadParameterError{"File Store reference names a payload that this writer does not own"}
        }

        if not .plainPayloadIds.contains(reference.chunkId)
        {
            fail BadParameterError{"File Store references require an uncompressed payload chunk"}
        }

        if not .mutablePayloadIds.contains(reference.chunkId)
        {
            fail BadParameterError{"File Store reference payload must be marked mutable"}
        }

        if reference.byteOffset > payloadBytes.count or 16 > payloadBytes.count - reference.byteOffset
        {
            fail BadParameterError{"File Store reference does not fit in the supplied payload"}
        }

        for index in 16
        {
            if payloadBytes[reference.byteOffset + cast(u64, index)] != reference.targetId.bytes[index]
            {
                fail BadParameterError{"File Store reference bytes do not match its target GUID"}
            }
        }

        for existing in .referenceItems where existing.chunkId == reference.chunkId
        {
            let existingEnd = existing.byteOffset + 16
            let newEnd      = reference.byteOffset + 16
            if reference.byteOffset < existingEnd and existing.byteOffset < newEnd
            {
                fail BadParameterError{"File Store references cannot overlap in one payload"}
            }
        }

        var storedReference = reference
        storedReference.slotIndex    = .referenceItems.count
        storedReference.slotSequence = 1
        storedReference.slotCopy     = 0
        .referenceItems.add(storedReference)
    }

    // Writes the item atomically at its deterministic sharded path.
    //
    // The writer retains its payloads and references for subsequent edits and saves.
    mtd save(root: string)->Guid128 fail
    {
        if not .initialized
        {
            fail BadParameterError{"File Store writer is not initialized"}
        }

        try validateInfo(ref .info)
        let path = try itemPath(root, .info.id)
        try Directory.create(Path.directoryName(path) orelse "", recurse: true)
        var generation = 1_u64
        if File.exists(path)
        {
            var existing: Scc.Reader
            try existing.initialize(path)
            if existing.kind() != storeId(ItemKindId) or existing.id() != .info.id
            {
                fail BadParameterError{"File Store item path is already owned by a different file"}
            }

            if existing.generation() == Swag.U64.Max
            {
                fail OverflowError{"SCC generation is exhausted"}
            }

            generation = existing.generation() + 1
        }

        .writer.setIdentity(.info.id, generation)

        // Metadata is derived for this save. Keep only the caller's payloads in the writer.
        defer .writer.truncateChunks(.payloadIds.count)
        var userOptions: Scc.ChunkOptions
        userOptions.typeId = storeId(UserInfoTypeId)
        userOptions.roleId = storeId(UserInfoRoleId)
        userOptions.flags  = .Metadata | .Required
        let userBytes = try storeEncodeUserInfo(ref .info)
        discard try .writer.addChunk(userBytes.toSlice(), userOptions)

        var referenceOptions: Scc.ChunkOptions
        referenceOptions.typeId = storeId(ReferencesTypeId)
        referenceOptions.roleId = storeId(ReferencesRoleId)
        referenceOptions.flags  = .Metadata | .Required | .Mutable
        let reserveSlots   = .referenceItems.count * 2
        let referenceBytes = try encodeReferenceStore(.referenceItems.toSlice(), reserveSlots)
        discard try .writer.addChunk(referenceBytes.toSlice(), referenceOptions)

        .writer.manifest().entries.clear()
        try .writer.saveAtomic(path)
        return .info.id
    }
}

// Opens one SCC item and decodes its indexed chunks without reading unrelated payloads.
#[Swag.NoCopy]
struct Reader
{
    private
    {
        reader:                Scc.Reader
        info:                  UserInfo
        referenceItems:        Array!{Reference}
        referenceChunkId:      Guid128
        referenceSlotCapacity: u64
        nextReferenceIndex:    u64
        nextReferenceSequence: u64
        nextReferenceCopy:     u8
        path:                  String
    }
}

impl Reader
{
    // Opens an item from its physical path and validates its identity and required index chunks.
    mtd initialize(path: string) fail
    {
        try .reader.initialize(path)
        if .reader.kind() != storeId(ItemKindId)
        {
            fail InvalidFormatError{"SCC file is not a Swag File Store item"}
        }

        var userChunk: maybe *const Scc.ChunkInfo
        var refsChunk: maybe *const Scc.ChunkInfo
        var userChunks = 0_u64
        var refsChunks = 0_u64
        for chunk in .reader.chunks()
        {
            if chunk.roleId == storeId(UserInfoRoleId)
            {
                userChunk  = chunk
                userChunks += 1
            }
            else if chunk.roleId == storeId(ReferencesRoleId)
            {
                refsChunk  = chunk
                refsChunks += 1
            }
        }

        if userChunks != 1 or refsChunks != 1
        {
            fail InvalidFormatError{"File Store item must contain exactly one user-info and reference chunk"}
        }

        let user = unwrap userChunk
        let referencesInfo = unwrap refsChunk
        if referencesInfo.flags.has(.Mutable) == false
        {
            fail InvalidFormatError{"File Store reference chunk is not mutable"}
        }

        var userBytes = try .reader.readChunk(user.id)
        var info      = try storeDecodeUserInfo(userBytes.toSlice())
        try validateInfo(ref info)
        .info = #move info
        if .info.id != .reader.id()
        {
            fail InvalidFormatError{"File Store item identity does not match its SCC identity"}
        }

        if .info.isFolder
        {
            for chunk in .reader.chunks()
            {
                if chunk.roleId != storeId(UserInfoRoleId) and chunk.roleId != storeId(ReferencesRoleId)
                {
                    fail InvalidFormatError{"Folder item contains a payload chunk"}
                }
            }
        }

        var referenceBytes = try .reader.readChunk(referencesInfo.id)
        let referenceStore = try decodeReferenceStore(referenceBytes.toSlice())
        .referenceItems        = referenceStore.references
        .referenceChunkId      = referencesInfo.id
        .referenceSlotCapacity = referenceStore.capacity
        .nextReferenceIndex    = referenceStore.nextSlot
        .nextReferenceSequence = referenceStore.nextSequence
        .nextReferenceCopy     = referenceStore.nextCopy
        var recoveredReferences: Array!{Reference}
        for ref reference in .referenceItems
        {
            let chunk = .reader.findChunk(reference.chunkId)
            if reference.targetId.isNull() or
               not chunk or
               not chunk.flags.has(.Mutable) or
               not chunk.codecId.isNull() or
               reference.byteOffset > chunk.decodedSize or
               16 > chunk.decodedSize - reference.byteOffset
            {
                fail InvalidFormatError{"File Store reference has an invalid target location"}
            }

            var actual: [16] u8
            if try .reader.readChunkRange(reference.chunkId, reference.byteOffset, actual) != actual.count
            {
                fail InvalidFormatError{"File Store reference location is truncated"}
            }

            var actualId: Guid128
            var isNull = true
            for index in actual.count
            {
                actualId.bytes[index] = actual[index]
                if actual[index] != 0
                {
                    isNull = false
                }
            }

            // The payload is authoritative after an interrupted payload-first patch/removal.
            // A zero GUID means the payload edit completed before the slot record did.
            if isNull
            {
                continue
            }

            reference.targetId = actualId
            for previous in recoveredReferences where previous.chunkId == reference.chunkId
            {
                if reference.byteOffset < previous.byteOffset + 16 and
                   previous.byteOffset < reference.byteOffset + 16
                {
                    fail InvalidFormatError{"File Store reference locations overlap"}
                }
            }

            recoveredReferences.add(reference)
        }

        .referenceItems = #move recoveredReferences

        .path = path
    }

    // Returns borrowed user metadata valid until the next successful initialization or destruction.
    mtd const userInfo()->*const UserInfo => ref .info

    // Returns the immutable GUID stored in the SCC envelope.
    mtd const id()->Guid128 => .reader.id()

    // Returns the SCC generation, incremented by atomic rewrites of this item.
    mtd const generation()->u64 => .reader.generation()

    // Returns borrowed references valid until the next successful initialization or destruction.
    mtd const references()->[..] const Reference => .referenceItems.toSlice()

    // Returns the number of fixed reference slots currently reserved in this item's SCC chunk.
    mtd const referenceCapacity()->u64 => .referenceSlotCapacity

    // Returns the next never-used fixed reference slot.
    mtd const nextReferenceSlot()->u64 => .nextReferenceIndex

    // Returns the chunk directory borrowed from the underlying SCC reader.
    mtd const chunks()->[..] const Scc.ChunkInfo => .reader.chunks()

    // Reads one complete uncompressed or registered-codec payload chunk.
    mtd readChunk(id: Guid128)->Array!{u8} fail => try .reader.readChunk(id)

    // Reads a range of an uncompressed payload without allocating the complete chunk.
    mtd readChunkRange(id: Guid128, offset: u64, destination: [..] u8)->u64 fail
        => try .reader.readChunkRange(id, offset, destination)
}

impl Reader
{
    // Closes the SCC file while retaining decoded metadata.
    mtd close() => .reader.close()

    // Releases the SCC file when this reader leaves scope.
    mtd opDrop() => .close()
}

private func patchReferenceSlot(path: string,
                                referenceChunkId: Guid128,
                                reference: *const Reference,
                                targetId: Guid128,
                                removed: bool = false) fail
{
    if reference.slotIndex == Swag.U64.Max or reference.slotSequence == Swag.U64.Max
    {
        fail OverflowError{"File Store reference slot sequence is exhausted"}
    }

    var changed = deref reference
    changed.targetId = targetId
    let sequence  = reference.slotSequence + 1
    let state     = removed ? ReferenceSlotRemoved : ReferenceSlotActive
    let encoded   = try encodeReferenceSlot(ref changed, sequence, state)
    let otherCopy = reference.slotCopy == 0 ? 1_u64 : 0_u64
    let offset    = ReferenceStoreHeaderSize + reference.slotIndex * ReferencePairSize + otherCopy * ReferenceSlotSize
    try Scc.patchMutableChunk(path, referenceChunkId, offset, encoded.toSlice())
}

private func rewriteReferenceStore(source: *Reader, references: [..] const Reference, capacity: u64) fail
{
    if source.generation() == Swag.U64.Max
    {
        fail OverflowError{"SCC generation is exhausted"}
    }

    var expanded: Array!{Reference}
    expanded.add(references)
    for ref reference, index in expanded
    {
        reference.slotIndex    = index
        reference.slotSequence = 1
        reference.slotCopy     = 0
    }

    let bytes = try encodeReferenceStore(expanded.toSlice(), capacity)
    let referenceChunk = source.reader.findChunk(source.referenceChunkId)
    if not referenceChunk
    {
        fail InvalidFormatError{"File Store reference chunk is missing"}
    }

    var writer: Scc.Writer
    writer.initialize(source.reader.kind())
    writer.copyHeaderFrom(ref source.reader)
    writer.setIdentity(source.id(), source.generation() + 1)
    for chunk in source.chunks()
    {
        if chunk.id != source.referenceChunkId
        {
            try writer.addStoredChunkFrom(ref source.reader, chunk.id)
        }
    }

    var options: Scc.ChunkOptions
    options.id            = referenceChunk.id
    options.typeId        = referenceChunk.typeId
    options.roleId        = referenceChunk.roleId
    options.schemaVersion = referenceChunk.schemaVersion
    options.flags         = referenceChunk.flags
    options.alignment     = 8
    discard try writer.addChunk(bytes.toSlice(), options)
    let path = source.path.toString()
    source.close()
    try writer.saveAtomic(path)
}

// Adds a reference to an existing item by claiming a fixed slot; capacity growth is rare and
// streams other SCC chunks through the atomic writer without buffering them in memory.
func addReference(path: string, reference: Reference) fail
{
    if reference.targetId.isNull() or reference.chunkId.isNull()
    {
        fail BadParameterError{"File Store reference target and chunk IDs must be non-null"}
    }

    var source: Reader
    try source.initialize(path)
    let payload = source.reader.findChunk(reference.chunkId)
    if not payload or not payload.codecId.isNull() or not payload.flags.has(.Mutable)
    {
        fail BadParameterError{"File Store references require an uncompressed mutable payload chunk"}
    }

    if reference.byteOffset > payload.decodedSize or 16 > payload.decodedSize - reference.byteOffset
    {
        fail BadParameterError{"File Store reference location exceeds its payload chunk"}
    }

    for existing in source.references() where existing.chunkId == reference.chunkId
    {
        if reference.byteOffset < existing.byteOffset + 16 and
           existing.byteOffset < reference.byteOffset + 16
        {
            fail BadParameterError{"File Store references cannot overlap in one payload"}
        }
    }

    var actual: [16] u8
    if try source.readChunkRange(reference.chunkId, reference.byteOffset, actual) != actual.count
    {
        fail InvalidFormatError{"File Store reference location is truncated"}
    }

    for index in 16 where actual[index] != reference.targetId.bytes[index]
    {
        fail InvalidFormatError{"File Store reference bytes do not match the stored payload"}
    }

    var added = reference
    if source.nextReferenceSlot() < source.referenceCapacity()
    {
        if source.nextReferenceSequence == Swag.U64.Max
        {
            fail OverflowError{"File Store reference slot sequence is exhausted"}
        }

        added.slotIndex    = source.nextReferenceSlot()
        added.slotSequence = source.nextReferenceSequence + 1
        added.slotCopy     = source.nextReferenceSequence ?
                             (source.nextReferenceCopy == 0 ? 1_u8 : 0_u8) : 0_u8
        let sequence = added.slotSequence
        let encoded  = try encodeReferenceSlot(ref added, sequence, ReferenceSlotActive)
        let offset   = ReferenceStoreHeaderSize + added.slotIndex * ReferencePairSize +
                       cast(u64, added.slotCopy) * ReferenceSlotSize
        let referenceChunk = source.referenceChunkId
        source.close()
        try Scc.patchMutableChunk(path, referenceChunk, offset, encoded.toSlice())
        return
    }

    var expanded: Array!{Reference}
    expanded.add(source.references())
    added.slotIndex    = expanded.count
    added.slotSequence = 1
    added.slotCopy     = 0
    expanded.add(added)
    let nextCapacity = Math.min(MaximumReferenceSlots,
                                Math.max(64, source.referenceCapacity() * 2))
    if nextCapacity < expanded.count
    {
        fail OverflowError{"File Store reference slot limit has been reached"}
    }

    try rewriteReferenceStore(ref source, expanded.toSlice(), nextCapacity)
}

private func rewriteUserInfo(path: string, info: *const UserInfo) fail
{
    try validateInfo(info)
    var source: Reader
    try source.initialize(path)
    if source.userInfo().id != info.id
    {
        fail BadParameterError{"File Store user metadata cannot change the item GUID"}
    }

    let userChunk = source.reader.findRole(storeId(UserInfoRoleId))
    if not userChunk
    {
        fail InvalidFormatError{"File Store item has no user-info chunk"}
    }

    if source.reader.generation() == Swag.U64.Max
    {
        fail OverflowError{"SCC generation is exhausted"}
    }

    var writer: Scc.Writer
    writer.initialize(source.reader.kind())
    writer.copyHeaderFrom(ref source.reader)
    writer.setIdentity(source.reader.id(), source.reader.generation() + 1)
    writer.manifest().name = info.name
    writer.manifest().tags = info.tags
    for chunk in source.reader.chunks()
    {
        if chunk.id != userChunk.id
        {
            try writer.addStoredChunkFrom(ref source.reader, chunk.id)
        }
    }

    var options: Scc.ChunkOptions
    options.id            = userChunk.id
    options.typeId        = userChunk.typeId
    options.roleId        = userChunk.roleId
    options.schemaVersion = userChunk.schemaVersion
    options.flags         = userChunk.flags
    let bytes = try storeEncodeUserInfo(info)
    discard try writer.addChunk(bytes.toSlice(), options)
    source.close()
    try writer.saveAtomic(path)
}

// Rewrites one item's display name and parent GUID without changing its GUID or references.
// Use `Catalog.rename` to validate the folder relationship and refresh an open catalog.
func rename(path: string, name: string, parentId: Guid128) fail
{
    var reader: Reader
    try reader.initialize(path)
    var info = deref reader.userInfo()
    info.name     = name
    info.parentId = parentId
    reader.close()
    try rewriteUserInfo(path, ref info)
}

// Replaces searchable tags, typed properties, and type-specific index data for one item.
func updateIndexData(path: string, tags: [..] const String, properties: [..] const IndexedProperty, indexData: [..] const u8) fail
{
    var reader: Reader
    try reader.initialize(path)
    var info = deref reader.userInfo()
    info.tags.clear()
    info.tags.add(tags)
    info.properties.clear()
    info.properties.add(properties)
    info.indexData.clear()
    info.indexData.add(indexData)
    reader.close()
    try rewriteUserInfo(path, ref info)
}

// Replaces one target GUID while preserving the item identity and unknown SCC chunks.
func patchReference(path: string, referenceIndex: u64, targetId: Guid128) fail
{
    if targetId.isNull()
    {
        fail BadParameterError{"File Store reference target cannot be null"}
    }

    var source: Reader
    try source.initialize(path)
    if referenceIndex >= source.references().count
    {
        fail BadParameterError{"File Store reference index is out of range"}
    }

    let reference = source.references()[referenceIndex]
    if reference.targetId == targetId
    {
        return
    }

    var actual: [16] u8
    if try source.readChunkRange(reference.chunkId, reference.byteOffset, actual) != actual.count
    {
        fail InvalidFormatError{"File Store reference location is truncated"}
    }

    for index in 16 where actual[index] != reference.targetId.bytes[index]
    {
        fail InvalidFormatError{"File Store reference bytes do not match the indexed target"}
    }

    let referenceChunk = source.referenceChunkId
    source.close()
    try Scc.patchMutableChunk(path, reference.chunkId, reference.byteOffset, targetId.bytes)
    try patchReferenceSlot(path, referenceChunk, ref reference, targetId)
}

// Removes one reference while preserving the item identity and unknown SCC chunks.
func removeReference(path: string, referenceIndex: u64) fail
{
    var source: Reader
    try source.initialize(path)
    if referenceIndex >= source.references().count
    {
        fail BadParameterError{"File Store reference index is out of range"}
    }

    let reference = source.references()[referenceIndex]
    var actual: [16] u8
    if try source.readChunkRange(reference.chunkId, reference.byteOffset, actual) != actual.count
    {
        fail InvalidFormatError{"File Store reference location is truncated"}
    }

    for index in 16 where actual[index] != reference.targetId.bytes[index]
    {
        fail InvalidFormatError{"File Store reference bytes do not match the indexed target"}
    }

    let referenceChunk = source.referenceChunkId
    source.close()
    var cleared: [16] u8
    try Scc.patchMutableChunk(path, reference.chunkId, reference.byteOffset, cleared)
    try patchReferenceSlot(path, referenceChunk, ref reference, reference.targetId, true)
}
