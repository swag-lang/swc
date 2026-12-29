#global internal
#global namespace Viewers.DiskUsage

using Core

enum LiveState
{
    Unavailable
    Following
    Stale
}

struct LiveVolume
{
    mount:           FileIndex.VolumeLocation
    cursor:          FileIndex.JournalStamp
    directories:     HashTable!{u64, u32}
    links:           HashTable!{u64, String}
    changes:         Array!{FileIndex.JournalChange}
    seen:            HashSet!{String}
    seenReferences:  HashSet!{u64}
    resolved:        HashTable!{u64, String}
    unknownParents:  HashSet!{u32}
    state:           LiveState
    more:            bool
    incomplete:      bool
    lazyDirectories: bool
}

struct LiveScan
{
    volumes:     Array!{LiveVolume}
    next:        u64
    changed:     HashSet!{u32}
    dirty:       bool
    unmonitored: bool
}

impl LiveScan
{
    mtd watch(model: *Model, root: u32)
        where ends .volumes
    {
        let entry = ref model.entries[root]
        let mount = FileIndex.volumeLocation(entry.path)
        if mount.identity.isEmpty()
        {
            .unmonitored = true
            return
        }

        var index = cast(u32, .volumes.count)
        for ref volume, id in .volumes where volume.mount.identity == mount.identity
        {
            index = cast(u32, id)
            break
        }

        if index == .volumes.count
        {
            let cursor = FileIndex.openJournal(mount.root)
            .volumes.add({mount: mount, cursor: cursor, state: cursor.isValid() ? LiveState.Following : LiveState.Unavailable})
        }

        if .volumes[index].state == .Following
        {
            entry.journal = index
            .track(model, root)
        }
    }

    mtd resume(model: *const Model, root: u32, stamp: FileIndex.JournalStamp)
    {
        let id = model.entries[root].journal
        if id != NoEntry
        {
            if stamp.isValid()
            {
                .volumes[id].cursor = .volumes[id].cursor.startingAt(stamp)
            }
            else
            {
                .volumes[id].incomplete = true
            }
        }
    }

    mtd track(model: *Model, id: u32, resolveDirectory = true)
    {
        let entry = ref model.entries[id]
        if entry.journal == NoEntry or entry.link or entry.mountPoint
        {
            return
        }

        let volume = ref .volumes[entry.journal]
        if entry.parent != 0 and
           not volume.lazyDirectories and
           not model.entries[entry.parent].reference
        {
            volume.incomplete = true
        }

        if not entry.directory
        {
            if entry.reference and entry.linkKey.count
            {
                discard volume.links.add(entry.reference, entry.linkKey)
            }

            return
        }

        if not entry.reference
        {
            if resolveDirectory
            {
                entry.reference = FileIndex.directoryReference(entry.path)
            }
            else
            {
                volume.lazyDirectories = true
            }
        }

        if entry.reference
        {
            discard volume.directories.add(entry.reference, id)
        }
        else if entry.parent == 0
        {
            volume.incomplete = true
        }
    }

    mtd const state()->LiveState
    {
        var following: bool
        var unavailable = .unmonitored
        for ref volume in .volumes
        {
            if volume.state == .Stale or volume.incomplete
            {
                return .Stale
            }

            following   = following or volume.state == .Following
            unavailable = unavailable or volume.state == .Unavailable
        }

        return following ? (unavailable ? .Stale : .Following) : .Unavailable
    }

    mtd const watching()->bool
    {
        for ref volume in .volumes where volume.state == .Following
        {
            return true
        }

        return false
    }

    mtd poll(model: *Model)->bool
    {
        if .volumes.isEmpty()
        {
            return false
        }

        for _ in .volumes.count
        {
            let index = .next
            .next = (.next + 1) % .volumes.count
            let volume = ref .volumes[index]
            if volume.state != .Following
            {
                continue
            }

            if volume.changes.isEmpty()
            {
                volume.seen.clear()
                volume.seenReferences.clear()
                volume.resolved.clear()
                volume.unknownParents.clear()
                let result = FileIndex.readJournalChanges(volume.mount.root, ref volume.cursor, ref volume.changes)
                if result == .Gap or result == .Unavailable
                {
                    volume.state = .Stale
                    volume.more  = false
                    continue
                }

                volume.more = result == .More
            }

            .apply(model, cast(u32, index), limit: 128)
        }

        for ref volume in .volumes
        {
            if volume.state == .Following and (volume.more or not volume.changes.isEmpty())
            {
                return true
            }
        }

        return false
    }

