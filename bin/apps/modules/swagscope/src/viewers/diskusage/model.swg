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
    version:           File.Version
}

struct FolderRequest
{
    entry:        u32
    path:         String
    readCapacity: bool
}

struct ScannedEntry
{
    info:    File.FileInfo
    version: File.Version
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

struct FolderListing
{
    request: FolderRequest
    entries: Array!{File.FileInfo}
    error:   String
    space:   Directory.VolumeSpace
}

func readFolder(request: *const FolderRequest)->FolderListing
{
    var result: #returntype
    result.request = deref request
    let info = catch File.info(request.path) as error
    {
        result.error = Errors.message(error)
        return result
    }

    if not info.isDirectory() or info.attributes.has(.ReparsePoint)
    {
        result.error = "The location is not a directory that can be scanned."
        return result
    }

    if request.readCapacity
    {
        result.space = catch Directory.volumeSpace(request.path) orelse {}
    }

    result.entries = catch Directory.enumerate(request.path, {}) as error
    {
        result.error = Errors.message(error)
        return result
    }

    return result
}

func observeEntry(item: *File.FileInfo)->ScannedEntry
{
    var version: File.Version
    if not item.isDirectory() and
       not (item.attributes & (.ReparsePoint | .Offline | .RecallOnOpen | .RecallOnDataAccess | .Device))
    {
        version = catch File.version(item.fullName) orelse {}
    }

    return {info: #move deref item, version: version}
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

    mtd publishEntry(parent: u32, child: *ScannedEntry)
    {
        let index     = cast(u32, .entries.count)
        let directory = child.info.isDirectory()
        let link      = child.info.attributes.has(.ReparsePoint)
        .entries[parent].children.add(index)

        .entries.resize(.entries.count + 1)
        with let entry = .entries.backPtr()
        {
            .path      = #move child.info.fullName
            .name      = Path.fileName(.path) orelse .path.toString()
            .parent    = parent
            .directory = directory
            .link      = link
            if directory
            {
                .mountPoint = me.mountPoints.contains(.path)
                if not link and not .mountPoint
                {
                    me.pending.add({index, .path, false})
                }

                return
            }

            .bytes     = child.info.size
            .files     = 1
            .version   = child.version
            .extension = String.toLower(Path.extension(.name))
            let versionMatches = child.version.size() == .bytes
            .unknownAllocation = .link or (versionMatches and child.version.allocatedSize(ref .allocated)) ? 0 : 1
            let key = child.version.hardLinkKey()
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
