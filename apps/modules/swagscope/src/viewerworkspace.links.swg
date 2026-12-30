#global internal

using Core, Gui

// A pane follows at most one other pane, named by identity so that moving panes around keeps
// every link. Several panes may follow the same one.
impl ViewerScene
{
    mtd paneId(index: u64)->u64
    {
        let view = ref .views[index]
        if not view.paneId
        {
            .lastPaneId += 1
            view.paneId = .lastPaneId
        }

        return view.paneId
    }

    // Returns the view `index` follows, or `Swag.U64.Max`.
    mtd const sourceOf(index: u64)->u64
    {
        let id = .views[index].follows
        for view, source in .views where id and view.paneId == id
        {
            return source
        }

        return Swag.U64.Max
    }

    // Tells whether `index` follows `source`, directly or through other panes.
    mtd const followsPane(index, source: u64)->bool
    {
        var current = index
        for _ in .views.count
        {
            current = .sourceOf(current)
            if current == Swag.U64.Max
            {
                return false
            }

            if current == source
            {
                return true
            }
        }

        return false
    }

    // Tells whether `source` can drive `index`: a pane that browses drives a listing or a reader.
    // A tree shows its own folders and follows nothing.
    mtd const canDrive(source, index: u64)->bool
    {
        return source != index and
               .views[source].isBrowsing() and
               not .views[index].showsTree() and
               not .followsPane(source, index)
    }

    // Returns the view whose choices `index` shows now, or `Swag.U64.Max`. A source leads one
    // listing and one reader: the first of each kind that follows it.
    mtd const drivingView(index: u64)->u64
    {
        let source = .sourceOf(index)
        if source == Swag.U64.Max or not .canDrive(source, index)
        {
            return Swag.U64.Max
        }

        let rival = .followerOf(source, .views[index].isBrowsing())
        return rival == index ? source : Swag.U64.Max
    }

    // Returns the listing, or else the reader, that `source` leads, or `Swag.U64.Max`.
    mtd const followerOf(source: u64, listing: bool)->u64
    {
        for view, index in .views where .sourceOf(index) == source and
                                        not view.showsTree() and
                                        view.isBrowsing() == listing
        {
            return index
        }

        return Swag.U64.Max
    }

    // Links `index` to `source` in place of the pane of the same kind it led.
    mtd followInstead(index, source: u64)->bool
    {
        if source != Swag.U64.Max
        {
            let rival = .followerOf(source, .views[index].isBrowsing())
            if rival != Swag.U64.Max and rival != index and .canDrive(source, index)
            {
                .views[rival].follows = 0
            }
        }

        return .follow(index, source)
    }

    // Links `index` to `source`; `Swag.U64.Max` cuts its link. A link that would make a pane
    // follow itself is refused.
    mtd follow(index, source: u64)->bool
    {
        if source == Swag.U64.Max
        {
            .views[index].follows = 0
            return true
        }

        if index == source or .followsPane(source, index)
        {
            return false
        }

        .views[index].follows = .paneId(source)
        return true
    }

    mtd const hasLinks()->bool
    {
        for _, index in .views where .sourceOf(index) != Swag.U64.Max
        {
            return true
        }

        return false
    }

    // Tells whether the links between the panes are in use, whatever else the tab links.
    mtd const keepsPaneLinks()->bool => .linked and .links.explorer and .hasLinks()

    mtd cutLinks()
    {
        for ref view in .views
        {
            view.follows = 0
        }
    }

    // Hands the followers of a closing pane over to what it was following itself.
    mtd releaseFollowers(index: u64)
    {
        let id = .views[index].paneId
        if not id
        {
            return
        }

        for ref view in .views where view.follows == id
        {
            view.follows = .views[index].follows
        }
    }

