impl ViewerWindow
{
    // Opens the shared appearance sheet and persists the reader's theme and language choices.
    private mtd createAppearanceChrome()
    {
        .appearanceButton = AppearanceButton.create(unwrap .surface, "scope.appearance", documentTheme: true)
        .appearanceButton.sigThemeChanged += func|window = me|(button)
        {
            window.themeIndex = cast(u32, button.appearanceTheme)
            window.captionDocument().layoutFileInfo()
            catch window.saveState()
        }

        .appearanceButton.sigLanguageChanged += func|window = me|(button)
        {
            window.language = button.language
            catch window.saveState()
        }

        .appearanceButton.sigAboutRequested += func|window = me|(_)
        {
            window.showAbout()
        }
    }

    // Builds the shared search row. The host reserves its space above the document.
    private mtd createSearchBar()
    {
        let theme          = me.theme()
        let metrics        = me.themeMetrics()
        let height         = themeActionButtonSize(metrics)
        let searchIconSize = themeActionIconSize(metrics)
        with .searchBar = FloatingPanel.create(me, id: "scope.search")
        {
            .padding = {x: SearchGroupSpacing, y: SearchGroupSpacing, z: SearchGroupSpacing, w: SearchGroupSpacing}
            .hide()
        }

        .searchGroup = Wnd.create!{Wnd}(.searchBar)
        .searchGroup.backgroundStyle = .Transparent
        with .searchBox = EditBox.create(.searchGroup, "", {0, 0, SearchFieldWidth, height}, flags: .ClearButton)
        {
            .setIcon(theme.icon(.Search, searchIconSize))
            .setPlaceholder(appStrings().ui_Search)
            .setValidator(func|window = me|(edit)->EditBoxCheckResult => window.validateSearchEdit(edit))
            .sigTextChanged += func|window = me|(_)
            {
                window.restartSearch(keepPosition: window.hasScrolledSource())
            }

            .sigSubmitted += func|window = me|(_)
            {
                if window.isExploring()
                {
                    window.explorer!.focusContent()
                }
                else
                {
                    window.findNext()
                }
            }

            .sigCancelled += func|window = me|(_)
            {
                window.hideSearch()
            }

            // An Explorer's empty field folds back to its glyph once the keyboard has gone
            // elsewhere, leaving the room to the name of the folder.
            .sigFocusLost += func|window = me|(_)
            {
                if window.isExploring() and window.searchBox.text().count == 0
                {
                    window.explorer!.foldFilter()
                }
            }

            .enable(false)
        }

        .searchNavigation = Wnd.create!{Wnd}(.searchGroup)
        .searchNavigation.backgroundStyle = .Transparent
        with .searchCountLabel = Label.create(.searchNavigation, "", {}, null, .SecondaryText)
        {
            .style.setFont(theme.createDefaultFontFs(12), .Regular)
            .setTextAlignment(.Center, .OpticalCenter)
        }

        with .searchPrevious = Viewer.createActionButton(.searchNavigation, .SearchPrevious)
        {
            .setToolTip(appStrings().ui_SearchPrevious, Input.formatKeyShortcut(.Shift, .F3))
            .sigPressed += func|window = me|(_) { window.findPrevious() }
            .enable(false)
        }

        with .searchNext = Viewer.createActionButton(.searchNavigation, .SearchNext)
        {
            .setToolTip(appStrings().ui_SearchNext, Input.formatKeyShortcut(.None, .F3))
            .sigPressed += func|window = me|(_) { window.findNext() }
            .enable(false)
        }

        with .searchCancelButton = Viewer.createActionButton(.searchNavigation, .Stop)
        {
            .toolTip    = appStrings().ui_SearchCancel
            .sigPressed += func|window = me|(_) { window.cancelSearch() }
            .hide()
        }

        with .searchOptionsButton = Viewer.createActionMenuButton(.searchGroup, .MatchWholeWord)
        {
            .toolTip    = appStrings().ui_SearchOptions
            .sigPressed += func|window = me|(_) { window.showSearchOptionsMenu() }
        }

        with .searchCloseButton = Viewer.createActionButton(.searchGroup, .WndClose)
        {
            .setToolTip(appStrings().ui_CloseSearch, Input.formatKeyShortcut(.None, .Escape))
            .sigPressed += func|window = me|(_) { window.hideSearch() }
        }

        .searchResults = ViewerSearchResults.create(me)
    }

