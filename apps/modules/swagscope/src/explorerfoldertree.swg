#global internal

using Core, Gui, Pixel

// What a row stands for. A row without a path is a heading, or a sentence about its branch.
struct ExplorerFolderTreeEntry
{
    path:             String
    name:             String     // Name of a shortcut, without the folder that tells it apart from another.
    specialDirectory: Env.SpecialDirectory
    shortcut:         bool     // Opens its folder, which has its own row under a drive.
    retry:            bool     // Says that its branch can't be read, and reads it again when chosen.
    hidden:           bool
    loaded:           bool     // Whether the branch was listed at least once.
    stale:            bool     // Whether the branch must be listed, for the first time or again.
    doubtful:         bool     // Whether the last listing failed.
    opened:           u64      // Rank of the last opening among all of them.
    readAt:           u64      // Time of the last listing; zero lists again without a pause.
    link:             bool     // Leads elsewhere, maybe to a place that does not answer.
    probeAt:          u64      // When to look again for subfolders while the branch is closed.
    file:             bool     // A file of the branch, shown while the tree lists them.
}

// How long the tree waits, in milliseconds, before it asks a drive the same question again.
struct ExplorerFolderTreePace
{
    listing: u64 = 1_000      // One branch that keeps changing.
    drives:  u64 = 2_000      // The list of the drives.
    retry:   u64 = ExplorerFolderDisk.RetryInterval     // A branch that nothing watches.
    probe:   u64 = 15_000     // A closed folder on screen, for its mark.
}

// A folder that was open in an earlier session, or before the tab was left.
private struct FolderRestore
{
    path:  String
    tried: bool     // Whether it was read once; only the reader asks again.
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

    timer:      maybe *Timer     // Follows the folders and drives while the tree is visible.
    probeTimer: maybe *Timer     // Waits for the end of a scroll before asking about the new rows.

    // The tree opens branch by branch as the drives answer. Its picture waits for the last one, or for
    // this timer when a drive is slow.
    arrivalTimer: maybe *Timer
    arriving = true
    entries:    HashTable!{u32, ExplorerFolderTreeEntry}     // By row identity, which the list never reuses.
    disks:      ArrayPtr!{ExplorerFolderDisk}     // One worker for each drive with an open branch.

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
    private guiding:      bool     // Whether the keyboard and the view go with the folder being revealed.
    private revealing:    bool
    private recheck:      bool            // Whether a missing folder deserves one more listing of its parent.
    private substitute = Swag.U32.Max     // Row selected for want of the current folder, further down.
    private pressed    = Swag.U32.Max
    private clicked    = Swag.U32.Max     // Row the last click opened, which a double click folds.
    private dragOrigin:   Math.Point
    private dragging:     bool            // Whether the pointer moves the pressed pin.
    private menuHeld:     bool            // The right button gave up a move; its release opens no menu.
    private dragPath:     String          // Folder or file of the pressed row, dragged once the pointer leaves it.
    private hovered    = Swag.U32.Max     // Drive under the pointer.
    private hoverPoint:   Math.Point
    private restores:     Array!{FolderRestore}
    private openings:     u64
    private nextDrives:   u64
    private retiring:     bool
    private showsFiles:   bool     // Whether the branches list their files after their folders.
}

impl ExplorerFolderTree
{
    const PollInterval: Time.Duration = 500_ms
    const ProbeDelay:   Time.Duration = 80_ms
    const ArrivalLimit: Time.Duration = 700_ms

    // The most open branches kept from one session to the next.
    const MaxOpenFolders = 64_u64

    // The most closed folders one drive looks into before it takes other work.
    const ProbeBatch = 16_u64

    // How long the free space of a drive stays fresh enough for its tooltip, in milliseconds.
    private const SpaceLifetime = 5_000_u64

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
            .updateFlags(add: .Ellipsis | .HotTrack | .ReserveExpandMargin | .PreserveSelectionOnEmptyClick |
                         .BranchKeys | .TypeAhead | .DetachedFocus)
            .sigExpanded += func|tree|(_, line)
            {
                tree.openBranch(line)
                tree.readBranches()
                tree.explorer.refreshFoot()
            }

            .sigCollapsed += func|tree|(_, line)
            {
                tree.revealing  = false
                tree.manualFold = true
                tree.forgetRestores(tree.entries[line.index].path)
                tree.reselect()
                tree.explorer.refreshFoot()
            }

            .sigKeyPressed += func|tree|(_, evt)
            {
                tree.guiding = false
                tree.finishArrival()
                if tree.dragging and evt.key == .Escape
                {
                    tree.endPinDrag()
                    evt.accepted = true
                    return
                }

                if evt.key == .Return and evt.modifiers == .None
                {
                    tree.openLine(tree.list.focusedLine(), direct: true)
                    evt.accepted = true
                }
            }

