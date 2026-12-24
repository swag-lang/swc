#global internal
#global namespace Viewers.DiskUsage

using Core

const NoEntry = Swag.U32.Max

struct Entry
{
    path:              String
    name:              String
    parent:            u32
    children:          Array!{u32}
    bytes:             u64
    allocated:         u64
    files:             u64
    unknownAllocation: u64
    failure:           String
    directory:         bool
    mountPoint:        bool
    link:              bool
    sharedAllocation:  bool
    extension:         String
    linkKey:           String
    reference:         u64
    journal:           u32 = NoEntry
    removed:           bool
}

struct FolderRequest
{
    entry:        u32
    path:         String
    readCapacity: bool
    live:         bool
}

struct Model
{
    entries:     Array!{Entry}
    pending:     Array!{FolderRequest}
    mountPoints: HashSet!{String}
    linkGroups:  HashTable!{String, Array!{u32}}
    fileTypes:   HashTable!{String, FileType}
    tracksTypes: bool
    space:       Directory.VolumeSpace
    failures:    u64
}

private func containsLocation(parent, child: string, mounts: *const HashSet!{String})->bool
{
    var current = child
    while current.count
    {
        if Path.equals(parent, current)
        {
            return true
        }

        if mounts.contains(String.from(current))
        {
            break
        }

        let next = Path.directoryName(current) orelse ""
        if next == current
        {
            break
        }

        current = next
    }

    return false
}

impl Model
{
    mtd reset(paths: [..] const String)
        where ends .pending
    {
        deref me     = {}
        .tracksTypes = true
        #static if #os == Swag.TargetOs.Linux
        {
            let drives = catch Directory.drives() orelse {}
            for ref path in drives where path.count > 1
            {
                .mountPoints.add(String.from(path.toString()[until path.count - 1]))
            }
        }

        .entries.add({parent: NoEntry, directory: true})
        for path, index in paths
        {
            var covered: bool
            for other, otherIndex in paths where index != otherIndex
            {
                if containsLocation(other.toString(), path.toString(), ref .mountPoints) and (not Path.equals(other.toString(), path.toString()) or otherIndex < index)
                {
                    covered = true
                    break
                }
            }

            if not covered
            {
                let root = cast(u32, .entries.count)
                .entries[0].children.add(root)
                .entries.add({path: deref path, name: Path.fileName(path.toString()) orelse path.toString(), directory: true})
                .pending.add({root, deref path, false})
            }
        }

        if .pending.count == 1
        {
            .pending[0].readCapacity = true
        }
    }

    mtd publishFolder(parent: u32, readCapacity: bool, space: Directory.VolumeSpace, error: string)
    {
        if error.count
        {
            .entries[parent].failure = error
            .failures += 1
        }
        else if readCapacity
        {
            .space = space
        }
    }

    mtd publishEntry(parent: u32, info: *File.FileInfo, indexed: *const FileIndex.Entry)
        where ends .entries
    {
        let index     = cast(u32, .entries.count)
        let directory = info.isDirectory()
        let link      = info.attributes.has(.ReparsePoint)
        .entries[parent].children.add(index)

        var name = String.from(Path.fileName(info.fullName) orelse info.fullName.toString())
        .entries.add({path: #move info.fullName, name: #move name, parent: parent, directory: directory, link: link,
                      reference: indexed.identity, journal: .entries[parent].journal})
        if directory
        {
            .entries[index].mountPoint = .mountPoints.contains(.entries[index].path)
            return
        }

        .entries[index].extension = String.toLower(Path.extension(.entries[index].name))
        .attachFile(index, info.size, indexed)
    }

    mtd attachFile(id: u32, bytes: u64, indexed: *const FileIndex.Entry)
    {
        let entry = ref .entries[id]
        entry.bytes             = bytes
        entry.files             = 1
        entry.allocated         = indexed.allocated
        entry.unknownAllocation = entry.link or indexed.allocationKnown ? 0 : 1
        entry.linkKey           = indexed.linkKey
        entry.sharedAllocation  = false
        if entry.linkKey.count and not entry.unknownAllocation
        {
            let group = .linkGroups.add(entry.linkKey, Array!{u32}{}, updateValue: false)
            entry.sharedAllocation = not group.value.isEmpty()
            if entry.sharedAllocation
            {
                entry.allocated = 0
            }

            group.value.add(id)
        }

        .adjustAncestors(entry, add: true)
    }

    mtd detachFile(id: u32)->u32
    {
        let entry = ref .entries[id]
        .adjustAncestors(entry, add: false)
        if let group = .linkGroups.tryFind(entry.linkKey)
        {
            .removeChild(ref group.value, id)
            if group.value.isEmpty()
            {
                .linkGroups.remove(entry.linkKey)
            }
            else if not entry.sharedAllocation
            {
                let owner = ref .entries[group.value[0]]
                .adjustAncestors(owner, add: false)
                owner.allocated        = entry.allocated
                owner.sharedAllocation = false
                .adjustAncestors(owner, add: true)
                return group.value[0]
            }
        }

        return NoEntry
    }

    mtd adjustAncestors(entry: *const Entry, add: bool)
    {
        if .tracksTypes and not entry.directory
        {
            if add
            {
                let totals = .fileTypes.add(entry.extension, FileType{name: entry.extension}, updateValue: false)
                totals.value.bytes             += entry.bytes
                totals.value.allocated         += entry.allocated
                totals.value.unknownAllocation += entry.unknownAllocation
                totals.value.files             += entry.files
            }
            else
            {
                let totals = unwrap .fileTypes.tryFind(entry.extension)
                totals.value.bytes             -= entry.bytes
                totals.value.allocated         -= entry.allocated
                totals.value.unknownAllocation -= entry.unknownAllocation
                totals.value.files             -= entry.files
                if not totals.value.files
                {
                    .fileTypes.remove(entry.extension)
                }
            }
        }

        var ancestor = entry.parent
        while ancestor != NoEntry
        {
            let aggregate = ref .entries[ancestor]
            if add
            {
                aggregate.bytes             += entry.bytes
                aggregate.allocated         += entry.allocated
                aggregate.files             += entry.files
                aggregate.unknownAllocation += entry.unknownAllocation
            }
            else
            {
                aggregate.bytes             -= entry.bytes
                aggregate.allocated         -= entry.allocated
                aggregate.files             -= entry.files
                aggregate.unknownAllocation -= entry.unknownAllocation
            }

            ancestor = aggregate.parent
        }
    }

    mtd const removeChild(children: *Array!{u32}, id: u32)
    {
        for child, index in children where child == id
        {
            children.removeAtOrdered(index)
            break
        }
    }

    mtd const containsEntry(root, id: u32)->bool
    {
        if root == 0
        {
            return true
        }

        var current = id
        while current != NoEntry
        {
            if current == root
            {
                return true
            }

            current = .entries[current].parent
        }

        return false
    }

    mtd const visitFiles(root: u32, visit: func||(u32))
    {
        var folders: Array!{u32}
        folders.add(root)
        while not folders.isEmpty() and not Swag.isCancelled()
        {
            let index = folders.popBack()
            let entry = ref .entries[index]
            for child in entry.children
            {
                if Swag.isCancelled()
                {
                    return
                }

                if .entries[child].directory
                {
                    folders.add(child)
                }
                else
                {
                    visit(child)
                }
            }
        }
    }
}
