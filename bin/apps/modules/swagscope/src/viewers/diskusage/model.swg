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
}

struct FolderRequest
{
    entry:        u32
    path:         String
    readCapacity: bool
}

struct Model
{
    entries:     Array!{Entry}
    pending:     Array!{FolderRequest}
    mountPoints: HashSet!{String}
    seenLinks:   HashSet!{String}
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
    {
        deref me = {}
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
    {
        let index     = cast(u32, .entries.count)
        let directory = info.isDirectory()
        let link      = info.attributes.has(.ReparsePoint)
        .entries[parent].children.add(index)

        .entries.resize(.entries.count + 1)
        with let entry = .entries.backPtr()
        {
            .path      = #move info.fullName
            .name      = Path.fileName(.path) orelse .path.toString()
            .parent    = parent
            .directory = directory
            .link      = link
            if directory
            {
                .mountPoint = me.mountPoints.contains(.path)
                return
            }

            .bytes     = info.size
            .files     = 1
            .extension = String.toLower(Path.extension(.name))
            .allocated = indexed.allocated
            .unknownAllocation = .link or indexed.allocationKnown ? 0 : 1
            let key = indexed.linkKey
            if key.count and not .unknownAllocation
            {
                .sharedAllocation = me.seenLinks.contains(key)
                if .sharedAllocation
                {
                    .allocated = 0
                }
                else
                {
                    me.seenLinks.add(key)
                }
            }

            var ancestor = parent
            while ancestor != NoEntry
            {
                let aggregate = ref me.entries[ancestor]
                aggregate.bytes             += .bytes
                aggregate.allocated         += .allocated
                aggregate.files             += 1
                aggregate.unknownAllocation += .unknownAllocation
                ancestor                    = aggregate.parent
            }
        }
    }

    mtd const visitFiles(root: u32, visit: func||(u32))
    {
        if root == 0
        {
            for entry, index in .entries
            {
                if Swag.isCancelled()
                {
                    return
                }

                if not entry.directory
                {
                    visit(cast(u32, index))
                }
            }

            return
        }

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
