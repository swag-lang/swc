#global internal

using Core, Gui, Pixel

private struct FolderTreeEntry
{
    path:             String
    loaded:           bool
    specialDirectory: Env.SpecialDirectory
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
    using wnd: Wnd
    late explorer: *Explorer
    late list:     *ListCtrl

    private roots:        ViewerHomeFolders
    private entries:      Array!{FolderTreeEntry}
    private sections:     [FolderTreePlaceGroups.count] FolderTreeSection
    private current:      String
    private confirmed:    bool
    private manualFold:   bool
    private revealing:    bool
    private updatingRows: bool
    private pressed:      maybe *ListLine
    private queued:       Array!{*ListLine}
    private pending:      maybe *ListLine
    private scan:         Viewer.BackgroundLoad!{Array!{File.FileInfo}}
    private executor:     Swag.Executor
    private retiring:     bool
}

impl ExplorerFolderTree
{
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
            .sigExpanded += func|tree|(_, line) { tree.enqueue(line) }
            .sigCollapsed += func|tree|(_, _)
            {
                if not tree.updatingRows
                {
                    tree.revealing = false
                    tree.manualFold = true
                }
            }

            .sigKeyPressed += func|tree|(_, evt)
            {
                if evt.key == .Return and evt.modifiers == .None
                {
                    tree.openLine(tree.list.focusedLine())
                    evt.accepted = true
                }
            }

            .sigRightClicked += func|tree|(_, point) { tree.showContextMenu(tree.list.listView.localToSurface(point)) }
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
        .roots.useDrives        = history.home.useDrives
        .roots.useSystemPlaces  = history.home.useSystemPlaces
        .roots.pinned           = history.pinnedFolders
        .roots.recent           = history.exploredFolders
        if not history.systemPlaces.isEmpty()
        {
            .roots.system = history.systemPlaces
        }

        if not .roots.started and (.roots.useDrives or (.roots.useSystemPlaces and .roots.system.isEmpty()))
        {
            .roots.startDiscovery(me)
        }
        else
        {
            .roots.collectPlaces()
        }

