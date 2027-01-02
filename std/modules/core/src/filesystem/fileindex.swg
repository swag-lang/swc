#global #[Swag.StrictSafety]
#global public
#global namespace FileIndex

// An entry in a filesystem index. Names are stored separately and paths are reconstructed on demand.
struct Entry
{
    public
    {
        nameOffset:      u64                     // Byte offset in the index name buffer.
        nameLength:      u32                     // UTF-8 byte length.
        foldedOffset:    u64                     // Offset of the case-folded name.
        foldedLength:    u32                     // Byte length of the case-folded name.
        parent:          u32                     // Parent entry, or NoParent for a root.
        size:            u64                     // Logical file size in bytes.
        attributes:      File.FileAttributes     // Filesystem attributes.
        modified:        Time.DateTime           // Last write time in UTC.
        identity:        u64                     // Host file identity, or zero when unavailable.
        allocated:       u64                     // Allocated bytes when allocationKnown is true.
        allocationKnown: bool                    // Whether the filesystem supplied an allocation size.
        linkKey:         String                  // Shared identity for hard links, empty for other entries.
    }
}

// What the filesystem told about the storage of one entry.
private struct FoundAllocation
{
    allocated: u64
    identity:  u64
    linkKey:   String
    isKnown:   bool
    isRead:    bool
}

// The parent identifier of a root entry.
const NoParent = Swag.U32.Max

private const SnapshotMagic      = 0x5844494647415753_u64
private const SnapshotRevision   = 6_u32
private const SnapshotBlockBytes = 256 * 1024_u64

// Records which optional parts a snapshot carries, as stored in its header.
#[Swag.EnumFlags]
private enum SnapshotFlags: u32
{
    Allocations        // File allocations and hard links were read.
    NamesOnly          // Sizes and timestamps are unavailable.
    VolumeMetadata     // Entries were read from volume records.
    Scanning           // The scan stopped before its last directory.
    Totals             // The header holds file and size totals.
    All = Allocations | NamesOnly | VolumeMetadata | Scanning | Totals
}

// NTFS keeps its own metadata in the first records, and the root directory among them.
private const NtfsRecordMask      = 0x0000FFFFFFFFFFFF_u64
private const NtfsRootRecord      = 5_u64
private const NtfsFirstUserRecord = 16_u64

// Entries whose content must not be opened to measure it.
private const UnmeasuredAttributes: File.FileAttributes = .Directory |
                                                          .ReparsePoint |
                                                          .Offline |
                                                          .RecallOnOpen |
                                                          .RecallOnDataAccess |
                                                          .Device

// Returns the form under which names and queries are compared: Unicode lower case.
private func foldIndexName(name: string)->String
{
    // Most names are ASCII, where folding in place costs no conversion to runes. A name that is
    // not valid UTF-8 keeps its other bytes, which a conversion would replace.
    for byte in cast([..] const u8, name) where byte >= 0x80
    {
        if Utf8.isValid(cast([..] const u8, name))
        {
            return String.toLower(name, .Unicode)
        }

        break
    }

    return String.toLower(name)
}

// Returns whether `attributes` describe a directory that a scan enters.
private func isScannable(attributes: File.FileAttributes)->bool => attributes.has(.Directory) and not attributes.has(.ReparsePoint)

// Information stored in a file index snapshot header.
struct SnapshotInfo
{
    public
    {
        volumeMetadata:         bool     // Entries were read from volume records.
        hasTotals:              bool     // File and size totals are present.
        files:                  u64      // Non-directory entries.
        logicalBytes:           u64      // Logical size, including each hard-link name.
        allocatedBytes:         u64      // Known allocation, counted once per hard-link identity.
        filesWithoutAllocation: u64      // Non-reparse files with no allocation measurement.
        failedDirectories:      u64      // Folders that could not be enumerated.
    }
}

// Lets a caller suspend work at batch boundaries or return false to stop an index operation.
alias Checkpoint = func||()->bool

// Identifies a mounted volume and its preferred path for reconstructing indexed names.
struct VolumeLocation
{
    public
    {
        root:     String     // Absolute path of the preferred mount point.
        identity: String     // Opaque operating system identity shared by alternate mount points.
    }
}

// Resolves the local Windows volume containing an existing path.
//
// An empty identity means there is no supported local volume for the path.
func volumeLocation(path: string)->VolumeLocation => volumeLocationNative(path)

internal func checkIndexWork(checkpoint: maybe Checkpoint)->bool
{
    return not Swag.isCancelled() and (not checkpoint or checkpoint())
}

private func checkSnapshotWork(checkpoint: maybe Checkpoint) fail
{
    if checkpoint and not checkIndexWork(checkpoint)
    {
        fail Errors.BadParameterError{"The file index operation was interrupted"}
    }
}

private func copySnapshotBytes(target: *Array!{u8}, bytes: [..] const u8, checkpoint: maybe Checkpoint) fail
{
    target.reserve(target.count + bytes.count)
    for var offset = 0_u64; offset < bytes.count; offset += SnapshotBlockBytes
    {
        try checkSnapshotWork(checkpoint)
        target.add(bytes[offset until Math.min(offset + SnapshotBlockBytes, bytes.count)])
    }
}

private func writeSnapshotBytes(stream: *File.FileStream, bytes: [..] const u8, checkpoint: maybe Checkpoint) fail
{
    for var offset = 0_u64; offset < bytes.count; offset += SnapshotBlockBytes
    {
        try checkSnapshotWork(checkpoint)
        try stream.writeAll(bytes[offset until Math.min(offset + SnapshotBlockBytes, bytes.count)])
    }
}

