#global internal

using Core, Gui, Pixel

// What a row stands for. A row without a path is a heading, or a sentence about its branch.
struct ExplorerFolderTreeEntry
{
    path:             String
    specialDirectory: Env.SpecialDirectory
    shortcut:         bool     // Opens its folder, which has its own row under a drive.
    retry:            bool     // Says that its branch can't be read, and reads it again when chosen.
    hidden:           bool
    loaded:           bool     // Whether the branch was listed at least once.
    stale:            bool     // Whether the branch must be listed, for the first time or again.
    doubtful:         bool     // Whether the last listing failed.
    opened:           u64      // Rank of the last opening among all of them.
    readAt:           u64      // Time of the last listing; zero lists again without a pause.
}

// How long the tree waits, in milliseconds, before it asks a drive the same question again.
struct ExplorerFolderTreePace
{
    listing: u64 = 1_000     // One branch that keeps changing.
    drives:  u64 = 2_000     // The list of the drives.
    retry:   u64 = ExplorerFolderDisk.RetryInterval     // A branch that nothing watches.
}

private struct FolderTreeSection
{
    heading: maybe *ListLine
    places:  Array!{maybe *ListLine}
}

private const FolderTreePlaceGroups = [ViewerHomePlaceGroup.Pinned, .Folders, .Drives, .Recent]

// The tree presentation of an Explorer uses the shared list for its row hierarchy
// and loads the children of expanded branches on demand.
struct ExplorerFolderTree
{
    using wnd:     Wnd
    late explorer: *Explorer
    late list:     *ListCtrl

    timer:   maybe *Timer     // Follows the folders and drives while the tree is visible.
    entries: HashTable!{u32, ExplorerFolderTreeEntry}     // By row identity, which the list never reuses.
    disks:   ArrayPtr!{ExplorerFolderDisk}     // One worker for each drive with an open branch.

    // Branches beyond this count, the ones opened longest ago, are listed again at the pace of a
    // branch that can't be watched.
    watchLimit = 32_u64
    pace: ExplorerFolderTreePace

    // On Windows an open watch keeps the folders above it from being renamed or removed; one watch
    // at the root of the drive holds none of them. Linux has no such watch.
    watchWholeDrives = #os == Swag.TargetOs.Windows

    private roots:        ViewerHomeFolders
    private sections:     [FolderTreePlaceGroups.count] FolderTreeSection
    private current:      String
    private chain:        Array!{String}     // The current folder, then each folder above it.
    private outsideRoots: Array!{String}     // Roots visited that the drives don't list, such as a network share.
    private confirmed:    bool
    private manualFold:   bool
    private revealing:    bool
    private recheck:      bool            // Whether a missing folder deserves one more listing of its parent.
    private substitute = Swag.U32.Max     // Row selected for want of the current folder, further down.
    private pressed    = Swag.U32.Max
    private openings:     u64
    private nextDrives:   u64
    private retiring:     bool
}

impl ExplorerFolderTree
{
    const PollInterval: Time.Duration = 500_ms

    private const MaxOutsideRoots = 8_u64

    func create(explorer: *Explorer)->*ExplorerFolderTree
    {
        with let tree = Wnd.create!{ExplorerFolderTree}(explorer, "scope.explorer.folderTree")
        {
            .explorer        = explorer
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
        }

        with tree.list = ListCtrl.createSimple(tree, id: "scope.explorer.folderTree.list")
        {
            .dockStyle = .Center
            .setFrameForm(.Transparent)
            .setIndentWidth(14)
            .setFirstColumnIconMargin(false)
            .updateFlags(add: .Ellipsis | .HotTrack | .ReserveExpandMargin | .PreserveSelectionOnEmptyClick)
            .sigExpanded += func|tree|(_, line)
            {
                tree.openBranch(line)
                tree.readBranches()
            }

            .sigCollapsed += func|tree|(_, _)
            {
                tree.revealing  = false
                tree.manualFold = true
            }

            .sigKeyPressed += func|tree|(_, evt)
            {
                if evt.key == .Return and evt.modifiers == .None
                {
                    tree.openLine(tree.list.focusedLine())
                    evt.accepted = true
                }
            }

            .sigRightClicked += func|tree|(_, point)
            {
                tree.showContextMenu(tree.list.listView.localToSurface(point))
            }

            .listView.hookOnEvent = func|tree|(_, evt)
            {
                if evt is MouseEvent as mouse
                {
                    if mouse.button == .Right and mouse.kind == .Pressed
                    {
                        return true
                    }

                    return tree.openClickedFolder(mouse)
                }

                if evt is FocusEvent as focus where focus.kind == .Lost
                {
                    tree.releaseShortcut()
                }

                return false
            }
        }

        return tree
    }

