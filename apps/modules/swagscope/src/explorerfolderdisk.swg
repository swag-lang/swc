#global internal

using Core, Gui

// What reports the folders created, deleted and renamed in one place.
private struct FolderWatch
{
    path:    String
    watcher: Directory.Watcher
    retryAt: u64      // When a place without a watcher asks for one again.
    failed:  bool     // Whether the last listing below it failed.
}

// What a look into a closed folder learned: whether opening it would show anything.
enum FolderGlance
{
    None     // Nobody looked yet.
    Empty
    Filled
    Unreadable
}

struct FolderProbe
{
    path:    String
    row:     u32     // Row that asked for it.
    answer:  FolderGlance
    elapsed: u64     // Milliseconds the look took.
}

// What a drive says of itself. Everything stays empty until it answers.
struct ExplorerFolderVolume
{
    known: bool     // Whether the drive was asked.
    label: String
    space: Directory.VolumeSpace
}

// Reads the folders of one drive and follows their changes on a thread of its own, so a drive
// that no longer answers holds back only its own branches.
//
// The GUI thread fills the request while the operation is idle, and takes the answer once it ends.
struct ExplorerFolderDisk
{
    using operation: Viewer.BackgroundOperation
    executor:        Swag.Executor
    root:            String
    retired:         bool     // The drive left the tree; only its watches remain to close.
    wholeDrive:      bool     // Whether one watch covers the drive instead of one by branch.
    retryInterval = RetryInterval

    // The request.
    open:       Array!{String}          // Paths of the open branches, the ones to watch first.
    watchCount: u64                     // How many of them get a watch.
    read:       String                  // Folder to list, or empty.
    readRow:    u32                     // Row that asked for it.
    restoring:  bool                    // Whether `read` was open in an earlier session, and opens only if it can be read.
    probes:     Array!{FolderProbe}     // Closed folders to look into when there is nothing to list.
    showHidden: bool                    // Whether a hidden subfolder counts.
    wantFiles:  bool                    // Whether the listing and the glances keep files.
    shown:      Array!{String}          // Closed folders on screen, whose changes are worth a report.
    describing: bool                    // Whether to read the name and the free space of the drive.
    answered:   bool                    // Whether the drive was read, so a share can be asked for them.
    driveList:  String                  // File standing in for the drives, which also names them, for tests.

    // The answer.
    folders:  Array!{File.FileInfo}     // Subfolders of `read`, in natural order.
    readable: bool     // Whether `read` could be listed.
    policy:   File.MountPrivacy         // What may be remembered of `read`, once it was listed.
    changed:  Array!{String}            // Folders of `open` and `shown` whose subfolders may have changed.
    renamed:  Array!{Directory.Change}
    found:    ExplorerFolderVolume     // What `describing` asked for.

    // What the GUI thread knows of the drive.
    volume:      ExplorerFolderVolume
    described:   bool     // Whether it was asked; clearing it asks again.
    describedAt: u64

    private watches: ArrayPtr!{FolderWatch}
}

impl ExplorerFolderDisk
{
    // A branch nothing watches is listed again at this pace, which is also how often a refused
    // watch is asked for again.
    const RetryInterval = 10_000_u64

    // How long looking into closed folders may hold back a listing, in milliseconds. One folder is
    // always read to its end.
    const ProbeBudget = 40_u64

    mtd start(owner: *Wnd)
        where .owner keeps owner
        where .task keeps owner
    {
        if not .executor.isStarted()
        {
            .executor.start("Scope Folders", .Background)
        }

        let disk = me
        .submit(func|disk|() { disk.run() }, owner, executor: ref .executor)
    }

    // Valid while the operation is idle.
    mtd const isWatching()->bool => not .watches.isEmpty()

    mtd opDrop()
    {
        .wait()
        .executor.close()
    }
}

private impl ExplorerFolderDisk
{
    mtd run()
    {
        .folders.clear()
        .changed.clear()
        .renamed.clear()

        // Watching starts before listing, so a change during the listing is reported next time.
        .updateWatches()
        if .read.isEmpty()
        {
            if .describing
            {
                .describe()
            }

            .probe()
            return
        }

        let watch   = .watchOf(.wholeDrive ? .root.toString() : .read.toString())
        let watched = Path.equals(watch.path, .read)
        .readable = true
        .folders  = catch Directory.enumerate(.read, {wantFiles: .wantFiles})
        {
            .readable    = false
            watch.failed = watch.failed or watched
            return
        }

        // A folder that can be read again can be watched again, without waiting for the next try.
        if watched and watch.failed
        {
            watch.failed  = false
            watch.retryAt = 0
        }

        // Folders lead, as in a listing.
        .folders.sort(func(a, b)->s32
        {
            let aFile = not a.attributes.has(.Directory)
            let bFile = not b.attributes.has(.Directory)
            return aFile != bFile ? (aFile ? 1 : -1) : Text.compareNames(a.fullName, b.fullName)
        })
        .policy = File.MountPrivacy.query(.read)
    }

