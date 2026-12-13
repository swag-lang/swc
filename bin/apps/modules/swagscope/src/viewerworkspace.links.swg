#global internal

using Core, Gui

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
    mtd openExplorerSetup(explorers: u64)->bool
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
        else
        {
            return false
        }

        .dismissVacancy()
        .stopDividerDrags()
        scene.layout         = explorers == 1 ? .SideBySide : .Columns3
        scene.maximized      = false
        scene.linked         = true
        scene.links.explorer = true
        scene.links.explorerSingleClick = true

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

        scene.active = scene.viewInCell(0)
        .showScene()
        catch .primary.saveState()
        return true
    }

    // Whether `source` is the Explorer of a linked tab of two cells, the other one showing what it
    // chooses: the tab its Linked Pane command opened.
    mtd explorerPaneOpen(source: *ViewerWindow)->bool
    {
        let scene = .scene()
        if not scene or
           not scene.linked or
           not scene.links.explorer or
           scene.cellCount() != 2 or
           scene.views.count > 2
        {
            return false
        }

        if not source.isExploring()
        {
            return false
        }

        for view in scene.views where view.document == source
        {
            return true
        }

        return false
    }

    // Whether the Explorer of `source` can gain its linked pane, standing alone in its tab, or lose it.
    mtd canToggleExplorerPane(source: *ViewerWindow)->bool
    {
        if not source.isExploring() or source.explorer == null or source.explorer.listing.isArchive
        {
            return false
        }

        if .explorerPaneOpen(source)
        {
            return true
        }

        let scene = .scene()
        if not scene
        {
            return source == .primary
        }

        return scene.views.count == 1 and scene.views[0].document == source and .vacancy == null
    }

    // Opens a content cell linked beside a lone Explorer, or gives the whole tab back to the Explorer.
    mtd toggleExplorerPane(source: *ViewerWindow)->bool
    {
        if not .canToggleExplorerPane(source)
        {
            return false
        }

        if not .explorerPaneOpen(source)
        {
            return .openExplorerSetup(explorers: 1)
        }

        let scene = unwrap .scene()
        scene.links.explorer = false
        scene.linked         = false
        scene.manual         = false
        var content = Swag.U64.Max
        for view, index in scene.views where view.document != source
        {
            content = index
        }

        if content != Swag.U64.Max
        {
            .closeView(content)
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

    // The view of the Explorer whose choices the content cell of `document` shows, in a linked tab.
    mtd linkedExplorerView(document: *ViewerWindow)->u64
    {
        let scene = .scene()
        if not scene or
           not scene.linked or
           not scene.links.explorer or
           scene.compared or
           document.isExploring()
        {
            return Swag.U64.Max
        }

        var cell = Swag.U64.Max
        for view, index in scene.views where view.document == document
        {
            cell = scene.cellOf(index)
        }

        if cell == Swag.U64.Max
        {
            return cell
        }

        for view, index in scene.views
        {
            if let source = view.document where source.isExploring() and
                                                not source.explorer!.listing.isArchive and
                                                .explorerContentCell(scene, index) == cell
            {
                return index
            }
        }

        return Swag.U64.Max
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
            return document.pendingFile.isEmpty() ? document.currentFile : document.pendingFile
        }

        return ""
    }

    // The folder the Explorer chained after the Explorer of `source` shows, or nothing.
    mtd linkedFollowingFolder(source: *ViewerWindow)->string
    {
        let scene = .scene()
        if not scene or not scene.linked or not scene.links.explorer or scene.compared
        {
            return ""
        }

        for view, index in scene.views where view.document == source
        {
            let target = .explorerFollowing(scene, index)
            if target == Swag.U64.Max
            {
                return ""
            }

            let explorer = unwrap scene.views[target].document!.explorer
            return explorer.listing.path.isEmpty() ? explorer.requested : explorer.listing.path
        }

        return ""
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

    // Opens in `document` the file `delta` steps away in the order of the Explorer that feeds its
    // cell, wrapping at either end, and moves the Explorer's choice with it.
    mtd navigateLinkedExplorer(document: *ViewerWindow, delta: s32)->bool
    {
        let index = .linkedExplorerView(document)
        if index == Swag.U64.Max
        {
            return false
        }

        let source   = unwrap .scene()!.views[index].document
        let explorer = unwrap source.explorer
        let current  = document.pendingFile.isEmpty() ? document.currentFile : document.pendingFile
        var files: Array!{u64}
        var at       = Swag.U64.Max
        for entry, row in explorer.shown where not explorer.entries[entry].directory
        {
            if Path.equals(explorer.entries[entry].path, current)
            {
                at = files.count
            }

            files.add(row)
        }

        // A file the Explorer does not show leaves the walk to the folder of the file.
        if at == Swag.U64.Max or files.count <= 1
        {
            return at != Swag.U64.Max
        }

        let count = cast(s64, files.count)
        let next  = files[cast(u64, ((cast(s64, at) + delta) % count + count) % count)]
        explorer.revealRow(next)
        document.queueFile(explorer.entries[explorer.shown[next]].path)
        .refreshLinkedMarks()
        return true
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

        let scene = unwrap .scene()
        if scene.compared
        {
            return false
        }

        for view, index in scene.views
        {
            if let document = view.document where document.isExploring() and
                                                  not document.explorer!.listing.isArchive and
                                                  (.explorerContentCell(scene, index) != Swag.U64.Max or
                                                   .explorerFollowing(scene, index) != Swag.U64.Max)
            {
                return true
            }
        }

        return false
    }

    mtd hasViewLinks()->bool =>
        .canLinkExplorer() or (.documentCount() > 1 and (.isMediaScene() or .canLinkFraming() or .canLinkScroll()))

    // Prefer an existing content panel after the Explorer in grid order, then a vacant cell.
    private mtd explorerContentCell(scene: *const ViewerScene, source: u64)->u64
    {
        let cells   = scene.cellCount()
        let first   = scene.cellOf(source)
        var vacancy = Swag.U64.Max
        for distance in 1 until cells
        {
            let cell  = (first + distance) % cells
            let index = scene.viewInCell(cell)
            if index == Swag.U64.Max
            {
                if vacancy == Swag.U64.Max
                {
                    vacancy = cell
                }
            }
            else if let document = scene.views[index].document where not document.isExploring()
            {
                return cell
            }
        }

        return vacancy
    }

    // The Explorer in the cell right after the source, which follows the folders the source selects.
    // An archive listing keeps its own navigation.
    private mtd explorerFollowing(scene: *const ViewerScene, source: u64)->u64
    {
        let next = scene.cellOf(source) + 1
        if next >= scene.cellCount()
        {
            return Swag.U64.Max
        }

        let index = scene.viewInCell(next)
        if index == Swag.U64.Max
        {
            return index
        }

        if let document = scene.views[index].document where document.isExploring() and not document.explorer!.listing.isArchive
        {
            return index
        }

        return Swag.U64.Max
    }

    // The view of a linked Explorer that reports its selection to the scene.
    private mtd linkedExplorerView(scene: *const ViewerScene, source: *ViewerWindow, singleClick: bool)->u64
    {
        if not .isTiled() or
           scene.compared or
           not scene.linked or
           not scene.links.explorer or
           (singleClick and not scene.links.explorerSingleClick)
        {
            return Swag.U64.Max
        }

        for view, index in scene.views where view.document == source
        {
            return index
        }

        return Swag.U64.Max
    }

    // A selected folder takes the next Explorer to that folder, leaving the selection of the source alone.
    mtd openLinkedExplorerFolder(source: *ViewerWindow, path: string)->bool
    {
        let scene = .scene()
        if not scene
        {
            return false
        }

        let index = .linkedExplorerView(scene, source, singleClick: true)
        if index == Swag.U64.Max
        {
            return false
        }

        let target = .explorerFollowing(scene, index)
        if target == Swag.U64.Max
        {
            return false
        }

        let explorer = unwrap scene.views[target].document!.explorer
        if not Path.equals(explorer.requested, path)
        {
            explorer.navigate(path)
        }

        .refreshLinkedMarks()
        return true
    }

    mtd openLinkedExplorerFile(source: *ViewerWindow, path: string, singleClick = false)->bool
    {
        let scene = .scene()
        if not scene
        {
            return false
        }

        let index = .linkedExplorerView(scene, source, singleClick)
        if index != Swag.U64.Max
        {
            let cell = .explorerContentCell(scene, index)
            if cell == Swag.U64.Max
            {
                return false
            }

            let target = scene.viewInCell(cell)
            if target == Swag.U64.Max
            {
                scene.views.add({path: String.from(path), cellPlusOne: cell + 1})
                ViewerWorkspace.attachDocument(me, scene.views.backPtr(), remember: true)
                .layoutScene()
            }
            else
            {
                let document = unwrap scene.views[target].document
                if not Path.equals(document.pendingFile, path) and
                   (not document.pendingFile.isEmpty() or not Path.equals(document.currentFile, path))
                {
                    .replaceDocument(target, path, select: false)
                }
            }

            .refreshLinkedMarks()
            return true
        }

        return false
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
    if not wnd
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
        if not target.isFitted
        {
            target.zoomToFit()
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
