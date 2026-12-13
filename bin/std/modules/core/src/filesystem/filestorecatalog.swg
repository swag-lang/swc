#global public
#global namespace FileStore

using Core.Errors

private const CatalogMagic         = "SWGFSDB\0"
private const CatalogVersion       = 2_u32
private const CatalogHeaderSize    = 24_u64
private const CatalogMaxEventSize  = 64_u32 * 1024 * 1024
private const CatalogCompactEvents = 4096_u64
private const CatalogCompactBytes  = 32_u64 * 1024 * 1024

private enum CatalogEventKind: u8
{
    Upsert = 1
    Remove = 2
}

private struct CatalogCursor
{
    bytes:    [..] const u8
    position: u64
}

impl CatalogCursor
{
    private mtd readByte()->u8 fail
    {
        if .position >= .bytes.count
        {
            fail InvalidFormatError{"File Store catalogue record is truncated"}
        }

        let value = .bytes[.position]
        .position += 1
        return value
    }

    private mtd readU32()->u32 fail
    {
        if .bytes.count - .position < 4
        {
            fail InvalidFormatError{"File Store catalogue record is truncated"}
        }

        var value: u32
        for index in 4
        {
            value |= cast(u32, .bytes[.position + index]) << (index * 8)
        }

        .position += 4
        return value
    }

    private mtd readU64()->u64 fail
    {
        if .bytes.count - .position < 8
        {
            fail InvalidFormatError{"File Store catalogue record is truncated"}
        }

        var value: u64
        for index in 8
        {
            value |= cast(u64, .bytes[.position + index]) << (index * 8)
        }

        .position += 8
        return value
    }

    private mtd readGuid()->Guid128 fail
    {
        if .bytes.count - .position < 16
        {
            fail InvalidFormatError{"File Store catalogue GUID is truncated"}
        }

        var value: Guid128
        for index in 16
        {
            value.bytes[index] = .bytes[.position + index]
        }

        .position += 16
        return value
    }

    private mtd readSlice(count: u64)->[..] const u8 fail
    {
        if count > .bytes.count - .position
        {
            fail InvalidFormatError{"File Store catalogue field is truncated"}
        }

        let value = .bytes[.position until .position + count]
        .position += count
        return value
    }

    private mtd readString()->String fail
    {
        let size = try .readU32()
        if size > 16 * 1024 * 1024
        {
            fail OverflowError{"File Store catalogue string exceeds its size limit"}
        }

        let bytes = try .readSlice(size)
        if not Utf8.isValid(bytes)
        {
            fail InvalidFormatError{"File Store catalogue string is not valid UTF-8"}
        }

        return String.from(cast(string, bytes))
    }
}

private func catalogWriteU32(bytes: *Array!{u8}, value: u32)
{
    for index in 4
    {
        bytes.add(Math.byteAt(value, index))
    }
}

private func catalogWriteU64(bytes: *Array!{u8}, value: u64)
{
    for index in 8
    {
        bytes.add(Math.byteAt(value, index))
    }
}

private func catalogWriteString(bytes: *Array!{u8}, value: string) fail
{
    if value.count > Swag.U32.Max
    {
        fail OverflowError{"File Store catalogue string exceeds its size limit"}
    }

    catalogWriteU32(bytes, cast(u32, value.count))
    bytes.add(cast([..] const u8, value))
}

