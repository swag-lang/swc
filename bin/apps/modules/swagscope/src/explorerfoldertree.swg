#global internal

using Core, Gui, Pixel

private struct FolderTreeEntry
{
    path:   String
    loaded: bool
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
    using wnd:     Wnd
    late explorer: *Explorer
    late list:     *ListCtrl

    private roots:         ViewerHomeFolders
    private entries:       Array!{FolderTreeEntry}
    private sections:      [FolderTreePlaceGroups.count] FolderTreeSection
    private current:       String
    private fallbackDrive: String
    private confirmed:     bool
    private manualFold:    bool
    private revealing:     bool
    private updatingRows:  bool
    private pressed:       maybe *ListLine
    private queued:        Array!{*ListLine}
    private pending:       maybe *ListLine
    private scan:          Viewer.BackgroundLoad!{Array!{File.FileInfo}}
    private executor:      Swag.Executor
    private retiring:      bool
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
            .sigExpanded += func|tree|(_, line)
            {
                tree.enqueue(line)
            }

            .sigCollapsed += func|tree|(_, _)
            {
                if not tree.updatingRows
                {
                    tree.revealing  = false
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
            .roots.startDiscovery(me)
        }
        else
        {
            .roots.collectPlaces()
        }

        .buildRoots()
    }

    // Reads the tree again under a new choice of hidden items. The branch the Explorer stands in
    // opens again; the others are read when they are next opened.
    mtd refreshHidden()
    {
        if .retiring
        {
            return
        }

        .pressed = null
        .pending = null
        .scan.task.cancel()
        .queued.clear()
        for ref entry in .entries
        {
            deref entry = {}
        }

        for ref section in .sections
        {
            deref section = {}
        }

        .list.updateRootLines([])
        .manualFold = false
        .revealing  = not .current.isEmpty()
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
                line.setItem(0, label, line.itemAt(0).icon)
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

    private mtd addLine(name: string, parent: maybe *ListLine = null, path: string = "", icon: Icon = {}, specialDirectory = Env.SpecialDirectory.Temp, shortcut = false)->*ListLine
    {
        let line    = .list.createLine(name, icon, parent)
        let expands = path.count != 0 and not shortcut
        .entries.add({path: path, loaded: not expands, specialDirectory: specialDirectory})
        line.forceExpandMark = expands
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
                .entries.add({loaded: true})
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

        let line = .addLine(name, path: path, icon: icon, specialDirectory: place.specialDirectory, shortcut: place.group == .Recent)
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
        .entries[line.index] = {}
        for child in line.lines
        {
            .forgetBranch(unwrap child)
        }
    }

    private mtd buildRoots()
    {
        let selected     = .list.selectedLine()
        let focused      = .list.focusedLine()
        let previousPath = selected ? .entries[selected.index].path : String{}
        var sections: [FolderTreePlaceGroups.count] FolderTreeSection
        var roots:    Array!{maybe *ListLine}
        var fallback     = ViewerHomePlace{folder: .fallbackDrive, group: .Drives}
        for ref place in .roots.found where place.group == .Drives and Path.equals(place.folder, fallback.folder)
        {
            fallback.folder.clear()
            break
        }

        var recentCount: u64
        for ref place in .roots.found
        {
            if place.group == .Recent
            {
                if not fallback.folder.isEmpty()
                {
                    .addRoot(ref fallback, ref sections[cast(u32, ViewerHomePlaceGroup.Drives)], ref roots)
                    fallback.folder.clear()
                }

                if recentCount == ViewerHomeFolders.MaxRecent
                {
                    break
                }

                recentCount += 1
            }

            .addRoot(place, ref sections[cast(u32, place.group)], ref roots)
        }

        if not fallback.folder.isEmpty()
        {
            .addRoot(ref fallback, ref sections[cast(u32, ViewerHomePlaceGroup.Drives)], ref roots)
        }

        // Retiring a row also retires work that was meant to populate its branch.
        .pressed = null
        if .pending and not roots.contains(rootOf(.pending))
        {
            .pending = null
            .scan.task.cancel()
        }

        for index in reversed(.queued.count)
        {
            if not roots.contains(rootOf(.queued[index]))
            {
                .queued.removeAtOrdered(index)
            }
        }

        for ref section in .sections
        {
            if section.heading and not roots.contains(section.heading)
            {
                .entries[section.heading.index] = {}
            }

            for line in section.places where not roots.contains(line)
            {
                .forgetBranch(unwrap line)
            }
        }

        .sections = #move sections
        .list.updateRootLines(roots.toSlice())

        if not .list.selectedLine() and not previousPath.isEmpty()
        {
            for index in .list.lineCount() where Path.equals(.entries[.list.lineAt(index)!.index].path, previousPath)
            {
                .list.selectLine(index)
                if focused == selected
                {
                    .list.setFocusedIndex(index, ensureVisible: false)
                }

                break
            }

            .revealing = not .list.selectedLine() and not .current.isEmpty() and not .manualFold
        }

        if .revealing
        {
            .reveal()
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
        var line:  maybe *ListLine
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
            if not Path.equals(.fallbackDrive, root)
            {
                // A directly opened volume can arrive before drive discovery.
                .fallbackDrive = root
                .buildRoots()
            }

            return
        }

        var selected: *ListLine = line
        while depth
        {
            .list.expand(selected)
            let childPath = ancestors[depth - 1].toString()
            var child     = .rowAtPath(selected.lines.toSlice(), childPath)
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
            depth    -= 1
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

            .pending       = line
            .scan.fileName = .entries[line.index].path
            let scan = ref .scan
            .scan.start(func|scan|()->Array!{File.FileInfo} fail
            {
                var folders = try Directory.enumerate(scan.fileName, {wantFiles: false})
                folders.sort(func(a, b)->s32 { return Text.compareNames(a.fullName, b.fullName) })
                return #move folders
            },
                        me,
                        executor: ref .executor)
            return
        }
    }

    private mtd finishScan()
    {
        var folders: Array!{File.FileInfo}
        let reason = .scan.finish(ref folders)
        let line   = .pending
        .pending = null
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
        line.forceExpandMark        = false
        for ref folder in folders
        {
            let name   = Path.fileName(folder.fullName) orelse folder.fullName.toString()
            let path   = folderTreePath(folder.fullName)
            let hidden = explorerHiddenName(name, cast(u64, folder.attributes))

            // The branch the Explorer stands in stays whole, hidden folders included.
            if hidden and
               not .explorer.window.showHiddenItems and
               not Path.equals(path, .current) and
               not Utf8.startsWith(.current, Path.combine(path, ""))
            {
                continue
            }

            let added = .addLine(name, line, path, .theme().icon(.Folder, .list.iconSize))
            if hidden
            {
                let item  = added.itemAt(0)
                let faint = .themeColors().faintText
                item.colorFg    = faint
                item.icon.color = faint
            }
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

        let row = .list.rowAt(evt.surfacePos)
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