    // Links the panes of a row by their places: each browsing pane drives the browsing pane in the
    // next cell, and the last one drives every pane that reads a file.
    mtd deriveFollows()
    {
        .cutLinks()
        var last = Swag.U64.Max
        for cell in .cellCount()
        {
            let index = .viewInCell(cell)
            if index == Swag.U64.Max or not .views[index].isBrowsing()
            {
                continue
            }

            if last != Swag.U64.Max and not .views[index].showsTree()
            {
                discard .follow(index, last)
            }

            last = index
        }

        if last == Swag.U64.Max
        {
            return
        }

        // One reader shows what is chosen there: the nearest one down the row.
        let first = .cellOf(last)
        for distance in 1 until .cellCount()
        {
            let index = .viewInCell((first + distance) % .cellCount())
            if index != Swag.U64.Max and not .views[index].isBrowsing()
            {
                discard .follow(index, last)
                return
            }
        }
    }
}

impl ViewerWorkspace
{
    // The folder an Explorer setup starts from: the current Explorer location or a lone file's folder.
    mtd explorerSetupFolder()->maybe string
    {
        let scene = .scene()
        if not scene
        {
            if not .primary.isExploring()
            {
                return null
            }

            let explorer = .primary.explorer
            if not explorer
            {
                return null
            }

            if explorer.showingPlaces()
            {
                return ""
            }

            return explorer.listing.path.isEmpty() ? explorer.requested : explorer.listing.path
        }

        if scene.views.count != 1
        {
            return null
        }

        let document = scene.views[0].document
        if not document
        {
            return null
        }

        if document.isExploring()
        {
            let explorer = document.explorer
            if not explorer
            {
                return null
            }

            if explorer.showingPlaces()
            {
                return ""
            }

            return explorer.listing.path.isEmpty() ? explorer.requested : explorer.listing.path
        }

        if document.currentFile.isEmpty() or not document.pendingFile.isEmpty()
        {
            return null
        }

        return Path.directoryName(document.currentFile)
    }

    mtd canOpenExplorerSetup()->bool
    {
        let scene = .scene()
        return (scene and scene.views.isEmpty()) or .explorerSetupFolder() != null
    }

    mtd explorerSetupsHidden()->bool => not .canOpenExplorerSetup()

    // A setup is nothing but a generic layout, its cells and the Explorer links set in one go: the
    // Explorers fill the first cells, the content fills the one after them, and the scene is linked
    // so that a file chosen in any Explorer opens in that content cell.
    mtd openExplorerSetup(explorers: u64, keepContentActive = false)->bool
    {
        .adoptExplorerTab()
        let scene = .scene()
        if not scene
        {
            return false
        }

        let directory    = .explorerSetupFolder()
        let soloExplorer = scene.views.count == 1 and
                           (scene.views[0].document?.isExploring() orelse false)
        var folder: String
        if directory
        {
            folder = String.from(directory)
        }
        else if scene.views.isEmpty()
        {
            folder = .primary.selectExplorerFolder()
            if folder.isEmpty()
            {
                return true
            }
        }
        else if not (soloExplorer and scene.views[0].showsPlaces())
        {
            return false
        }

        .dismissVacancy()
        .stopDividerDrags()
        scene.layout         = explorers == 1 ? .SideBySide : .Columns3
        scene.maximized      = false
        scene.linked         = true
        scene.links.explorer = true

        if scene.views.isEmpty()
        {
            for cell in explorers
            {
                .focusVacancy(cell)
                let explorer = unwrap .vacancy
                explorer.openExplorer(folder)
            }

            .focusVacancy(explorers)
            .fillVacancy(unwrap .vacancy, "")
        }
        else
        {
            if soloExplorer and explorers == 2
            {
                .focusVacancy(1)
                let explorer = unwrap .vacancy
                explorer.openExplorer(folder)
            }

            if soloExplorer
            {
                .focusVacancy(explorers)
                .fillVacancy(unwrap .vacancy, "")
            }
            else
            {
                scene.views[0].cellPlusOne = explorers + 1
                for cell in explorers
                {
                    .focusVacancy(cell)
                    let explorer = unwrap .vacancy
                    explorer.openExplorer(folder)
                }
            }
        }

        scene.active = scene.viewInCell(keepContentActive ? explorers : 0)
        scene.deriveFollows()
        .showScene()
        catch .primary.saveState()
        return true
    }