    mtd refreshRoots()
    {
        if .retiring
        {
            return
        }

        let history = .explorer.window.historyWindow()
        .roots.allPlaces       = true
        .roots.useDrives       = history.home.useDrives
        .roots.useSystemPlaces = history.home.useSystemPlaces
        .roots.pinned          = history.pinnedFolders
        .roots.recent          = history.exploredFolders
        if not history.systemPlaces.isEmpty()
        {
            .roots.system = history.systemPlaces
        }

        if not .roots.started and (.roots.useDrives or (.roots.useSystemPlaces and .roots.system.isEmpty()))
        {
            .discoverDrives()
        }
        else
        {
            .roots.collectPlaces()
        }

        .buildRoots()
    }

    // Reads the places and every open branch again.
    mtd refresh()
    {
        .refreshRoots()
        .rereadBranches()
    }

    // Follows a new choice of hidden items. A folded branch follows it when it is next opened.
    mtd refreshHidden() { .rereadBranches() }

    private mtd rereadBranches()
    {
        for line in .openBranches()
        {
            .reread(line)
        }

        .readBranches()
    }

    mtd refreshPlaces()
    {
        if .retiring
        {
            return
        }

        let history = .explorer.window.historyWindow()
        if Slice.equals(history.pinnedFolders.toSlice(), .roots.pinned.toSlice()) and
           Slice.equals(history.exploredFolders.toSlice(), .roots.recent.toSlice())
        {
            return
        }

        .roots.pinned = history.pinnedFolders
        .roots.recent = history.exploredFolders
        .roots.collectPlaces()
        .buildRoots()
    }

    mtd retranslate()
    {
        for kind, index in FolderTreePlaceGroups
        {
            .sections[index].heading?.setItem(0, ViewerHome.groupName(kind))
        }

        for line in .sections[cast(u32, ViewerHomePlaceGroup.Folders)].places where line
        {
            let label = ViewerHomePlace.systemLabel(.entries[line.index].specialDirectory)
            if label.count
            {
                line.setItem(0, label, line.itemAt(0).icon)
            }
        }

        let sentence = appStrings().explore_FolderUnreadable
        for line in .openBranches()
        {
            for child in line.lines where .entries[child!.index].retry
            {
                child.itemAt(0).name = sentence
            }
        }

        .list.invalidate()
    }

    mtd follow(path: string, confirmed: bool)
    {
        let location = folderTreePath(path)
        if not Path.equals(.current, location)
        {
            .current    = location
            .chain      = ancestry(location)
            .manualFold = false
        }
        else if .confirmed == confirmed or .manualFold
        {
            return
        }

        .confirmed = confirmed
        .revealing = true
        .recheck   = true
        .reveal()
    }

    mtd revealWhenVisible()
    {
        if .retiring or not .isVisible()
        {
            return
        }

        if not .timer
        {
            .timer = .addTimer(PollInterval)
            .followDisks()
        }

        if .revealing
        {
            .reveal()
        }
    }

    // Asks every worker to stop. The watches close on their own threads: the owner destroys the
    // tree once nothing is pending.
    mtd cancelForRetirement()
    {
        if .retiring
        {
            return
        }

        .retiring = true
        .stopTimer(ref .timer)
        .roots.task.cancel()
        for index in reversed(.disks.count)
        {
            .retireDisk(index)
        }
    }

    mtd hasPendingWork()->bool
    {
        for disk in .disks where disk!.isPending()
        {
            return true
        }

        return .roots.isPending()
    }

    private func folderTreePath(path: string)->String
    {
        var result = String.from(path)
        Path.normalize(ref result)
        let root   = Path.rootLength(result)
        var length = result.count
        while length > root and Path.isDirectorySeparator(result[length - 1])
        {
            length -= 1
        }

        result.removeBack(result.count - length)

        // A share has one spelling, the one its own folders give as their parent.
        if result.count and result.count == root and not Path.isDirectorySeparator(result.back())
        {
            result += "/"
        }

        return result
    }

