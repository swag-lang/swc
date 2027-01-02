using Core, Gui, Pixel

// How long a system launcher is watched. One still running then is the application it opened.
private const DesktopLaunchWatchMicroseconds = 10_000_000_u64

// One request handed to the system, kept until its outcome is known.
internal struct DesktopLaunchWatch
{
    launch: Env.DesktopLaunch
    action: String     // Caption of the action, for the failure message.
    since:  u64        // Monotonic microseconds of the request.
}

impl ViewerWindow
{
    mtd isExploring()->bool => .explorerActive and .explorer and .explorer.isLocallyVisible()

    mtd showsCaptionTitle()->bool
    {
        // The tabs name the scenes in the strip.
        if .workspace?.showsSceneTabs() orelse false
        {
            return false
        }

        // A window on its own names its file in its top bar, not in the plain title.
        if not .workspace and .hasViewCaption()
        {
            return false
        }

        return not .isExploring() and not .isEdgeToEdge()
    }

    // Reports whether the selected plugin explicitly requests an edge-to-edge presentation.
    mtd isEdgeToEdge()->bool
    {
        if .isExploring() or .activeChoiceIndex >= .choices.count
        {
            return false
        }

        return .index.plugins[.choices[.activeChoiceIndex].pluginIndex].edgeToEdge
    }

    // Reports whether the selected viewer asks for the host's line of readings at the document foot.
    //
    // A folder cell never does: its own foot is its one line, and the readings of the document
    // it hides are not shown under it.
    mtd canShowReadingLine()->bool
    {
        if .isExploring()
        {
            return false
        }

        if .activeChoiceIndex >= .choices.count
        {
            return true
        }

        if .currentView is Viewers.Film.Panel and (.workspace?.isTiled() orelse false)
        {
            return false
        }

        return .index.plugins[.choices[.activeChoiceIndex].pluginIndex].showReadingLine
    }

    mtd isArchivePreview()->bool => not .isExploring() and
                                    .explorer and
                                    .explorer.listing.isArchive and
                                    not .committedMember.isEmpty()

    // Keep the full report for Information and the tooltip. Only the reading belongs at the foot.
    mtd showFileInfo(details, size: string)
    {
        var line: String = details
        if size.count
        {
            if not line.isEmpty()
            {
                line += " · "
            }

            line += size
        }

        let key = .activeChoiceIndex < .choices.count ? .choices[.activeChoiceIndex].key.toString() : ""
        .readingLine.summary = essentialReading(key, details)
        .readingLine.details.toolTip = line
    }

    mtd updateFileInfo(details: string)
    {
        .showFileInfo(details, .currentFileSize)
        .refreshTitle()
        .layoutFileInfo()
        if .infoSheet.isLocallyVisible()
        {
            .refreshInformation()
        }
    }

    // Lays the line of readings out again after its details or a viewer contribution changed,
    // and shows it only while it has something to say.
    internal mtd layoutFileInfo()
    {
        .refreshReadingAppearance()
        .noteFileSource()

        // Only the active document owns the shared title strip.
        if .canRefreshCaption()
        {
            .surface?.wnd.showTitle(.showsCaptionTitle())
        }

        .updateDocumentInsets()
        .refreshReadingTools()
        .privacy.refreshIndicator()
        let wasVisible = .readingLine.isLocallyVisible()
        .readingLine.show(.hasCellFooter() or
                          not .fullScreen and
                          (.readingLine.hasProvenanceMark() or
                           .readingLine.hasContent() and
                           .canShowReadingLine() and
                           not .isEdgeToEdge()))
        .readingLine.computeLayout()
        if wasVisible != .readingLine.isLocallyVisible()
        {
            .applyLayout()
        }
        else
        {
            .documentHost.applyLayout()
        }

        .layoutViewerBar()
    }