    mtd folderTreeWindow()->maybe *ViewerWindow
    {
        let scene = .scene()
        if scene
        {
            let index = scene.folderTreeIndex()
            if index != Swag.U64.Max
            {
                return scene.views[index].document
            }
        }

        return null
    }

    mtd canToggleFolderTree(source: *ViewerWindow)->bool
    {
        if .folderTreeWindow()
        {
            return source.isExploring()
        }

        if not source.isExploring() or .vacancy
        {
            return false
        }

        let scene = .scene()
        return not scene or scene.views.count == 1 or scene.explorerPaneIndex() == scene.viewIndex(source)
    }

    mtd toggleFolderTree(source: *ViewerWindow)->bool
    {
        if not .canToggleFolderTree(source)
        {
            return false
        }

        .adoptExplorerTab()
        let scene    = unwrap .scene()
        let existing = scene.folderTreeIndex()
        if existing != Swag.U64.Max
        {
            if scene.active == existing and scene.views.count > 1
            {
                scene.active = scene.viewInCell(1)
            }

            .closeView(existing)
            return true
        }

        for ref view in scene.views
        {
            view.cellPlusOne = view.document == source ? 2 : 3
        }

        scene.layout         = scene.views.count == 1 ? .SideBySide : .Columns3
        scene.maximized      = false
        scene.linked         = true
        scene.links.explorer = true
        if scene.layout == .SideBySide
        {
            scene.split = 0.30
        }

        // Keep the first view narrower while leaving room for both the listing and the reader.
        scene.columnCuts.resize(1, 3, 0.27)
        scene.columnCuts.resize(2, 3, 0.64)
        let view = scene.views.emplaceInitAddress()
        view.cellPlusOne = 1
        view.leftPane    = true
        view.treeMode    = true
        view.explorerHistory.push("")
        ViewerWorkspace.attachDocument(me, view, remember: false)
        scene.deriveFollows()
        .showScene()
        catch .primary.saveState()
        return true
    }

    // Whether the source is one side of an Explorer and content pair.
    mtd explorerPaneOpen(source: *ViewerWindow)->bool
    {
        let scene = .scene()
        if not scene or
           not scene.linked or
           not scene.links.explorer
        {
            return false
        }

        if scene.hasFolderTreeLayout()
        {
            let cell = scene.viewInCell(2)
            return cell != Swag.U64.Max and
                   (scene.views[cell].document == source or
                    scene.viewInCell(1) == scene.viewIndex(source))
        }

        if scene.cellCount() != 2 or scene.views.count > 2
        {
            return false
        }

        if not source.isExploring()
        {
            return .linkedExplorerView(source) != Swag.U64.Max
        }

        for view in scene.views where view.document == source
        {
            return true
        }

        return false
    }

    // Whether the source can open or close its companion pane.
    mtd canToggleExplorerPane(source: *ViewerWindow)->bool
    {
        let exploring = source.isExploring()
        if .explorerPaneOpen(source)
        {
            return true
        }

        let scene = .scene()
        if not scene
        {
            return exploring and source == .primary
        }

        if scene.hasFolderTreeLayout()
        {
            return exploring and not .vacancy and scene.viewIndex(source) == scene.viewInCell(1)
        }

        if scene.views.count != 1 or scene.views[0].document != source or .vacancy != null
        {
            return false
        }

        return exploring or (not .isTiled() and source.committedMember.isEmpty() and .explorerSetupFolder() != null)
    }