// Opaque position in a particular volume change journal.
struct JournalStamp
{
    internal
    {
        id:      u64
        next:    s64
        unnamed: bool
    }
}

internal struct VolumeName
{
    id:         u64
    parent:     u64
    attributes: File.FileAttributes
    name:       String
}

// Whether a saved index can be verified against its filesystem.
enum Freshness
{
    Unavailable     // The host cannot verify the snapshot.
    Current         // No volume changes occurred since the scan started.
    Changed         // The volume changed or its journal was replaced.
}

// Outcome of replaying the changes since a journal position into a name index.
enum NameReplay
{
    Current     // The existing names remain current. The cursor may have advanced.
    Updated     // The changes produced a replacement name index.
    Rebuild     // The journal or topology could not verify the index, or the operation stopped.
}

private struct VolumeObservation
{
    info:            File.FileInfo
    allocated:       u64
    allocationKnown: bool
    linkKey:         String
    links:           Array!{String}
    valid:           bool
}

private struct DirectoryBatch
{
    parent:  u32
    path:    String
    entries: Array!{File.FileInfo}
    error:   String
}

private struct SnapshotReader
{
    bytes:    [..] const u8
    position: u64
}

private impl SnapshotReader
{
    mtd readBytes(count: u64)->[..] const u8 fail
    {
        if count > .bytes.count - .position
        {
            fail Errors.InvalidFormatError{"File index snapshot is truncated"}
        }

        let value = .bytes[.position until .position + count]
        .position += count
        return value
    }