    mtd apply(model: *Model, index: u32, limit: u64)
    {
        let deadline = Time.monotonicMicroseconds() + 16_000

        // Inspect the newest name first so an in-scope rename can keep its existing subtree.
        for _ in Math.min(.volumes[index].changes.count, limit)
        {
            if Time.monotonicMicroseconds() >= deadline or Swag.isCancelled()
            {
                break
            }

            let change = .volumes[index].changes.popBack()
            let parent = .findJournalDirectory(model, index, change.parentIdentity)
            var path: String
            if parent != NoEntry
            {
                if change.name.isEmpty()
                {
                    path = .applyReference(model, index, parent, ref change)
                }
                else
                {
                    path = Path.combine(model.entries[parent].path, change.name)
                    .reconcileOnce(model, index, parent, path, change.identity)
                }
            }
            else if let directory = .volumes[index].directories.tryFind(change.identity)
            {
                let entry = ref model.entries[directory.value]
                if entry.parent == 0 and change.namespaceChanged and not Directory.exists(entry.path)
                {
                    .volumes[index].incomplete = true
                }
            }

            if change.linksChanged
            {
                if not .volumes[index].seenReferences.contains(change.identity)
                {
                    .volumes[index].seenReferences.add(change.identity)
                    .reconcileLinks(model, index, change.identity, path)
                }
            }
            else if parent == NoEntry
            {
                // A write may be made through a link outside the analyzed folders.
                if let linked = .volumes[index].links.tryFind(change.identity)
                {
                    if let group = model.linkGroups.tryFind(linked.value) where not group.value.isEmpty()
                    {
                        let entry       = ref model.entries[group.value[0]]
                        let currentPath = entry.path
                        .reconcileOnce(model, index, entry.parent, currentPath, change.identity)
                    }
                    else
                    {
                        .volumes[index].links.remove(change.identity)
                    }
                }
            }
        }
    }

    // Older folder snapshots lack directory IDs. Bind a parent only when the journal needs it.
    private mtd findJournalDirectory(model: *Model, index: u32, reference: u64, knownPath: string = "")->u32
    {
        let volume = ref .volumes[index]
        if let found = volume.directories.tryFind(reference)
        {
            return found.value
        }

        if not volume.lazyDirectories or not reference
        {
            return NoEntry
        }

        let resolved = knownPath.count ? String{} : .resolveJournalPath(index, reference)
        var ancestors: Array!{string}
        var current  = knownPath.count ? knownPath : resolved.toString()
        while current.count
        {
            let root = findChild(model, 0, current)
            if root != NoEntry and model.entries[root].journal == index
            {
                var id = root
                while not ancestors.isEmpty()
                {
                    id = findChild(model, id, ancestors.popBack())
                    if id == NoEntry
                    {
                        return NoEntry
                    }

                    let entry = ref model.entries[id]
                    if not entry.directory or entry.link or entry.mountPoint or entry.removed
                    {
                        return NoEntry
                    }
                }

                let entry = ref model.entries[id]
                if entry.reference and entry.reference != reference
                {
                    return NoEntry
                }

                entry.reference = reference
                discard volume.directories.add(reference, id)
                return id
            }

            ancestors.add(current)
            let next = Path.directoryName(current) orelse ""
            if next == current
            {
                break
            }

            current = next
        }

        return NoEntry
    }

    private mtd resolveJournalPath(volume: u32, reference: u64)->String
    {
        let state = ref .volumes[volume]
        if let found = state.resolved.tryFind(reference)
        {
            return found.value
        }

        let path = FileIndex.journalPath(state.mount.root, reference)
        discard state.resolved.add(reference, path)
        return path
    }