    // Opens or closes a companion pane while keeping the source view in place.
    mtd toggleExplorerPane(source: *ViewerWindow)->bool
    {
        if not .canToggleExplorerPane(source)
        {
            return false
        }

        if let scene = .scene() where scene.hasFolderTreeLayout()
        {
            let reader = scene.viewInCell(2)
            if reader != Swag.U64.Max
            {
                .closeView(source.isExploring() ? reader : scene.viewInCell(1))
            }
            else
            {
                scene.layout    = .Columns3
                scene.maximized = false
                scene.views.add({cellPlusOne: 3})
                ViewerWorkspace.attachDocument(me, scene.views.backPtr(), remember: false)
                discard scene.follow(scene.views.count - 1, scene.viewInCell(1))
                .showScene()
                catch .primary.saveState()
            }

            return true
        }

        if not .explorerPaneOpen(source)
        {
            return .openExplorerSetup(explorers: 1, keepContentActive: not source.isExploring())
        }

        let scene = unwrap .scene()
        scene.cutLinks()
        scene.links.explorer = false
        scene.linked         = false
        scene.manual         = false
        var companion = Swag.U64.Max
        for view, index in scene.views where view.document != source
        {
            companion = index
        }

        if companion != Swag.U64.Max
        {
            .closeView(companion)
        }
        else
        {
            .dismissVacancy()
            scene.layout = .Single
            .showScene()
            catch .primary.saveState()
        }

        source.explorer?.focusContent()
        return true
    }

    // The view of the Explorer whose choices the pane of `document` shows, in a linked tab.
    mtd linkedExplorerView(document: *ViewerWindow)->u64
    {
        let scene = .scene()
        if not scene or
           not scene.linked or
           not scene.links.explorer or
           scene.compared
        {
            return Swag.U64.Max
        }

        let index = scene.viewIndex(document)
        if index == Swag.U64.Max
        {
            return index
        }

        let source = scene.sourceOf(index)
        if source == Swag.U64.Max
        {
            return source
        }

        let explorer = scene.views[source].document
        if not explorer or not explorer.isExploring()
        {
            return Swag.U64.Max
        }

        return document.isExploring() and explorer != document.linkedFileSource ? Swag.U64.Max : source
    }

    // The file the content cell linked to the Explorer of `source` shows, or nothing.
    mtd linkedContentFile(source: *ViewerWindow)->string
    {
        let scene = .scene()
        if not scene or not scene.linked or not scene.links.explorer or scene.compared
        {
            return ""
        }

        for view, index in scene.views where view.document == source
        {
            let cell = .explorerContentCell(scene, index)
            if cell == Swag.U64.Max
            {
                return ""
            }

            let target = scene.viewInCell(cell)
            if target == Swag.U64.Max
            {
                return ""
            }

            let document = unwrap scene.views[target].document
            return document.logicalFile().count ? document.logicalFile() : document.explorer?.requested.toString() orelse ""
        }

        return ""
    }

    // The folder the Explorer chained after the Explorer of `source` shows, or nothing.
    mtd linkedFollowingFolder(source: *ViewerWindow)->string
    {
        let explorer = .linkedFollowingExplorer(source)
        if not explorer or explorer.showingPlaces()
        {
            return ""
        }

        return explorer.listing.path.isEmpty() ? explorer.requested : explorer.listing.path
    }

    // Repaints the marks of the Explorers of the tab once a link has moved.
    mtd refreshLinkedMarks()
    {
        let scene = .scene()
        if not scene
        {
            return
        }

        for view in scene.views
        {
            if let document = view.document where document.isExploring()
            {
                document.explorer?.refreshFolderTreeSelection()
                document.explorer?.refreshLinkedMarks()
            }
        }
    }

    // The folder of the Explorer the content cell of `document` follows, or nothing.
    mtd linkedExplorerFolder(document: *ViewerWindow)->String
    {
        let index = .linkedExplorerView(document)
        if index == Swag.U64.Max
        {
            return {}
        }

        let explorer = unwrap (unwrap .scene()).views[index].document!.explorer
        return String.from(explorer.listing.path.isEmpty() ? explorer.requested : explorer.listing.path)
    }

    mtd fileSequenceExplorer(document: *ViewerWindow)->maybe *Explorer
        where document.linkedFileSource keeps me
    {
        let index = .linkedExplorerView(document)
        if index == Swag.U64.Max
        {
            return null
        }

        let source   = unwrap .scene()!.views[index].document
        let explorer = unwrap source.explorer

        // A tree lists no folder of its own to step through.
        if explorer.showingPlaces() or explorer.treeMode
        {
            return null
        }

        let local = document.explorer
        if not document.committedMember.isEmpty() and
           (not explorer.listing.isArchive or
            not local or
            local.locationText() != explorer.locationText())
        {
            return null
        }

        if source != document.linkedFileSource
        {
            if FileSequence.position(explorer.visibleFiles().toSlice(), document.logicalFile()) == Swag.U64.Max
            {
                return null
            }

            document.linkedFileSource = source
        }

        return explorer
    }