private func catalogEncodeEntry(entry: *const CatalogEntry)->Array!{u8} fail
{
    var bytes: Array!{u8}
    bytes.add(2_u8)
    bytes.add(cast([..] const u8, entry.info.id.bytes))
    try catalogWriteString(ref bytes, entry.info.name.toString())
    bytes.add(cast([..] const u8, entry.info.parentId.bytes))
    bytes.add(entry.info.isFolder ? 1_u8 : 0_u8)

    if entry.info.tags.count > Swag.U32.Max or
       entry.references.count > Swag.U32.Max or
       entry.info.indexData.count > Swag.U32.Max
    {
        fail OverflowError{"File Store catalogue collection exceeds its size limit"}
    }

    catalogWriteU32(ref bytes, cast(u32, entry.info.tags.count))
    for tag in entry.info.tags
    {
        try catalogWriteString(ref bytes, tag.toString())
    }

    if entry.info.properties.count > Swag.U32.Max
    {
        fail OverflowError{"File Store catalogue property count exceeds its size limit"}
    }

    catalogWriteU32(ref bytes, cast(u32, entry.info.properties.count))
    for ref property in entry.info.properties
    {
        try catalogWriteString(ref bytes, property.name.toString())
        bytes.add(property.kind)
        switch property.kind
        {
        case PropertyText:     try catalogWriteString(ref bytes, property.textValue.toString())
        case PropertySigned:   catalogWriteU64(ref bytes, cast #bit (u64, property.signedValue))
        case PropertyUnsigned: catalogWriteU64(ref bytes, property.unsignedValue)
        case PropertyFloat:    catalogWriteU64(ref bytes, cast #bit (u64, property.floatValue))
        case PropertyBoolean:  bytes.add(property.booleanValue ? 1_u8 : 0_u8)
        default: fail BadParameterError{"File Store property kind is invalid"}
        }
    }

    catalogWriteU32(ref bytes, cast(u32, entry.info.indexData.count))
    bytes.add(entry.info.indexData.toSlice())

    catalogWriteU32(ref bytes, cast(u32, entry.references.count))
    for reference in entry.references
    {
        bytes.add(cast([..] const u8, reference.targetId.bytes))
        bytes.add(cast([..] const u8, reference.chunkId.bytes))
        catalogWriteU64(ref bytes, reference.byteOffset)
    }

    try catalogWriteString(ref bytes, entry.versionToken.toString())
    if bytes.count > CatalogMaxEventSize
    {
        fail OverflowError{"File Store catalogue entry exceeds its size limit"}
    }

    return bytes
}

private func catalogDecodeEntry(bytes: [..] const u8)->CatalogEntry fail
{
    var cursor = CatalogCursor{bytes: bytes}
    if try cursor.readByte() != 2
    {
        fail InvalidVersion{wantedVersion: 2, foundVersion: 1}
    }

    var entry: CatalogEntry
    entry.info.id       = try cursor.readGuid()
    entry.info.name     = try cursor.readString()
    entry.info.parentId = try cursor.readGuid()
    let isFolder = try cursor.readByte()
    if isFolder > 1
    {
        fail InvalidFormatError{"File Store catalogue folder marker is invalid"}
    }

    entry.info.isFolder = isFolder != 0

    let tagCount = try cursor.readU32()
    if tagCount > 1_000_000
    {
        fail OverflowError{"File Store catalogue tag count exceeds its size limit"}
    }

    entry.info.tags.reserve(tagCount)
    for tagCount
    {
        entry.info.tags.add(try cursor.readString())
    }

    let propertyCount = try cursor.readU32()
    if propertyCount > 1_000_000
    {
        fail OverflowError{"File Store catalogue property count exceeds its size limit"}
    }

    entry.info.properties.reserve(propertyCount)
    for propertyCount
    {
        var property: IndexedProperty
        property.name = try cursor.readString()
        property.kind = try cursor.readByte()
        switch property.kind
        {
        case PropertyText:
            property.textValue = try cursor.readString()

        case PropertySigned:
            property.signedValue = cast #bit (s64, try cursor.readU64())

        case PropertyUnsigned:
            property.unsignedValue = try cursor.readU64()

        case PropertyFloat:
            property.floatValue = cast #bit (f64, try cursor.readU64())

        case PropertyBoolean:
            let value = try cursor.readByte()
            if value > 1
            {
                fail InvalidFormatError{"File Store boolean property is invalid"}
            }

            property.booleanValue = value != 0

        default:
            fail InvalidFormatError{"File Store property kind is invalid"}
        }

        entry.info.properties.add(property)
    }

    let indexDataCount = try cursor.readU32()
    if indexDataCount > CatalogMaxEventSize
    {
        fail OverflowError{"File Store catalogue type data exceeds its size limit"}
    }

    entry.info.indexData.add(try cursor.readSlice(indexDataCount))

    let referenceCount = try cursor.readU32()
    if referenceCount > 1_000_000
    {
        fail OverflowError{"File Store catalogue reference count exceeds its size limit"}
    }

    entry.references.reserve(referenceCount)
    for referenceCount
    {
        var reference: Reference
        reference.targetId   = try cursor.readGuid()
        reference.chunkId    = try cursor.readGuid()
        reference.byteOffset = try cursor.readU64()
        entry.references.add(reference)
    }

    entry.versionToken = try cursor.readString()
    if cursor.position != bytes.count
    {
        fail InvalidFormatError{"File Store catalogue entry has trailing bytes"}
    }

    return entry
}

private func catalogHeader(checkpointOffset: u64 = CatalogHeaderSize)->Array!{u8} fail
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, CatalogMagic))
    catalogWriteU32(ref bytes, CatalogVersion)
    catalogWriteU64(ref bytes, checkpointOffset)
    catalogWriteU32(ref bytes, Hash.Crc32.compute(bytes.toSlice()))
    return bytes
}

private func catalogWriteRecord(stream: *File.FileStream,
                                kind: CatalogEventKind,
                                id: Guid128,
                                entry: maybe *const CatalogEntry,
                                flush: bool = true)->u64 fail
{
    var payload: Array!{u8}
    payload.add(cast(u8, kind))
    payload.add(cast([..] const u8, id.bytes))
    if kind == .Upsert
    {
        if not entry
        {
            fail BadParameterError{"File Store upsert event has no entry"}
        }

        let entryBytes = try catalogEncodeEntry(entry)
        payload.add(entryBytes.toSlice())
    }

    if payload.count > CatalogMaxEventSize
    {
        fail OverflowError{"File Store catalogue event exceeds its size limit"}
    }

    var header:   [4] u8
    var checksum: [4] u8
    let crc = Hash.Crc32.compute(payload.toSlice())
    for index in 4
    {
        header[index]   = Math.byteAt(cast(u32, payload.count), index)
        checksum[index] = Math.byteAt(crc, index)
    }

    try stream.writeAll(header)
    try stream.writeAll(payload.toSlice())
    try stream.writeAll(checksum)
    if flush
    {
        try stream.flush()
    }

    return payload.count + 8
}

private func catalogAppendFileHeader(path: string) fail
{
    let header = try catalogHeader()
    var stream = try File.openWrite(path)
    try stream.writeAll(header.toSlice())
    try stream.flush()
    try stream.closeChecked()
}

private func catalogValidateEntry(entry: *const CatalogEntry) fail
{
    try validateInfo(ref entry.info)
    if entry.info.id.isNull()
    {
        fail BadParameterError{"File Store catalogue entry GUID cannot be null"}
    }

    if not Utf8.isValid(entry.info.name.toString()) or
       not Utf8.isValid(entry.versionToken.toString())
    {
        fail InvalidFormatError{"File Store catalogue entry contains invalid UTF-8"}
    }

    for tag in entry.info.tags
    {
        if tag.isEmpty() or not Utf8.isValid(tag.toString())
        {
            fail BadParameterError{"File Store catalogue tags must be nonempty valid UTF-8"}
        }
    }

    for ref property in entry.info.properties
    {
        if property.name.isEmpty() or not Utf8.isValid(property.name.toString())
        {
            fail BadParameterError{"File Store catalogue property names must be nonempty valid UTF-8"}
        }

        if property.kind != PropertyText and
           property.kind != PropertySigned and
           property.kind != PropertyUnsigned and
           property.kind != PropertyFloat and
           property.kind != PropertyBoolean
        {
            fail BadParameterError{"File Store catalogue property kind is invalid"}
        }

        if property.kind == PropertyText and not Utf8.isValid(property.textValue.toString())
        {
            fail InvalidFormatError{"File Store catalogue property text is not valid UTF-8"}
        }
    }

    for ref reference in entry.references
    {
        if reference.targetId.isNull() or
           reference.chunkId.isNull() or
           reference.byteOffset > Swag.U64.Max - 16
        {
            fail InvalidFormatError{"File Store catalogue reference is invalid"}
        }
    }

    if entry.info.isFolder and entry.references.count
    {
        fail InvalidFormatError{"File Store folders cannot carry payload references"}
    }

    if entry.info.isFolder and entry.info.indexData.count
    {
        fail InvalidFormatError{"File Store folders cannot carry type-specific payload data"}
    }
}