    // Builds the floating bar the active viewer's commands stand in, at the foot of the document.
    private mtd createViewerBar()
    {
        // The viewer's commands stand on a mini-bar: its small corner and its tight padding.
        with .viewerBar = FloatingPanel.create(me, {0, 0, 0, BarHeight}, "scope.commands")
        {
            let metrics = me.themeMetrics()
            let pad     = metrics.miniBar_Padding
            .corner  = metrics.miniBar_Corner
            .padding = Math.Vector4{x: pad * 2, y: pad, z: pad * 2, w: pad}
            .hide()
        }

        .createCellCaption()
    }

    private mtd showViewerOverlay(panel: *FloatingPanel, show: bool, animate = true)
    {
        if not animate
        {
            panel.show(show)
            return
        }

        if panel.isLocallyVisible() == show
        {
            return
        }

        let metrics  = .themeMetrics()
        let duration = Time.Duration.fromSeconds(metrics.motion_PanelSeconds)
        if show
        {
            let travel = metrics.motion_AnchorTravel
            discard .app().animator.arrive(panel, {0, travel}, duration, .EaseInOut)
        }
        else
        {
            discard .app().animator.leave(panel, duration, .EaseInOut)
        }
    }

    // A window on its own, outside any workspace, names its file on a chip in the strip. In a
    // workspace the tab does, one or many: a single file is a single tab.
    mtd hasSoloCaption()->bool => not .fullScreen and not .workspace

    mtd hasViewCaption()->bool
    {
        if .isExploring() and not .workspace
        {
            return false
        }

        if .currentFile.isEmpty() and
           not .hasFileRequest() and
           not .isExploring() and
           not .isLocationViewer()
        {
            return false
        }

        if not .workspace
        {
            return .hasSoloCaption()
        }

        return .workspace.vacancy != me and
               (.hasSoloCaption() or .workspace.usesCellCaptions()) and
               (not .fullScreen or .workspace.isTiled())
    }

    // A grid cell keeps its reading line for its name and cross, even with nothing else to read.
    // A folder cell has none: its own foot counts what it holds.
    mtd hasCellFooter()->bool => .hasViewCaption() and not .isExploring() and (.workspace?.usesCellCaptions() orelse false)