    // The folder at `path`, then each folder above it.
    private func ancestry(path: string)->Array!{String}
    {
        var result: #returntype
        var folder = path
        while folder.count
        {
            result.add(folder)
            folder = Path.directoryName(folder) orelse ""
        }

        return result
    }

    private func isNetworkRoot(root: string)->bool
    {
        return root.count > 1 and Path.isDirectorySeparator(root[0]) and Path.isDirectorySeparator(root[1])
    }

    // Adds a row for a folder; only a folder with a place of its own in the tree can unfold.
    private mtd addFolder(name, path: string, parent: maybe *ListLine, icon: Icon, shortcut = false)->*ListLine
    {
        let line = .list.createLine(name, icon, parent)
        .entries.add(line.index, {path: path, shortcut: shortcut})
        line.forceExpandMark = not shortcut
        return line
    }

    private mtd addRoot(place: *const ViewerHomePlace, section: *FolderTreeSection, roots: *Array!{maybe *ListLine})
    {
        let path     = folderTreePath(place.folder)
        let label    = ViewerHomePlace.systemLabel(place.specialDirectory)
        let name     = place.group == .Drives ? path.toString() : label.count ? label : (Path.fileName(path) orelse path.toString())
        let icon     = place.placeIcon(.explorer.window, .list.iconSize)
        let previous = ref .sections[cast(u32, place.group)]
        if not section.heading
        {
            section.heading = previous.heading
            if not section.heading
            {
                section.heading = .list.createSectionHeading(ViewerHome.groupName(place.group))
                .entries.add(section.heading.index, {})
            }

            roots.add(section.heading)
        }

        for row in previous.places where row and
                                         .entries[row.index].specialDirectory == place.specialDirectory and
                                         Path.equals(.entries[row.index].path, path)
        {
            row.setItem(0, name, icon)
            section.places.add(row)
            roots.add(row)
            return
        }

        let line = .addFolder(name, path, null, icon, shortcut: place.group != .Drives)
        .entries[line.index].specialDirectory = place.specialDirectory
        section.places.add(line)
        roots.add(line)
    }

    private func rootOf(line: *ListLine)->*ListLine
    {
        var root = line
        while root.parent
        {
            root = root.parent
        }

        return root
    }

    private mtd forgetBranch(line: *ListLine)
    {
        for child in line.lines
        {
            .forgetBranch(unwrap child)
        }

        .entries.remove(line.index)
    }

    private mtd drives()->*Array!{maybe *ListLine} => ref .sections[cast(u32, ViewerHomePlaceGroup.Drives)].places

    private mtd rootLines()->Array!{maybe *ListLine}
    {
        var result: #returntype
        for ref section in .sections where section.heading
        {
            result.add(section.heading)
            result.add(section.places.toSlice())
        }

        return result
    }

    private mtd buildRoots()
    {
        var sections: [FolderTreePlaceGroups.count] FolderTreeSection
        var roots:    Array!{maybe *ListLine}
        for group in FolderTreePlaceGroups
        {
            let section = ref sections[cast(u32, group)]
            for ref place in .roots.found where place.group == group
            {
                if group == .Recent and section.places.count == ViewerHomeFolders.MaxRecent
                {
                    break
                }

                .addRoot(place, section, ref roots)
            }

            if group == .Drives
            {
                .addOutsideRoots(section, ref roots)
            }
        }

        // Drives that come or go change the place of the folders below them.
        var arrived, departed: Array!{String}
        for line in sections[cast(u32, ViewerHomePlaceGroup.Drives)].places where not .drives().contains(line)
        {
            arrived.add(.entries[line!.index].path)
        }

        for line in .drives() where not roots.contains(line)
        {
            departed.add(.entries[line!.index].path)
        }

        for ref section in .sections
        {
            if section.heading and not roots.contains(section.heading)
            {
                .entries.remove(section.heading.index)
            }

            for line in section.places where not roots.contains(line)
            {
                .forgetBranch(unwrap line)
            }
        }

        let focus = .list.focusIndex
        .sections = #move sections
        .list.updateRootLines(roots.toSlice())
        .keepFocusNear(focus)
        .retireMissingDisks()

        var moved: bool
        for path in arrived
        {
            .removeFolder(deref path)
            moved = moved or .leadsToCurrent(deref path)
        }

        for path in departed
        {
            if let parent = .rowAt(Path.directoryName(deref path) orelse "")
            {
                .reread(parent)
            }
        }

        if (moved or not .list.selectedLine()) and not .current.isEmpty() and not .manualFold
        {
            .revealing = true
        }

        .revealWhenVisible()
        .readBranches()
    }