            .sigSectionPressed += func|tree|(_, heading)
            {
                for kind, index in FolderTreePlaceGroups where tree.sections[index].heading == heading
                {
                    tree.explorer.window.sendCommand!{PlaceSectionOptions}(ViewerCommands.ToggleSection, {section: kind})
                }
            }

            // The faint ink of the folder that tells two shortcuts apart.
            .listView.style.addStyleSheetColors("richColor1 $faintText")
            .scrollWnd.sigScrollPositionChanged += func|tree|(_, _, _)
            {
                tree.requestProbes()
            }

            .listView.hookOnEvent = func|tree|(_, evt)
            {
                switch evt
                {
                case MouseEvent as mouse: return tree.handleMouse(mouse)
                case ResizeEvent:         tree.requestProbes()
                }

                return false
            }
        }

        tree.list.setPresentationOpacity(0)
        tree.applyRowHeight()
        return tree
    }

    // Shows the tree once the current folder is selected and the branches of the last session are open.
    private mtd showWhenSettled()
    {
        if not .arriving or .retiring or .roots.isPending() or .revealing
        {
            return
        }

        for disk in .disks where disk!.started and (not disk.read.isEmpty() or not disk.probes.isEmpty())
        {
            return
        }

        .finishArrival()
    }

    private mtd finishArrival()
    {
        if not .arriving
        {
            return
        }

        .arriving = false
        .stopTimer(ref .arrivalTimer)
        let line = .list.selectedLine()
        let row  = line ? .visibleRow(line) : Swag.U32.Max
        if row != Swag.U32.Max
        {
            .list.ensureVisibleLine(row)
        }

        discard .app().animator.fadeIn(.list, Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds))
    }

    // The rows are closer here than in a list of files: a tree of places is read at a glance.
    private mtd applyRowHeight()
    {
        .list.setLineHeight(Math.max(.themeMetrics().property_CondensedRowHeight, .list.font().regular!.height + 4))
    }

    // Lists or hides the files of every open branch.
    mtd setShowsFiles(shows: bool)
    {
        if .showsFiles == shows or .retiring
        {
            return
        }

        .showsFiles = shows
        for line in .openBranches()
        {
            .reread(line)
        }

        for row in .list.lineCount()
        {
            let line = unwrap .list.lineAt(cast(u32, row))
            .entries[line.index].probeAt = 0
        }

        .readBranches()
    }

    mtd const isShowingFiles()->bool => .showsFiles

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

    mtd hasOpenBranch()->bool
    {
        for line in .drives() where line!.expanded
        {
            return true
        }

        return false
    }

    // Closes every branch, without leaving the current folder: its drive stands for it.
    mtd collapseAll()
    {
        .restores.clear()
        .revealing  = false
        .manualFold = true
        .list.collapseAll()
        .reselect()
        .readBranches()
    }

    // Returns the branches to open again next time, the last opened first. Their drives were read
    // or were not reached yet: nothing here touches a disk.
    mtd openFolders()->Array!{String}
    {
        var result: #returntype
        for line in .openBranches() where result.count < MaxOpenFolders
        {
            let entry = ref .entries[line.index]
            if entry.loaded and not entry.doubtful and not line.lines.isEmpty()
            {
                result.add(entry.path)
            }
        }

        for ref restore in .restores where result.count < MaxOpenFolders and not result.contains(restore.path)
        {
            result.add(restore.path)
        }

        return result
    }

    // Opens these branches again as their rows appear. Each one opens once it has been read, so a
    // folder that is gone or a drive that does not answer stays closed.
    mtd restoreFolders(paths: [..] const String)
        where ends .restores
    {
        for path in paths where .restores.count < MaxOpenFolders
        {
            .restores.add({path: folderTreePath(deref path)})
        }

        .readBranches()
    }

    // Follows a new choice of hidden items. A folded branch follows it when it is next opened.
    mtd refreshHidden() { .rereadBranches() }

    private mtd rereadBranches()
    {
        for row in .list.lineCount()
        {
            .entries[.list.lineAt(cast(u32, row))!.index].probeAt = 0
        }

        for line in .openBranches()
        {
            .reread(line)
        }

        for disk in .disks
        {
            disk!.described = false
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
            if .foldSections()
            {
                .showSections()
            }

            return
        }

        .roots.pinned = history.pinnedFolders
        .roots.recent = history.exploredFolders
        .roots.collectPlaces()
        .buildRoots()
    }

    // Gives the headings the folded state the reader left, and reports whether one changed.
    private mtd foldSections()->bool
    {
        let folded = ref .explorer.window.historyWindow().foldedPlaces
        var changed: bool
        for kind, index in FolderTreePlaceGroups where .sections[index].heading
        {
            let heading = unwrap .sections[index].heading
            let fold    = folded.contains(kind) ? ListSectionFold.Folded : ListSectionFold.Open
            changed = changed or heading.sectionFold != fold
            heading.sectionFold = fold
        }

        return changed
    }

    // Lays the rows out after a section was folded or unfolded. The selection of a folded section is
    // hidden with it, and the current folder may have changed meanwhile.
    private mtd showSections()
    {
        let focus = .list.focusIndex
        .list.updateRootLines(.rootLines().toSlice())
        .explorer.refreshFoot()
        .keepFocusNear(focus)
        .guiding = false
        if .manualFold
        {
            .reselect()
        }
        else
        {
            .revealing = true
        }

        .revealWhenVisible()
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
                .entries[line.index].name = label
            }
        }

        .nameShortcuts()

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
            .guiding    = true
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
            if .arriving and not .arrivalTimer
            {
                .arrivalTimer = .addTimer(ArrivalLimit)
            }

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
        where ends any Application
    {
        if .retiring
        {
            return
        }

        .retiring = true
        .stopTimer(ref .timer)
        .stopTimer(ref .probeTimer)
        .stopTimer(ref .arrivalTimer)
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
        let path  = folderTreePath(place.folder)
        let label = ViewerHomePlace.systemLabel(place.specialDirectory)
        let name  = place.group == .Drives ? driveName(path, .diskOf(path)?.volume.label.toString() orelse "") :
                    String.from(label.count ? label : (Path.fileName(path) orelse path.toString()))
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
            .entries[row.index].name = name
            section.places.add(row)
            roots.add(row)
            return
        }

        let line = .addFolder(name, path, null, icon, shortcut: place.group != .Drives)
        .entries[line.index].specialDirectory = place.specialDirectory
        .entries[line.index].name = name
        section.places.add(line)
        roots.add(line)
    }

    // "Windows (C:)", or the letter alone for a drive without a name. A mount takes the name of its folder.
    private func driveName(root, label: string)->String
    {
        var place = String.from(Path.fileName(root) orelse root)
        if place.count == 3 and place[1] == ':'
        {
            place.removeBack()
        }

        return label.count ? Format.toString("% (%)", label, place) : place
    }

    // Tells apart the shortcuts that share a name by the nearest folder above that differs.
    private mtd nameShortcuts()
    {
        var shortcuts: Array!{*ListLine}
        for ref section in .sections
        {
            for line in section.places where .entries[line!.index].shortcut
            {
                shortcuts.add(line)
            }
        }

        for line in shortcuts
        {
            let entry         = ref .entries[line.index]
            var above: string = ""
            for other in shortcuts
            {
                let namesake = ref .entries[other.index]
                if Path.equals(namesake.path, entry.path) or rowKey(namesake.name) != rowKey(entry.name)
                {
                    continue
                }

                // The shorter path is higher: it differs from every folder of that name.
                let folder = distinctFolder(entry.path, namesake.path)
                above = above.count and above.count < folder.count ? above : folder
            }

            let item = line.itemAt(0)
            item.name = entry.name
            if above.count
            {
                item.name.append("  ")
                item.name.append(Path.fileName(above) orelse above, {paletteIndex: 1})
            }
        }

        .list.invalidate()
    }

    private func distinctFolder(path, other: string)->string
    {
        var folder = Path.directoryName(path) orelse ""
        var facing = Path.directoryName(other) orelse ""
        while folder.count and
              facing.count and
              rowKey(Path.fileName(folder) orelse folder) == rowKey(Path.fileName(facing) orelse facing)
        {
            let above = Path.directoryName(folder)
            if not above
            {
                break
            }

            folder = above
            facing = Path.directoryName(facing) orelse ""
        }

        return folder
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

    // Counts the folders the tree lists on its open branches, each once whatever the rows that lead to it.
    mtd folderCount()->u64
    {
        var seen: HashSet!{String}
        for ref section in .sections where section.heading and section.heading.sectionFold != .Folded
        {
            for line in section.places where line
            {
                .countFolders(line, ref seen)
            }
        }

        return seen.count
    }

    private mtd countFolders(line: *ListLine, seen: *HashSet!{String})
    {
        if .entries.contains(line.index)
        {
            let entry = ref .entries[line.index]
            if not entry.file and not entry.retry and not entry.path.isEmpty()
            {
                seen.add(rowKey(entry.path))
            }
        }

        if line.expanded
        {
            for child in line.lines where child
            {
                .countFolders(child, seen)
            }
        }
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
        let rows     = .list.lineCount()
        let position = .list.scrollWnd.scrollPosition()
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
        .nameShortcuts()
        discard .foldSections()
        .list.updateRootLines(roots.toSlice())
        .explorer.refreshFoot()
        .keepFocusNear(focus)

        // Rows that only changed places leave the view where it is.
        if .list.lineCount() == rows
        {
            .list.scrollWnd.setScrollPos(position.x, position.y)
        }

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
    private mtd nearestRow(chain: [..] const String, unfold = false)->struct { line: maybe *ListLine, missing: u64 }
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
                // The way to the current folder opens even when nothing was seen below this row.
                if unfold and not line.expanded
                {
                    line.forceExpandMark = true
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

        if .awaitsDrives()
        {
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
            if .guiding
            {
                .list.setFocusedIndex(row, ensureVisible: false)
                .list.ensureVisibleLine(row)
                .guiding = found.missing != 0
            }
        }

        .readBranches()
    }

    // Until the drives are known, the way to the current folder could open one that merely holds the
    // folder where its own drive is mounted. A list slow to come does not hold the tree back.
    private mtd awaitsDrives()->bool
    {
        return .roots.drives.isEmpty() and
               .roots.useDrives and
               .roots.isPending() and
               Time.monotonicMilliseconds() < .nextDrives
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

        .substitute = found.missing or shown != line ? shown.index : Swag.U32.Max
        let row = .visibleRow(shown)
        if row != Swag.U32.Max
        {
            .list.selectLine(row)
        }
    }

    // The current folder can come back after another one took its selection.
    private mtd revealReturned()
    {
        let selected = .list.selectedLine()
        if not selected or selected.index != .substitute
        {
            return
        }

        // A branch the reader closes and opens again shows the current folder where it stands.
        if .manualFold
        {
            .reselect()
            return
        }

        let nearest = .nearestRow(.chain.toSlice()).line
        if nearest and nearest != selected
        {
            .revealing = true
            .guiding   = .list.focusedLine() == selected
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
        if .revealing and .roots.drives.isEmpty()
        {
            .reveal()
        }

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
        else
        {
            .revealWhenVisible()
        }

        .showWhenSettled()
    }

    // Marks a branch the reader opened, with the open ones below it, to be listed at once.
    private mtd openBranch(line: *ListLine)
    {
        .openings += 1
        .entries[line.index].opened = .openings
        .reread(line)
        for child in line.lines
        {
            .entries[child!.index].probeAt = 0
            if child.expanded
            {
                .openBranch(child)
            }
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

    // Gives each idle drive its next work: the most urgent listing, then a branch to restore, then
    // the closed folders on screen. With `poll` it looks at what changed even without any of them.
    private mtd readBranches(poll = false)
    {
        if .retiring or not .isVisible()
        {
            return
        }

        var branches = .openBranches()
        for line in .drives()
        {
            .addDisk(.entries[line!.index].path)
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

            else
            {
                .planRestore(disk)
            }

            .planProbes(disk)
            let root = .rowAtPath(.drives().toSlice(), disk.root)
            disk.answered   = root != null and .entries[root.index].loaded and not .entries[root.index].doubtful
            disk.describing = not disk.described and disk.read.isEmpty()
            let hasWork = not disk.read.isEmpty() or not disk.probes.isEmpty() or disk.describing
            if hasWork or (poll and (disk.isWatching() or not disk.open.isEmpty()))
            {
                disk.start(me)
            }
        }
    }

    private mtd diskOf(root: string)->maybe *ExplorerFolderDisk
    {
        for disk in .disks where not disk!.retired and Path.equals(disk.root, root)
        {
            return disk
        }

        return null
    }

    private mtd addDisk(root: string)
    {
        if .diskOf(root)
        {
            return
        }

        let disk = .disks.addNew()
        disk.root          = root
        disk.driveList     = .roots.driveList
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
        disk.restoring  = false
        disk.watchCount = 0
        disk.wantFiles  = .showsFiles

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

    // Returns the closed row of a branch to open again, once it shows and until it was tried.
    private mtd rowToRestore(restore: *const FolderRestore)->maybe *ListLine
    {
        let line = restore.tried ? null : .rowAt(restore.path)
        return line and not line.expanded and (not line.parent or line.parent.expanded) ? line : null
    }

    private mtd planRestore(disk: *ExplorerFolderDisk)
    {
        for ref restore in .restores
        {
            let line = .rowToRestore(restore)
            if not line or not Path.equals(.entries[rootOf(line).index].path, disk.root)
            {
                continue
            }

            // Its watch opens before it is listed, as for any branch.
            restore.tried   = true
            disk.restoring  = true
            disk.read       = .entries[line.index].path
            disk.readRow    = line.index
            disk.watchCount += 1
            disk.open.insertAt(0, disk.read)
            return
        }
    }

    // Opens a branch of an earlier session now that it was read. The view stays on the selection
    // when it shows it, and otherwise on the row at its top.
    private mtd finishRestore(disk: *ExplorerFolderDisk)
    {
        let line = .rowAt(disk.read)
        if not line or
           line.index != disk.readRow or
           line.expanded or
           not disk.readable or
           not .awaitsRestore(disk.read)
        {
            return
        }

        let selected = .list.selectedLine()
        let height   = .list.lineHeight()
        let scroll   = .list.scrollWnd
        let row      = selected ? .visibleRow(selected) : Swag.U32.Max
        let top      = cast(f32, row) * height - scroll.scrollPosition().y
        let inView   = row != Swag.U32.Max and top > -height and top < .list.listView.clientRect().height

        .publishListing(line, disk)
        if line.lines.isEmpty()
        {
            return
        }

        .openings     += 1
        .entries[line.index].opened = .openings
        line.expanded = true
        .list.updateRootLines(.rootLines().toSlice())
        .explorer.refreshFoot()
        if inView
        {
            let place = cast(f32, .visibleRow(unwrap selected)) * height - top
            scroll.setScrollPos(scroll.scrollPosition().x, place)
        }
    }

    private mtd awaitsRestore(path: string)->bool
    {
        for ref restore in .restores where Path.equals(restore.path, path)
        {
            return true
        }

        return false
    }

    // Leaves closed what the reader closed: the branch at `path` and the ones below it.
    private mtd forgetRestores(path: string)
    {
        for index in reversed(.restores.count)
        {
            for folder in ancestry(.restores[index].path) where Path.equals(deref folder, path)
            {
                .restores.removeAtOrdered(index)
                break
            }
        }
    }

    // A listing settles the branch itself, and the ones below it whose folder is gone.
    private mtd settleRestores(line: *ListLine)
    {
        let path = .entries[line.index].path
        for index in reversed(.restores.count)
        {
            var below: string = ""
            let folders       = ancestry(.restores[index].path)
            for folder in folders
            {
                if not Path.equals(deref folder, path)
                {
                    below = deref folder
                    continue
                }

                if not below.count or
                   (not .rowAtPath(line.lines.toSlice(), below) and not .rowAtPath(.drives().toSlice(), below))
                {
                    .restores.removeAtOrdered(index)
                }

                break
            }
        }
    }

    private mtd requestProbes()
    {
        if .timer and not .probeTimer
        {
            .probeTimer = .addTimer(ProbeDelay)
        }
    }

    // Describes the closed folders on screen to their drive, and asks about the ones due when
    // there is nothing to list. A drive that was not read, or no longer is, is left alone.
    private mtd planProbes(disk: *ExplorerFolderDisk)
    {
        disk.probes.clear()
        disk.shown.clear()
        disk.showHidden = .explorer.window.showHiddenItems
        let root = .rowAtPath(.drives().toSlice(), disk.root)
        if not root or not .entries[root.index].loaded or .entries[root.index].doubtful
        {
            return
        }

        let first = .list.firstVisibleLineIndex()
        let last  = .list.lastVisibleLineIndex()
        if first == Swag.U32.Max or last == Swag.U32.Max
        {
            return
        }

        let now = Time.monotonicMilliseconds()
        for row in first to last
        {
            let line = unwrap .list.lineAt(row)
            if not .mayProbe(line) or rootOf(line) != root
            {
                continue
            }

            let entry = ref .entries[line.index]
            if disk.wholeDrive
            {
                disk.shown.add(entry.path)
            }

            if disk.read.isEmpty() and disk.probes.count < ProbeBatch and now >= entry.probeAt
            {
                entry.probeAt = now + .pace.probe
                disk.probes.add({path: entry.path, row: line.index})
            }
        }
    }

    // An open branch is listed instead. A link is never followed, and the way to the current
    // folder keeps its mark, as it can go through hidden folders.
    private mtd mayProbe(line: *ListLine)->bool
    {
        let entry = ref .entries[line.index]
        return line.parent != null and
               not .entries[line.index].file and
               not line.expanded and
               not entry.retry and
               not entry.link and
               not .entries[line.parent.index].doubtful and
               (not .leadsToCurrent(entry.path) or Path.equals(entry.path, .current))
    }

    private mtd finishProbes(disk: *ExplorerFolderDisk)
    {
        if disk.probes.isEmpty()
        {
            return
        }

        let now = Time.monotonicMilliseconds()
        for ref probe in disk.probes where .entries.contains(probe.row)
        {
            let entry = ref .entries[probe.row]
            let line  = .rowAt(probe.path)
            let asked = probe.answer != .None and disk.showHidden == .explorer.window.showHiddenItems
            if not asked or not line or line.index != probe.row
            {
                entry.probeAt = 0
                continue
            }

            if not .mayProbe(line)
            {
                continue
            }

            // A folder that is long to read is read again less often. Zero means that something
            // changed since the question.
            if entry.probeAt
            {
                entry.probeAt = Math.max(entry.probeAt, now + probe.elapsed * 1000)
            }

            // In doubt the mark stays: opening the folder tells.
            line.forceExpandMark = probe.answer != .Empty
            if probe.answer == .Empty and not line.lines.isEmpty()
            {
                var none: Array!{maybe *ListLine}
                .setChildren(line, none.toSlice(), line.lines.count)
            }
        }

        .list.invalidate()
    }

    // Shows the name a drive gave. One that was not asked keeps what it said before.
    private mtd finishDescription(disk: *ExplorerFolderDisk)
    {
        disk.described   = true
        disk.describedAt = Time.monotonicMilliseconds()
        let root = .rowAtPath(.drives().toSlice(), disk.root)
        if not disk.found.known or not root
        {
            return
        }

        let former = .hoverText()
        disk.volume         = disk.found
        root.itemAt(0).name = driveName(disk.root, disk.volume.label)
        .list.invalidate()
        let text = .hoverText()
        if text != former
        {
            ToolTip.show(.list.listView, .hoverPoint, text)
        }
    }

    // Returns the free space of the drive under the pointer, or nothing until it is known.
    mtd hoverText()->String
    {
        let disk = .hovered != Swag.U32.Max ? .diskOf(.entries[.hovered].path) : null
        if not disk or not disk.volume.space.capacity
        {
            return {}
        }

        let space = ref disk.volume.space
        return Format.toString(appStrings().explore_DriveSpace, displaySize(space.available), displaySize(space.capacity))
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
               not disk.restoring and
               disk.readRow == line.index and
               Path.equals(entry.path, disk.read)
            {
                listed = line
            }
        }

        for path in disk.changed
        {
            if let closed = .rowAt(deref path)
            {
                .entries[closed.index].probeAt = 0
            }
        }

        .finishProbes(disk)
        if disk.describing
        {
            .finishDescription(disk)
        }

        if disk.restoring
        {
            .finishRestore(disk)
        }

        if listed
        {
            .publishListing(listed, disk)
            .revealReturned()
        }

        .revealWhenVisible()
        .readBranches()
        .showWhenSettled()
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
            // Saving the session asks what may be remembered of a branch; the answer is known by then.
            .explorer.window.privacy.track(entry.path, disk.policy)
            if not line.parent and (not entry.loaded or entry.doubtful)
            {
                disk.described = false
            }

            entry.loaded         = true
            entry.doubtful       = false
            line.forceExpandMark = false
            .mergeFolders(line, disk.folders.toSlice())
            .settleRestores(line)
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

            let file = not folder.attributes.has(.Directory)
            var row  = known.tryFind(rowKey(name))?.value
            if row and .entries[row.index].file != file
            {
                row = null
            }

            if not row
            {
                let icon = file ? .theme().fileGlyph(name, false, .list.iconSize) : .theme().icon(.Folder, .list.iconSize)
                row = .addFolder(name, path, line, icon)
                if file
                {
                    .entries[row.index].file = true
                    row.forceExpandMark      = false
                }
            }
            else if row.itemAt(0).name.text != name
            {
                .moveFolder(row, path)
            }

            .entries[row.index].link = folder.attributes.has(.ReparsePoint)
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
        item.icon    = entry.file ? .theme().fileGlyph(item.name.text, false, .list.iconSize) : .theme().icon(.Folder, .list.iconSize)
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
        .explorer.refreshFoot()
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

    // Follows a click on `line`. `direct` is a double click or Return, which also opens a file no
    // other pane is there to show.
    private mtd openLine(line: maybe *ListLine, direct = false)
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

        if .entries[line.index].file
        {
            .explorer.openTreeFile(path, direct)
            return
        }

        .explorer.window.sendCommand!{PathOptions}(ViewerCommands.OpenPlace, {path: path})
        if let workspace = .explorer.window.workspace
        {
            discard workspace.showLinkedFolderCard(.explorer.window, path)
        }

        // Opening the current folder again moves nothing, yet its row must come back in view.
        if Path.equals(path, .current)
        {
            .manualFold = false
            .revealing  = true
            .guiding    = true
            .reveal()
        }
    }

    // Follows the pointer over the drives. The free space is asked again when it has aged.
    private mtd hoverDrive(point: Math.Point)
    {
        let row   = .list.rowAt(point)
        let line  = row < .list.lineCount() ? .list.lineAt(row) : null
        let drive = line and .drives().contains(line) ? line.index : Swag.U32.Max
        .hoverPoint = point
        if drive == .hovered
        {
            return
        }

        .hovered = drive
        ToolTip.hide(.list.listView)
        let disk = drive != Swag.U32.Max ? .diskOf(.entries[drive].path) : null
        if not disk
        {
            return
        }

        ToolTip.show(.list.listView, point, .hoverText())
        if Time.monotonicMilliseconds() - disk.describedAt >= SpaceLifetime
        {
            disk.described = false
            .readBranches()
        }
    }

    // Returns the gap of the pinned section nearest to `point`, from the one above its first row to
    // the one below its last, or `Swag.U64.Max` outside the section.
    private mtd pinGapAt(point: Math.Point)->u64
    {
        let view = .list.listView
        let pins = ref .sections[cast(u32, ViewerHomePlaceGroup.Pinned)].places
        if pins.isEmpty() or not view.surfaceRect().contains(point)
        {
            return Swag.U64.Max
        }

        let first  = .visibleRow(unwrap pins[0])
        let height = .list.lineHeight()
        let offset = view.surfaceToLocal(point).y + .list.scrollWnd.scrollPosition().y - cast(f32, first) * height
        return first == Swag.U32.Max or offset < 0 or offset > pins.count * height ? Swag.U64.Max : cast(u64, Math.round(offset / height))
    }

    // Returns the place of the pressed pin in its section, or `Swag.U64.Max` when none is pressed.
    private mtd pressedPin()->u64
    {
        for line, index in .sections[cast(u32, ViewerHomePlaceGroup.Pinned)].places where line!.index == .pressed
        {
            return index
        }

        return Swag.U64.Max
    }

    // Moves the drop mark with the pointer once it left the place where it pressed a pin.
    private mtd dragPin(evt: *MouseEvent)->bool
    {
        let view = .list.listView
        if view.mouseCapture() != view
        {
            if .dragging
            {
                .endPinDrag()
            }

            return false
        }

        if not .dragging
        {
            if not .app().mouse.isButtonPressed(.Left) or not view.exceedsDragThreshold(.dragOrigin, evt.surfacePos)
            {
                return false
            }

            // Escape has to reach the tree, whichever cell had the keyboard.
            .dragging = true
            .list.setFocus()
            ToolTip.hide(view)
        }

        // The gaps on both sides of the pin would leave it where it is.
        let pins = ref .sections[cast(u32, ViewerHomePlaceGroup.Pinned)].places
        let from = .pressedPin()
        let gap  = .pinGapAt(evt.surfacePos)
        if from == Swag.U64.Max or gap == Swag.U64.Max or gap == from or gap == from + 1
        {
            .list.clearDropMark()
            return true
        }

        let last = gap == pins.count
        .list.setDropMark(.visibleRow(unwrap pins[last ? gap - 1 : gap]), last ? .After : .Before)
        return true
    }

    private mtd dropPin(point: Math.Point)
    {
        let pins = ref .sections[cast(u32, ViewerHomePlaceGroup.Pinned)].places
        let from = .pressedPin()
        let gap  = .pinGapAt(point)
        .endPinDrag()
        if from == Swag.U64.Max or gap == Swag.U64.Max
        {
            return
        }

        let window = .explorer.window
        let target = .entries[pins[gap > from ? gap - 1 : gap]!.index].path
        let path   = .entries[pins[from]!.index].path
        let index  = window.pinnedFolderIndex(target)
        if index != Swag.U64.Max
        {
            window.sendCommand!{PinPlaceOptions}(ViewerCommands.MovePinTo, {path: path, position: index + 1})
        }
    }

    private mtd endPinDrag()
    {
        .dragging = false
        .pressed  = Swag.U32.Max
        .list.clearDropMark()
        if .list.listView.mouseCapture() == .list.listView
        {
            .list.listView.releaseMouse()
        }
    }

    // Drags the pressed row out as a file or a folder. A pin reorders its section while the pointer
    // stays over the tree.
    private mtd dragRow(evt: *MouseEvent)->bool
    {
        let view = .list.listView
        if .dragPath.isEmpty()
        {
            return false
        }

        if view.mouseCapture() != view or not .app().mouse.isButtonPressed(.Left)
        {
            .dragPath.clear()
            return false
        }

        if not view.exceedsDragThreshold(.dragOrigin, evt.surfacePos) or
           .pressedPin() != Swag.U64.Max and
           view.surfaceRect().contains(evt.surfacePos)
        {
            return false
        }

        let path = #move .dragPath
        .endPinDrag()
        .explorer.dragPlace(view, path)
        return true
    }

    // Reads the mouse before the list, which would select what is pressed. Returns whether the
    // event stops here.
    private mtd handleMouse(evt: *MouseEvent)->bool
    {
        // Nobody can aim at rows that do not show yet.
        if .arriving
        {
            return true
        }

        if evt.kind == .Move
        {
            if .dragRow(evt) or .dragPin(evt)
            {
                return true
            }

            .hoverDrive(evt.surfacePos)
            return false
        }

        if evt.kind == .Leave
        {
            .hovered = Swag.U32.Max
            return false
        }

        let press   = evt.kind == .Pressed
        let release = evt.kind == .Released
        if release
        {
            .dragPath.clear()
        }

        if release and evt.button == .Left and .list.listView.mouseCapture() == .list.listView
        {
            .list.listView.releaseMouse()
            if .dragging
            {
                .dropPin(evt.surfacePos)
                return true
            }
        }

        if not press and not release and evt.kind != .DoubleClick
        {
            return false
        }

        let row  = .list.rowAt(evt.surfacePos)
        let line = row < .list.lineCount() ? .list.lineAt(row) : null
        switch evt.button
        {
        case .Left where line:
            return .handleClick(evt, unwrap line, row)

        case .Middle:
            if release and line
            {
                .explorer.openPathInNewTab(.entries[line.index].path)
            }

            return true

        case .Right:

            // The button gives up moving a pin, and its release then opens no menu.
            if press
            {
                .menuHeld = .dragging
                if .dragging
                {
                    .endPinDrag()
                }
            }
            else if release and not .menuHeld
            {
                let pinned = .sections[cast(u32, ViewerHomePlaceGroup.Pinned)].places.contains(line)
                .showContextMenu(evt.surfacePos, line ? .entries[line.index].path.toString() : "", line and pinned)
            }

            return true

        default:
            return false
        }
    }

    // A click opens the folder and a double click also folds it. The mark folds on its own.
    private mtd handleClick(evt: *MouseEvent, line: *ListLine, row: u32)->bool
    {
        let x    = .list.listView.surfaceToLocal(evt.surfacePos).x
        let text = .list.cellTextRect(row, 0)
        let body = not line.canExpand() or x >= text.x - .list.iconSize - .themeMetrics().iconText_Margin
        switch evt.kind
        {
        case .Pressed:
            .pressed = body and evt.modifiers == .None ? line.index : Swag.U32.Max
            .clicked = Swag.U32.Max

            // A row with a place can be dragged out once the pointer leaves where it was pressed.
            let entry = ref .entries[line.index]
            .dragPath.clear()
            if body and evt.modifiers == .None and not entry.retry and not entry.path.isEmpty()
            {
                .dragPath   = entry.path
                .dragOrigin = evt.surfacePos
                .list.listView.captureMouse()
            }

            // The list selects what is pressed, which only a folder in its own place may be.
            if .holdsSelection(line)
            {
                return false
            }

            .list.setFocusedIndex(row, ensureVisible: false)
            if .pressedPin() != Swag.U64.Max
            {
                .dragOrigin = evt.surfacePos
                .list.listView.captureMouse()
            }

            return true

        case .DoubleClick:

            // The first click may have moved another row under the pointer.
            if body and .clicked == line.index
            {
                if .entries[line.index].file
                {
                    .openLine(line, direct: true)
                }
                else
                {
                    .list.toggleExpand(line)
                }
            }

            .clicked = Swag.U32.Max
            return body

        default:
            if body and .pressed == line.index
            {
                .clicked = line.index
                .openLine(line)
            }

            .pressed = Swag.U32.Max
            return true
        }
    }

    private mtd showContextMenu(position: Math.Point, path: string, pinned: bool)
    {
        let window = .explorer.window
        let row    = path.count ? .rowAt(path) : null
        let folder = not row or not .entries[row.index].file
        let menu   = path.count ? window.createLocationMenu(path, directory: folder) : MenuCtrl.createPopup(window, owner: window)
        if pinned
        {
            window.addPinOrderActions(menu, path)
        }

        if path.count
        {
            menu.addSeparator()
        }

        menu.addItem(ViewerCommands.CollapseAll)
        menu.addItem(ViewerCommands.Refresh)
        discard menu.doModal(position, autoDestroy: true)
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

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        evt.accepted = false
        if evt.kind == .ThemeChanged
        {
            .applyRowHeight()
        }
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if .arrivalTimer and evt.timer == .arrivalTimer
        {
            .finishArrival()
            return
        }

        if .probeTimer and evt.timer == .probeTimer
        {
            .stopTimer(ref .probeTimer)
            .readBranches()
            return
        }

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