    // Sets the name of the view and the cross that closes it: centred in the strip on its chip for
    // a single file, at the start of the reading line for a grid cell. A single view without a
    // file, the home or a folder, names nothing and has no cross; a folder cell shows its path in
    // its own header instead.
    mtd layoutCellCaption()
    {
        if .paneBar != null
        {
            .paneBar.refresh()
        }

        if .cellCaption == null
        {
            return
        }

        let caption   = .cellCaption
        let exploring = .isExploring()
        let location  = .isLocationViewer()
        let places    = exploring and .explorer!.showingPlaces()
        let footer    = .workspace?.usesCellCaptions() orelse false

        // A cell with no displayed file can still be closed while its first frame is prepared.
        var path = .currentFile.isEmpty() ? .desiredFile() : .logicalFile()
        if location
        {
            path = .locationRequest.paths[0]
        }
        else if exploring
        {
            let explorer = unwrap .explorer
            path = places ? "" : (explorer.listing.path.isEmpty() ? explorer.requested : explorer.listing.path)
        }

        // A folder cell of a grid names its folder at the start of the Explorer's foot, with the
        // cross that closes it, as a file cell does on its reading line. A single folder view
        // shows its path in its own header and names nothing.
        let name = places or (exploring and .explorer!.treeMode) ? appStrings().home_Places :
                   (Path.fileName(path) orelse path)
        if not .hasViewCaption() or (exploring and not footer) or name.count == 0
        {
            caption.hide()
            caption.close.hide()
            .readingLine.computeLayout()
            .explorer?.layoutFoot()
            return
        }

        let action   = footer ? appStrings().scene_CloseView : appStrings().ui_CloseFile
        let shortcut = .acceptsViewCommands() and .isWorkspaceActive() ? .keyShortcutName(ViewerCommands.Close) : String{}
        setViewCloseHint(caption.close, name, action, shortcut)
        caption.close.show()

        var parent = footer ? cast(*Wnd, .readingLine) : cast(*Wnd, me)
        if exploring
        {
            parent = (unwrap .explorer).foot
        }

        if caption.parent != parent
        {
            caption.setParent(parent)
        }

        let label = footer ? .workspace!.mediaCaption(me, name) : String.from(name)
        let size  = themeRowIconSize(.themeMetrics())
        .refreshFollowLink(footer)
        let icon = exploring or location ? .directoryGlyph(path, size) : .fileNameIcon(name, size)
        caption.setFile(path, label, icon)
        caption.setFramed(not footer)
        caption.setCell(footer)
        caption.markActive(footer and .workspace!.marksActiveCell(me))
        caption.show()
        .readingLine.computeLayout()
        .explorer?.layoutFoot()
        if footer
        {
            return
        }

        let frame  = .surface!.wnd
        let room   = frame.captionContentRect()
        let width  = caption.widthFor(room.width)
        let x      = Math.clamp(frame.clientRect().horzCenter() - width * 0.5, room.x, Math.max(room.x, room.right() - width))
        let origin = .surfaceToLocal(frame.localToSurface(Math.Point{x, room.vertCenter()}))
        caption.place(origin.x, origin.y, width)
    }

    // Shows the linked Explorer's path on the focus shortcut in the reading line.
    private mtd refreshFollowLink(footer: bool)
    {
        let folder = footer ? .workspace!.linkedExplorerFolder(me) : String{}
        if folder.isEmpty()
        {
            .followLink.hide()
            return
        }

        .followLink.toolTip = folder
        .followLink.show()
    }

    private mtd createCellCaption()
    {
        .cellCaption = ViewerFileCaption.create(me)
        .cellCaption.close.sigPressed += func|document = me|(_)
        {
            if document.workspace
            {
                document.workspace.closeDocument(document)
            }
            else
            {
                document.closeFile()
            }
        }

        .readingLine.caption = .cellCaption

        // The link returns focus to the Explorer that feeds this cell.
        with .followLink = IconButton.createQuiet(.readingLine, menu: false)
        {
            .setIcon(me.theme().icon(.Link, themeRowIconSize(me.themeMetrics())))
            .updateFlags(.IconOnly)
            .resize(Explorer.ControlSize, Explorer.ControlSize)
            .sigPressed += func|document = me|(_) { discard document.workspace?.focusLinkedExplorer(document) orelse false }
            .hide()
        }
    }

    // Builds the sheet of readings `I` opens.
    private mtd createSheet()
    {
        .information = ViewerInformation.create(me, me)
        .infoSheet   = InfoSheet.create(me, "scope.information", closeButton: false)
        .infoSheet.setFillHeight(true)
    }

    // Gives the sheet its air from the top and the bottom of the window or pane it stands in.
    private mtd setInformationMargins(top, bottom: f32)
    {
        if .infoSheet.margin.y == top and .infoSheet.margin.w == bottom
        {
            return
        }

        .infoSheet.margin.y = top
        .infoSheet.margin.w = bottom
        .infoSheet.itf.onLayout()
    }