    // Lists the roots the tree was taken to that are not among the drives. Once these are known,
    // only a network share can be missing from them and still be there.
    private mtd addOutsideRoots(section: *FolderTreeSection, roots: *Array!{maybe *ListLine})
    {
        for index in reversed(.outsideRoots.count)
        {
            let root = .outsideRoots[index]
            if not .mayAddRoot(root) or .rowAtPath(section.places.toSlice(), root)
            {
                .outsideRoots.removeAtOrdered(index)
            }
        }

        for root in .outsideRoots
        {
            let place = ViewerHomePlace{folder: root, group: .Drives}
            .addRoot(ref place, section, roots)
        }
    }

    private mtd mayAddRoot(root: string)->bool => .roots.drives.isEmpty() or isNetworkRoot(root)

    // Moves the keyboard to the row above when the one that had it is gone.
    private mtd keepFocusNear(index: u32)
    {
        if index == Swag.U32.Max or .list.focusIndex != Swag.U32.Max
        {
            return
        }

        var row = Math.min(index + 1, .list.lineCount())
        while row and .list.focusIndex == Swag.U32.Max
        {
            row -= 1
            .list.setFocusedIndex(row, ensureVisible: false)
        }
    }

    private mtd rowAtPath(rows: [..] const maybe *ListLine, path: string)->maybe *ListLine
    {
        for row in rows where Path.equals(.entries[row!.index].path, path)
        {
            return row
        }

        return null
    }

    // Finds the row nearest to the first folder of `chain`, and how many folders it lacks to
    // reach it. The deepest drive holding the folder wins, so a folder has one place only.
    private mtd nearestRow(chain: [..] const String, unfold = false)->{ line: maybe *ListLine, missing: u64 }
    {
        for ref ancestor, index in chain
        {
            let root = .rowAtPath(.drives().toSlice(), deref ancestor)
            if not root
            {
                continue
            }

            var line: *ListLine = root
            var missing         = index
            while missing
            {
                if unfold
                {
                    .list.expand(line)
                }

                let child = .rowAtPath(line.lines.toSlice(), chain[missing - 1])
                if not child
                {
                    break
                }

                line    = child
                missing -= 1
            }

            return {line, missing}
        }

        return {null, chain.count}
    }

    private mtd rowAt(path: string)->maybe *ListLine
    {
        let chain = ancestry(path)
        let found = .nearestRow(chain.toSlice())
        return found.missing ? null : found.line
    }

    private mtd reveal()
    {
        if not .isVisible()
        {
            return
        }

        if .current.isEmpty()
        {
            .list.unselectAll()
            .revealing = false
            return
        }

        let found = .nearestRow(.chain.toSlice(), unfold: true)
        let line  = found.line
        if not line
        {
            .revealOutsideRoot()
            return
        }

        // The folder may have been created since its parent was listed.
        if found.missing and .recheck and .entries[line.index].loaded
        {
            .reread(line)
        }

        .recheck    = false
        .revealing  = found.missing != 0 and .awaitsListing(line)
        .substitute = found.missing ? line.index : Swag.U32.Max
        let row = .visibleRow(line)
        if row != Swag.U32.Max
        {
            .list.selectLine(row)
            .list.setFocusedIndex(row, ensureVisible: false)
            .list.ensureVisibleLine(row)
        }

        .readBranches()
    }

    private mtd revealOutsideRoot()
    {
        let root = .chain.back()
        if not .mayAddRoot(root) or .outsideRoots.contains(root)
        {
            .list.unselectAll()
            .revealing = false
            return
        }

        if .outsideRoots.count == MaxOutsideRoots
        {
            .outsideRoots.removeAtOrdered(0)
        }

        .outsideRoots.add(root)
        .buildRoots()
    }