        .buildRoots()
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
                line.setItem(0, label, .theme().icon(.Folder, .list.iconSize))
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
            .manualFold = false
        }
        else if .confirmed == confirmed or .manualFold
        {
            return
        }

        .confirmed = confirmed
        .revealing = true
        .reveal()
    }

    mtd revealWhenVisible()
    {
        if .isVisible() and .revealing
        {
            .reveal()
        }
    }

    mtd cancelForRetirement()
    {
        .retiring = true
        .roots.task.cancel()
        .scan.task.cancel()
    }

    mtd hasPendingWork()->bool => .roots.isPending() or .scan.isPending()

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
        return result
    }

    private mtd addLine(name: string, parent: maybe *ListLine = null, path: string = "", icon: Icon = {},
                        specialDirectory = Env.SpecialDirectory.Temp, shortcut = false)->*ListLine
    {
        let line    = .list.createLine(name, icon, parent)
        let expands = path.count != 0 and not shortcut
        .entries.add({path: path, loaded: not expands, specialDirectory: specialDirectory})
        line.forceExpandMark = expands
        return line
    }

    private mtd addPlace(kind: ViewerHomePlaceGroup, name, path: string, icon: Icon,
                         specialDirectory = Env.SpecialDirectory.Temp)->*ListLine
    {
        let section = ref .sections[cast(u32, kind)]
        if not section.heading
        {
            section.heading = .list.createSectionHeading(ViewerHome.groupName(kind))
            .entries.add({loaded: true})
        }

        let line = .addLine(name, path: path, icon: icon, specialDirectory: specialDirectory, shortcut: kind == .Recent)
        section.places.add(line)
        return line
    }

    private mtd addDriveRoot(path: string)->*ListLine
    {
        return .addPlace(.Drives, path, path, .theme().icon(.Folder, .list.iconSize))
    }

    private mtd buildRoots(fallbackDrive: string = "")
    {
        .pending = null
        .pressed = null
        .queued.clear()
        .scan.task.cancel()
        .list.clear()
        .entries.clear()
        for ref section in .sections
        {
            section.heading = null
            section.places.clear()
        }

        var recentCount: u64
        for ref place in .roots.found
        {
            if place.group == .Recent
            {
                if recentCount == 0 and fallbackDrive.count
                {
                    discard .addDriveRoot(fallbackDrive)
                }

                if recentCount == ViewerHomeFolders.MaxRecent
                {
                    break
                }

                recentCount += 1
            }

            let path  = folderTreePath(place.folder)
            let label = ViewerHomePlace.systemLabel(place.specialDirectory)
            let name  = label.count ? label : (Path.fileName(path) orelse path.toString())
            let icon  = .theme().icon(place.pinned ? .StarFilled : .Folder, .list.iconSize)
            discard .addPlace(place.group, name, path, icon, place.specialDirectory)
        }

        .list.computeLayout()
        .revealing = true
        .manualFold = false
        .reveal()
    }

    private mtd rowAtPath(rows: [..] const maybe *ListLine, path: string)->maybe *ListLine
    {
        for row in rows where Path.equals(.entries[row!.index].path, path)
        {
            return row
        }

        return null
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

        var ancestors: Array!{String}
        var path = .current.toString()
        while path.count
        {
            ancestors.add(path)
            path = Path.directoryName(path) orelse ""
        }

        // Find the closest navigable root. Recent folders are shortcuts into these branches.
        var line: maybe *ListLine
        var depth: u64
        for ref ancestor, index in ancestors
        {
            for kind in [ViewerHomePlaceGroup.Pinned, .Folders, .Drives]
            {
                let places = ref .sections[cast(u32, kind)].places
                line = .rowAtPath(places.toSlice(), deref ancestor)
                if line
                {
                    break
                }
            }

            if line
            {
                depth = index
                break
            }
        }

        if not line
        {
            let root = ancestors.back()
            if .sections[cast(u32, ViewerHomePlaceGroup.Recent)].heading
            {
                // Insert a directly opened volume above Recent when enumeration did not supply it.
                .buildRoots(root)
                return
            }

            line  = .addDriveRoot(root)
            depth = ancestors.count - 1
        }

        var selected: *ListLine = line
        while depth
        {
            .list.expand(selected)
            let childPath = ancestors[depth - 1].toString()
            var child = .rowAtPath(selected.lines.toSlice(), childPath)
            if not child and .confirmed and .entries[selected.index].loaded
            {
                // The Explorer may have opened a folder created after this branch was read.
                .updatingRows = true
                .list.collapse(selected)
                child = .addLine(Path.fileName(childPath) orelse childPath, selected, childPath, .theme().icon(.Folder, .list.iconSize))
                .list.expand(selected)
                .updatingRows = false
            }

            if not child
            {
                break
            }

            selected = child
            depth -= 1
        }

        for row in .list.lineCount() where .list.lineAt(cast(u32, row)) == selected
        {
            let index = cast(u32, row)
            .list.selectLine(index)
            .list.setFocusedIndex(index, ensureVisible: false)
            .list.ensureVisibleLine(index)
            break
        }

        .revealing = depth != 0 and not .entries[selected.index].loaded
    }

    private mtd enqueue(line: *ListLine)
    {
        if .entries[line.index].loaded or .pending == line or .queued.contains(line) or .retiring
        {
            return
        }

        .queued.add(line)
        .startNextScan()
    }

    private mtd startNextScan()
    {
        if .scan.started or .retiring
        {
            return
        }

        while not .queued.isEmpty()
        {
            let line = .queued[0]
            .queued.removeAtOrdered(0)
            if not line.expanded
            {
                continue
            }

            if not .executor.isStarted()
            {
                .executor.start(.Background)
            }

            .pending = line
            .scan.fileName = .entries[line.index].path
            let scan = ref .scan
            .scan.start(func|scan|()->Array!{File.FileInfo} fail
            {
                var folders = try Directory.enumerate(scan.fileName, {wantFiles: false})
                folders.sort(func(a, b)->s32 { return Text.compareNames(a.fullName, b.fullName) })
                return #move folders
            }, me, executor: ref .executor)
            return
        }
    }

    private mtd finishScan()
    {
        var folders: Array!{File.FileInfo}
        let reason = .scan.finish(ref folders)
        let line   = .pending
        .pending   = null
        if not line or .retiring
        {
            .startNextScan()
            return
        }

        .updatingRows = true
        let expanded = line.expanded
        if expanded
        {
            .list.collapse(line)
        }

        .entries[line.index].loaded = true
        line.forceExpandMark = false
        for ref folder in folders
        {
            let name = Path.fileName(folder.fullName) orelse folder.fullName.toString()
            discard .addLine(name, line, folderTreePath(folder.fullName), .theme().icon(.Folder, .list.iconSize))
        }

        if not reason.isEmpty()
        {
            line.itemAt(0).colorFg = .themeColors().faintText
        }

        if expanded
        {
            .list.expand(line)
        }

        .updatingRows = false
        .revealWhenVisible()
        .list.invalidate()
        .startNextScan()
    }

    private mtd openLine(line: maybe *ListLine)
    {
        if not line
        {
            return
        }

        let path = .entries[line.index].path.toString()
        if path.count
        {
            let argument = Format.toString("--path=%", path)
            .explorer.window.sendCommandEvent(ViewerCommands.OpenPlace, [argument.toString()])
        }
    }

    private mtd openClickedFolder(evt: *MouseEvent)->bool
    {
        if evt.button != .Left or (evt.kind != .Pressed and evt.kind != .Released)
        {
            return false
        }

        let row  = .list.rowAt(evt.surfacePos)
        if row >= .list.lineCount()
        {
            .pressed = null
            return false
        }

        let line = .list.lineAt(row)
        let x    = .list.listView.surfaceToLocal(evt.surfacePos).x
        let text = .list.cellTextRect(row, 0)
        let body = line != null and x >= text.x - .list.iconSize - .themeMetrics().iconText_Margin
        if evt.kind == .Pressed
        {
            .pressed = body and evt.modifiers == .None ? line : null
            return false
        }

        let pressed = .pressed
        .pressed = null
        if body and pressed == line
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
                .explorer.window.showLocationMenu(path, position, directory: true, place: true)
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
            .roots.wait()
            .roots.finishDiscovery()
            if not .retiring
            {
                let history = .explorer.window.historyWindow()
                if history.systemPlaces.isEmpty()
                {
                    history.systemPlaces = .roots.system
                }

                .buildRoots()
            }
        }
        else if .scan.claim(evt)
        {
            .finishScan()
        }
        else
        {
            evt.accepted = false
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .cancelForRetirement()
        .roots.wait()
        .roots.executor.close()
        if .scan.started
        {
            .scan.task.wait()
        }

        .executor.close()
    }

}