    mtd readValue!{T}()->T fail
    {
        let bytes = try .readBytes(#sizeof(T))
        return Math.readLittleEndian!{T}(bytes, 0)
    }
}

private struct SnapshotHeader
{
    flags:       SnapshotFlags
    count:       u64
    nameBytes:   u64
    foldedBytes: u64
    journal:     JournalStamp
    nextDir:     u32
    info:        SnapshotInfo
}

private func readSnapshotHeader(reader: *SnapshotReader)->SnapshotHeader fail
{
    if (try reader.readValue!{u64}()) != SnapshotMagic or (try reader.readValue!{u32}()) != SnapshotRevision
    {
        fail Errors.BadParameterError{}
    }

    var header: #returntype
    header.flags       = cast(SnapshotFlags, try reader.readValue!{u32}())
    header.info.failedDirectories = try reader.readValue!{u64}()
    header.count       = try reader.readValue!{u64}()
    header.nameBytes   = try reader.readValue!{u64}()
    header.foldedBytes = try reader.readValue!{u64}()
    header.journal     = {try reader.readValue!{u64}(), try reader.readValue!{s64}()}
    let active = header.flags.has(.Scanning)
    header.nextDir = active ? try reader.readValue!{u32}() : 0_u32
    if header.flags & ~SnapshotFlags.All or
       not header.count or
       header.count > Swag.U32.Max or
       (active and (header.flags & (.NamesOnly | .VolumeMetadata) or header.nextDir > header.count))
    {
        fail Errors.BadParameterError{}
    }

    header.info.volumeMetadata = header.flags.has(.VolumeMetadata)
    header.info.hasTotals      = header.flags.has(.Totals)
    if header.info.hasTotals
    {
        header.info.files                  = try reader.readValue!{u64}()
        header.info.logicalBytes           = try reader.readValue!{u64}()
        header.info.allocatedBytes         = try reader.readValue!{u64}()
        header.info.filesWithoutAllocation = try reader.readValue!{u64}()
    }

    return header
}

// Reads the snapshot header without decoding any entries. Older snapshots may lack totals.
func snapshotInfo(fileName: string)->SnapshotInfo fail
{
    var stream = try File.open(fileName, .Open, .Read, .Read | .Delete)
    var buffer: [100] u8
    let bytes  = buffer[until Math.min(#sizeof(buffer), try stream.size())]
    if not (try stream.readExact(bytes))
    {
        fail Errors.InvalidFormatError{"File index snapshot is truncated"}
    }

    var reader = SnapshotReader{bytes: bytes}
    return (try readSnapshotHeader(ref reader)).info
}

// An incrementally built index of names and metadata below one root.
//
// Entry identifiers remain stable until the index is replaced or refreshed. The index
// does not follow directory links. Failed directory reads are counted and scanning
// continues with the remaining directories.
struct Index
{
    private
    {
        entries:         Array!{Entry}
        names:           Array!{u8}
        folded:          Array!{u8}
        nextDir:         u32
        errors:          u64
        active:          bool
        allocations:     bool
        failedDirectory: u32
        failure:         String
        journal:         JournalStamp
        namesOnly:       bool
        volumeMetadata:  bool
    }
}

impl Index
{
    // Starts a new scan of an existing directory.
    //
    // With `allocations`, reads file allocation and hard-link metadata as well.
    mtd begin(root: string, allocations = false) fail
        where ends me
    {
        let info = try File.info(root)
        if not info.isDirectory() or info.attributes.has(.ReparsePoint)
        {
            fail Errors.BadParameterError{}
        }

        deref me = {}
        .append(root, NoParent, ref info)
        .journal     = journalNative(root)
        .allocations = allocations
        .active      = true
    }

    // Reads at most one directory. Returns false when the scan has finished.
    //
    // When supplied, `visitDirectory` can exclude a directory's contents from the scan.
    mtd advance(visitDirectory: maybe func||(string)->bool = null)->bool
        where ends me
        where lends me
    {
        .failure.clear()
        if not .active
        {
            return false
        }

        while .nextDir < .entries.count and not Swag.isCancelled()
        {
            let id = .nextDir
            if not isScannable(.entries[id].attributes)
            {
                .nextDir += 1
                continue
            }

            let folder = .path(id)
            if visitDirectory and not visitDirectory(folder)
            {
                .nextDir += 1
                continue
            }

            let children = catch Directory.enumerate(folder, {}) as error
            {
                if Swag.isCancelled()
                {
                    return false
                }

                .nextDir         += 1
                .errors          += 1
                .failedDirectory = id
                .failure         = Errors.message(error)
                return true
            }

            if Swag.isCancelled()
            {
                return false
            }

            let firstEntry = .entries.count
            for ref child in children
            {
                .appendChild(id, child)
            }

            .nextDir += 1
            if .allocations
            {
                .observeAllocations(firstEntry)
            }

            return true
        }

        if not Swag.isCancelled()
        {
            .active = false
        }

        return false
    }

    // Reads a bounded batch of directories in parallel.
    //
    // Entries are published in directory order after the reads finish. The same
    // exclusion and failure rules as [[Core.FileIndex.Index.advance]] apply.
    // When supplied, `onFailure` receives each failed directory identifier and message.
    mtd advanceBatch(visitDirectory: maybe func||(string)->bool = null,
                     onFailure: maybe func||(u32, string) = null)->bool
        where ends me
        where lends me
    {
        let directoryLimit = cast(u64, Hardware.processorShare(32))
        .failure.clear()
        if not .active
        {
            return false
        }

        var batches: Array!{DirectoryBatch}
        var next = .nextDir
        while next < .entries.count and batches.count < directoryLimit and not Swag.isCancelled()
        {
            let id = next
            next += 1
            if not isScannable(.entries[id].attributes)
            {
                continue
            }

            let folder = .path(id)
            if not visitDirectory or visitDirectory(folder)
            {
                batches.add({parent: id, path: folder})
            }
        }

        if Swag.isCancelled()
        {
            return false
        }

        if batches.isEmpty()
        {
            .nextDir = next
            .active  = false
            return false
        }

        parallel for |ref batches| i in batches.count
        {
            let batch = ref batches[i]
            catch
            {
                batch.entries = try Directory.enumerate(batch.path, {})
            } as error
            {
                batch.error = Errors.message(error)
            }
        }

        if Swag.isCancelled()
        {
            return false
        }

        let firstEntry = .entries.count
        for ref batch in batches
        {
            if batch.error.count
            {
                .errors          += 1
                .failedDirectory = batch.parent
                .failure         = batch.error
                if onFailure
                {
                    onFailure(batch.parent, batch.error)
                }

                continue
            }

            for ref child in batch.entries
            {
                .appendChild(batch.parent, child)
            }
        }

        .nextDir = next
        if .allocations
        {
            .observeAllocations(firstEntry)
        }

        return true
    }

    // Returns the number of indexed entries, including the root.
    mtd const count()->u64 => .entries.count

    // Returns whether more directories remain to be read.
    mtd const scanning()->bool => .active

    // Reports whether a directory has been processed by the scan. Use
    // [[Core.FileIndex.Index.failures]] to check for incomplete reads.
    mtd const directoryScanned(id: u32)->bool
    {
        return id < .entries.count and
               isScannable(.entries[id].attributes) and
               (not .active or id < .nextDir)
    }

    // Returns the number of directory reads that failed.
    mtd const failures()->u64 => .errors

    // Reports whether sizes and timestamps are unavailable in this index.
    mtd const isNamesOnly()->bool => .namesOnly

    // Reports whether this index was built from NTFS volume records.
    mtd const usesVolumeMetadata()->bool => .volumeMetadata

    // Attempts a bulk NTFS name scan of a volume root without requesting elevation.
    //
    // Returns false if the host cannot read the volume or its records. The
    // current index is unchanged on failure. NTFS enumeration can omit additional
    // hard-link names. Unreachable branches are counted by [[Core.FileIndex.Index.failures]].
    mtd tryVolumeNames(root: string)->bool
        where ends me
    {
        return .tryVolumeNames(root, null)
    }

    // Enumerates NTFS names with a checkpoint between I/O batches and groups of entries.
    //
    // A false checkpoint result stops the scan and leaves this index unchanged.
    // The returned index omits sizes and may omit additional hard-link names.
    mtd tryVolumeNames(root: string, checkpoint: maybe Checkpoint)->bool
        where ends me
    {
        return .tryVolumeNames(root, checkpoint, "")
    }

    // Enumerates NTFS names and resumes from saved native batches in `progressPath`.
    //
    // The caller supplies an exclusively owned cache path and removes it after saving the
    // completed index. An empty path keeps progress in memory. An invalid or superseded cache
    // starts from the beginning. Changes since the initial batch are reconciled before publication.
    // If supplied, `denied` reports whether Windows refused access to a local NTFS volume.
    mtd tryVolumeNames(root: string, checkpoint: maybe Checkpoint, progressPath: string, denied: maybe *bool = null)->bool
        where ends me
    {
        if denied
        {
            deref denied = false
        }

        let absolute = catch Path.absolute(root) { return false }

        var records: Array!{VolumeName}
        var stamp:   JournalStamp
        if not volumeNamesNative(absolute, ref records, ref stamp, checkpoint, progressPath, denied)
        {
            return false
        }

        return .buildVolumeNames(absolute, ref records, stamp, checkpoint)
    }

    // Reconciles an NTFS names-only index with the changes since its saved journal cursor.
    //
    // Returns false without changing this index if the journal cannot cover the cursor, a
    // change cannot be resolved, or the checkpoint stops the operation. The caller can then
    // request a full rebuild. This operation does not enumerate the MFT again.
    mtd tryRefreshVolumeNames(checkpoint: maybe Checkpoint = null)->bool
        where ends me
    {
        var stamp  = .journal
        var refreshed: Index
        let replay = .replayVolumeNames(ref stamp, ref refreshed, checkpoint)
        if replay == .Rebuild
        {
            return false
        }

        if replay == .Updated
        {
            deref me = #move refreshed
        }
        else
        {
            .journal = stamp
        }

        return true
    }

    // Returns the journal position from which the index was built.
    mtd const journalStamp()->JournalStamp => .journal

    // Replays changes while leaving the source index available to its readers.
    //
    // Initialize `stamp` with [[Core.FileIndex.Index.journalStamp]]. Use the replacement
    // after Updated; continue with the source after Current. The stamp and replacement
    // are left unchanged on Rebuild.
    mtd const replayVolumeNames(stamp: *JournalStamp, replacement: *Index, checkpoint: maybe Checkpoint = null)->NameReplay
        where ends replacement
    {
        if not .namesOnly or
           .entries.isEmpty() or
           not stamp.id or
           stamp.id != .journal.id or
           stamp.next < .journal.next
        {
            return .Rebuild
        }

        let root = .path(0)
        var changes: VolumeChanges
        var next = deref stamp
        if not volumeChangesNative(root, ref next, ref changes, checkpoint)
        {
            return .Rebuild
        }

        if not changes.updated.count and changes.deleted.isEmpty()
        {
            deref stamp = next
            return .Current
        }

        var records: Array!{VolumeName}
        records.reserve(.entries.count - 1)
        for id in .entries.count - 1
        {
            if id % 4096 == 0 and not checkIndexWork(checkpoint)
            {
                return .Rebuild
            }

            let entry  = ref .entries[id + 1]
            let parent = entry.parent == 0 ? NtfsRootRecord : .entries[entry.parent].identity
            records.add({id: entry.identity, parent: parent, attributes: entry.attributes, name: .name(cast(u32, id + 1))})
        }

        if not changes.apply(ref records, checkpoint) or not replacement.buildVolumeNames(root, ref records, next, checkpoint)
        {
            return .Rebuild
        }

        replacement.errors = Math.max(replacement.errors, .errors)
        deref stamp        = next
        return .Updated
    }

    // Appends the entry of `record` when its parent is known, or excludes it below an excluded one.
    //
    // Returns whether the record is settled; a record waiting for its parent is not.
    private mtd placeVolumeName(record: *VolumeName, directories: *HashTable!{u64, u32}, ignored: *HashSet!{u64})->bool
    {
        if (record.id & NtfsRecordMask) == NtfsRootRecord
        {
            directories.add(record.id, 0)
            return true
        }

        let parentRecord = record.parent & NtfsRecordMask
        if ignored.contains(record.parent) or (parentRecord < NtfsFirstUserRecord and parentRecord != NtfsRootRecord)
        {
            ignored.add(record.id)
            return true
        }

        var parent: u32
        if parentRecord != NtfsRootRecord
        {
            let found = directories.tryFind(record.parent)
            if not found
            {
                return false
            }

            parent = found.value
        }

        let id   = cast(u32, .entries.count)
        let info = File.FileInfo{attributes: record.attributes, identity: record.id}
        .append(record.name, parent, ref info)
        if isScannable(record.attributes)
        {
            directories.add(record.id, id)
        }
        else if record.attributes.has(.Directory)
        {
            ignored.add(record.id)
        }

        return true
    }

    // Adds the records of missing directories that still have a path on the volume.
    //
    // A missing directory record can strand an entire branch. `missing` receives every absent
    // parent; `attempted` keeps the ones already looked up. Returns false when interrupted.
    private func recoverParents(absolute: string, records: *Array!{VolumeName}, attempted, missing: *HashSet!{u64}, checkpoint: maybe Checkpoint)->bool
    {
        var pending: HashSet!{u64}
        for ref record in records where record.id and record.attributes.has(.Directory)
        {
            pending.add(record.id)
        }

        for ref record in records where record.id and not pending.contains(record.parent)
        {
            missing.add(record.parent)
        }

        for id in missing where not attempted.contains(id)
        {
            if not checkIndexWork(checkpoint)
            {
                return false
            }

            attempted.add(id)
            let path = journalPathNative(absolute, id)
            if path.isEmpty()
            {
                continue
            }

            let directory = catch File.info(path) orelse File.FileInfo{}
            if not directory.isDirectory() or directoryReferenceNative(path) != id
            {
                continue
            }

            let parentId = directoryReferenceNative(Path.directoryName(path) orelse "")
            let name     = Path.fileName(path) orelse ""
            if parentId and name.count
            {
                records.add({id: id, parent: parentId, attributes: directory.attributes, name: name})
            }
        }

        return true
    }

    internal mtd buildVolumeNames(absolute: string, records: *Array!{VolumeName}, stamp: JournalStamp, checkpoint: maybe Checkpoint = null)->bool
        where ends records
        where ends me
    {
        // An entry identifier has 32 bits, and one value stands for a missing parent.
        if records.count >= NoParent - 1
        {
            return false
        }

        let info = catch File.info(absolute) { return false }
        if not info.isDirectory()
        {
            return false
        }

        var staged: Index
        staged.append(absolute, NoParent, ref info)
        staged.journal        = stamp
        staged.namesOnly      = true
        staged.volumeMetadata = true
        var directories:      HashTable!{u64, u32}
        var ignored:          HashSet!{u64}
        var attemptedParents: HashSet!{u64}
        var remaining = records.count
        for ref record, index in records
        {
            if index % 512 == 0 and not checkIndexWork(checkpoint)
            {
                return false
            }

            if (record.id & NtfsRecordMask) < NtfsFirstUserRecord
            {
                ignored.add(record.id)
                record.id = 0
                remaining -= 1
            }
        }

        while remaining and not Swag.isCancelled()
        {
            let recordCount = records.count
            var progress: u64
            for ref record, index in records
            {
                if index % 512 == 0 and not checkIndexWork(checkpoint)
                {
                    return false
                }

                if record.id and staged.placeVolumeName(record, ref directories, ref ignored)
                {
                    record.id = 0
                    remaining -= 1
                    progress  += 1
                }
            }

            if not progress
            {
                var missing: HashSet!{u64}
                if not recoverParents(absolute, records, ref attemptedParents, ref missing, checkpoint)
                {
                    return false
                }

                progress  = records.count - recordCount
                remaining += progress
                if not progress
                {
                    staged.errors = Math.max(1_u64, missing.count)
                    break
                }
            }
        }

        if not checkIndexWork(checkpoint) or (remaining and staged.entries.count == 1)
        {
            return false
        }

        deref me = #move staged
        return true
    }

    // Builds a complete metadata index from an accessible NTFS volume.
    //
    // File metadata is read in parallel. Additional hard-link names are included.
    // Inaccessible entries are omitted and their parent directories are counted as
    // failures. Returns false without changing this index if the volume cannot be read.
    mtd tryVolumeMetadata(root: string)->bool
        where ends me
    {
        return .tryVolumeMetadata(root, "")
    }

    // Reads metadata for a volume and retains completed MFT packets in `progressPath`
    // so that a later attempt can resume the name enumeration.
    mtd tryVolumeMetadata(root, progressPath: string)->bool
        where ends me
    {
        var staged: Index
        if not staged.tryVolumeNames(root, null, progressPath)
        {
            return false
        }

        return .hydrateVolumeNames(ref staged, staged.journal)
    }

    // Reads metadata using a published NTFS name index and its most recent verified journal stamp.
    //
    // Pending name changes are replayed before reading file metadata. If the root can no longer
    // be verified, returns false and leaves this index unchanged. Pass the original stamp from
    // [[Core.FileIndex.Index.journalStamp]] when there have been no subsequent replays.
    mtd tryVolumeMetadata(names: *const Index, stamp: JournalStamp)->bool
        where ends me
    {
        var current = stamp
        var refreshed: Index
        switch #complete names.replayVolumeNames(ref current, ref refreshed)
        {
        case .Current: return .hydrateVolumeNames(names, current)
        case .Updated: return .hydrateVolumeNames(ref refreshed, current)
        case .Rebuild: return false
        }
    }

    internal mtd hydrateVolumeNames(staged: *const Index, stamp: JournalStamp)->bool
        where ends me
    {
        let count = staged.entries.count

        // Every child follows its parent. Build directory paths once before the
        // parallel observations so each file needs only one path join.
        var folderPaths: HashTable!{u32, String}
        discard folderPaths.add(0, staged.name(0))
        for ref entry, id in staged.entries where id != 0 and entry.attributes.has(.Directory)
        {
            if Swag.isCancelled()
            {
                return false
            }

            if let parent = folderPaths.tryFind(entry.parent)
            {
                let path = Path.combine(parent.value, staged.name(cast(u32, id)))
                discard folderPaths.add(cast(u32, id), path)
            }
        }

        var observations: Array!{VolumeObservation}
        observations.resize(count)
        let index = staged
        let paths = cast(*const HashTable!{u32, String}, ref folderPaths)
        parallel for |index, paths, ref observations| id in count
        {
            if Swag.isCancelled()
            {
                continue
            }

            let observation = ref observations[id]
            let path        = index.volumeEntryPath(paths, cast(u32, id))
            if path.isEmpty()
            {
                continue
            }

            catch
            {
                let attributes = index.entries[id].attributes
                observation.info.attributes = attributes
                if not (attributes & UnmeasuredAttributes)
                {
                    let version = try File.version(path)
                    if version.id[0] != index.entries[id].identity
                    {
                        continue
                    }

                    observation.info.size          = version.size()
                    observation.info.lastWriteTime = volumeModifiedNative(version)
                    observation.allocationKnown    = version.allocatedSize(ref observation.allocated)
                    observation.linkKey            = version.hardLinkKey()
                    if observation.linkKey.count and not volumeLinksNative(path, ref observation.links)
                    {
                        continue
                    }
                }
                else
                {
                    observation.info = try File.info(path)
                    observation.info.fullName = {}
                    if observation.info.attributes.has(.Directory) != attributes.has(.Directory)
                    {
                        continue
                    }
                }

                observation.valid = true
            }
        }

        if Swag.isCancelled()
        {
            return false
        }

        if not observations[0].valid
        {
            return false
        }

        // Omit inaccessible entries and their descendants, counting each affected
        // directory once. The caller can present the result as partial.
        var compact: Index
        compact.journal        = stamp
        compact.volumeMetadata = true
        compact.allocations    = true
        var remap: Array!{u32}
        remap.resize(count)
        var failed:      HashSet!{u32}
        var directories: HashTable!{String, u32}
        for ref observation, id in observations
        {
            let item = ref staged.entries[id]
            remap[id] = NoParent
            if id and remap[item.parent] == NoParent
            {
                continue
            }

            if not observation.valid
            {
                failed.add(remap[item.parent])
                continue
            }

            let parent = id ? remap[item.parent] : NoParent
            let next   = cast(u32, compact.entries.count)
            compact.appendObserved(staged.name(cast(u32, id)), parent, item.identity, observation)
            remap[id] = next
            if isScannable(observation.info.attributes)
            {
                let folder = unwrap paths.tryFind(cast(u32, id))
                directories.add(folder.value.toLower(), next)
            }
        }

        let absolute = staged.name(0)
        for ref observation, id in observations where not observation.links.isEmpty()
        {
            if remap[id] == NoParent
            {
                continue
            }

            let original = staged.volumeEntryPath(paths, cast(u32, id))
            var foundOriginal: bool
            for ref relative in observation.links
            {
                if relative.count < 2 or not Path.isDirectorySeparator(relative[0])
                {
                    failed.add(compact.entries[remap[id]].parent)
                    continue
                }

                let path = catch Path.absolute(Path.combine(absolute, relative.toString()[1 to])) { return false }
                if Path.equals(path, original)
                {
                    foundOriginal = true
                    continue
                }

                let parentPath = Path.directoryName(path) orelse ""
                let parent     = directories.tryFind(String.toLower(parentPath))
                let name       = Path.fileName(path) orelse ""
                if not parentPath.count or not parent or not name.count
                {
                    failed.add(compact.entries[remap[id]].parent)
                    continue
                }

                if compact.entries.count >= Swag.U32.Max
                {
                    return false
                }

                compact.appendObserved(name, parent.value, staged.entries[id].identity, observation)
            }

            if not foundOriginal
            {
                failed.add(compact.entries[remap[id]].parent)
            }
        }

        compact.errors = staged.errors + failed.count
        deref me       = #move compact
        return true
    }

    // Appends an entry with the metadata that `observation` measured.
    private mtd appendObserved(name: string, parent: u32, identity: u64, observation: *const VolumeObservation)
    {
        .append(name, parent, ref observation.info)
        with let added = .entries.backPtr()
        {
            .identity        = identity
            .allocated       = observation.allocated
            .allocationKnown = observation.allocationKnown
            .linkKey         = observation.linkKey
        }
    }

    private mtd const volumeEntryPath(folders: *const HashTable!{u32, String}, id: u32)->String
    {
        let entry     = ref .entries[id]
        let directory = entry.attributes.has(.Directory)
        if let folder = folders.tryFind(directory ? id : entry.parent)
        {
            return directory ? folder.value : Path.combine(folder.value, .name(id))
        }

        return {}
    }

    // Checks the volume journal against the cursor captured before scanning.
    // A changed volume may have changed outside the indexed root.
    mtd const freshness()->Freshness
    {
        if .entries.isEmpty() or not .journal.id
        {
            return .Unavailable
        }

        let current = journalNative(.path(0))
        if not current.id
        {
            return .Unavailable
        }

        return current.id == .journal.id and current.next == .journal.next ? .Current : .Changed
    }

    // Reports whether allocation metadata was requested for this index.
    //
    // Individual files can still lack allocation information.
    mtd const includesAllocations()->bool => .allocations

    // Reads allocation metadata for an existing index without enumerating its directories again.
    //
    // Returns false if cancelled. Calling it again after cancellation retries the observations.
    mtd readAllocations()->bool
        where ends .entries
        where lends me
    {
        if .namesOnly
        {
            return false
        }

        .allocations = false
        .observeAllocations(0)
        if Swag.isCancelled()
        {
            return false
        }

        .allocations = true
        return true
    }

    // Returns the most recent advance failure and its directory identifier.
    //
    // The message is empty when that advance succeeded.
    mtd const lastFailure(directory: *u32)->String
    {
        deref directory = .failedDirectory
        return .failure
    }

    // Returns metadata for an entry. The identifier must be less than count().
    mtd const entry(id: u32)->Entry => .entries[id]

    // Returns the parent identifier, or [[Core.FileIndex.NoParent]] for the root.
    // Parents precede their children in the index.
    mtd const parent(id: u32)->u32 => .entries[id].parent

    // Returns owned filesystem metadata for an entry, including its reconstructed path.
    mtd const info(id: u32)->File.FileInfo
    {
        let item = .entries[id]
        return {fullName: .path(id), attributes: item.attributes, size: item.size,
                lastWriteTime: item.modified, identity: item.identity}
    }

    // Returns an owned copy of the entry name.
    mtd const name(id: u32)->String
    {
        let item = .entries[id]
        return String.from(cast(string, .names.toSlice()[item.nameOffset until item.nameOffset + item.nameLength]))
    }

    // Reconstructs a path from the entry's ancestors.
    mtd const path(id: u32)->String
    {
        var parts: Array!{u32}
        var current = id
        while current != NoParent
        {
            parts.add(current)
            current = .entries[current].parent
        }

        var result: String
        while not parts.isEmpty()
        {
            let part = .name(parts.popBack())
            result = result.isEmpty() ? part : Path.combine(result, part)
        }

        return result
    }

    // Finds names containing the query, ignoring letter case. Results are entry identifiers.
    //
    // The limit bounds returned identifiers. Set `countAll` to false to stop at the limit.
    // When supplied, `accept` can exclude a matching entry by its identifier before it is counted.
    mtd const search(query: string, results: *Array!{u32}, limit = Swag.U64.Max, countAll = true, accept: maybe func||(u32)->bool = null)->u64
        where ends results
    {
        results.clear()
        let folded = foldIndexName(query)
        var matches: u64
        for ref item, id in .entries
        {
            if Swag.isCancelled() or (not countAll and matches == limit)
            {
                break
            }

            let bytes = .folded.toSlice()[item.foldedOffset until item.foldedOffset + item.foldedLength]
            if (folded.isEmpty() or Utf8.contains(cast(string, bytes), folded.toString())) and
               (not accept or accept(cast(u32, id)))
            {
                if matches < limit
                {
                    results.add(cast(u32, id))
                }

                matches += 1
            }
        }

        return matches
    }

    // Saves a completed index, replacing the destination after writing succeeds.
    mtd const save(fileName: string) fail
    {
        try .save(fileName, null)
    }

    // Saves a completed index with a checkpoint between groups of entries and blocks of bytes.
    //
    // Writing or stopping the operation early leaves the previous snapshot in place.
    mtd const save(fileName: string, checkpoint: maybe Checkpoint) fail
    {
        if .active
        {
            fail Errors.BadParameterError{}
        }

        try .saveProgress(fileName, checkpoint)
    }

    // Saves the entries and traversal position of an unfinished or completed directory index.
    //
    // Load the resulting snapshot with [[Core.FileIndex.Index.load]]. If scanning was in
    // progress, the loaded index can continue with [[Core.FileIndex.Index.advanceBatch]].
    // A failed write leaves the previous snapshot in place.
    mtd const saveProgress(fileName: string, checkpoint: maybe Checkpoint = null) fail
    {
        if .entries.isEmpty()
        {
            fail Errors.BadParameterError{}
        }

        try checkSnapshotWork(checkpoint)
        var staged    = File.stage(fileName)
        let temporary = staged.path.toString()
        scope
        {
            var stream = try File.openWrite(temporary)
            var bytes: Array!{u8}
            bytes.addLittleEndian(SnapshotMagic)
            bytes.addLittleEndian(SnapshotRevision)
            bytes.addLittleEndian(cast(u32, .snapshotFlags()))
            bytes.addLittleEndian(.errors)
            bytes.addLittleEndian(.entries.count)
            bytes.addLittleEndian(.names.count)
            bytes.addLittleEndian(.folded.count)
            bytes.addLittleEndian(.journal.id)
            bytes.addLittleEndian(.journal.next)
            if .active
            {
                bytes.addLittleEndian(.nextDir)
            }

            let totalsOffset = bytes.count
            var totals:    SnapshotInfo
            var seenLinks: HashSet!{String}
            if not .namesOnly
            {
                for _ in 4
                {
                    bytes.addLittleEndian(0_u64)
                }
            }

            try stream.writeAll(bytes.toSlice())
            try writeSnapshotBytes(ref stream, .names.toSlice(), checkpoint)
            try writeSnapshotBytes(ref stream, .folded.toSlice(), checkpoint)

            bytes.clear()
            for ref item, index in .entries
            {
                if index % 512 == 0
                {
                    try writeSnapshotBytes(ref stream, bytes.toSlice(), checkpoint)
                    bytes.clear()
                }

                bytes.addLittleEndian(item.nameOffset)
                bytes.addLittleEndian(item.nameLength)
                bytes.addLittleEndian(item.foldedOffset)
                bytes.addLittleEndian(item.foldedLength)
                bytes.addLittleEndian(item.parent)
                bytes.addLittleEndian(item.size)
                bytes.addLittleEndian(cast(u32, item.attributes))
                let date: [7] u16 = [item.modified.year, item.modified.month, item.modified.day,
                                     item.modified.hour, item.modified.minute, item.modified.second, item.modified.millisecond]
                for value in date
                {
                    bytes.addLittleEndian(value)
                }

                bytes.addLittleEndian(item.identity)
                bytes.addLittleEndian(item.allocated)
                bytes.add(item.allocationKnown ? 1_u8 : 0_u8)
                bytes.addLittleEndian(cast(u32, item.linkKey.count))
                bytes.add(cast([..] const u8, item.linkKey.toString()))

                if not .namesOnly and not item.attributes.has(.Directory)
                {
                    totals.files        += 1
                    totals.logicalBytes += item.size
                    if not item.allocationKnown and not item.attributes.has(.ReparsePoint)
                    {
                        totals.filesWithoutAllocation += 1
                    }
                    else if item.linkKey.isEmpty() or not seenLinks.contains(item.linkKey)
                    {
                        totals.allocatedBytes += item.allocated
                        if item.linkKey.count
                        {
                            seenLinks.add(item.linkKey)
                        }
                    }
                }
            }

            try writeSnapshotBytes(ref stream, bytes.toSlice(), checkpoint)
            if not .namesOnly
            {
                bytes.clear()
                bytes.addLittleEndian(totals.files)
                bytes.addLittleEndian(totals.logicalBytes)
                bytes.addLittleEndian(totals.allocatedBytes)
                bytes.addLittleEndian(totals.filesWithoutAllocation)
                try stream.writeAllAt(totalsOffset, bytes.toSlice())
            }

            try stream.closeChecked()
        }

        try checkSnapshotWork(checkpoint)
        try staged.commit()
    }

    private mtd const snapshotFlags()->SnapshotFlags
    {
        var flags: SnapshotFlags = .namesOnly ? .NamesOnly : .Totals
        if .allocations
        {
            flags |= .Allocations
        }

        if .volumeMetadata
        {
            flags |= .VolumeMetadata
        }

        if .active
        {
            flags |= .Scanning
        }

        return flags
    }

    // Loads a saved snapshot, whose metadata may be stale.
    //
    // A malformed snapshot leaves the current index unchanged.
    mtd load(fileName: string) fail
        where ends me
    {
        try .load(fileName, null)
    }

    // Loads a saved snapshot with a checkpoint between blocks of bytes and groups of entries.
    //
    // A read failure, malformed snapshot, or false checkpoint result leaves this index unchanged.
    mtd load(fileName: string, checkpoint: maybe Checkpoint) fail
        where ends me
    {
        try checkSnapshotWork(checkpoint)
        var stream = try File.openRead(fileName)
        let length = try stream.size()
        var bytes: Array!{u8}
        bytes.reserve(length)
        for var offset = 0_u64; offset < length; offset += SnapshotBlockBytes
        {
            try checkSnapshotWork(checkpoint)
            bytes.resize(Math.min(offset + SnapshotBlockBytes, length))
            if not (try stream.readExact(bytes.toSlice()[offset to]))
            {
                fail Errors.BadParameterError{"The file index snapshot ended early"}
            }
        }

        try .loadSnapshot(bytes.toSlice(), checkpoint)
    }

    // Decodes an immutable snapshot, for example bytes from a mapped cache file.
    // The index owns its decoded data. Invalid or interrupted input leaves it unchanged.
    mtd loadSnapshot(bytes: [..] const u8, checkpoint: maybe Checkpoint = null) fail
        where ends me
    {
        try checkSnapshotWork(checkpoint)
        var reader = SnapshotReader{bytes: bytes}
        let header = try readSnapshotHeader(ref reader)
        let flags  = header.flags
        let count  = header.count
        let active = flags.has(.Scanning)

        var names:  Array!{u8}
        var folded: Array!{u8}
        try copySnapshotBytes(ref names, try reader.readBytes(header.nameBytes), checkpoint)
        try copySnapshotBytes(ref folded, try reader.readBytes(header.foldedBytes), checkpoint)
        if count > (reader.bytes.count - reader.position) / 75
        {
            fail Errors.BadParameterError{}
        }

        var entries: Array!{Entry}
        entries.reserve(count)
        for id in count
        {
            if id % 512 == 0
            {
                try checkSnapshotWork(checkpoint)
            }

            var item: Entry
            item.nameOffset   = try reader.readValue!{u64}()
            item.nameLength   = try reader.readValue!{u32}()
            item.foldedOffset = try reader.readValue!{u64}()
            item.foldedLength = try reader.readValue!{u32}()
            item.parent       = try reader.readValue!{u32}()
            item.size         = try reader.readValue!{u64}()
            item.attributes   = cast(File.FileAttributes, try reader.readValue!{u32}())
            item.modified     = {try reader.readValue!{u16}(), try reader.readValue!{u16}(), try reader.readValue!{u16}(),
                                 try reader.readValue!{u16}(), try reader.readValue!{u16}(), try reader.readValue!{u16}(),
                                 try reader.readValue!{u16}()}
            item.identity  = try reader.readValue!{u64}()
            item.allocated = try reader.readValue!{u64}()
            let known = try reader.readValue!{u8}()
            item.allocationKnown = known != 0
            let keyLength = try reader.readValue!{u32}()
            let key       = try reader.readBytes(keyLength)
            if known > 1 or not Utf8.isValid(key)
            {
                fail Errors.BadParameterError{}
            }

            item.linkKey = String.from(cast(string, key))
            if (id == 0 ? item.parent != NoParent : item.parent >= id) or
               item.nameOffset > names.count or
               item.nameLength > names.count - item.nameOffset or
               item.foldedOffset > folded.count or
               item.foldedLength > folded.count - item.foldedOffset
            {
                fail Errors.BadParameterError{}
            }

            entries.add(#move item)
        }

        if reader.position != reader.bytes.count
        {
            fail Errors.BadParameterError{}
        }

        try checkSnapshotWork(checkpoint)
        deref me = {entries: #move entries, names: #move names, folded: #move folded, active: active, nextDir: header.nextDir,
                    errors: header.info.failedDirectories, allocations: flags.has(.Allocations), namesOnly: flags.has(.NamesOnly),
                    volumeMetadata: header.info.volumeMetadata, journal: header.journal}
    }

    private mtd observeAllocations(firstEntry: u64)
    {
        // The names of the parents are read during the whole loop, so what the turns find is stored after it.
        var found: Array!{FoundAllocation}
        found.resize(.entries.count - firstEntry)
        let self: *const Index = me
        let slots = found.toSlice()
        parallel for |self, firstEntry, slots| offset in slots.count
        {
            if Swag.isCancelled()
            {
                continue
            }

            let id = cast(u32, firstEntry + offset)
            if not (self.entries[id].attributes & UnmeasuredAttributes)
            {
                slots[offset] = self.findAllocation(id)
            }
        }

        for ref one, offset in found where one.isRead
        {
            let item = ref .entries[firstEntry + offset]
            item.allocated       = one.allocated
            item.allocationKnown = one.isKnown
            item.linkKey         = #move one.linkKey
            if not item.identity
            {
                item.identity = one.identity
            }
        }
    }

    // Reads what the filesystem allocated for one entry.
    private mtd const findAllocation(id: u32)->FoundAllocation
    {
        let item    = ref .entries[id]
        let version = catch File.version(.path(id)) orelse {}
        var result  = FoundAllocation{isRead: true}
        if version.size() == item.size
        {
            result.isKnown = version.allocatedSize(ref result.allocated)
            result.linkKey = version.hardLinkKey()
            if not item.identity
            {
                result.identity = fileReference(version)
            }
        }

        return result
    }

    private mtd appendChild(parent: u32, child: *const File.FileInfo)
    {
        let name = Path.fileName(child.fullName) orelse child.fullName.toString()
        .append(name, parent, child)
    }

    private mtd append(name: string, parent: u32, info: *const File.FileInfo)
    {
        let offset = .names.count
        .names.add(cast([..] const u8, name))
        let lower        = foldIndexName(name)
        let foldedOffset = .folded.count
        .folded.add(cast([..] const u8, lower.toString()))
        .entries.add({foldedOffset: foldedOffset,
                      foldedLength: cast(u32, lower.count),
                      nameOffset: offset,
                      nameLength: cast(u32, name.count),
                      parent: parent,
                      size: info.size,
                      attributes: info.attributes,
                      modified: info.lastWriteTime,
                      identity: info.identity})
    }
}