    // Selects the current folder, or the nearest one shown, where it already stands: nothing
    // unfolds or scrolls.
    private mtd reselect()
    {
        let found = .nearestRow(.chain.toSlice())
        let line  = found.line
        if not line
        {
            .list.unselectAll()
            return
        }

        var shown: *ListLine = line
        var parent = line.parent
        while parent
        {
            if not parent.expanded
            {
                shown = parent
            }

            parent = parent.parent
        }

        .substitute = found.missing ? shown.index : Swag.U32.Max
        .list.selectLine(.visibleRow(shown))
    }

    // The current folder can come back after another one took its selection.
    private mtd revealReturned()
    {
        let selected = .list.selectedLine()
        if .manualFold or not selected or selected.index != .substitute
        {
            return
        }

        let nearest = .nearestRow(.chain.toSlice()).line
        if nearest and nearest != selected
        {
            .revealing = true
        }
    }

    // The arrow keys can stand on a shortcut, but the selection returns to the folder itself.
    private mtd releaseShortcut()
    {
        let line = .list.selectedLine()
        if line and not .holdsSelection(line)
        {
            .reselect()
        }
    }

    private mtd holdsSelection(line: *ListLine)->bool
    {
        let entry = ref .entries[line.index]
        return not entry.shortcut and not entry.retry
    }

    private mtd visibleRow(line: *ListLine)->u32
    {
        for row in .list.lineCount() where .list.lineAt(cast(u32, row)) == line
        {
            return cast(u32, row)
        }

        return Swag.U32.Max
    }

    private mtd discoverDrives()
    {
        .nextDrives      = Time.monotonicMilliseconds() + .pace.drives
        .roots.driveList = .explorer.window.historyWindow().home.driveList
        .roots.startDiscovery(me)
    }

    // Looks for changes. Everything that touches a drive runs on the workers.
    private mtd followDisks()
    {
        if .surface!.isMinimized
        {
            return
        }

        .readBranches(poll: true)
        if .roots.useDrives and not .roots.started and Time.monotonicMilliseconds() >= .nextDrives
        {
            .discoverDrives()
        }
    }

    private mtd finishDrives()
    {
        var known = .roots.drives
        .roots.wait()
        .roots.finishDiscovery()
        if .retiring
        {
            return
        }

        let history = .explorer.window.historyWindow()
        let learned = history.systemPlaces.isEmpty() and not .roots.system.isEmpty()
        if learned
        {
            history.systemPlaces = .roots.system
        }

        if learned or known != .roots.drives
        {
            .buildRoots()
        }
    }

    // Marks a branch the reader opened, with the open ones below it, to be listed at once.
    private mtd openBranch(line: *ListLine)
    {
        .openings += 1
        .entries[line.index].opened = .openings
        .reread(line)
        for child in line.lines where child!.expanded
        {
            .openBranch(child)
        }
    }

    private mtd reread(line: *ListLine)
    {
        let entry = ref .entries[line.index]
        entry.stale  = true
        entry.readAt = 0
    }

    // Reports whether a listing of the branch is still to come.
    private mtd awaitsListing(line: *ListLine)->bool
    {
        if .entries[line.index].stale
        {
            return true
        }

        for disk in .disks where disk!.started and not disk.read.isEmpty() and disk.readRow == line.index
        {
            return true
        }

        return false
    }

    // Lists the branches that show their folders, the last opened first.
    private mtd openBranches()->Array!{*ListLine}
    {
        func collect(lines: [..] const maybe *ListLine, result: *Array!{*ListLine})
        {
            for line in lines where line!.expanded
            {
                result.add(line)
                collect(line.lines.toSlice(), result)
            }
        }

        var result: #returntype
        collect(.drives().toSlice(), ref result)
        let entries = ref .entries
        result.sort(func|entries|(a, b)->s32 => entries[b.index].opened <=> entries[a.index].opened)
        return result
    }

    // Gives each idle drive its next work: the most urgent listing, or with `poll` a look at what
    // changed even when there is nothing to list.
    private mtd readBranches(poll = false)
    {
        if .retiring or not .isVisible()
        {
            return
        }

        var branches = .openBranches()
        for line in .drives() where line!.expanded
        {
            .addDisk(.entries[line.index].path)
        }

        for disk in .disks where not disk!.started and not disk.retired
        {
            let next = .planDisk(disk, branches.toSlice())
            if next
            {
                let entry = ref .entries[next.index]
                entry.stale  = false
                disk.read    = entry.path
                disk.readRow = next.index
            }

            if next or (poll and (disk.isWatching() or not disk.open.isEmpty()))
            {
                disk.start(me)
            }
        }
    }