    // A changed sort or filter immediately updates the reader that follows the listing.
    mtd refreshFileSequences()
    {
        if let scene = .scene()
        {
            for view in scene.views
            {
                view.document?.explorer?.refreshFolderTreeSelection()
                view.document?.refreshFileSteps()
            }
        }
    }

    // Gives the keyboard back to the Explorer the content cell of `document` follows.
    mtd focusLinkedExplorer(document: *ViewerWindow)->bool
    {
        let index = .linkedExplorerView(document)
        if index == Swag.U64.Max
        {
            return false
        }

        .selectView(index)
        (unwrap .scene()).views[index].document!.explorer?.focusContent()
        return true
    }

    mtd canLinkFraming()->bool
    {
        let scene = unwrap .scene()
        var images: u32
        for view in scene.views where sceneImage(view.document)
        {
            images += 1
        }

        return images >= 2
    }

    mtd canLinkScroll()->bool
    {
        let scene = unwrap .scene()
        var pages, editors, others, scrolls: u32
        for view in scene.views
        {
            let content = view.document?.currentView
            let scroll  = firstDocumentScroll(content)
            if not scroll and not (content is Viewers.PdfDocument.Panel)
            {
                continue
            }

            if content is Viewers.PdfDocument.Panel
            {
                pages += 1
            }
            else if sceneTextEditor(view.document)
            {
                editors += 1
            }
            else
            {
                others += 1
            }

            if scroll
            {
                scrolls += 1
            }
        }

        return pages >= 2 or editors >= 2 or others > 0 and scrolls >= 2
    }

    mtd canLinkExplorer()->bool
    {
        if not .isTiled()
        {
            return false
        }

        // Any browsing pane can drive its neighbours once the tab has room for two.
        let scene = unwrap .scene()
        if scene.compared or scene.cellCount() < 2
        {
            return false
        }

        for view in scene.views where view.isBrowsing()
        {
            return true
        }

        return false
    }

    mtd hasViewLinks()->bool =>
        .canLinkExplorer() or (.documentCount() > 1 and (.isMediaScene() or .canLinkFraming() or .canLinkScroll()))

    // The cell that shows what the Explorer of `source` chooses: the nearest pane reading a file
    // down its chain, or else a free cell.
    private mtd explorerContentCell(scene: *const ViewerScene, source: u64)->u64
    {
        var reached: Array!{u64}
        reached.add(source)
        var next: u64
        while next < reached.count
        {
            let from = reached[next]
            next += 1
            for view, index in scene.views where scene.sourceOf(index) == from and not reached.contains(index)
            {
                if not view.isBrowsing()
                {
                    return scene.cellOf(index)
                }

                reached.add(index)
            }
        }

        let cells = scene.cellCount()
        let first = scene.cellOf(source)
        for distance in 1 until cells
        {
            let cell = (first + distance) % cells
            if scene.viewInCell(cell) == Swag.U64.Max
            {
                return cell
            }
        }

        return Swag.U64.Max
    }

    // The Explorer that would have opened its next file in the empty `cell`, or `Swag.U64.Max`: a
    // file the reader puts there keeps the place it holds for that Explorer.
    mtd emptyCellSource(scene: *const ViewerScene, cell: u64, path: string)->u64
    {
        if not scene.linked or not scene.links.explorer or scene.compared
        {
            return Swag.U64.Max
        }

        for view, index in scene.views where view.isBrowsing() and .explorerContentCell(scene, index) == cell
        {
            return Directory.exists(path) ? Swag.U64.Max : index
        }

        return Swag.U64.Max
    }

    // Whether the Explorer of `source` already leads a listing, or else a pane reading files.
    mtd drivesPane(scene: *const ViewerScene, source: u64, listing: bool)->bool
    {
        if listing
        {
            return .explorerFollowing(scene, source) != Swag.U64.Max
        }

        let cell = .explorerContentCell(scene, source)
        let view = cell == Swag.U64.Max ? cell : scene.viewInCell(cell)
        return view != Swag.U64.Max and scene.followsPane(view, source)
    }