private func catalogPropertyKey(property: *const IndexedProperty)->String
{
    let name = property.name.toString()
    var key  = Format.toString("%/%/", name.count, name)
    switch property.kind
    {
    case PropertyText:     key += Format.toString("t/%", property.textValue)
    case PropertySigned:   key += Format.toString("i/%", property.signedValue)
    case PropertyUnsigned: key += Format.toString("u/%", property.unsignedValue)
    case PropertyFloat:    key += Format.toString("f/%", cast #bit (u64, property.floatValue))
    case PropertyBoolean:  key += property.booleanValue ? "b/1" : "b/0"
    default: Swag.assert(false)
    }

    return key
}

// Keep singleton matches inline. Shared tags, names, properties and targets need a set.
private struct CatalogMatches
{
    first: Guid128
    more:  HashSet!{Guid128}
}

private impl CatalogMatches
{
    mtd const isEmpty()->bool => .first.isNull() and not .more.count

    mtd add(id: Guid128)
    {
        if .more.count
        {
            .more.add(id)
        }
        else if .first.isNull()
        {
            .first = id
        }
        else if id != .first
        {
            .more.add(.first)
            .more.add(id)
            .first = {}
        }
    }

    mtd remove(id: Guid128)
    {
        if .more.count
        {
            .more.remove(id)
            if .more.count == 1
            {
                for remaining in .more
                {
                    .first = remaining
                    break
                }

                .more = {}
            }
        }
        else if .first == id
        {
            .first = {}
        }
    }

    mtd const toArray()->Array!{Guid128}
    {
        var result: #returntype
        if not .first.isNull()
        {
            result.add(.first)
        }
        else
        {
            result.reserve(.more.count)
            for id in .more
            {
                result.add(id)
            }
        }

        return result
    }
}

// Owns the searchable in-memory catalogue and its compact append-only persistent log.
//
// Open queries use hash indexes. Refresh scans only the bounded sharded tree to discover
// filesystem changes, then appends records only for changed items.
#[Swag.NoCopy]
struct Catalog
{
    public readonly
    {
        root:  String     // File Store root directory.
        count: u64        // Number of indexed items.
    }

    private
    {
        path:                  String
        entries:               HashTable!{Guid128, CatalogEntry}
        reverseReferences:     HashTable!{Guid128, CatalogMatches}
        names:                 HashTable!{String, CatalogMatches}
        tags:                  HashTable!{String, CatalogMatches}
        childrenByParent:      HashTable!{Guid128, HashTable!{String, Guid128}}
        unresolvedParents:     HashSet!{Guid128}
        properties:            HashTable!{String, CatalogMatches}
        unresolvedTargets:     HashSet!{Guid128}
        eventsSinceCheckpoint: u64
        journalBytes:          u64
        batchStream:           File.FileStream
        batching:              bool
        suspendCompaction:     bool
        initialized:           bool
    }
}

impl Catalog
{
    // Opens a catalogue, recovering its committed log or rebuilding it when absent or corrupt.
    func open(root: string)->Catalog fail
    {
        var result: #returntype
        try result.initialize(root)
        return result
    }

    // Loads the catalogue from `root`, rebuilding it when absent, corrupt, or outdated.
    //
    // A successful call replaces this catalog's previous indexes. Failure preserves them.
    mtd initialize(root: string) fail
    {
        if not root.count
        {
            fail BadParameterError{"File Store root cannot be empty"}
        }

        var opened: Catalog
        opened.root = root
        opened.path = Path.combine(root, DatabaseFileName)
        try Directory.create(root, recurse: true)
        try Directory.create(Path.combine(root, "objects"), recurse: true)
        opened.initialized = true
        if File.exists(opened.path.toString())
        {
            catch opened.load()
            {
                try opened.rebuild()
            }
        }
        else
        {
            try opened.rebuild()
        }

        deref me = #move opened
    }

    // Closes the logical catalogue; all persistent transactions are already flushed.
    mtd close()
    {
        .initialized = false
    }

    // Returns a borrowed entry by GUID, or null when it is absent.
    //
    // The pointer is invalidated when an upsert, removal, refresh, or rebuild changes the entry table.
    mtd const find(id: Guid128)->maybe *const CatalogEntry
    {
        let found = .entries.tryFind(id)
        return found ? ref found.value : null
    }

    // Returns whether the GUID is present in the catalogue.
    mtd const contains(id: Guid128)->bool => .entries.contains(id)

    // Returns a copy of the GUIDs whose complete name matches, ignoring Latin-1 case.
    mtd searchName(name: string)->Array!{Guid128}
    {
        let found = .names.tryFind(String.from(name).toLower())
        if found
        {
            return found.value.toArray()
        }

        return {}
    }

    // Returns a copy of the GUIDs carrying `tag`, compared without Latin-1 case differences.
    mtd searchTag(tag: string)->Array!{Guid128}
    {
        let found = .tags.tryFind(String.from(tag).toLower())
        if found
        {
            return found.value.toArray()
        }

        return {}
    }

    // Returns indexed items directly inside a folder, using a null parent ID for the virtual root.
    // Every child is a permanent SCC item, including empty folders.
    mtd listFolder(parentId: Guid128)->Array!{VirtualChild} fail
    {
        if not parentId.isNull()
        {
            let parent = .entries.tryFind(parentId)
            if not parent or not parent.value.info.isFolder
            {
                fail BadParameterError{"File Store parent GUID does not identify a folder"}
            }
        }

        let found = .childrenByParent.tryFind(parentId)
        if not found
        {
            return {}
        }

        var result: #returntype
        result.reserve(found.value.count)
        for _, id in found.value
        {
            let child = .entries.tryFind(id)
            if child
            {
                result.add(VirtualChild{
                    name: child.value.info.name,
                    id: child.value.info.id,
                    isFolder: child.value.info.isFolder})
            }
        }

        return result
    }

    // Resolves an item's user-facing path by following its folder GUID chain.
    mtd displayPath(id: Guid128)->String fail
    {
        var current = .entries.tryFind(id)
        if not current
        {
            fail BadParameterError{"File Store item is not in the catalogue"}
        }

        var names: Array!{String}
        var itemId = id
        for var depth = 0_u64; depth <= .entries.count; depth += 1
        {
            let item = .entries.tryFind(itemId)
            if not item
            {
                fail InvalidFormatError{"File Store item has a missing parent folder"}
            }

            names.add(item.value.info.name)
            let parentId = item.value.info.parentId
            if parentId.isNull()
            {
                var result = String{}
                for reverseIndex in names.count
                {
                    let name = names[names.count - reverseIndex - 1]
                    result = result.count ? Format.toString("%/%", result, name) : name
                }

                return result
            }

            let parent = .entries.tryFind(parentId)
            if not parent or not parent.value.info.isFolder
            {
                fail InvalidFormatError{"File Store item has a missing or non-folder parent"}
            }

            itemId = parentId
        }

        fail InvalidFormatError{"File Store item folder chain contains a cycle"}
    }

    // Returns a copy of GUIDs whose indexed property exactly equals `property`.
    mtd searchProperty(property: IndexedProperty)->Array!{Guid128}
    {
        let found = .properties.tryFind(catalogPropertyKey(ref property))
        if found
        {
            return found.value.toArray()
        }

        return {}
    }

    // Returns a copy of GUIDs that directly reference `targetId`.
    mtd incomingReferences(targetId: Guid128)->Array!{Guid128}
    {
        let found = .reverseReferences.tryFind(targetId)
        if found
        {
            return found.value.toArray()
        }

        return {}
    }

    // Returns a copy of the target GUIDs directly referenced by `sourceId`.
    mtd outgoingReferences(sourceId: Guid128)->Array!{Guid128}
    {
        let entry = .entries.tryFind(sourceId)
        if not entry
        {
            return {}
        }

        var result: #returntype
        result.reserve(entry.value.references.count)
        var seen: HashSet!{Guid128}
        for reference in entry.value.references
        {
            if not seen.contains(reference.targetId)
            {
                seen.add(reference.targetId)
                result.add(reference.targetId)
            }
        }

        return result
    }

    // Returns unresolved target GUIDs known from the indexed reference chunks.
    mtd missingTargets()->Array!{Guid128}
    {
        var result: #returntype
        result.reserve(.unresolvedTargets.count)
        for target in .unresolvedTargets
        {
            result.add(target)
        }

        return result
    }

    // Returns parent GUIDs referenced by items but missing or occupied by a non-folder item.
    mtd missingParents()->Array!{Guid128}
    {
        var result: #returntype
        result.reserve(.unresolvedParents.count)
        for id in .unresolvedParents
        {
            result.add(id)
        }

        return result
    }

    private mtd validateParent(parentId: Guid128) fail
    {
        if parentId.isNull()
        {
            return
        }

        let parent = .entries.tryFind(parentId)
        if not parent or not parent.value.info.isFolder
        {
            fail BadParameterError{"File Store parent GUID does not identify a cataloged folder"}
        }
    }

    private mtd validateSiblingName(parentId: Guid128, name: string, exceptId: Guid128 = {}) fail
    {
        let children = .childrenByParent.tryFind(parentId)
        if not children
        {
            return
        }

        let sibling = children.value.tryFind(String.from(name).toLower())
        if sibling and sibling.value != exceptId
        {
            fail BadParameterError{"File Store sibling names must be unique without case differences"}
        }
    }

    // Applies one item snapshot and durably appends it before changing the lookup indexes.
    mtd upsert(entry: *const CatalogEntry) fail
    {
        if not .initialized or entry.info.id.isNull()
        {
            fail BadParameterError{"File Store catalogue is not initialized or item GUID is null"}
        }

        try catalogValidateEntry(entry)
        try .validateSiblingName(entry.info.parentId, entry.info.name.toString(), entry.info.id)
        .journalBytes += try .appendEvent(.Upsert, entry.info.id, entry)
        .apply(.Upsert, entry.info.id, entry)
        .eventsSinceCheckpoint += 1
        try .compactIfNeeded()
    }

    // Removes an item from the persistent and in-memory indexes.
    private mtd remove(id: Guid128) fail
    {
        if not .initialized
        {
            fail BadParameterError{"File Store catalogue is not initialized"}
        }

        if not .entries.contains(id)
        {
            return
        }

        .journalBytes += try .appendEvent(.Remove, id, null)
        .apply(.Remove, id, null)
        .eventsSinceCheckpoint += 1
        try .compactIfNeeded()
    }

    // Deletes an item. Incoming references reject deletion unless `force` is true; forced deletion
    // leaves those targets indexed as missing so callers can repair them.
    //
    // The item is first moved to a temporary sibling. If the catalogue transaction fails, the
    // item is moved back so a later reconciliation cannot mistake a failed deletion for success.
    mtd delete(id: Guid128, force: bool = false) fail
    {
        let incoming = .reverseReferences.tryFind(id)
        if incoming and not incoming.value.isEmpty() and not force
        {
            fail BadParameterError{"File Store item is referenced; force deletion to leave orphan references"}
        }

        let item = .entries.tryFind(id)
        if item and item.value.info.isFolder
        {
            let children = .childrenByParent.tryFind(id)
            if children and not children.value.isEmpty()
            {
                fail BadParameterError{"File Store folders must be empty before deletion"}
            }
        }

        let path = try itemPath(.root.toString(), id)
        if not File.exists(path.toString())
        {
            try .remove(id)
            return
        }

        let tombstone = Format.toString("%.delete-%", path, Guid128.random())
        try File.move(tombstone, path.toString())
        catch .remove(id) as e
        {
            discard catch File.move(path.toString(), tombstone)
            discard catch .refreshItem(id)
            fail e
        }

        try File.delete(tombstone)
    }

    // Reindexes one changed item by GUID without scanning its shard or the rest of the store.
    mtd refreshItem(id: Guid128) fail
    {
        if not .initialized or id.isNull()
        {
            fail BadParameterError{"File Store catalogue is not initialized or item GUID is null"}
        }

        let path = try itemPath(.root.toString(), id)
        if not File.exists(path.toString())
        {
            try .remove(id)
            return
        }

        let version = try File.version(path.toString()).token()
        let current = .entries.tryFind(id)
        if current and current.value.versionToken.toString() == version.toString()
        {
            return
        }

        var reader: Reader
        try reader.initialize(path.toString())
        var entry: CatalogEntry
        entry.info = deref reader.userInfo()
        entry.references.add(reader.references())
        entry.versionToken = version
        if entry.info.id != id
        {
            fail InvalidFormatError{"File Store path GUID does not match the SCC identity"}
        }

        try .upsert(ref entry)
    }

    // Creates an empty folder item whose GUID remains the parent identity for its children.
    mtd createFolder(name: string, parentId: Guid128)->Guid128 fail
    {
        if not .initialized
        {
            fail BadParameterError{"File Store catalogue is not initialized"}
        }

        var info: UserInfo
        info.id       = Guid128.random()
        info.name     = name
        info.parentId = parentId
        info.isFolder = true
        return try .createItem(#move info)
    }

    // Creates an empty file item under a virtual folder and indexes it immediately.
    mtd createFile(name: string, parentId: Guid128)->Guid128 fail
    {
        if not .initialized
        {
            fail BadParameterError{"File Store catalogue is not initialized"}
        }

        var info: UserInfo
        info.id       = Guid128.random()
        info.name     = name
        info.parentId = parentId
        return try .createItem(#move info)
    }

    // Creates an empty file with caller-supplied tags and indexed properties.
    mtd createFile(info: #move UserInfo)->Guid128 fail
    {
        if info.isFolder
        {
            fail BadParameterError{"File Store createFile cannot create a folder item"}
        }

        return try .createItem(#move info)
    }

    private mtd createItem(info: #move UserInfo)->Guid128 fail
    {
        if not .initialized
        {
            fail BadParameterError{"File Store catalogue is not initialized"}
        }

        if info.id.isNull()
        {
            info.id = Guid128.random()
        }

        let destination = try itemPath(.root.toString(), info.id)
        if .entries.contains(info.id) or File.exists(destination.toString())
        {
            fail BadParameterError{"File Store item GUID is already in use"}
        }

        try .validateParent(info.parentId)
        try .validateSiblingName(info.parentId, info.name.toString())
        try validateInfo(ref info)
        var writer: Writer
        writer.initialize(#move info)
        let id = try writer.save(.root.toString())
        try .refreshItem(id)
        return id
    }

    // Adds a searchable tag to an item, preserving its other indexed metadata.
    mtd addTag(id: Guid128, tag: string) fail
    {
        let entry = .entries.tryFind(id)
        if not entry or not tag.count or not Utf8.isValid(tag)
        {
            fail BadParameterError{"File Store tag needs an existing item and nonempty valid UTF-8"}
        }

        let normalizedTag = String.from(tag).toLower()
        for existing in entry.value.info.tags
        {
            if existing.toLower() == normalizedTag
            {
                return
            }
        }

        var tags: Array!{String}
        tags.add(entry.value.info.tags.toSlice())
        tags.add(String.from(tag))
        let path = try itemPath(.root.toString(), id)
        try updateIndexData(path.toString(), tags.toSlice(), entry.value.info.properties.toSlice(), entry.value.info.indexData.toSlice())
        try .refreshItem(id)
    }

    // Removes matching tags using the same case comparison as tag queries.
    mtd removeTag(id: Guid128, tag: string) fail
    {
        let entry = .entries.tryFind(id)
        if not entry
        {
            fail BadParameterError{"File Store item is not in the catalogue"}
        }

        let normalizedTag = String.from(tag).toLower()
        var tags: Array!{String}
        for existing in entry.value.info.tags where existing.toLower() != normalizedTag
        {
            tags.add(existing)
        }

        if tags.count == entry.value.info.tags.count
        {
            return
        }

        let path = try itemPath(.root.toString(), id)
        try updateIndexData(path.toString(), tags.toSlice(), entry.value.info.properties.toSlice(), entry.value.info.indexData.toSlice())
        try .refreshItem(id)
    }

    // Walks all existing items reachable through outgoing references, once each.
    mtd dependencies(id: Guid128)->Array!{Guid128} fail
    {
        if not .entries.contains(id)
        {
            fail BadParameterError{"File Store item is not in the catalogue"}
        }

        var result:  Array!{Guid128}
        var pending: Array!{Guid128}
        var visited: HashSet!{Guid128}
        pending.add(id)
        visited.add(id)
        for var index = 0_u64; index < pending.count; index += 1
        {
            let current = pending[index]
            let entry   = .entries.tryFind(current)
            if not entry
            {
                continue
            }

            for reference in entry.value.references
            {
                let target = reference.targetId
                if .entries.contains(target) and not visited.contains(target)
                {
                    visited.add(target)
                    result.add(target)
                    pending.add(target)
                }
            }
        }

        return result
    }

    // Walks all existing items that can reach this item through incoming references, once each.
    mtd dependents(id: Guid128)->Array!{Guid128} fail
    {
        if not .entries.contains(id)
        {
            fail BadParameterError{"File Store item is not in the catalogue"}
        }

        var result:  Array!{Guid128}
        var pending: Array!{Guid128}
        var visited: HashSet!{Guid128}
        pending.add(id)
        visited.add(id)
        for var index = 0_u64; index < pending.count; index += 1
        {
            let incoming = .reverseReferences.tryFind(pending[index])
            if not incoming
            {
                continue
            }

            func enqueue(source: Guid128, visited: *HashSet!{Guid128}, result, pending: *Array!{Guid128})
            {
                if not visited.contains(source)
                {
                    visited.add(source)
                    result.add(source)
                    pending.add(source)
                }
            }

            if not incoming.value.first.isNull()
            {
                enqueue(incoming.value.first, ref visited, ref result, ref pending)
            }
            else
            {
                for source in incoming.value.more
                {
                    enqueue(source, ref visited, ref result, ref pending)
                }
            }
        }

        return result
    }

    // Renames or reparents one item by changing only that item's SCC metadata.
    mtd rename(id: Guid128, name: string, parentId: Guid128) fail
    {
        if not .initialized
        {
            fail BadParameterError{"File Store catalogue is not initialized"}
        }

        let item = .entries.tryFind(id)
        if not item
        {
            fail BadParameterError{"File Store item is not in the catalogue"}
        }

        try .validateParent(parentId)
        try .validateSiblingName(parentId, name, id)
        if item.value.info.isFolder
        {
            var ancestor    = parentId
            var reachedRoot = ancestor.isNull()
            for var depth = 0_u64; depth <= .entries.count; depth += 1
            {
                if ancestor.isNull()
                {
                    reachedRoot = true
                    break
                }

                if ancestor == id
                {
                    fail BadParameterError{"File Store folder cannot be moved inside itself"}
                }

                let ancestorEntry = .entries.tryFind(ancestor)
                if not ancestorEntry or not ancestorEntry.value.info.isFolder
                {
                    fail InvalidFormatError{"File Store folder ancestry contains a missing or non-folder parent"}
                }

                ancestor = ancestorEntry.value.info.parentId
            }

            if not reachedRoot
            {
                fail InvalidFormatError{"File Store folder ancestry contains a cycle"}
            }
        }

        let path = try itemPath(.root.toString(), id)
        try FileStore.rename(path.toString(), name, parentId)
        try .refreshItem(id)
    }

    // Reindexes the item named by a changed sharded path.
    mtd refreshPath(path: string) fail
    {
        let fileName = Path.fileName(path) orelse ""
        if fileName.count != 40 or not String.from(fileName).endsWith(ItemExtension)
        {
            fail BadParameterError{"File Store path is not a GUID-named SCC item"}
        }

        var id: Guid128
        if not Guid128.tryParse(fileName[until 36], ref id)
        {
            fail BadParameterError{"File Store path contains an invalid GUID"}
        }

        let expected = try itemPath(.root.toString(), id)
        if not Path.equals(path, expected.toString())
        {
            fail BadParameterError{"File Store path does not match the item's stable shard path"}
        }

        try .refreshItem(id)
    }

    // Reconciles filesystem revisions and missing item files against the catalogue.
    mtd refresh() fail
    {
        if not .initialized
        {
            fail BadParameterError{"File Store catalogue is not initialized"}
        }

        if .batching
        {
            fail BadParameterError{"File Store catalogue refresh is already in progress"}
        }

        let objectRoot = Path.combine(.root.toString(), "objects")
        let files      = try Directory.enumerateFiles(objectRoot, ItemExtension, recurse: true)
        var seen: HashSet!{Guid128}
        seen.reserve(files.count)
        for ref file in files
        {
            let fileName = Path.fileName(file.fullName.toString()) orelse ""
            if fileName.count != 40
            {
                continue
            }

            var id: Guid128
            if not Guid128.tryParse(fileName[until 36], ref id)
            {
                continue
            }

            let expected = try itemPath(.root.toString(), id)
            if not Path.equals(file.fullName.toString(), expected.toString())
            {
                fail BadParameterError{"File Store path does not match the item's stable shard path"}
            }

            seen.add(id)
        }

        let wasSuspended = .suspendCompaction
        .batchStream       = try File.open(.path.toString(), .Append, .Write, .Zero)
        .batching          = true
        .suspendCompaction = true
        defer #fail
        {
            if .batching
            {
                .batching = false
                discard catch .batchStream.closeChecked()
            }

            .suspendCompaction = wasSuspended
        }

        var stale: Array!{Guid128}
        for id, _ in .entries
        {
            if not seen.contains(id)
            {
                stale.add(id)
            }
        }

        for id in stale
        {
            try .remove(id)
        }

        for id in seen
        {
            try .refreshItem(id)
        }

        try .batchStream.flush()
        try .batchStream.closeChecked()
        .batching = false
        .suspendCompaction = wasSuspended
        if not wasSuspended
        {
            try .compactIfNeeded()
        }
    }

    // Rebuilds the catalogue from SCC files, preserving the open snapshot on failure.
    mtd rebuild() fail
    {
        if not .initialized
        {
            fail BadParameterError{"File Store catalogue is not initialized"}
        }

        let temporaryPath = Format.toString("%.rebuild-%", .path, Guid128.random())
        var ownsTemporary = true
        defer
        {
            if ownsTemporary
            {
                discard catch File.delete(temporaryPath)
            }
        }

        var replacement: Catalog
        replacement.root        = .root
        replacement.path        = temporaryPath
        replacement.initialized = true
        try catalogAppendFileHeader(temporaryPath)
        try replacement.refresh()
        try File.move(.path.toString(), temporaryPath)
        ownsTemporary    = false
        replacement.path = .path
        deref me         = #move replacement
    }

    private mtd load() fail
    {
        var mapped = try File.MappedFile.open(.path.toString(), .Read)
        var region = try mapped.mapAll()
        let bytes  = region.bytes()
        let size   = bytes.count
        if size < CatalogHeaderSize
        {
            fail InvalidFormatError{"File Store catalogue header is truncated"}
        }

        var header: [CatalogHeaderSize] u8
        for index in CatalogHeaderSize
        {
            header[index] = bytes[index]
        }

        if Swag.memcmp(ref header[0], CatalogMagic.buffer, CatalogMagic.count) != 0
        {
            fail InvalidFormatError{"File Store catalogue signature is invalid"}
        }

        var cursor  = ByteSource.openMemory(header[8 to])
        let version = try cursor.readLittleEndian!{u32}()
        if version != CatalogVersion
        {
            fail InvalidVersion{wantedVersion: CatalogVersion, foundVersion: version}
        }

        let checkpointOffset = try cursor.readLittleEndian!{u64}()
        let checksum         = try cursor.readLittleEndian!{u32}()
        if checksum != Hash.Crc32.compute(header[until 20])
        {
            fail InvalidFormatError{"File Store catalogue header checksum is invalid"}
        }

        if checkpointOffset < CatalogHeaderSize or checkpointOffset > size
        {
            fail InvalidFormatError{"File Store catalogue checkpoint offset is invalid"}
        }

        var validEnd = CatalogHeaderSize
        var records  = CatalogCursor{bytes: bytes[CatalogHeaderSize to]}
        while records.position < size - CatalogHeaderSize
        {
            let recordStart = CatalogHeaderSize + records.position
            let remaining   = size - CatalogHeaderSize - records.position
            if remaining < 4
            {
                break
            }

            let payloadSize = try records.readU32()
            if not payloadSize or payloadSize > CatalogMaxEventSize
            {
                fail InvalidFormatError{"File Store catalogue event length is invalid"}
            }

            let recordSize = 4_u64 + payloadSize + 4
            if recordSize > remaining
            {
                if recordStart < checkpointOffset
                {
                    fail InvalidFormatError{"File Store catalogue checkpoint is truncated"}
                }

                break
            }

            if recordStart < checkpointOffset and recordStart + recordSize > checkpointOffset
            {
                fail InvalidFormatError{"File Store checkpoint offset splits a catalogue event"}
            }

            let payload   = try records.readSlice(payloadSize)
            let storedCrc = try records.readU32()
            if storedCrc != Hash.Crc32.compute(payload)
            {
                if recordSize == remaining and recordStart >= checkpointOffset
                {
                    break
                }

                fail InvalidFormatError{"File Store catalogue event checksum is invalid"}
            }

            try .applyPayload(payload)
            validEnd = CatalogHeaderSize + records.position
            if recordStart >= checkpointOffset
            {
                .eventsSinceCheckpoint += 1
                .journalBytes += recordSize
            }
        }

        if validEnd < checkpointOffset
        {
            fail InvalidFormatError{"File Store catalogue checkpoint is incomplete"}
        }

        if validEnd != size
        {
            region.close()
            mapped.close()
            var stream = try File.open(.path.toString(), .Open, .ReadWrite, .Zero)
            try stream.resize(validEnd)
            try stream.flush()
            try stream.closeChecked()
        }

        .journalBytes = validEnd - checkpointOffset
    }

    private mtd applyPayload(payload: [..] const u8) fail
    {
        var cursor = CatalogCursor{bytes: payload}
        let kind   = try cursor.readByte()
        let id     = try cursor.readGuid()
        if id.isNull()
        {
            fail InvalidFormatError{"File Store catalogue event has a null GUID"}
        }

        if kind == cast(u8, CatalogEventKind.Remove)
        {
            if cursor.position != payload.count
            {
                fail InvalidFormatError{"File Store removal event has trailing bytes"}
            }

            .apply(.Remove, id, null)
            return
        }

        if kind != cast(u8, CatalogEventKind.Upsert)
        {
            fail InvalidFormatError{"File Store catalogue event kind is invalid"}
        }

        let entry = try catalogDecodeEntry(payload[cursor.position to])
        if entry.info.id != id
        {
            fail InvalidFormatError{"File Store catalogue event GUID does not match its entry"}
        }

        try catalogValidateEntry(ref entry)
        try .validateSiblingName(entry.info.parentId, entry.info.name.toString(), entry.info.id)

        .apply(.Upsert, id, ref entry)
    }

    private mtd appendEvent(kind: CatalogEventKind, id: Guid128, entry: maybe *const CatalogEntry)->u64 fail
    {
        if .batching
        {
            return try catalogWriteRecord(ref .batchStream, kind, id, entry, flush: false)
        }

        var stream = try File.open(.path.toString(), .Append, .Write, .Zero)
        let size   = try catalogWriteRecord(ref stream, kind, id, entry)
        try stream.closeChecked()
        return size
    }

    private mtd addVirtualEntry(info: *const UserInfo)
    {
        let children = .childrenByParent.findOrAdd(info.parentId)
        children.value.add(info.name.toLower(), info.id)
    }

    private mtd removeVirtualEntry(info: *const UserInfo)
    {
        let children = .childrenByParent.tryFind(info.parentId)
        if children
        {
            children.value.remove(info.name.toLower())
            if children.value.isEmpty()
            {
                .childrenByParent.remove(info.parentId)
            }
        }
    }

    private mtd updateParentState(parentId: Guid128)
    {
        if parentId.isNull()
        {
            return
        }

        let children = .childrenByParent.tryFind(parentId)
        if not children or children.value.isEmpty()
        {
            .unresolvedParents.remove(parentId)
            return
        }

        let parent = .entries.tryFind(parentId)
        if not parent or not parent.value.info.isFolder
        {
            .unresolvedParents.add(parentId)
        }
        else
        {
            .unresolvedParents.remove(parentId)
        }
    }

    private mtd apply(kind: CatalogEventKind, id: Guid128, entry: maybe *const CatalogEntry)
    {
        var affectedTargets:   Array!{Guid128}
        var affectedTargetSet: HashSet!{Guid128}
        var affectedParents:   Array!{Guid128}
        var affectedParentSet: HashSet!{Guid128}
        let old = .entries.tryFind(id)
        if old
        {
            if not old.value.info.parentId.isNull() and not affectedParentSet.contains(old.value.info.parentId)
            {
                affectedParents.add(old.value.info.parentId)
                affectedParentSet.add(old.value.info.parentId)
            }

            .removeVirtualEntry(ref old.value.info)
            for ref reference in old.value.references
            {
                if not affectedTargetSet.contains(reference.targetId)
                {
                    affectedTargets.add(reference.targetId)
                    affectedTargetSet.add(reference.targetId)
                }

                let incoming = .reverseReferences.tryFind(reference.targetId)
                if incoming
                {
                    incoming.value.remove(id)
                    if incoming.value.isEmpty()
                    {
                        .reverseReferences.remove(reference.targetId)
                    }
                }
            }

            for tag in old.value.info.tags
            {
                let key    = tag.toLower()
                let values = .tags.tryFind(key)
                if values
                {
                    values.value.remove(id)
                    if values.value.isEmpty()
                    {
                        .tags.remove(key)
                    }
                }
            }

            let nameKey    = old.value.info.name.toLower()
            let nameValues = .names.tryFind(nameKey)
            if nameValues
            {
                nameValues.value.remove(id)
                if nameValues.value.isEmpty()
                {
                    .names.remove(nameKey)
                }
            }

            for ref property in old.value.info.properties
            {
                let key    = catalogPropertyKey(property)
                let values = .properties.tryFind(key)
                if values
                {
                    values.value.remove(id)
                    if values.value.isEmpty()
                    {
                        .properties.remove(key)
                    }
                }
            }

            .entries.remove(id)
        }

        if kind == .Upsert and entry
        {
            .entries.add(id, deref entry)
            if not entry.info.parentId.isNull() and not affectedParentSet.contains(entry.info.parentId)
            {
                affectedParents.add(entry.info.parentId)
                affectedParentSet.add(entry.info.parentId)
            }

            for ref reference in entry.references
            {
                if not affectedTargetSet.contains(reference.targetId)
                {
                    affectedTargets.add(reference.targetId)
                    affectedTargetSet.add(reference.targetId)
                }

                let incoming = .reverseReferences.findOrAdd(reference.targetId)
                incoming.value.add(id)
            }

            for tag in entry.info.tags
            {
                let key    = tag.toLower()
                let values = .tags.findOrAdd(key)
                values.value.add(id)
            }

            let nameKey    = entry.info.name.toLower()
            let nameValues = .names.findOrAdd(nameKey)
            nameValues.value.add(id)

            .addVirtualEntry(ref entry.info)

            for ref property in entry.info.properties
            {
                let key    = catalogPropertyKey(property)
                let values = .properties.findOrAdd(key)
                values.value.add(id)
            }
        }

        if not id.isNull() and not affectedParentSet.contains(id)
        {
            affectedParents.add(id)
            affectedParentSet.add(id)
        }

        for parentId in affectedParents
        {
            .updateParentState(parentId)
        }

        for target in affectedTargets
        {
            if .entries.contains(target) or not .reverseReferences.contains(target)
            {
                .unresolvedTargets.remove(target)
            }
            else
            {
                .unresolvedTargets.add(target)
            }
        }

        if .entries.contains(id) or not .reverseReferences.contains(id)
        {
            .unresolvedTargets.remove(id)
        }
        else
        {
            .unresolvedTargets.add(id)
        }

        .count = .entries.count
    }

    private mtd compactIfNeeded() fail
    {
        if .suspendCompaction or
           (.eventsSinceCheckpoint < CatalogCompactEvents and .journalBytes < CatalogCompactBytes)
        {
            return
        }

        let previous      = .path
        let temporary     = Format.toString("%.compact-%", previous, Guid128.random())
        var ownsTemporary = false
        defer
        {
            if ownsTemporary
            {
                discard catch File.delete(temporary)
            }
        }

        let header = try catalogHeader()
        var output = try File.open(temporary, .CreateNew, .Write, .Zero)
        ownsTemporary = true
        try output.writeAll(header.toSlice())
        for ref id, entry in .entries
        {
            discard try catalogWriteRecord(ref output, .Upsert, id, entry, flush: false)
        }

        let checkpointOffset = try output.position()
        let finalHeader      = try catalogHeader(checkpointOffset)
        try output.writeAllAt(0, finalHeader.toSlice())
        try output.flush()
        try output.closeChecked()
        try File.move(previous.toString(), temporary)
        ownsTemporary = false
        .journalBytes = 0
        .eventsSinceCheckpoint = 0
    }
}