    // The standard-user journal supplies references. Resolve new names first, then
    // verify the old names still present in the model against the filesystem.
    private mtd applyReference(model: *Model, volume, parent: u32, change: *const FileIndex.JournalChange)->String
    {
        var known:   Array!{u32}
        var unknown: Array!{u32}
        for id in model.entries[parent].children
        {
            let reference = model.entries[id].reference
            if reference == change.identity
            {
                known.add(id)
            }
            else if not reference and change.previousName
            {
                unknown.add(id)
            }
        }

        var current: String
        if change.namespaceChanged or known.isEmpty()
        {
            current = .resolveJournalPath(volume, change.identity)
            if current.count
            {
                let directory = Path.directoryName(current) orelse ""
                let name      = Path.fileName(current) orelse ""
                let owner     = Path.equals(directory, model.entries[parent].path) ? parent :
                                .findJournalDirectory(model, volume, FileIndex.directoryReference(directory), directory)
                if owner != NoEntry and name.count
                {
                    let local = Path.combine(model.entries[owner].path, name)
                    .reconcileOnce(model, volume, owner, local, change.identity)
                }
            }
        }

        for id in known
        {
            let entry = ref model.entries[id]
            if not entry.removed
            {
                let path = entry.path
                .reconcileOnce(model, volume, entry.parent, path, change.identity)
                if current.isEmpty() and not model.entries[id].removed
                {
                    current = path
                }
            }
        }

        // Early snapshots may contain names without a file reference. Only revisit
        // those entries under the parent of an unmatched removal or old-name record.
        if not unknown.isEmpty() and not .volumes[volume].unknownParents.contains(parent)
        {
            .volumes[volume].unknownParents.add(parent)
            for id in unknown
            {
                let entry = ref model.entries[id]
                if not entry.removed and (not entry.directory or not Directory.exists(entry.path))
                {
                    let path = entry.path
                    .reconcileOnce(model, volume, entry.parent, path, 0)
                }
            }
        }

        return current
    }

    private mtd reconcileOnce(model: *Model, volume, parent: u32, path: string, reference: u64)
    {
        if not .volumes[volume].seen.contains(String.from(path))
        {
            .volumes[volume].seen.add(String.from(path))
            .reconcile(model, parent, path, reference)
        }
    }

    private mtd reconcileLinks(model: *Model, volume: u32, reference: u64, hint: string)
    {
        var forms: Array!{u32}
        var source = String.from(hint)
        if let key = .volumes[volume].links.tryFind(reference)
        {
            if let group = model.linkGroups.tryFind(key.value)
            {
                forms = group.value
            }
        }

        if forms.isEmpty()
        {
            for ref entry, id in model.entries where not entry.removed and
                                                     not entry.directory and
                                                     entry.journal == volume and
                                                     entry.reference == reference
            {
                forms.add(cast(u32, id))
            }
        }

        for id in forms
        {
            let entry       = ref model.entries[id]
            let currentPath = entry.path
            if source.isEmpty() or not File.exists(source)
            {
                source = currentPath
            }

            .reconcileOnce(model, volume, entry.parent, currentPath, reference)
        }

        if source.isEmpty() or not File.exists(source)
        {
            return
        }

        let version = catch File.version(source)
        {
            return
        }

        if not version.hardLinkKey().count
        {
            return
        }

        var aliases: Array!{String}
        if not FileIndex.hardLinkPaths(source, ref aliases)
        {
            .volumes[volume].incomplete = true
            return
        }

        for ref path in aliases
        {
            let owner  = Path.directoryName(path.toString()) orelse ""
            let name   = Path.fileName(path.toString()) orelse ""
            let parent = .findJournalDirectory(model, volume, FileIndex.directoryReference(owner), owner)
            if parent != NoEntry
            {
                let local = Path.combine(model.entries[parent].path, name)
                .reconcileOnce(model, volume, parent, local, reference)
            }
        }
    }

    private mtd reconcile(model: *Model, parent: u32, path: string, reference: u64)
    {
        let volume = ref .volumes[model.entries[parent].journal]
        let id     = findChild(model, parent, path)
        var error: Swag.Error
        let info   = catch File.info(path) into error orelse File.FileInfo{}
        if not error.isEmpty()
        {
            if error.value() is Errors.FileNotFoundError
            {
                if id != NoEntry
                {
                    .removeTree(model, id)
                }
            }
            else
            {
                volume.incomplete = true
            }

            return
        }

        var metadata = FileIndex.Entry{identity: reference}
        var measured = info
        let link     = info.attributes.has(.ReparsePoint)
        if info.isDirectory() and not link
        {
            metadata.identity = FileIndex.directoryReference(path)
            if not metadata.identity
            {
                volume.incomplete = true
                return
            }

            if let tracked = volume.directories.tryFind(metadata.identity)
            {
                let existing = tracked.value
                if existing == id and model.entries[existing].path == path
                {
                    return
                }

                if model.entries[existing].parent != 0
                {
                    if model.containsEntry(existing, parent)
                    {
                        volume.incomplete = true
                        return
                    }

                    if id != NoEntry and id != existing
                    {
                        .removeTree(model, id)
                    }

                    .moveDirectory(model, existing, parent, path)
                    return
                }
            }
        }
        else if not link and not (info.attributes & (.Offline | .RecallOnOpen | .RecallOnDataAccess | .Device))
        {
            let version = catch File.version(path) as versionError
            {
                if versionError is Errors.FileNotFoundError
                {
                    if id != NoEntry
                    {
                        .removeTree(model, id)
                    }

                    return
                }

                volume.incomplete = true
                return
            }

            measured.size     = version.size()
            metadata.identity = FileIndex.fileReference(version)
            if not metadata.identity
            {
                metadata.identity = reference
            }

            metadata.allocationKnown = version.allocatedSize(ref metadata.allocated)
            metadata.linkKey         = version.hardLinkKey()
        }

        if id != NoEntry and not model.entries[id].directory and not info.isDirectory()
        {
            .setFile(model, id, path, measured.size, link, ref metadata)
            return
        }

        if id != NoEntry
        {
            .removeTree(model, id)
        }

        let added = cast(u32, model.entries.count)
        model.publishEntry(parent, ref measured, ref metadata)
        .track(model, added)
        if info.isDirectory() and not link and not model.entries[added].mountPoint
        {
            model.pending.add({entry: added, path: String.from(path), live: true})
        }

        .dirty = true
    }