    private mtd addDisk(root: string)
    {
        for disk in .disks where not disk!.retired and Path.equals(disk.root, root)
        {
            return
        }

        let disk = .disks.addNew()
        disk.root          = root
        disk.wholeDrive    = .watchWholeDrives
        disk.retryInterval = .pace.retry
    }

    // Describes the open branches of the drive to its worker, and returns the one to list next: a
    // branch that shows nothing yet, or the highest one, as listing it can remove others.
    private mtd planDisk(disk: *ExplorerFolderDisk, branches: [..] *ListLine)->maybe *ListLine
    {
        let now = Time.monotonicMilliseconds()
        disk.open.clear()
        disk.read.clear()
        disk.watchCount = 0

        var next: maybe *ListLine
        for line, index in branches where Path.equals(.entries[rootOf(line).index].path, disk.root)
        {
            let entry = ref .entries[line.index]
            disk.open.add(entry.path)
            if index < .watchLimit
            {
                disk.watchCount += 1
            }

            let rested = entry.readAt == 0 or now - entry.readAt >= .pace.listing
            if not entry.stale or not rested
            {
                continue
            }

            if not next
            {
                next = line
                continue
            }

            let nextLoaded = .entries[next.index].loaded
            if entry.loaded == nextLoaded ? line.level < next.level : nextLoaded
            {
                next = line
            }
        }

        return next
    }

    private mtd finishDisk(index: u64)
    {
        let disk = unwrap .disks[index]
        disk.wait()
        if disk.retired
        {
            .retireDisk(index)
            return
        }

        for ref change in disk.renamed
        {
            .renameFolder(change.oldPath, change.path)
        }

        var listed: maybe *ListLine
        for line in .openBranches()
        {
            let entry = ref .entries[line.index]
            for path in disk.changed where Path.equals(entry.path, deref path)
            {
                entry.stale = true
            }

            if not disk.read.isEmpty() and
               disk.readRow == line.index and
               Path.equals(entry.path, disk.read)
            {
                listed = line
            }
        }

        if listed
        {
            .publishListing(listed, disk)
            .revealReturned()
        }

        .revealWhenVisible()
        .readBranches()
    }

    // Stops following a drive. Its watches close on its worker, which reports back here.
    private mtd retireDisk(index: u64)
    {
        let disk = unwrap .disks[index]
        disk.retired = true
        if disk.started
        {
            disk.task.cancel()
        }
        else if disk.isWatching()
        {
            disk.open.clear()
            disk.read.clear()
            disk.start(me)
        }
        else
        {
            .disks.deleteAt(index)
        }
    }

    private mtd retireMissingDisks()
    {
        for index in reversed(.disks.count)
        {
            let disk = unwrap .disks[index]
            if not disk.retired and not .rowAtPath(.drives().toSlice(), disk.root)
            {
                .retireDisk(index)
            }
        }
    }

    private mtd publishListing(line: *ListLine, disk: *ExplorerFolderDisk)
    {
        let entry = ref .entries[line.index]
        entry.readAt = Time.monotonicMilliseconds()
        if disk.readable
        {
            entry.loaded         = true
            entry.doubtful       = false
            line.forceExpandMark = false
            .mergeFolders(line, disk.folders.toSlice())
            return
        }

        // A branch that could be read until now may just have been removed: its parent knows.
        if entry.loaded and not entry.doubtful and line.parent
        {
            entry.doubtful = true
            .reread(line)
            .reread(line.parent)
            return
        }

        entry.loaded         = true
        entry.doubtful       = true
        line.forceExpandMark = false
        .showUnreadable(line)
    }