    // Resolves the appearance from the current reader's canvas, or from the desktop.
    mtd refreshReadingAppearance()
    {
        if .updatingReadingAppearance or not .canRefreshCaption()
        {
            return
        }

        .updatingReadingAppearance = true
        defer .updatingReadingAppearance = false

        let active         = not .isExploring()
        let markdown       = active ? readingMarkdownView(.currentView) : null
        let customMarkdown = markdown and Viewers.MarkdownText.g_ViewerSettings.themeIndex != 0
        let background     = active ? .authoredReadingBackground() : Color{}
        var documentTheme  = AppearanceTheme.System
        if customMarkdown
        {
            documentTheme = appearanceForGround(markdown!.themeColors().view_Bk)
        }
        else if background.a == 255
        {
            documentTheme = appearanceForGround(background)
        }

        if .workspace and .workspace.documentCount() > 1
        {
            .appearanceButton.setDocumentTheme(.System)
            .surface?.wnd.setChromePalette(null)
            return
        }

        .appearanceButton.setDocumentTheme(documentTheme)

        // A Markdown sheet also sets the inks for its own reading surface.
        if customMarkdown and .appearanceButton.appearanceTheme == .Document
        {
            let colors   = markdown!.themeColors()
            var document = documentTheme == .Light ? ThemeColors.papierPalette() : ThemeColors.encrePalette()
            document.ground    = colors.view_Bk
            document.text      = colors.label_Text
            document.softText  = colors.label_TextLight
            document.faintText = colors.label_TextFaint
            .surface?.wnd.setChromePalette(ref document)
            .style.setStyleSheetColors(Format.toString("ground 0x%{X08}", document.ground.argb))
        }
        else
        {
            .surface?.wnd.setChromePalette(null)
            .style.clearStyleSheetColors()
        }

        .computeStyle()
        .invalidate()
    }

    private mtd authoredReadingBackground()->Color
    {
        switch .currentView
        {
        case Viewers.Html.Panel as page: return page.view.authoredCanvasBackground()
        case Viewers.Epub.Panel as book: return book.view?.authoredCanvasBackground() orelse Color{}
        case Viewers.Docx.Panel as word: return word.view?.authoredCanvasBackground() orelse Color{}
        case Viewers.Odt.Panel as word:  return word.view?.authoredCanvasBackground() orelse Color{}
        case Viewers.Rtf.Panel as rich:  return rich.view?.authoredCanvasBackground() orelse Color{}
        case Viewers.Pptx.Panel as deck: return deck.view?.authoredCanvasBackground() orelse Color{}
        case Viewers.PdfDocument.Panel:  return Color.fromArgb(Argb.White)
        case Viewers.Xlsx.Panel as workbook where workbook.grid: return Color.fromArgb(Argb.White)
        default: return {}
        }
    }

    private func appearanceForGround(ground: Color)->AppearanceTheme
    {
        let light = ground.contrastRatio(ThemeColors.papierPalette().ground)
        let dark  = ground.contrastRatio(ThemeColors.encrePalette().ground)
        return light <= dark ? .Light : .Dark
    }

    // Puts `fileName` at the head of the recent list, keeping it free of repeats and bounded.
    mtd rememberRecent(fileName: string)
    {
        if not .privacy.mayRemember(fileName)
        {
            return
        }

        .recentOpened.resize(.recent.count)
        for one, index in .recent where deref one == fileName
        {
            .recent.removeAtOrdered(index)
            .recentOpened.removeAtOrdered(index)
            break
        }

        .recent.insertAt(0, fileName)
        .recentOpened.insertAt(0, Time.Timestamp.now().ticks)
        while .recent.count > RecentCount
        {
            .recent.removeAtOrdered(.recent.count - 1)
            .recentOpened.removeAtOrdered(.recentOpened.count - 1)
        }
    }

    // Puts an explored directory at the head of the folders the home offers.
    mtd rememberExplored(location: string, listed = false)
    {
        if .thumbnailMode or
           not location.count or
           not .privacy.mayRemember(location) or
           (not listed and not Directory.exists(location))
        {
            return
        }

        if let primary = .workspace?.primary where primary != me
        {
            .privacy.shareKnownPolicy(location, ref primary.privacy)
            primary.rememberExplored(location, listed: true)
        }

        for one, index in .exploredFolders where Utf8.compare(one.toSlice(), location, .Latin1NoCase) == 0
        {
            .exploredFolders.removeAtOrdered(index)
            break
        }

        .exploredFolders.insertAt(0, location)
        while .exploredFolders.count > FolderHistoryCount
        {
            .exploredFolders.removeBack()
        }

        if not .isPendingDestroy
        {
            .refreshHome()
        }
    }

    mtd canPinCurrentFolder()->bool
    {
        return .isExploring() and
               not .explorer!.showingPlaces() and
               not .explorer!.listing.isArchive and
               not .explorer!.listing.isFileStore
    }

