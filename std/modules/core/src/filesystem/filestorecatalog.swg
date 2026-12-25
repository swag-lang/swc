#global public
#global namespace FileStore

using Core.Errors

private const CatalogMagic         = "SWGFSDB\0"
private const CatalogVersion       = 2_u32
private const CatalogEntryVersion  = 2_u8
private const CatalogHeaderSize    = 24_u64
private const CatalogMaxEventSize  = 64_u32 * 1024 * 1024
private const CatalogCompactEvents = 4096_u64
private const CatalogCompactBytes  = 32_u64 * 1024 * 1024
private const CatalogMaxItems      = 1_000_000_u32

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
    private mtd readSlice(count: u64)->[..] const u8 fail
    {
        if count > .bytes.count - .position
        {
            fail InvalidFormatError{"File Store catalogue record is truncated"}
        }

        let value = .bytes[.position until .position + count]
        .position += count
        return value
    }

    private mtd readLittleEndian!{T}()->T fail
    {
        let bytes = try .readSlice(#sizeof(T))
        return Math.readLittleEndian!{T}(bytes.buffer)
    }

    private mtd readFlag()->bool fail
    {
        let value = try .readLittleEndian!{u8}()
        if value > 1
        {
            fail InvalidFormatError{"File Store catalogue flag is invalid"}
        }

        return value != 0
    }

    // Reads a collection size and rejects one above `limit` before anything is reserved for it.
    private mtd readCount(limit: u32)->u32 fail
    {
        let count = try .readLittleEndian!{u32}()
        if count > limit
        {
            fail OverflowError{"File Store catalogue collection exceeds its size limit"}
        }

        return count
    }

    private mtd readGuid()->Guid128 fail
    {
        let bytes = try .readSlice(#sizeof(Guid128))
        var value: #returntype
        Memory.copy(ref value, bytes.buffer, #sizeof(Guid128))
        return value
    }

    private mtd readString()->String fail
    {
        let size = try .readLittleEndian!{u32}()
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

private func catalogWriteString(bytes: *Array!{u8}, value: string) fail
{
    if value.count > Swag.U32.Max
    {
        fail OverflowError{"File Store catalogue string exceeds its size limit"}
    }

    bytes.addLittleEndian!{u32}(cast(u32, value.count))
    bytes.add(cast([..] const u8, value))
}

private func catalogEncodeEntry(entry: *const CatalogEntry)->Array!{u8} fail
{
    var bytes: Array!{u8}
    bytes.add(CatalogEntryVersion)
    bytes.add(cast([..] const u8, entry.info.id.bytes))
    try catalogWriteString(ref bytes, entry.info.name.toString())
    bytes.add(cast([..] const u8, entry.info.parentId.bytes))
    bytes.add(entry.info.isFolder ? 1_u8 : 0_u8)

    if entry.info.tags.count > Swag.U32.Max or
       entry.info.properties.count > Swag.U32.Max or
       entry.references.count > Swag.U32.Max or
       entry.info.indexData.count > Swag.U32.Max
    {
        fail OverflowError{"File Store catalogue collection exceeds its size limit"}
    }

    bytes.addLittleEndian!{u32}(cast(u32, entry.info.tags.count))
    for tag in entry.info.tags
    {
        try catalogWriteString(ref bytes, tag.toString())
    }

    bytes.addLittleEndian!{u32}(cast(u32, entry.info.properties.count))
    for ref property in entry.info.properties
    {
        try catalogWriteString(ref bytes, property.name.toString())
        bytes.add(property.kind)
        switch property.kind
        {
        case PropertyText:     try catalogWriteString(ref bytes, property.textValue.toString())
        case PropertySigned:   bytes.addLittleEndian!{u64}(cast #bit (u64, property.signedValue))
        case PropertyUnsigned: bytes.addLittleEndian!{u64}(property.unsignedValue)
        case PropertyFloat:    bytes.addLittleEndian!{u64}(cast #bit (u64, property.floatValue))
        case PropertyBoolean:  bytes.add(property.booleanValue ? 1_u8 : 0_u8)
        default: fail BadParameterError{"File Store property kind is invalid"}
        }
    }

    bytes.addLittleEndian!{u32}(cast(u32, entry.info.indexData.count))
    bytes.add(entry.info.indexData.toSlice())

    bytes.addLittleEndian!{u32}(cast(u32, entry.references.count))
    for reference in entry.references
    {
        bytes.add(cast([..] const u8, reference.targetId.bytes))
        bytes.add(cast([..] const u8, reference.chunkId.bytes))
        bytes.addLittleEndian!{u64}(reference.byteOffset)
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
    var cursor  = CatalogCursor{bytes: bytes}
    let version = try cursor.readLittleEndian!{u8}()
    if version != CatalogEntryVersion
    {
        fail InvalidVersion{wantedVersion: CatalogEntryVersion, foundVersion: version}
    }

    var entry: CatalogEntry
    entry.info.id       = try cursor.readGuid()
    entry.info.name     = try cursor.readString()
    entry.info.parentId = try cursor.readGuid()
    entry.info.isFolder = try cursor.readFlag()

    let tagCount = try cursor.readCount(CatalogMaxItems)

    entry.info.tags.reserve(tagCount)
    for tagCount
    {
        entry.info.tags.add(try cursor.readString())
    }

    let propertyCount = try cursor.readCount(CatalogMaxItems)

    entry.info.properties.reserve(propertyCount)
    for propertyCount
    {
        var property: IndexedProperty
        property.name = try cursor.readString()
        property.kind = try cursor.readLittleEndian!{u8}()
        switch property.kind
        {
        case PropertyText:     property.textValue = try cursor.readString()
        case PropertySigned:   property.signedValue = cast #bit (s64, try cursor.readLittleEndian!{u64}())
        case PropertyUnsigned: property.unsignedValue = try cursor.readLittleEndian!{u64}()
        case PropertyFloat:    property.floatValue = cast #bit (f64, try cursor.readLittleEndian!{u64}())
        case PropertyBoolean:  property.booleanValue = try cursor.readFlag()
        default: fail InvalidFormatError{"File Store property kind is invalid"}
        }

        entry.info.properties.add(property)
    }

    let indexDataCount = try cursor.readCount(CatalogMaxEventSize)

    entry.info.indexData.add(try cursor.readSlice(indexDataCount))

    let referenceCount = try cursor.readCount(CatalogMaxItems)

    entry.references.reserve(referenceCount)
    for referenceCount
    {
        var reference: Reference
        reference.targetId   = try cursor.readGuid()
        reference.chunkId    = try cursor.readGuid()
        reference.byteOffset = try cursor.readLittleEndian!{u64}()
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
    bytes.addLittleEndian!{u32}(CatalogVersion)
    bytes.addLittleEndian!{u64}(checkpointOffset)
    bytes.addLittleEndian!{u32}(Hash.Crc32.compute(bytes.toSlice()))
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
    Math.writeLittleEndian!{u32}(header.buffer, cast(u32, payload.count))
    Math.writeLittleEndian!{u32}(checksum.buffer, crc)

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
    if not Utf8.isValid(entry.versionToken.toString())
    {
        fail InvalidFormatError{"File Store catalogue entry contains invalid UTF-8"}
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

// Returns a copy of the GUIDs that `index` holds under `key`.
private func matchesOf!{K}(index: *const HashTable!{K, CatalogMatches}, key: K)->Array!{Guid128}
{
    let found = index.tryFind(key)
    if not found
    {
        return {}
    }

    return found.value.toArray()
}

private func addMatch!{K}(index: *HashTable!{K, CatalogMatches}, key: K, id: Guid128)
{
    let found = index.findOrAdd(key)
    found.value.add(id)
}

// Removes `id` from the matches of `key`, and the key itself after its last match.
private func removeMatch!{K}(index: *HashTable!{K, CatalogMatches}, key: K, id: Guid128)
{
    let found = index.tryFind(key)
    if found
    {
        found.value.remove(id)
        if found.value.isEmpty()
        {
            index.remove(key)
        }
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
        where ends me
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
        return matchesOf(ref .names, String.toLower(name))
    }

    // Returns a copy of the GUIDs carrying `tag`, compared without Latin-1 case differences.
    mtd searchTag(tag: string)->Array!{Guid128}
    {
        return matchesOf(ref .tags, String.toLower(tag))
    }

    // Returns indexed items directly inside a folder, using a null parent ID for the virtual root.
    // Every child is a permanent SCC item, including empty folders.
    mtd listFolder(parentId: Guid128)->Array!{VirtualChild} fail
    {
        if not parentId.isNull() and not .findFolder(parentId)
        {
            fail BadParameterError{"File Store parent GUID does not identify a folder"}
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

            if not .findFolder(parentId)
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
        return matchesOf(ref .properties, catalogPropertyKey(ref property))
    }

    // Returns a copy of GUIDs that directly reference `targetId`.
    mtd incomingReferences(targetId: Guid128)->Array!{Guid128}
    {
        return matchesOf(ref .reverseReferences, targetId)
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
            visitOnce(reference.targetId, ref seen, ref result)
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

    // Returns the entry of a cataloged folder, or null for any other item.
    private mtd const findFolder(id: Guid128)->maybe *const CatalogEntry
    {
        let found = .find(id)
        return found and found.info.isFolder ? found : null
    }

    private mtd const checkInitialized() fail
    {
        if not .initialized
        {
            fail BadParameterError{"File Store catalogue is not initialized"}
        }
    }

    private mtd validateParent(parentId: Guid128) fail
    {
        if not parentId.isNull() and not .findFolder(parentId)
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

        let sibling = children.value.tryFind(String.toLower(name))
        if sibling and sibling.value != exceptId
        {
            fail BadParameterError{"File Store sibling names must be unique without case differences"}
        }
    }

    // Applies one item snapshot and durably appends it before changing the lookup indexes.
    mtd upsert(entry: *const CatalogEntry) fail
        where ends me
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
        try .checkInitialized()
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
        where ends me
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
        where ends me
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
        where ends me
    {
        return try .createItem({name: name, parentId: parentId, isFolder: true})
    }

    // Creates an empty file item under a virtual folder and indexes it immediately.
    mtd createFile(name: string, parentId: Guid128)->Guid128 fail
        where ends me
    {
        return try .createItem({name: name, parentId: parentId})
    }

    // Creates an empty file with caller-supplied tags and indexed properties.
    mtd createFile(info: #move UserInfo)->Guid128 fail
        where ends me
    {
        if info.isFolder
        {
            fail BadParameterError{"File Store createFile cannot create a folder item"}
        }

        return try .createItem(#move info)
    }

    private mtd createItem(info: #move UserInfo)->Guid128 fail
    {
        try .checkInitialized()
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

    private mtd rewriteTags(info: *const UserInfo, tags: [..] const String) fail
    {
        let id   = info.id
        let path = try itemPath(.root.toString(), id)
        try updateIndexData(path.toString(), tags, info.properties.toSlice(), info.indexData.toSlice())
        try .refreshItem(id)
    }

    // Adds a searchable tag to an item, preserving its other indexed metadata.
    mtd addTag(id: Guid128, tag: string) fail
        where ends me
    {
        let entry = .entries.tryFind(id)
        if not entry or not tag.count or not Utf8.isValid(tag)
        {
            fail BadParameterError{"File Store tag needs an existing item and nonempty valid UTF-8"}
        }

        let normalizedTag = String.toLower(tag)
        for existing in entry.value.info.tags where existing.toLower() == normalizedTag
        {
            return
        }

        var tags: Array!{String}
        tags.add(entry.value.info.tags.toSlice())
        tags.add(String.from(tag))
        try .rewriteTags(ref entry.value.info, tags.toSlice())
    }

    // Removes matching tags using the same case comparison as tag queries.
    mtd removeTag(id: Guid128, tag: string) fail
        where ends me
    {
        let entry = .entries.tryFind(id)
        if not entry
        {
            fail BadParameterError{"File Store item is not in the catalogue"}
        }

        let normalizedTag = String.toLower(tag)
        var tags: Array!{String}
        for existing in entry.value.info.tags where existing.toLower() != normalizedTag
        {
            tags.add(existing)
        }

        if tags.count == entry.value.info.tags.count
        {
            return
        }

        try .rewriteTags(ref entry.value.info, tags.toSlice())
    }

    // Appends `id` to `reached` the first time it is met.
    private func visitOnce(id: Guid128, visited: *HashSet!{Guid128}, reached: *Array!{Guid128})
    {
        if not visited.contains(id)
        {
            visited.add(id)
            reached.add(id)
        }
    }

    // Walks all existing items reachable through outgoing references, once each.
    mtd dependencies(id: Guid128)->Array!{Guid128} fail
    {
        if not .entries.contains(id)
        {
            fail BadParameterError{"File Store item is not in the catalogue"}
        }

        var reached: Array!{Guid128}
        var visited: HashSet!{Guid128}
        reached.add(id)
        visited.add(id)
        for var index = 0_u64; index < reached.count; index += 1
        {
            let entry = unwrap .find(reached[index])
            for reference in entry.references where .contains(reference.targetId)
            {
                visitOnce(reference.targetId, ref visited, ref reached)
            }
        }

        reached.removeAtOrdered(0)
        return reached
    }

    // Walks all existing items that can reach this item through incoming references, once each.
    mtd dependents(id: Guid128)->Array!{Guid128} fail
    {
        if not .entries.contains(id)
        {
            fail BadParameterError{"File Store item is not in the catalogue"}
        }

        var reached: Array!{Guid128}
        var visited: HashSet!{Guid128}
        reached.add(id)
        visited.add(id)
        for var index = 0_u64; index < reached.count; index += 1
        {
            for source in .incomingReferences(reached[index])
            {
                visitOnce(source, ref visited, ref reached)
            }
        }

        reached.removeAtOrdered(0)
        return reached
    }

    // Renames or reparents one item by changing only that item's SCC metadata.
    mtd rename(id: Guid128, name: string, parentId: Guid128) fail
        where ends me
    {
        try .checkInitialized()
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

                let folder = .findFolder(ancestor)
                if not folder
                {
                    fail InvalidFormatError{"File Store folder ancestry contains a missing or non-folder parent"}
                }

                ancestor = folder.info.parentId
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

    // Returns the GUID that names the file at `path`, or a null one when no GUID does.
    //
    // Fails when an item file is not where its GUID places it.
    private mtd const itemOfPath(path: string)->Guid128 fail
    {
        var id: #returntype
        let extension = Path.extension(path) orelse ""
        let name      = Path.fileNameWithoutExtension(path) orelse ""
        if extension != ItemExtension or not Guid128.tryParse(name, ref id)
        {
            return {}
        }

        if not Path.equals(path, try itemPath(.root.toString(), id))
        {
            fail BadParameterError{"File Store path does not match the item's stable shard path"}
        }

        return id
    }

    // Reindexes the item named by a changed sharded path.
    mtd refreshPath(path: string) fail
        where ends me
    {
        let id = try .itemOfPath(path)
        if id.isNull()
        {
            fail BadParameterError{"File Store path is not a GUID-named SCC item"}
        }

        try .refreshItem(id)
    }

    // Reconciles filesystem revisions and missing item files against the catalogue.
    mtd refresh() fail
        where ends me
    {
        try .checkInitialized()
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
            let id = try .itemOfPath(file.fullName)
            if not id.isNull()
            {
                seen.add(id)
            }
        }

        .batchStream = try File.open(.path.toString(), .Append, .Write, .Zero)
        .batching    = true
        defer #fail
        {
            if .batching
            {
                .batching = false
                discard catch .batchStream.closeChecked()
            }
        }

        var stale: Array!{Guid128}
        for id, _ in .entries where not seen.contains(id)
        {
            stale.add(id)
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
        try .compactIfNeeded()
    }

    // Rebuilds the catalogue from SCC files, preserving the open snapshot on failure.
    mtd rebuild() fail
        where ends me
    {
        try .checkInitialized()
        let temporaryPath = Format.toString("%.rebuild-%", .path, Guid128.random())
        defer #fail discard catch File.delete(temporaryPath)

        var replacement: Catalog
        replacement.root        = .root
        replacement.path        = temporaryPath
        replacement.initialized = true
        try catalogAppendFileHeader(temporaryPath)
        try replacement.refresh()
        try File.move(.path.toString(), temporaryPath)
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

        let header = bytes[until CatalogHeaderSize]
        if not Slice.equals(header[until CatalogMagic.count], CatalogMagic)
        {
            fail InvalidFormatError{"File Store catalogue signature is invalid"}
        }

        var cursor  = CatalogCursor{bytes: header, position: CatalogMagic.count}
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

            let payloadSize = try records.readLittleEndian!{u32}()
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
            let storedCrc = try records.readLittleEndian!{u32}()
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
        let kind   = try cursor.readLittleEndian!{u8}()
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

        if .childrenByParent.contains(parentId) and not .findFolder(parentId)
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
        var targets: HashSet!{Guid128}
        var parents: HashSet!{Guid128}
        targets.add(id)
        parents.add(id)

        let old = .find(id)
        if old
        {
            parents.add(old.info.parentId)
            .removeVirtualEntry(ref old.info)
            removeMatch(ref .names, old.info.name.toLower(), id)
            for tag in old.info.tags
            {
                removeMatch(ref .tags, tag.toLower(), id)
            }

            for ref property in old.info.properties
            {
                removeMatch(ref .properties, catalogPropertyKey(property), id)
            }

            for ref reference in old.references
            {
                targets.add(reference.targetId)
                removeMatch(ref .reverseReferences, reference.targetId, id)
            }

            .entries.remove(id)
        }

        if kind == .Upsert and entry
        {
            .entries.add(id, deref entry)
            parents.add(entry.info.parentId)
            .addVirtualEntry(ref entry.info)
            addMatch(ref .names, entry.info.name.toLower(), id)
            for tag in entry.info.tags
            {
                addMatch(ref .tags, tag.toLower(), id)
            }

            for ref property in entry.info.properties
            {
                addMatch(ref .properties, catalogPropertyKey(property), id)
            }

            for ref reference in entry.references
            {
                targets.add(reference.targetId)
                addMatch(ref .reverseReferences, reference.targetId, id)
            }
        }

        for parentId in parents
        {
            .updateParentState(parentId)
        }

        for target in targets
        {
            if .reverseReferences.contains(target) and not .entries.contains(target)
            {
                .unresolvedTargets.add(target)
            }
            else
            {
                .unresolvedTargets.remove(target)
            }
        }

        .count = .entries.count
    }

    private mtd compactIfNeeded() fail
    {
        if .batching or
           (.eventsSinceCheckpoint < CatalogCompactEvents and .journalBytes < CatalogCompactBytes)
        {
            return
        }

        let previous  = .path
        let temporary = Format.toString("%.compact-%", previous, Guid128.random())

        let header = try catalogHeader()
        var output = try File.open(temporary, .CreateNew, .Write, .Zero)
        defer #fail discard catch File.delete(temporary)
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
        .journalBytes = 0
        .eventsSinceCheckpoint = 0
    }
}