    // The Explorer following the source, which follows the folders the source selects. An
    // archive listing keeps its own navigation.
    private mtd explorerFollowing(scene: *const ViewerScene, source: u64)->u64
    {
        for view, index in scene.views
        {
            if scene.sourceOf(index) != source
            {
                continue
            }

            if let document = view.document where document.isExploring() and
                                                  not document.explorer!.treeMode and
                                                  ((scene.views[source].document?.explorer?.treeMode orelse false) or
                                                   not document.explorer!.listing.isArchive)
            {
                return index
            }
        }

        return Swag.U64.Max
    }

    // The source view of an Explorer opening an entry in a linked scene.
    private mtd linkedExplorerView(scene: *const ViewerScene, source: *ViewerWindow)->u64
    {
        if not .isTiled() or
           scene.compared or
           not scene.linked or
           not scene.links.explorer
        {
            return Swag.U64.Max
        }

        for view, index in scene.views where view.document == source
        {
            return index
        }

        return Swag.U64.Max
    }

    mtd linkedFollowingExplorer(source: *ViewerWindow)->maybe *Explorer
    {
        let scene = .scene()
        if not scene
        {
            return null
        }

        let index = .linkedExplorerView(scene, source)
        if index != Swag.U64.Max
        {
            let target = .explorerFollowing(scene, index)
            if target != Swag.U64.Max
            {
                return scene.views[target].document!.explorer
            }
        }

        return null
    }

    // Opens the folder in the next linked Explorer and leaves the source in place.
    mtd openLinkedExplorerFolder(source: *ViewerWindow, path: string)->bool
    {
        let explorer = .linkedFollowingExplorer(source)
        if not explorer or explorer.window.linkedFileSource == source
        {
            return false
        }

        if explorer.showingPlaces() or not Path.equals(explorer.requested, path)
        {
            explorer.navigate(path)
        }

        .refreshLinkedMarks()
        return true
    }

    // A pane reading files that follows a tree shows the card of the folder chosen there.
    mtd showLinkedFolderCard(source: *ViewerWindow, path: string)->bool
    {
        let scene = .scene()
        if not scene
        {
            return false
        }

        let index = .linkedExplorerView(scene, source)
        if index == Swag.U64.Max or .explorerFollowing(scene, index) != Swag.U64.Max
        {
            return false
        }

        for view, i in scene.views where scene.sourceOf(i) == index and not view.isBrowsing()
        {
            return view.document?.showFolderCard(path) orelse false
        }

        return false
    }

    // Returns the content window paired with an Explorer, allocating its vacant cell on demand.
    mtd linkedExplorerDestination(source: *ViewerWindow)->maybe *ViewerWindow
    {
        let scene = .scene()
        if not scene
        {
            return null
        }

        let index = .linkedExplorerView(scene, source)
        if index != Swag.U64.Max
        {
            let cell = .explorerContentCell(scene, index)
            if cell == Swag.U64.Max
            {
                return null
            }

            let target = scene.viewInCell(cell)
            if target == Swag.U64.Max
            {
                scene.views.add({cellPlusOne: cell + 1})
                discard scene.follow(scene.views.count - 1, index)
                ViewerWorkspace.attachDocument(me, scene.views.backPtr(), remember: false)
                .layoutScene()
                return scene.views.back().document
            }

            return scene.views[target].document
        }

        return null
    }

    mtd openLinkedExplorerFile(source: *ViewerWindow, path: string)->bool
    {
        let document = .linkedExplorerDestination(source)
        if not document
        {
            return false
        }

        let pending = document.desiredFile()
        if not Path.equals(pending.count ? pending : document.logicalFile(), path)
        {
            document.queueFile(path, fileStep: true, restoreResume: true)
        }

        document.linkedFileSource = source
        document.refreshFileSteps()
        .refreshLinkedMarks()
        return true
    }