    mtd isFolderPinned(location: string)->bool => .pinnedFolderIndex(location) != Swag.U64.Max

    // Returns the place of a folder among the pins, or `Swag.U64.Max` when it is not pinned.
    mtd pinnedFolderIndex(location: string)->u64
    {
        if not location.count
        {
            return Swag.U64.Max
        }

        var path = catch Path.absolute(location) { return Swag.U64.Max }
        Path.normalize(ref path)
        for pinned, index in .historyWindow().pinnedFolders where Path.equals(folderPinIdentity(deref pinned), folderPinIdentity(path))
        {
            return index
        }

        return Swag.U64.Max
    }

    // Moves a pinned folder to `position` among the pins, and reports whether it moved.
    mtd movePinnedFolder(location: string, position: u64)->bool
    {
        let history = .historyWindow()
        let index   = .pinnedFolderIndex(location)
        if index == Swag.U64.Max or index == position or position >= history.pinnedFolders.count
        {
            return false
        }

        var pinned = history.pinnedFolders[index]
        history.pinnedFolders.removeAtOrdered(index)
        history.pinnedFolders.insertAt(position, #move pinned)
        catch history.saveState()
        history.refreshHome()
        return true
    }

    // Folds or unfolds one section of the Places trees.
    mtd togglePlaceSection(group: ViewerHomePlaceGroup)
    {
        let history = .historyWindow()
        let index   = Slice.findLinear(history.foldedPlaces.toSlice(), group)
        if index == Swag.U64.Max
        {
            history.foldedPlaces.add(group)
        }
        else
        {
            history.foldedPlaces.removeAtOrdered(index)
        }

        catch history.saveState()
        history.refreshFolderTrees()
    }

    mtd togglePinnedFolder(location: string)
    {
        let history = .historyWindow()
        if .isFolderPinned(location)
        {
            .unpinFolder(location)
            return
        }

        if history.pinnedFolders.count >= PinnedFolderCount
        {
            Toast.create(me).show(Format.toString(appStrings().explore_PinnedFolderLimit, PinnedFolderCount), tone: .Failure)
            return
        }

        var absolute = catch Path.absolute(location)
        {
            return
        }
        Path.normalize(ref absolute)
        if not .privacy.mayRemember(absolute)
        {
            return
        }

        history.pinnedFolders.insertAt(0, #move absolute)
        catch history.saveState()
        history.refreshHome()
    }

    mtd unpinFolder(location: string)
    {
        if not location.count
        {
            return
        }

        let history = .historyWindow()
        var path    = catch Path.absolute(location)
        {
            return
        }
        Path.normalize(ref path)
        for pinned, index in history.pinnedFolders where Path.equals(folderPinIdentity(deref pinned), folderPinIdentity(path))
        {
            history.pinnedFolders.removeAtOrdered(index)
            catch history.saveState()
            history.refreshHome()
            return
        }
    }

    private mtd refreshFolderTrees()
    {
        .explorer?.folderTree?.refreshPlaces()
        if .workspace
        {
            for scene in .workspace.scenes where scene
            {
                for view in scene.views where view.document != me
                {
                    view.document?.explorer?.folderTree?.refreshPlaces()
                }
            }
        }
    }

    // Puts the file's folder at the head of the bounded folder history.
    mtd rememberFolder(fileName: string)
    {
        if not .privacy.mayRemember(fileName)
        {
            return
        }

        let folder = Path.directoryName(fileName)
        if not folder
        {
            return
        }

        for one, index in .folderHistory where Utf8.compare(one.folder.toSlice(), folder, .Latin1NoCase) == 0
        {
            .folderHistory.removeAtOrdered(index)
            break
        }

        .folderHistory.insertAt(0, ViewerFolderHistory{folder, fileName})
        while .folderHistory.count > FolderHistoryCount
        {
            .folderHistory.removeAtOrdered(.folderHistory.count - 1)
        }
    }

    // Shows what the open file offers, wherever the reader pointed at it.
    //
    // The history entries stay out: a file is not taken out of the list of what was read from the
    // place that is reading it.
    mtd showCurrentFileActions(position: Math.Point)
    {
        if .currentFile.isEmpty()
        {
            return
        }

        .showFileActions(.currentFile, position)
    }

    // Keeps file actions on the selection while the Explorer is on screen.
    mtd fileActionPath()->string
    {
        if not .isExploring()
        {
            return .currentFile
        }

        let explorer = unwrap .explorer
        if explorer.showingPlaces() or
           explorer.listing.isArchive or
           explorer.load.started or
           explorer.selected >= explorer.entries.count
        {
            return ""
        }

        let item = ref explorer.entries[explorer.selected]
        return item.directory ? "" : item.path.toString()
    }

    // Builds what one file offers, wherever the reader pointed at it.
    internal mtd createFileActionsMenu(fileName: string = "")->*MenuCtrl
    {
        let menu = MenuCtrl.createPopup(me, owner: me)
        .addFileActions(menu, fileName)
        if fileName.count
        {
            setPathMenuArguments(menu, fileName)
        }

        return menu
    }

    // `fileName` decides whether the file has contents to explore.
    internal mtd addFileActions(menu: *MenuCtrl, fileName: string, archiveMember = false)
        where ends menu.items
    {
        bindPathMenu(menu)
        let texts = appStrings()
        if archiveMember
        {
            .addPathAction(menu, texts.cmd_OpenChosen, ViewerCommands.OpenChosen)
            .addOpenItemAction(menu)
        }
        else
        {
            .addOpenItemAction(menu)
        }

        if Viewers.Archive.contentsKind(fileName) != .None
        {
            .addPathAction(menu, texts.cmd_ExploreContents, ViewerCommands.ExploreContents)
        }

        .addPathAction(menu, texts.ui_MenuOpenDefault, ViewerCommands.OpenDefault)
        .addPathAction(menu, texts.ui_MenuOpenWith, ViewerCommands.OpenWith)
        if archiveMember
        {
            .addPathAction(menu, texts.explore_RevealArchive, ViewerCommands.RevealArchive)
        }
        else
        {
            if .isExploring() and .explorer!.search.active
            {
                .addPathAction(menu, texts.explore_ShowInItsFolder, ViewerCommands.ShowInItsFolder)
            }

            .addPathAction(menu, texts.ui_MenuLocate, ViewerCommands.Locate)
        }

        menu.addSeparator()
        .addPathAction(menu, texts.ui_MenuCopyPath, ViewerCommands.CopyPath)
        .addPathAction(menu, texts.ui_MenuCopyName, ViewerCommands.CopyName)
    }

    internal mtd createArchiveEntryActionsMenu(readable, extract, canOpen: bool, openName, fileName: string)->*MenuCtrl
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        let menu  = MenuCtrl.createPopup(me, owner: me)
        let texts = appStrings()
        if readable
        {
            .addFileActions(menu, fileName, archiveMember: true)
        }
        else
        {
            bindPathMenu(menu)
            .addPathAction(menu, openName, ViewerCommands.OpenChosen)
            if canOpen
            {
                .addOpenItemAction(menu)
            }

            .addPathAction(menu, texts.explore_RevealArchive, ViewerCommands.RevealArchive)
            menu.addSeparator()
            .addPathAction(menu, texts.ui_MenuCopyPath, ViewerCommands.CopyPath)
            .addPathAction(menu, texts.ui_MenuCopyName, ViewerCommands.CopyName)
        }

        if extract
        {
            menu.addSeparator()
            menu.addItem(texts.cmd_Extract, ViewerCommands.ExtractChosen, .commandGlyph(.Download), disabled: .explorer!.extraction.started)
        }

        return menu
    }

    internal mtd addLocationActions(menu: *MenuCtrl, directory, archive: bool)
        where ends menu.items
    {
        bindPathMenu(menu)
        let texts = appStrings()
        if directory
        {
            .addOpenItemAction(menu)
            .addPathAction(menu, texts.explore_OpenSystemFolder, ViewerCommands.OpenSystemFolder)
        }
        else if archive
        {
            .addPathAction(menu, texts.explore_RevealArchive, ViewerCommands.RevealArchive)
        }

        .addPathAction(menu, texts.ui_MenuCopyPath, ViewerCommands.CopyLocation)
    }

    mtd createLocationMenu(path: string, directory: bool, archive: string = "", canPin = true, analyze = true)->*MenuCtrl
    {
        let menu = MenuCtrl.createPopup(me, owner: me)
        .addLocationActions(menu, directory, archive.count != 0)
        if directory and canPin
        {
            .addFolderPinAction(menu, path)
        }

        if analyze and directory and not archive.count and not .index.locations.isEmpty()
        {
            menu.addSeparator()
            .addLocationViewerActions(menu, path)
        }

        setPathMenuArguments(menu, path, archive: archive)
        return menu
    }

    mtd showLocationMenu(path: string, position: Math.Point, directory: bool, archive: string = "", canPin = true, analyze = true)
    {
        let menu = .createLocationMenu(path, directory, archive, canPin, analyze)
        discard menu.doModal(position, autoDestroy: true)
    }

    mtd addFolderPinAction(menu: *MenuCtrl, path: string)
        where ends any Theme.res.icons
        where ends menu.items
    {
        bindPathMenu(menu)
        let pinned = .isFolderPinned(path)
        let texts  = appStrings()
        let item   = menu.addItem(pinned ? texts.explore_UnpinFolder : texts.explore_PinFolder,
                                  ViewerCommands.PinFolder,
                                  .commandGlyph(pinned ? .StarFilled : .Star))
        let option = Format.toString("path: %", path)
        item.setArguments([option.toString()])
    }

    mtd addPinOrderActions(menu: *MenuCtrl, path: string)
        where ends menu.items
    {
        let index = .pinnedFolderIndex(path)
        let texts = appStrings()
        menu.addItem(texts.explore_MovePinUp, ViewerCommands.MovePinUp, .commandGlyph(.ChevronUp), disabled: index == 0)
        menu.addItem(texts.explore_MovePinDown,
                     ViewerCommands.MovePinDown,
                     .commandGlyph(.ChevronDown),
                     disabled: index + 1 >= .historyWindow().pinnedFolders.count)
        setPathMenuArguments(menu, path)
    }

    private mtd addOpenItemAction(menu: *MenuCtrl)
    {
        if let workspace = .workspace
        {
            .addPathAction(menu, appStrings().tab_OpenItem, TabCommands.OpenItem, disabled: workspace.scenes.count >= ViewerWorkspace.MaxScenes)
        }
    }

    private mtd addPathAction(menu: *MenuCtrl, name: string, id: WndId, disabled = false)
    {
        menu.addItem(name, id, .commandGlyph(pathActionGlyph(id)), disabled: disabled)
    }

    // Shows what one file offers, wherever the reader pointed at it.
    internal mtd showFileActions(fileName: string, position: Math.Point)
    {
        let menu = .createFileActionsMenu(fileName)
        discard menu.doModal(position, autoDestroy: true)
    }

    internal mtd showLensPathActions(path: string, position: Math.Point)
        where ends any Application
    {
        let menu = Directory.exists(path) ? .createLocationMenu(path, directory: true) : .createFileActionsMenu(path)
        if menu.doModal(position, autoDestroy: true)
        {
            .lens.close()
        }
    }

    internal mtd runFileAction(chosen: WndId, fileName: string)
    {
        if fileName.count == 0
        {
            return
        }

        if .isArchivePreview() and
           Path.equals(fileName, .currentFile) and
           .runContainerFileAction(chosen)
        {
            return
        }

        let texts = appStrings()
        switch chosen
        {
        case TabCommands.OpenItem:
            .workspace?.openDocument(fileName, newTab: true)

        case ViewerCommands.ExploreContents:
            .openExplorer(fileName)

        case ViewerCommands.Locate, ViewerCommands.RevealArchive:
            if not Env.showInFileExplorer(fileName)
            {
                .reportFileActionFailure(texts.ui_MenuLocate)
            }

        case ViewerCommands.OpenDefault:
            .openWithSystem(fileName, texts.ui_MenuOpenDefault)

        case ViewerCommands.OpenSystemFolder:
            .openWithSystem(fileName, texts.explore_OpenSystemFolder)

        case ViewerCommands.OpenWith:
            if not Env.openFileWith(fileName)
            {
                .reportFileActionFailure(texts.ui_MenuOpenWith)
            }

        case ViewerCommands.CopyPath, ViewerCommands.CopyLocation:
            Clipboard.setString(fileName)

        case ViewerCommands.CopyName:
            Clipboard.setString(Path.fileName(fileName) orelse fileName)
        }
    }

    private mtd runContainerFileAction(chosen: WndId)->bool
    {
        let explorer = unwrap .explorer
        switch chosen
        {
        case ViewerCommands.CopyPath, ViewerCommands.CopyLocation:
            Clipboard.setString(.logicalFile())

        case ViewerCommands.CopyName:
            let path = .logicalFile()
            Clipboard.setString(Path.fileName(path) orelse path)

        case ViewerCommands.Locate, ViewerCommands.RevealArchive:
            .runFileAction(ViewerCommands.RevealArchive, explorer.nativeArchivePath())

        case TabCommands.OpenItem, ViewerCommands.OpenDefault, ViewerCommands.OpenWith:
            let index = explorer.selected
            if explorer.hasArchiveEntry(index) and
               explorer.readerEntryPath(index) == .logicalFile() and
               explorer.entries[index].archiveIndex == .committedMemberRecord and
               (chosen == TabCommands.OpenItem or explorer.archiveEntryCanOpenExternally(index))
            {
                explorer.runArchiveEntryAction(chosen, index)
            }
            else
            {
                let texts   = appStrings()
                let caption = chosen == TabCommands.OpenItem ? texts.tab_OpenItem :
                              (chosen == ViewerCommands.OpenDefault ? texts.ui_MenuOpenDefault : texts.ui_MenuOpenWith)
                .reportFileActionFailure(caption)
            }

        default:
            return false
        }

        return true
    }

    // Hands `fileName` to the system, and reports a refusal even when it arrives after the request.
    private mtd openWithSystem(fileName, action: string)
    {
        var watched: DesktopLaunchWatch
        watched.launch = Env.launchFile(fileName)
        watched.action = String.from(action)
        watched.since  = Time.monotonicMicroseconds()
        switch watched.launch.state
        {
        case .Failed:
            .reportFileActionFailure(action)

        case .Pending:
            .desktopLaunches.add(#move watched)
            if not .desktopLaunchTimer
            {
                .desktopLaunchTimer = .addTimer(200_ms)
            }

        default:
            break
        }
    }

    internal mtd pollDesktopLaunches()
    {
        for var index = .desktopLaunches.count; index > 0; index -= 1
        {
            let watched = ref .desktopLaunches[index - 1]
            let state   = watched.launch.poll()

            // A launcher still running after this long is the application itself.
            if state == .Pending and Time.monotonicMicroseconds() - watched.since < DesktopLaunchWatchMicroseconds
            {
                continue
            }

            if state == .Failed
            {
                .reportFileActionFailure(watched.action.toString())
            }

            .desktopLaunches.removeAtOrdered(index - 1)
        }

        if .desktopLaunches.isEmpty()
        {
            .stopTimer(ref .desktopLaunchTimer)
        }
    }

    private mtd reportFileActionFailure(action: string)
    {
        let message = Format.toString(appStrings().explore_ActionFailed, action)
        Toast.create(me).show(String.from(message), tone: .Failure)
    }

    // Drops one file from the history, keeping the rest of it in order.
    mtd forgetRecent(fileName: string)
    {
        for index in reversed(.viewerRecent.count) where Path.equals(.viewerRecent[index].path, fileName)
        {
            .viewerRecent.removeAtOrdered(index)
        }

        .recentOpened.resize(.recent.count)
        for one, index in .recent where deref one == fileName
        {
            .recent.removeAtOrdered(index)
            .recentOpened.removeAtOrdered(index)
            break
        }

        .historyChanged()
    }

    // Empties the history and the folders explored with it. What is open stays open: the list
    // says what was read, not what is.
    mtd clearRecent()
    {
        .viewerRecent.clear()
        .recent.clear()
        .recentOpened.clear()
        .exploredFolders.clear()
        .historyChanged()
    }

    // Counts the files of the history last opened more than a month ago.
    mtd olderRecentCount()->u64
    {
        let limit  = .monthAgo()
        var result = 0_u64
        for i in .recent.count where i >= .recentOpened.count or .recentOpened[i] < limit
        {
            result += 1
        }

        return result
    }

    // Takes the files that are gone from the disk out of the history.
    mtd removeMissingRecent()
    {
        .historyCleanup.start(me)
    }

    // Takes the files last opened more than a month ago out of the history.
    mtd removeOlderRecent()
    {
        .recentOpened.resize(.recent.count)
        let limit = .monthAgo()
        for i in reversed(.recent.count) where .recentOpened[i] < limit
        {
            .recent.removeAtOrdered(i)
            .recentOpened.removeAtOrdered(i)
        }

        .historyChanged()
    }

    private mtd monthAgo()->u64
    {
        var limit = Time.Timestamp.now()
        limit.addMonths(-1)
        return limit.ticks
    }

    // Shows the history as it now stands, and keeps it.
    mtd historyChanged()
    {
        .captionDocument().refreshViewerRecent()
        .pruneResume()
        .refreshHome()
        catch .saveState()
    }

    // Confirms the destructive history action before applying it.
    mtd confirmClearRecent()
    {
        if MessageDlg.confirm(unwrap .surface, appStrings().ui_ConfirmClearHistory) == Dialog.BtnYes
        {
            .clearRecent()
        }
    }

    // Offers to forget a file that disappeared after it was added to the history.
    mtd confirmForgetMissingRecent(fileName: string)
    {
        let file    = String.from(fileName)
        let history = .historyWindow()
        if not history.recent.contains(file)
        {
            return
        }

        let texts = appStrings()
        var options: MessageDlgOptions
        options.title = texts.home_MissingTitle
        if MessageDlg.confirm(unwrap .surface,
                              texts.ui_FailureNotFound,
                              texts.home_AskForgetMissing,
                              options: options) == Dialog.BtnYes
        {
            history.forgetRecent(file)
        }
    }

    // Rebuilds the list the next and previous commands walk: the folder's files, or only those
    // sharing the current file's viewer when the same-kind filter is on.
    mtd rebuildSiblings()
    {
        .siblings     = .folderSameKind ? .index.filesSharingViewer(.currentFile, .folderFiles.toSlice()) : .folderFiles
        .siblingIndex = 0
        for i in .siblings.count where .siblings[i] == .currentFile
        {
            .siblingIndex = i
            break
        }

        .siblingsDirty = false
    }

    // Applies the folder-navigation filter and refreshes what depends on it.
    mtd setFolderSameKind(value: bool)
    {
        if .folderSameKind == value
        {
            return
        }

        .folderSameKind = value
        .siblingsDirty  = true
        catch .saveState()
    }

    // Image-only controls retain their own wrapping sequence. A picture read from a container
    // walks the listing of that container: its temporary file has no neighbors of its own.
    mtd navigateImage(delta: s32)
    {
        if not .committedMember.isEmpty()
        {
            let sequence = .memberSequence()
            let count    = sequence.files.count
            if sequence.displayed == Swag.U64.Max
            {
                return
            }

            for step in 1 until count
            {
                let index = (sequence.displayed + (delta < 0 ? count - step : step)) % count
                if .namesImage(sequence.files[index])
                {
                    .openStep(sequence, index)
                    return
                }
            }

            return
        }

        let files   = .imageSiblings()
        let current = FileSequence.position(files.toSlice(), .currentFile)
        if current == Swag.U64.Max or files.count <= 1
        {
            return
        }

        var index = cast(s64, current) + delta
        if index < 0
        {
            index = cast(s64, files.count) - 1
        }
        else if index >= cast(s64, files.count)
        {
            index = 0
        }

        .queueFile(files[cast(u64, index)], keepSequence: true)
    }

    // Returns the files of the current file's folder that its viewer opens, in folder order and
    // whatever the navigation filter says: a play mode walks the movies of a folder past the notes
    // stored beside them, whether or not ordinary navigation includes those notes.
    mtd kindSiblings()->Array!{String}
    {
        var result: #returntype
        if .activeChoiceIndex >= .choices.count
        {
            return result
        }

        let pluginIndex = .choices[.activeChoiceIndex].pluginIndex
        for file in .folderFiles where .index.offersViewer(deref file, pluginIndex)
        {
            result.add(deref file)
        }

        return result
    }

    // Returns only folder entries whose names select the image viewer.
    private mtd imageSiblings()->Array!{String}
    {
        var result: #returntype
        for file in .folderFiles where .namesImage(deref file)
        {
            result.add(deref file)
        }

        return result
    }

    // Reports whether the name of `file` selects the image viewer.
    private mtd namesImage(file: string)->bool
    {
        var pluginIndex: u64
        return .index.namePlugin(file, ref pluginIndex) and .index.plugins[pluginIndex].key == "image"
    }
}

private func folderPinIdentity(path: string)->string
{
    let root = Path.rootLength(path)
    var end  = path.count
    while end > root and Path.isDirectorySeparator(path[end - 1])
    {
        end -= 1
    }

    return path[until end]
}

internal func pathActionGlyph(id: WndId)->ThemeIcons
{
    switch id
    {
    case TabCommands.OpenItem:                                        return .Duplicate
    case ViewerCommands.ExploreContents:                              return .ExploreFolder
    case ViewerCommands.ShowInItsFolder:                              return .ParentFolder
    case ViewerCommands.Locate:                                       return .GoTo
    case ViewerCommands.OpenDefault, ViewerCommands.OpenSystemFolder: return .OpenExternal
    case ViewerCommands.OpenWith:                                     return .Options
    case ViewerCommands.CopyPath, ViewerCommands.CopyLocation:        return .Copy
    case ViewerCommands.CopyName:                                     return .File
    case ViewerCommands.RevealArchive:                                return .FileArchive
    default: return .File
    }
}

internal func isPathMenuAction(id: WndId)->bool
{
    return Slice.contains([TabCommands.OpenItem, ViewerCommands.ExploreContents, ViewerCommands.OpenPlace, ViewerCommands.PinFolder, ViewerCommands.MovePinUp, ViewerCommands.MovePinDown,
                           ViewerCommands.ShowInItsFolder, ViewerCommands.Locate, ViewerCommands.OpenDefault,
                           ViewerCommands.OpenWith, ViewerCommands.CopyPath, ViewerCommands.CopyName,
                           ViewerCommands.CopyLocation, ViewerCommands.OpenSystemFolder,
                           ViewerCommands.RevealArchive],
                          id)
}

func setPathMenuArguments(menu: *MenuCtrl, path: string, location: string = "", archive: string = "")
{
    for item in menu.items where item and item.id and isPathMenuAction(item.id)
    {
        let target = item.id == ViewerCommands.CopyLocation and location.count ? location :
                     item.id == ViewerCommands.RevealArchive and archive.count ? archive : path
        let option = Format.toString("path: %", target)
        item.setArguments([option.toString()])
    }
}

private func bindPathMenu(menu: *MenuCtrl)
{
    // The selected path belongs to the menu, which can point at an inactive tab.
    menu.hookOnEvent = func(_, evt)
    {
        if evt is CommandStateEvent as command where command.kind == .Compute and isPathMenuAction(command.id)
        {
            command.accepted = true
            return true
        }

        return false
    }
}

// Project the host's middle-dot separated report onto the reading line. Keep the
// session report intact for Information, accessibility and the full tooltip.
internal func essentialReading(key, details: string)->String
{
    if details.count == 0
    {
        return {}
    }

    // These viewers already show the document kind or page in their own controls.
    switch key
    {
    case "html":
        if details == Viewers.Html.texts().ui_Details
        {
            return {}
        }
    case "pdf", "comic", "shortcut":
        return {}
    case "epub":
        if details == Viewers.Epub.texts().ui_Name
        {
            return {}
        }
    }

    let fields = Tokenize.split(details, key == "model" ? ", " : " · ", removeEmpty: false)
    var result: String
    for field, i in fields
    {
        // Keep live state after the static fields, including altered playback, a
        // selected channel, a table summary or a warning about omitted content.
        switch key
        {
        case "model":
            if i == 1 or i == 2 { continue }
        case "archive", "subtitle":
            if i != 0 { continue }
        case "code", "image":
            if i == 1 { continue }
        case "markdown":
            if i != 0 and i != 2 { continue }
        case "text":
            if fields.count >= 3 and (i == 0 or i > 2) { continue }
        case "table":
            if i == 2 or i == 3 { continue }
        case "video":
            if i < 2 { continue }
        case "sound":
            // A recording with an unavailable picture leads with its diagnostic.
            let start = Utf8.endsWith(fields[0], " Hz") ? 0_u64 : 1_u64
            if i == start or i == start + 2 { continue }
        case "midi":
            if i == 1 or i == 2 { continue }
        case "hex":
            if i == 0 or fields.count > 3 and (i == 2 or i == 3) { continue }
        case "trace":
            if i != 0 and i + 1 != fields.count { continue }
        case "rtf", "docx", "odt", "pptx", "odp", "odg":
            if i == 0 { continue }
        }

        if not result.isEmpty()
        {
            result += " · "
        }

        result += field
    }

    return result
}