    // Brings the rows of a branch to the folders just listed. A folder already shown keeps its
    // row, with its open branches.
    private mtd mergeFolders(line: *ListLine, folders: [..] const File.FileInfo)
    {
        let formerCount = line.lines.count
        var known: HashTable!{String, *ListLine}
        for child in line.lines where not .entries[child!.index].retry
        {
            known.add(rowKey(child.itemAt(0).name.text), child)
        }

        var rows: Array!{maybe *ListLine}
        for ref folder in folders
        {
            let name   = Path.fileName(folder.fullName) orelse folder.fullName.toString()
            let path   = folderTreePath(folder.fullName)
            let hidden = explorerHiddenName(name, cast(u64, folder.attributes))

            // The branch the Explorer stands in stays whole, hidden folders included.
            if hidden and not .explorer.window.showHiddenItems and not .leadsToCurrent(path)
            {
                continue
            }

            // A mounted drive has its own place, among the drives.
            if .rowAtPath(.drives().toSlice(), path)
            {
                continue
            }

            var row = known.tryFind(rowKey(name))?.value
            if not row
            {
                row = .addFolder(name, path, line, .theme().icon(.Folder, .list.iconSize))
            }
            else if row.itemAt(0).name.text != name
            {
                .moveFolder(row, path)
            }

            .setHidden(row, hidden)
            rows.add(row)
        }

        .setChildren(line, rows.toSlice(), formerCount)
    }

    // Two names of one folder share their key, following the rules of the target's paths.
    private func rowKey(name: string)->String
    {
        #static if #os == Swag.TargetOs.Windows
        {
            return String.toUpper(name, .Unicode)
        }
        else
        {
            return String.from(name)
        }
    }

    private mtd leadsToCurrent(path: string)->bool
    {
        for folder in .chain where Path.equals(deref folder, path)
        {
            return true
        }

        return false
    }

    private mtd setHidden(line: *ListLine, hidden: bool)
    {
        let entry = ref .entries[line.index]
        if entry.hidden == hidden
        {
            return
        }

        entry.hidden = hidden
        let item = line.itemAt(0)
        item.icon    = .theme().icon(.Folder, .list.iconSize)
        item.colorFg = {}
        if hidden
        {
            let faint = .themeColors().faintText
            item.colorFg    = faint
            item.icon.color = faint
        }

        .list.invalidate()
    }

    // Replaces the folders of a branch by the offer to read it again. The way to the current
    // folder stays, as a folder can be open below one that can't be listed.
    private mtd showUnreadable(line: *ListLine)
    {
        let formerCount = line.lines.count
        var rows: Array!{maybe *ListLine}
        for child in line.lines where .entries[child!.index].retry
        {
            rows.add(child)
        }

        if rows.isEmpty()
        {
            let sentence = .list.createLine(appStrings().explore_FolderUnreadable, parentLine: line)
            sentence.itemAt(0).colorFg = .themeColors().faintText
            .entries.add(sentence.index, {retry: true})
            rows.add(sentence)
        }

        for folder, index in .chain where .confirmed and index and Path.equals(deref folder, .entries[line.index].path)
        {
            let path = .chain[index - 1].toString()
            let row  = .rowAtPath(line.lines.toSlice(), path) orelse
                       .addFolder(Path.fileName(path) orelse path, path, line, .theme().icon(.Folder, .list.iconSize))
            rows.add(row)
        }

        .setChildren(line, rows.toSlice(), formerCount)
    }

    // Gives a branch its rows, in order. The selection, the keyboard, the open branches and the
    // rows in view stay on the folders that remain. `formerCount` tells how many rows the list
    // showed there: the ones created since then follow them.
    private mtd setChildren(line: *ListLine, rows: [..] const maybe *ListLine, formerCount: u64)
    {
        if rows.count == formerCount and Slice.equals(line.lines.toSlice(), rows)
        {
            return
        }

        var kept: HashSet!{u32}
        for row in rows
        {
            discard kept.add(row!.index)
        }

        var gone: Array!{maybe *ListLine}
        for child in line.lines where not kept.contains(child!.index)
        {
            gone.add(child)
        }

        func isBelow(row: maybe *ListLine, tops: [..] const maybe *ListLine)->bool
        {
            var top = row
            while top
            {
                if Slice.contains(tops, top)
                {
                    return true
                }

                top = top.parent
            }

            return false
        }

        let selectionGone = isBelow(.list.selectedLine(), gone.toSlice())
        let focusGone     = isBelow(.list.focusedLine(), gone.toSlice())
        if selectionGone
        {
            .list.unselectAll()
        }

        // The list still reads its former rows while it takes the new ones, so the rows that
        // leave are deleted last.
        line.lines.detachAll()
        line.lines.add(rows)
        .list.updateRootLines(.rootLines().toSlice())
        for child in gone
        {
            .forgetBranch(unwrap child)
            line.lines.destroy(child)
        }

        if focusGone
        {
            .list.setFocusedIndex(.visibleRow(line), ensureVisible: false)
        }

        if selectionGone
        {
            .reselect()
        }
    }