    // A share that nobody opened is left alone: when it is away, asking would wait for it.
    mtd describe()
    {
        .found = {}
        if not .answered and Directory.isRemote(.root)
        {
            return
        }

        .found.known = true
        .found.label = catch .readLabel()
        {
            return
        }
        .found.space = catch Directory.volumeSpace(.root) orelse {}
    }

    mtd readLabel()->String fail
    {
        if .driveList.isEmpty()
        {
            return try Directory.volumeLabel(.root)
        }

        let text = try File.readAllText(.driveList)
        for line in Tokenize.splitLines(text)
        {
            let fields = Tokenize.split(line, '\t'_u8)
            if fields.count == 2 and Path.equals(fields[0], .root)
            {
                return String.from(fields[1])
            }
        }

        return {}
    }

    mtd probe()
    {
        let start = Time.monotonicMilliseconds()
        for ref probe in .probes
        {
            let before = Time.monotonicMilliseconds()
            if Swag.isCancelled() or before - start >= ProbeBudget
            {
                return
            }

            probe.answer  = glance(probe.path, .showHidden, .wantFiles)
            probe.elapsed = Time.monotonicMilliseconds() - before
        }
    }

    // `Directory` has no enumeration that stops at the first match, so the whole folder is read.
    internal func glance(path: string, showHidden: bool, wantFiles = false)->FolderGlance
    {
        let folders = catch Directory.enumerate(path, {wantFiles: wantFiles}) { return .Unreadable }
        for ref folder in folders
        {
            let name = Path.fileName(folder.fullName) orelse ""
            if showHidden or not explorerHiddenName(name, cast(u64, folder.attributes))
            {
                return .Filled
            }
        }

        return .Empty
    }

    mtd updateWatches()
    {
        var places: Array!{String}
        if not .wholeDrive
        {
            places = .open
        }
        else if not .open.isEmpty()
        {
            places.add(.root)
        }

        for index in reversed(.watches.count) where not holdsPath(places.toSlice(), .watches[index]!.path)
        {
            .watches.deleteAt(index)
        }

        let now = Time.monotonicMilliseconds()
        for path, index in places
        {
            let watch     = .watchOf(deref path)
            let mayListen = .wholeDrive or index < .watchCount
            if not mayListen
            {
                watch.watcher.close()
            }

            if watch.watcher.isOpen() and .poll(watch)
            {
                continue
            }

            if now >= watch.retryAt
            {
                watch.retryAt = now + .retryInterval
                if mayListen
                {
                    let filter = .wantFiles ? Directory.WatchFilter.DirectoryName | .FileName : Directory.WatchFilter.DirectoryName
                    watch.watcher = catch Directory.watch(watch.path, {filter: filter, recurse: .wholeDrive}) orelse {}
                }

                // Nothing reported what happened here until now.
                .reportBranches(watch)
            }
        }
    }

    mtd watchOf(path: string)->*FolderWatch
    {
        for watch in .watches where Path.equals(watch!.path, path)
        {
            return watch
        }

        let watch = .watches.addNew()
        watch.path = path
        return watch
    }

    // Collects the changes already reported. Returns false once the watch lost track of them,
    // which closes it and lets another one open at once.
    mtd poll(watch: *FolderWatch)->bool
    {
        let batch = catch watch.watcher.next(0) orelse {status: .Cancelled}
        if batch.status == .Overflow or batch.status == .Cancelled
        {
            watch.watcher.close()
            watch.retryAt = 0
            return false
        }

        for ref change in batch.changes
        {
            let parent = Path.directoryName(change.path) orelse ""
            .reportBranch(parent)
            if change.kind == .Renamed
            {
                let source = Path.directoryName(change.oldPath) orelse ""
                if not Path.equals(source, parent)
                {
                    .reportBranch(source)
                }
                else if holdsPath(.open.toSlice(), parent)
                {
                    .renamed.add(deref change)
                }
            }
        }

        return true
    }

    mtd reportBranches(watch: *FolderWatch)
    {
        if not .wholeDrive
        {
            .reportBranch(watch.path)
            return
        }

        for path in .open
        {
            .reportBranch(deref path)
        }

        for path in .shown
        {
            .reportBranch(deref path)
        }
    }

    mtd reportBranch(path: string)
    {
        // The listing under way comes after every change reported here.
        if not Path.equals(path, .read) and
           (holdsPath(.open.toSlice(), path) or holdsPath(.shown.toSlice(), path)) and
           not holdsPath(.changed.toSlice(), path)
        {
            .changed.add(path)
        }
    }

    func holdsPath(paths: [..] const String, path: string)->bool
    {
        for one in paths where Path.equals(one.toString(), path)
        {
            return true
        }

        return false
    }
}