    mtd openLinkedContainerEntry(explorer: *Explorer, index: u64, playback = false, autoplayScene = false)->bool
    {
        let source = explorer.window
        let target = .linkedExplorerDestination(source)
        if not target
        {
            return false
        }

        if target.explorer and
           target.explorer.listing.path == explorer.listing.path and
           target.explorer.listingMatchesRequest and
           not target.explorer.load.started
        {
            let entry = ref explorer.entries[index]
            for ref candidate, position in target.explorer.entries where candidate.archiveIndex == entry.archiveIndex and
                                                                         candidate.path == entry.path
            {
                target.explorer.openArchiveReader(position, fileStep: not playback, playback: playback, autoplayScene: autoplayScene)
                target.linkedFileSource = source
                return true
            }
        }

        var address = explorer.entrySource(index)
        target.openExplorerSource(#move address)
        target.linkedFileSource = source
        .refreshLinkedMarks()
        return true
    }

    mtd dropLinkedExplorerFile(scene: *const ViewerScene, cell: u64, path: string)->bool
    {
        // A folder is listed by the pane it lands on, which then follows nothing.
        if not scene.linked or not scene.links.explorer or scene.compared or Directory.exists(path)
        {
            return false
        }

        for ref view, index in scene.views
        {
            let source = view.document
            if not source or not source.isExploring() or .explorerContentCell(scene, index) != cell
            {
                continue
            }

            let explorer = unwrap source.explorer
            if not explorer.listing.isArchive and
               (explorer.draggingFile or FileSequence.position(explorer.visibleFiles().toSlice(), path) != Swag.U64.Max)
            {
                return .openLinkedExplorerFile(source, path)
            }
        }

        return false
    }

    mtd dropContainerContent(evt: *DragDropEvent)->bool
    {
        let scene = .scene()
        if not scene or not scene.linked or not scene.links.explorer or scene.compared
        {
            return false
        }

        for ref view, index in scene.views
        {
            let explorer = view.document?.explorer
            if not explorer or not explorer.draggingFile or not explorer.listing.isArchive
            {
                continue
            }

            let entry = explorer.dragEntry
            let cell  = .explorerContentCell(scene, index)
            if cell == Swag.U64.Max or
               not explorer.hasArchiveEntry(entry) or
               explorer.dragListing != explorer.listingRevision
            {
                return false
            }

            let target = scene.viewInCell(cell)
            let rect   = target == Swag.U64.Max ? .gridCellRect(scene, cell) : .dropRect(scene, target)
            if not rect.contains(.surfaceToLocal(evt.surfacePos)) or not evt.allowed.has(.Copy)
            {
                .clearDropHighlight()
                return false
            }

            if evt.kind == .Drop
            {
                .clearDropHighlight()
                discard .openLinkedContainerEntry(explorer, entry)
            }
            else
            {
                .dropView = cell
                .aimDropCell(rect)
            }

            evt.effect = .Copy
            return true
        }

        return false
    }

    // Opens a folder viewer in the linked content cell while the source Explorer stays available.
    mtd openLinkedExplorerLocation(source: *ViewerWindow, request: *LocationViewRequest)->bool
    {
        let scene = .scene()
        if not scene
        {
            return false
        }

        let index = .linkedExplorerView(scene, source)
        if index == Swag.U64.Max
        {
            return false
        }

        let cell   = .explorerContentCell(scene, index)
        var target = cell == Swag.U64.Max ? .explorerFollowing(scene, index) : scene.viewInCell(cell)
        if target == Swag.U64.Max
        {
            if cell == Swag.U64.Max
            {
                return false
            }

            target = scene.views.count
            scene.views.add({cellPlusOne: cell + 1})
            discard scene.follow(target, index)
            ViewerWorkspace.attachDocument(me, scene.views.backPtr(), remember: false)
            .layoutScene()
        }

        let document = unwrap scene.views[target].document
        let opened   = document.openLocationRequest(#move deref request, replaceFile: true)
        .refreshLinkedMarks()
        return opened
    }

    mtd registerReadingLinks(document: *ViewerWindow)
    {
        if not document.currentView
        {
            return
        }

        let workspace = me
        if document.currentView is Viewers.PdfDocument.Panel as pdf
        {
            pdf.pdfView.sigPageChanged += func|workspace, document|(_)
            {
                workspace.linkReading(document)
            }
        }
        else if let scroll = firstDocumentScroll(document.currentView)
        {
            scroll.sigScrollPositionChanged += func|workspace, document|(_, _, _)
            {
                workspace.linkReading(document)
            }
        }

        if let image = sceneImage(document)
        {
            image.sigZoomChanged += func|workspace, document|(_) { workspace.linkReading(document) }
            image.sigPanChanged  += func|workspace, document|(_) { workspace.linkReading(document) }
        }
    }

    mtd linkReading(document: *ViewerWindow)
    {
        let scene = .scene()
        if not scene or
           not scene.linked or
           scene.views.count < 2 or
           .readingLinksBusy or
           .activeDocument() != document
        {
            return
        }

        .readingLinksBusy = true
        defer .readingLinksBusy = false

        if scene.links.framing
        {
            let source = sceneImage(document)
            if source
            {
                for view in scene.views where view.document != document
                {
                    let target = sceneImage(view.document)
                    if target
                    {
                        linkImages(source, target)
                    }
                }
            }
        }

        if scene.links.scroll
        {
            if document.currentView is Viewers.PdfDocument.Panel as pdf
            {
                let page = pdf.pdfView.pageIndex
                for ref view in scene.views where view.document != document
                {
                    if view.document?.currentView is Viewers.PdfDocument.Panel as other where other.pdfView.pageIndex != page
                    {
                        other.pdfView.showPage(page)
                    }
                }
            }
            else if let source = sceneTextEditor(document)
            {
                let line = source.topLogicalLineNumber()
                if line
                {
                    for view in scene.views where view.document != document
                    {
                        if let target = sceneTextEditor(view.document)
                        {
                            discard target.scrollToLogicalLine(line)
                        }
                    }
                }
            }
            else if let source = firstDocumentScroll(document.currentView)
            {
                let pos = source.scrollPosition()
                for view in scene.views where view.document != document
                {
                    if let target = firstDocumentScroll(view.document?.currentView)
                    {
                        target.setScrollPos(pos)
                    }
                }
            }
        }
    }
}

private func firstDocumentScroll(wnd: maybe *Wnd)->maybe *ScrollWnd
{
    // The channel list of a histogram scrolls beside the picture and is no part of the document.
    if not wnd or wnd is Viewers.Picture.HistogramPanel
    {
        return null
    }

    if wnd is ScrollWnd as scroll
    {
        return scroll
    }

    for child in wnd.children
    {
        if let scroll = firstDocumentScroll(deref child)
        {
            return scroll
        }
    }

    return null
}

private func sceneTextEditor(document: maybe *ViewerWindow)->maybe *RichEditCtrl
{
    switch document?.currentView
    {
    case Viewers.PlainText.Panel as text: return text.editor
    case Viewers.Code.Panel as code:      return code.editor
    default: return null
    }
}

private func sceneImage(document: maybe *ViewerWindow)->maybe *ImageView
{
    switch document?.currentView
    {
    case Viewers.Picture.Panel as picture: return picture.imageView
    case Viewers.Film.Panel as film:       return film.imageView
    default: return null
    }
}

private func linkImages(source, target: *ImageView)
{
    let from = source.clientRect()
    let into = target.clientRect()
    if source.isFitted
    {
        if not target.isFitted or target.fit != source.fit
        {
            target.zoomToFit(source.fit)
        }
    }
    else
    {
        let zoom = source.zoom * target.fittedZoom() / Math.max(source.fittedZoom(), 0.001)
        if target.isFitted or Math.abs(target.zoom - zoom) > 0.001
        {
            target.setZoom(zoom)
        }
    }

    let offset = Math.Point{
        source.panOffset.x * into.width / Math.max(from.width, 1),
        source.panOffset.y * into.height / Math.max(from.height, 1)}
    if target.panOffset != offset
    {
        target.setPanOffset(offset)
    }
}