    private mtd removeFolder(path: string)
    {
        let parent = .rowAt(Path.directoryName(path) orelse "")
        if not parent
        {
            return
        }

        var rows: Array!{maybe *ListLine}
        for child in parent.lines where not Path.equals(.entries[child!.index].path, path)
        {
            rows.add(child)
        }

        .setChildren(parent, rows.toSlice(), parent.lines.count)
    }

    private mtd renameFolder(oldPath, path: string)
    {
        let line = .rowAt(oldPath)
        if not line or not line.parent or .rowAt(path)
        {
            return
        }

        // The Explorer still stands at the former path: the selection waits on a folder above.
        let current = .leadsToCurrent(oldPath)
        .moveFolder(line, path)
        if current
        {
            .reselect()
        }
    }

    // Gives a row and the ones below it their new paths. The open branches are listed again, as
    // their watches start over there.
    private mtd moveFolder(line: *ListLine, path: string)
    {
        let entry = ref .entries[line.index]
        if entry.retry
        {
            return
        }

        entry.path = path
        let item = line.itemAt(0)
        item.name = Path.fileName(path) orelse path
        if line.expanded
        {
            .reread(line)
        }

        for child in line.lines where child
        {
            .moveFolder(child, Path.combine(path, child.itemAt(0).name.text))
        }

        .list.invalidate()
    }

    private mtd retryBranch(line: *ListLine)
    {
        .reread(line)
        .readBranches()
    }

    private mtd openLine(line: maybe *ListLine)
    {
        if not line
        {
            return
        }

        if .entries[line.index].retry
        {
            .retryBranch(unwrap line.parent)
            return
        }

        let path = String.from(.entries[line.index].path)
        if path.isEmpty()
        {
            return
        }

        let argument = Format.toString("--path=%", path)
        .explorer.window.sendCommandEvent(ViewerCommands.OpenPlace, [argument.toString()])

        // Opening the current folder again moves nothing, yet its row must come back in view.
        if Path.equals(path, .current)
        {
            .manualFold = false
            .revealing  = true
            .reveal()
        }
    }

    private mtd openClickedFolder(evt: *MouseEvent)->bool
    {
        if evt.button != .Left or (evt.kind != .Pressed and evt.kind != .Released)
        {
            return false
        }

        let pressed = .pressed
        .pressed = Swag.U32.Max
        let row = .list.rowAt(evt.surfacePos)
        if row >= .list.lineCount()
        {
            return false
        }

        let line = unwrap .list.lineAt(row)
        let x    = .list.listView.surfaceToLocal(evt.surfacePos).x
        let text = .list.cellTextRect(row, 0)
        let body = x >= text.x - .list.iconSize - .themeMetrics().iconText_Margin
        if evt.kind == .Pressed
        {
            if body and evt.modifiers == .None
            {
                .pressed = line.index
            }

            // The list selects what is pressed, which only a folder in its own place may be.
            if .holdsSelection(line)
            {
                return false
            }

            .list.setFocusedIndex(row, ensureVisible: false)
            return true
        }

        if body and pressed == line.index
        {
            .openLine(line)
            return true
        }

        return false
    }

    private mtd showContextMenu(position: Math.Point)
    {
        let row = .list.rowAt(position)
        if row < .list.lineCount()
        {
            let line = unwrap .list.lineAt(row)
            let path = .entries[line.index].path.toString()
            if path.count
            {
                .explorer.window.showLocationMenu(path, position, directory: true)
            }
        }
    }
}

impl IWnd for ExplorerFolderTree
{
    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .roots.claim(evt)
        {
            .finishDrives()
            return
        }

        for disk, index in .disks where disk!.claim(evt)
        {
            .finishDisk(index)
            return
        }

        evt.accepted = false
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer != .timer
        {
            evt.accepted = false
            return
        }

        // Showing the tree again starts the timer again.
        if not .isVisible()
        {
            .stopTimer(ref .timer)
            return
        }

        .followDisks()
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .cancelForRetirement()
        .roots.wait()
        .roots.executor.close()
        .disks.clear()
    }
}