    // Reports whether the window has the room to keep the information beside the document: not in
    // full screen, nor in a cell or a window too narrow for both.
    mtd docksInformation()->bool
    {
        if .fullScreen
        {
            return false
        }

        let metrics = .themeMetrics()
        let panel   = RightPanelMinWidth + metrics.floating_Inset + metrics.splitView_BarSize
        let outline = .mainSplitter.isPaneVisible(LeftPanelIndex) ? panel : 0
        return .clientRect().width >= DocumentMinWidth + panel + outline
    }

    // Reports whether the information stands beside the document now.
    mtd informationDocked()->bool => .infoSheet != null and .infoSheet.docked and .infoSheet.isLocallyVisible()

    mtd rememberInformationWidth()
    {
        if .informationDocked()
        {
            .informationWidth = .mainSplitter.items[RightPanelIndex]!.size
        }
    }

    // Stands the information in the right lane when the window has the room, or floats it over the
    // document, then shows what the lane holds.
    mtd placeInformation()
    {
        if .infoSheet == null
        {
            return
        }

        let docked = .docksInformation()
        if docked != .infoSheet.docked
        {
            .rememberInformationWidth()
            .infoSheet.setParent(docked ? .informationHost : cast(*Wnd, me))
            .infoSheet.setDocked(docked)
            if not docked and .infoSheet.isLocallyVisible()
            {
                .infoSheet.bringToFront()
            }
        }

        .refreshRightLane()
    }

    // Gives the right lane to the information, else to the panel of the viewer, else to neither.
    //
    // The lane holds one panel at a time: opening either closes the other.
    private mtd refreshRightLane()
    {
        let item        = unwrap .mainSplitter.items[RightPanelIndex]
        let information = .informationDocked()
        let button      = .currentSidePanelButton
        let side        = not information and
                          not .fullScreen and
                          button and
                          button.id != OutlineToggleId and
                          button.isChecked
        let view    = information ? .informationHost : side ? .currentSidePanelHost orelse .sidePanelPlaceholder : .sidePanelPlaceholder
        let changed = item.view != view
        if changed
        {
            item.view.hide()
            .mainSplitter.setPaneVisible(RightPanelIndex, false)
            item.view = view
        }

        let shown = information or side
        view.show(shown)
        if changed and shown
        {
            let gutter = .themeMetrics().floating_Inset
            if information
            {
                item.size = .informationWidth > 0 ? .informationWidth : .themeMetrics().infoSheet_Width
            }
            else
            {
                item.size = (.rightPanelWidth > 0 ? .rightPanelWidth : RightPanelDefaultWidth) + gutter
            }

            item.size = Math.clamp(item.size, item.minimumSize, item.maximumSize)
        }

        if .mainSplitter.isPaneVisible(RightPanelIndex) != shown
        {
            .mainSplitter.setPaneVisible(RightPanelIndex, shown)
            .mainSplitter.applyLayout()
        }
    }

    // Follows the toggle of the panel a viewer keeps beside its document.
    mtd sidePanelToggled(button: *IconButton)
    {
        if .currentSidePanelButton != button
        {
            return
        }

        if button.id == OutlineToggleId
        {
            .updateOutlineCaptionState()
            .placeInformation()
        }
        else if button.isChecked and .informationDocked()
        {
            .keepInformation(false)
            .closeInformation()
        }
        else
        {
            .refreshRightLane()
        }
    }