    private mtd setFile(model: *Model, id: u32, path: string, bytes: u64, link: bool, metadata: *const FileIndex.Entry)
    {
        let entry = ref model.entries[id]
        if metadata.linkKey.count and metadata.linkKey == entry.linkKey and metadata.allocationKnown
        {
            if let group = model.linkGroups.tryFind(entry.linkKey)
            {
                for linked in group.value
                {
                    let item = ref model.entries[linked]
                    model.adjustAncestors(item, add: false)
                    if linked == id
                    {
                        item.path      = path
                        item.name      = Path.fileName(path) orelse path
                        item.extension = String.toLower(Path.extension(item.name))
                    }

                    item.bytes     = bytes
                    item.allocated = item.sharedAllocation ? 0 : metadata.allocated
                    model.adjustAncestors(item, add: true)
                    .changed.add(linked)
                }

                .dirty = true
                return
            }
        }

        let promoted = model.detachFile(id)
        if promoted != NoEntry
        {
            .changed.add(promoted)
        }

        entry.path      = path
        entry.name      = Path.fileName(path) orelse path
        entry.extension = String.toLower(Path.extension(entry.name))
        entry.link      = link
        entry.reference = metadata.identity
        model.attachFile(id, bytes, metadata)
        .track(model, id)
        .changed.add(id)
        .dirty = true
    }

    private mtd removeTree(model: *Model, root: u32)
    {
        var subtree: Array!{u32}
        subtree.add(root)
        var cursor: u64
        while cursor < subtree.count
        {
            subtree.add(model.entries[subtree[cursor]].children.toSlice())
            cursor += 1
        }

        let parent = model.entries[root].parent
        model.removeChild(ref model.entries[parent].children, root)
        for id in reversed(subtree.toSlice())
        {
            let entry = ref model.entries[id]
            if entry.directory
            {
                if let tracked = .volumes[entry.journal].directories.tryFind(entry.reference)
                {
                    if tracked.value == id
                    {
                        .volumes[entry.journal].directories.remove(entry.reference)
                    }
                }

                if entry.failure.count
                {
                    model.failures -= 1
                }
            }
            else
            {
                let promoted = model.detachFile(id)
                if promoted != NoEntry
                {
                    .changed.add(promoted)
                }

                .changed.add(id)
            }

            deref entry = {parent: parent, removed: true}
        }

        .dirty = true
    }

    private mtd moveDirectory(model: *Model, id, parent: u32, path: string)
    {
        let entry = ref model.entries[id]
        model.adjustAncestors(entry, add: false)
        model.removeChild(ref model.entries[entry.parent].children, id)
        model.entries[parent].children.add(id)
        entry.parent = parent
        entry.path   = path
        entry.name   = Path.fileName(path) orelse path
        model.adjustAncestors(entry, add: true)
        var folders: Array!{u32}
        folders.add(id)
        while not folders.isEmpty()
        {
            let folder = ref model.entries[folders.popBack()]
            for child in folder.children
            {
                let item = ref model.entries[child]
                item.path = Path.combine(folder.path, item.name)
                if item.directory
                {
                    folders.add(child)
                }
            }
        }

        .dirty = true
    }
}

private func findChild(model: *const Model, parent: u32, path: string)->u32
{
    var match = NoEntry
    for id in model.entries[parent].children
    {
        if model.entries[id].path == path
        {
            return id
        }

        if Path.equals(model.entries[id].path, path)
        {
            match = id
        }
    }

    return match
}
