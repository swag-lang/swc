#global internal

using Core, Gui, Pixel

private struct FolderTreeEntry
{
    path:   String
    loaded: bool
}

// The tree presentation of an Explorer uses the shared list for its row hierarchy
// and loads the children of expanded branches on demand.
struct ExplorerFolderTree
{
    using wnd: Wnd
    late explorer: *Explorer
    late list:     *ListCtrl

    private roots:        ViewerHomeFolders
    private entries:      Array!{FolderTreeEntry}
    private favorites:    maybe *ListLine
    private drives:       maybe *ListLine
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

        .roots.allPlaces = true
        .roots.useDrives = .explorer.window.historyWindow().home.useDrives
        .roots.pinned    = .explorer.window.historyWindow().pinnedFolders
        if .roots.useDrives and not .roots.started
        {
            .roots.startDiscovery(me)
        }
        else
        {
            .roots.collectPlaces()
        }

        .buildRoots()
    }

    mtd refreshPins()
    {
        if .retiring
        {
            return
        }

        let pins = ref .explorer.window.historyWindow().pinnedFolders
        if Slice.equals(pins.toSlice(), .roots.pinned.toSlice())
        {
            return
        }

        .roots.pinned = deref pins
        .roots.collectPlaces()
        .buildRoots()
    }

    mtd retranslate()
    {
        .favorites?.setItem(0, appStrings().home_Pinned)
        .drives?.setItem(0, appStrings().home_Drives)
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

    mtd hasPendingWork()->bool => (.roots.started and not .roots.isDone()) or (.scan.started and not .scan.isDone())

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

    private mtd addLine(name: string, parent: maybe *ListLine = null, path: string = "", icon: Icon = {})->*ListLine
    {
        let line = .list.createLine(name, icon, parent)
        .entries.add({path: path, loaded: path.count == 0})
        line.forceExpandMark = path.count != 0
        return line
    }

    private mtd buildRoots()
    {
        .pending = null
        .pressed = null
        .queued.clear()
        .scan.task.cancel()
        .list.clear()
        .entries.clear()
        .favorites = null
        if not .roots.pinned.isEmpty()
        {
            .favorites = .addLine(appStrings().home_Pinned)
        }

        .drives = null
        for ref place in .roots.found where place.group == .Pinned or place.group == .Drives
        {
            if place.group == .Drives and not .drives
            {
                .drives = .addLine(appStrings().home_Drives)
            }

            let path   = folderTreePath(place.folder)
            let name   = Path.fileName(path) orelse path.toString()
            let parent = place.group == .Pinned ? .favorites : .drives
            let icon   = .theme().icon(place.group == .Pinned ? .StarFilled : .Folder, .list.iconSize)
            discard .addLine(name, parent, path, icon)
        }

        if .favorites
        {
            .list.expand(.favorites)
        }

        if .drives
        {
            .list.expand(.drives)
        }

        .list.computeLayout()
        .revealing = true
        .manualFold = false
        .reveal()
    }

    private mtd childAtPath(parent: maybe *ListLine, path: string)->maybe *ListLine
    {
        if parent
        {
            for child in parent.lines where Path.equals(.entries[child!.index].path, path)
            {
                return child
            }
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

        // Prefer the nearest pinned folder, then the matching drive. A share reached
        // directly may have a root that the system's drive enumeration never returns.
        var line: maybe *ListLine
        var depth: u64
        for ref ancestor, index in ancestors
        {
            let favorite = .childAtPath(.favorites, deref ancestor)
            let drive    = .childAtPath(.drives, deref ancestor)
            line = favorite orelse drive
            if line
            {
                depth = index
                break
            }
        }

        if not line
        {
            if not .drives
            {
                .drives = .addLine(appStrings().home_Drives)
            }

            let root  = ancestors.back()
            let group = .drives
            .updatingRows = true
            .list.collapse(group)
            line  = .addLine(root, group, root, .theme().icon(.Folder, .list.iconSize))
            depth = ancestors.count - 1
            .updatingRows = false
        }

        var selected: *ListLine = line
        .list.expand(unwrap selected.parent)
        while depth
        {
            .list.expand(selected)
            let childPath = ancestors[depth - 1].toString()
            var child = .childAtPath(selected, childPath)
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