    // Builds the document with its home, the faint line of readings at its foot,
    // and the loading and search overlays drawn above the active viewer.
    private mtd createDocumentPanel()
    {
        with .documentHost = Wnd.create!{Wnd}(.mainSplitter)
        {
            .backgroundStyle = .Transparent
        }

        with .readingLine = ViewerReadingLine.create(me)
        {
            .dockStyle = .Bottom
            .margin    = Math.Vector4{ViewerReadingLine.LeftInset, 0, ViewerReadingLine.RightInset, ViewerReadingLine.BottomInset}
            .hide()
        }

        .paneBar = PaneBar.create(.documentHost, me)

        with .documentPanel = Wnd.create!{Wnd}(.documentHost)
        {
            .dockStyle       = .Center
            .backgroundStyle = .View
        }

        .home = ViewerHome.create(.documentPanel, me)

        // The editor can measure its scroll range during paint, while the cover keeps that
        // preliminary frame off screen. Apply the saved position after the editor has drawn.
        with .readingCover = Wnd.create!{Wnd}(.documentPanel, "scope.readingCover")
        {
            .dockStyle       = .Center
            .backgroundStyle = .View
            .wndFlags        |= WndFlags.TopMost | WndFlags.Disabled
            .hookOnEvent     = func|window = me|(_, evt)
            {
                if evt is PaintEvent
                {
                    window.finishReadingRestore(afterPaint: true)
                }

                return false
            }

            .hide()
        }

        .loadingOverlay = ViewerLoadingOverlay.create(.documentPanel)
        .searchOverlay  = ViewerSearchOverlay.create(.documentPanel)
        with .outlinePanelPlaceholder = Wnd.create!{Wnd}(.mainSplitter)
        {
            .backgroundStyle = .Transparent
            .hide()
        }

        let gutter           = .themeMetrics().floating_Inset
        let leftWidth        = (.leftPanelWidth > 0 ? .leftPanelWidth : RightPanelDefaultWidth) + gutter
        with let outlineItem = .mainSplitter.addPane(.outlinePanelPlaceholder, leftWidth)
        {
            .minimumSize  = RightPanelMinWidth + gutter
            .maximumSize  = RightPanelMaxWidth + gutter
            .preserveSize = true
        }

        .mainSplitter.addPane(.documentHost).minimumSize = DocumentMinWidth
        with .sidePanelPlaceholder = Wnd.create!{Wnd}(.mainSplitter)
        {
            .backgroundStyle = .Transparent
            .hide()
        }

        with let sideItem = .mainSplitter.addPane(.sidePanelPlaceholder, RightPanelDefaultWidth + gutter)
        {
            .minimumSize  = RightPanelMinWidth + gutter
            .maximumSize  = RightPanelMaxWidth + gutter
            .preserveSize = true
        }

        .mainSplitter.setPaneVisible(LeftPanelIndex, false)
        .mainSplitter.setPaneVisible(RightPanelIndex, false)
        with .informationHost = Wnd.create!{Wnd}(.mainSplitter)
        {
            .backgroundStyle = .Transparent
            .hide()
        }
    }

    // A splitter inside a cell shares the available width between the document and its optional side panel.
    func fitDocumentPanes(splitter: *SplitterCtrl, width: f32)
    {
        if splitter.items.count <= RightPanelIndex
        {
            return
        }

        let metrics = splitter.themeMetrics()
        let panel   = RightPanelMinWidth + metrics.floating_Inset
        let room    = Math.max(0, width - metrics.splitView_BarSize)
        let scale   = Math.min(1.0, room / (DocumentMinWidth + panel))
        splitter.items[LeftPanelIndex]!.minimumSize     = Math.floor(panel * scale)
        splitter.items[RightPanelIndex]!.minimumSize    = Math.floor(panel * scale)
        splitter.items[DocumentPanelIndex]!.minimumSize = Math.floor(DocumentMinWidth * scale)
    }

