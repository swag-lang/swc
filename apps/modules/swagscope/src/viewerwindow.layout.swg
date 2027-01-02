using Core, Gui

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

        // The strip keeps one menu for the window; the theme and language open from it.
        .appearanceButton.hide()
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

        with .searchTarget = Label.create(.searchBar, "", flags: .SecondaryText | .Ellipsis)
        {
            .style.setFont(theme.createDefaultFontFs(12), .Regular)
            .setTextAlignment(.Right, .OpticalCenter)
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

    // A window on its own, outside any workspace, names its file in its top bar, not in the title.
    // In a workspace the tab does, one or many: a single file is a single tab.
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

    // A grid cell keeps its reading line, even with nothing to read, so the cells of a row stay level.
    // A folder cell has none: its own foot counts what it holds.
    // Shows on the top bar of the pane what applies to it now: its form, path and actions.
    mtd refreshPaneChrome()
    {
        .refreshPaneBar()
        if .isExploring()
        {
            .explorer?.layoutTools()
        }
    }

    // Shows on the pane what its document offers: its outline and what it holds, each marked while
    // it is open.
    mtd refreshReadingTools()
    {
        if .readingLine == null or .readingLine.outline == null or .readingLine.contents == null
        {
            return
        }

        let text     = appStrings()
        let size     = themeRowIconSize(.themeMetrics())
        let selected = .acceptsViewCommands()
        let reading  = not .isExploring() and not .fullScreen
        let toggle   = .currentSidePanelButton
        let outline  = .readingLine.outline
        outline.show(reading and toggle and toggle.id == OutlineToggleId)
        outline.setIcon(.scopeIcon(.DocumentOutline, size))
        outline.setToolTip(outlineTitle(), Input.formatKeyShortcut(Input.KeyModifiers.Control | .Shift, .O))
        outline.setChecked(toggle and toggle.id == OutlineToggleId and toggle.isChecked)
        outline.enable(selected)

        let inContents = .exploredDocument().count != 0
        let contents   = .readingLine.contents
        contents.show(reading and (inContents or .holdsContents()))
        contents.setIcon(.theme().icon(.ExploreFolder, size))
        contents.setToolTip(inContents ? text.cmd_ReadDocument : text.cmd_ExploreContents, Input.formatKeyShortcut(.Alt, .Down))
        contents.setChecked(inContents)
        contents.enable(selected)
        .readingLine.computeLayout()
    }

    mtd hasCellFooter()->bool => .hasViewCaption() and not .isExploring() and (.workspace?.usesCellCaptions() orelse false)

    // Brings the top bar, which names the file and carries its cross, up to the window's state.
    mtd refreshPaneBar()
    {
        if .paneBar != null
        {
            .paneBar.refresh()
        }

        .refreshPaneLinkButton(unwrap .readingLine.link)
        if .home != null and .home.isLocallyVisible()
        {
            .home.empty?.refresh()
        }

        .refreshReadingTools()
        .explorer?.layoutFoot()
    }

    // Builds the sheet of readings `I` opens.
    private mtd createSheet()
    {
        .information = ViewerInformation.create(me, me)
        .infoSheet   = InfoSheet.create(me, "scope.information")
        .infoSheet.sigCloseRequested += func|window = me|(_)
        {
            window.keepInformation(false)
            window.sheetToggled(false)
        }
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

    // Only the active tiled document lends its controls to the workspace.
    mtd sharesTools()->bool => .workspace and .workspace.primary != null and .workspace.isTiled() and
                               .workspace.scene()!.visibleLayout() != .Single and not .workspace.wantsComparisonSheet() and
                               not .workspace.focusOnGrid and not .fullScreen and .isWorkspaceActive()

    mtd sharedInformation()->bool => .infoSheet != null and .infoSheet.isLocallyVisible() and .sharesTools()

    mtd sharedFind()->bool => .searchBar != null and .searchBar.isLocallyVisible() and .sharesTools() and
                              not .isExploring() and not .traceSearchNavigation()

    // The workspace supplies the inspector host for all tiled readers. A single
    // reader docks the sheet in its own splitter only when both sides fit.
    mtd docksInformation()->bool
    {
        if .fullScreen
        {
            return false
        }

        if .sharesTools()
        {
            return true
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
        if .informationDocked() and .infoSheet.parent == .informationHost
        {
            .informationWidth = .mainSplitter.items[RightPanelIndex]!.size
        }
    }

    // Stands the information in the right lane when the window has the room, or floats it over the
    // document, then shows what the lane holds.
    mtd placeInformation()
    {
        // A window that is being destroyed still lays out, and moves nothing.
        if .infoSheet == null or .isPendingDestroy
        {
            return
        }

        let shared = .sharedInformation()
        let docked = .docksInformation()
        let parent = shared ? .workspace!.inspector : docked ? .informationHost : cast(*Wnd, me)
        if parent != .infoSheet.parent or docked != .infoSheet.docked
        {
            .rememberInformationWidth()
            .infoSheet.setParent(parent)
            .infoSheet.owner = shared ? me : null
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
        let information = .informationDocked() and not .sharedInformation()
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
            .refreshReadingTools()
            .placeInformation()
        }
        else if button.isChecked and .informationDocked() and not .sharedInformation()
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
            .link     = createPaneLinkButton(me.readingLine, me)
            .contents = createPaneToolButton(me.readingLine, me, ViewerCommands.ExploreContents, "scope.reading.contents")
            .outline  = createPaneToolButton(me.readingLine, me, ViewerCommands.Outline, "scope.reading.outline")
            .lock     = createPaneMark(me.readingLine, "scope.reading.private")
            .store    = createPaneMark(me.readingLine, "scope.reading.filestore")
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
        let searchGap  = .shortSearch() ? SearchGroupSpacing : metrics.floating_Inset
        let search     = .searchBar != null and .searchBar.isLocallyVisible() and not .sharedFind() ?
                         Math.max(.searchBar.position.height, themeActionButtonSize(metrics)) + searchGap : 0
        .documentHost.padding = Math.Vector4{0, strip + search, 0, 0}
        if let markdown = readingMarkdownView(.currentView)
        {
            // With no top bar between them, let the page reach the chrome when both use the same
            // reading appearance.
            if not .hasPaneBar() and (Viewers.MarkdownText.g_ViewerSettings.themeIndex == 0 or .appearanceButton.appearanceTheme == .Document)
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
            // Hold the same space through pointer motion. A reader must be able to
            // scroll its last line, cell or glyph clear of the command buttons.
            .documentPanel.margin.w = commands and (comparison or .reservesViewerBar() and not .shortSearch()) ?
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
        .documentPanel.hookOnEvent = func|window = me|(panel, evt)
        {
            if evt is MoveEvent as moved
            {
                window.holdLeavingPage(moved.oldPos - Math.Point{panel.position.x, panel.position.y})
                return false
            }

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