    // Keeps the document below the strip floating over the top of the window, out of full screen,
    // and the panels beside it the floating inset away from the top as well, as the sheet stands.
    mtd updateDocumentInsets()
    {
        let metrics = .themeMetrics()
        let inset   = .hasViewCaption() ? Math.clamp(.clientRect().width / 16, metrics.miniBar_Padding, metrics.floating_Inset) : metrics.floating_Inset
        .readingLine.margin.x = Math.min(inset, ViewerReadingLine.LeftInset)
        .readingLine.margin.z = ViewerReadingLine.RightInset
        let compact    = .compactVideoCell()
        let tiledVideo = .currentView is Viewers.Film.Panel and (.workspace?.isTiled() orelse false)
        let strip      = .fullScreen or .isEdgeToEdge() ? 0.0 : .stripInset()
        let search     = .searchBar != null and .searchBar.isLocallyVisible() ?
                         Math.max(.searchBar.position.height, themeActionButtonSize(metrics)) + metrics.floating_Inset : 0
        .documentHost.padding = Math.Vector4{0, strip + search, 0, 0}
        if let markdown = readingMarkdownView(.currentView)
        {
            // Let the page reach the chrome when both use the same reading appearance.
            if Viewers.MarkdownText.g_ViewerSettings.themeIndex == 0 or .appearanceButton.appearanceTheme == .Document
            {
                .documentHost.padding.y = 0
                markdown.padding.y      = strip + search
            }
            else
            {
                markdown.padding.y = 0
            }
        }

        if .viewerBar != null
        {
            let commands = visibleViewerCommands(.currentCommands)
            if .currentView is Viewers.Film.Panel as film where film.bottomVeil.compact != compact
            {
                film.bottomVeil.compact = compact
                let height = compact ? themeActionButtonSize(metrics) : Viewers.Film.BottomHeight

                // Only the height changes: the width asked for outlives the narrow cell.
                film.commands.resize(film.commands.preferredSize.x, height)
            }

            if .currentView is Viewers.Sound.Panel as sound
            {
                let bar = Viewers.Sound.TransportHeight + .viewerBar.padding.y + .viewerBar.padding.w
                sound.setCompactTransport((.workspace?.isTiled() orelse false) and .clientRect().height < 3 * bar)
            }

            // The dedicated comparison paints its own canvas above the two transport bars.
            let comparison = tiledVideo and
                             (.workspace?.wantsComparisonSheet() orelse false) and
                             (.workspace?.isMediaScene() orelse false) and
                             not .fullScreen
            let clearance = comparison ? metrics.floating_Inset : metrics.miniBar_Distance
            .documentPanel.margin.w = commands and comparison ?
                                      commands.position.height + .viewerBar.padding.y + .viewerBar.padding.w +
                                      2 * clearance : 0
        }

        if .currentSidePanelHost is ViewerSidePanelHost as side
        {
            side.placeBelowStrip(strip)
        }
    }

    mtd compactVideoCell()->bool
    {
        return .currentView is Viewers.Film.Panel and
               (.workspace?.isTiled() orelse false) and
               .clientRect().height < 3 * (Viewers.Film.BottomHeight + 2 * .viewerBar.padding.y)
    }

    private mtd hookChildEvents()
    {
        // The splitter's resize precedes its panes. Align overlays only once the document has
        // received its new bounds, so a narrower window cannot leave search outside the work.
        .documentPanel.hookOnEvent = func|window = me|(_, evt)
        {
            if evt is ResizeEvent
            {
                window.layoutFloatingParts()
            }

            return false
        }

        .hookOnChildEvent = func|window = me|(_, evt)
        {
            switch evt
            {
            case KeyEvent as key where key.kind == .Pressed and key.key == .Space and key.modifiers == .Control:
                window.sendCommandEvent(ViewerCommands.Lens)
                return true

            case KeyEvent as key where window.routePlaybackKey(key):
                return true

            case KeyEvent as key where window.routeSearchNavigationKey(key):
                return true

            case MouseEvent as mouse where window.routeHistoryButton(mouse):
                return true

            case MouseEvent as mouse where mouse.kind == .Move or mouse.kind == .Enter:
                window.notePointer(mouse.surfacePos)

            case TaskEvent:
                window.retryRetirement()
            }

            return false
        }
    }
}
