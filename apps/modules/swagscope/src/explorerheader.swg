#global internal

using Core, Gui, Pixel

// A small chip naming one filter of the listing, on the Arc selection ground. Pressing it, or its
// cross, lifts the filter.
struct ExplorerChip
{
    using wnd: Wnd

    text:       String
    sigCleared: SigArray!{func||(*ExplorerChip)}
    late close: *IconButton
}

impl IWnd for ExplorerChip
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let corner  = .themeMetrics().corner_Chip
        let rect    = .clientRect()
        painter.setAntialiased(true)
        painter.fillRoundRect(rect, corner, corner, colors.selection)

        let font = unwrap .font().regular
        let room = Math.max(rect.width - ExplorerChip.LeadingInset - ExplorerChip.CloseGap - ExplorerChip.CloseSize - ExplorerChip.TrailingInset, 0)
        let text = Painter.elideString(.text.toString(), font, room, .deviceScale())
        painter.drawString(ExplorerChip.LeadingInset, font.opticalLineTop(rect.vertCenter()), text.toString(), font, colors.text)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Released and evt.button == .Left
        {
            .sigCleared.call(me)
            return
        }

        evt.accepted = false
    }
}

impl ExplorerChip
{
    const Height        = 22.0
    const LeadingInset  = 8.0
    const TrailingInset = 3.0
    const CloseGap      = 3.0
    const CloseSize     = 16.0
    const MaxWidth      = 160.0

    func create(parent: *Wnd)->*ExplorerChip
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends parent
    {
        with let result = Wnd.create!{ExplorerChip}(parent, "scope.explorer.chip")
        {
            .backgroundStyle = .Transparent
            .toolTip         = appStrings().explore_ClearFilter
            .style.setFont(parent.theme().createDefaultFontFs(12), .Regular)
            .hide()
        }

        with result.close = IconButton.create(result, parent.theme().icon(.WndClose, parent.themeMetrics().chevron_Size), flags: .Overlay | .CenterContent | .IconOnly)
        {
            .focusPolicy = .None
            .setForm(.RoundedRectangle)
            .sigPressed += func|chip = result|(_) { chip.sigCleared.call(chip) }
        }

        return result
    }

    // Writes the words of the chip.
    mtd setLabel(text: string)
    {
        if .text.toString() != text
        {
            .text = text
            .invalidate()
        }
    }

    // Returns the width the words and the cross want, at most `room`.
    mtd widthFor(room: f32)->f32
    {
        let font   = unwrap .font().regular
        let width  = Math.ceil(Painter.measureStringSnapped(.text.toString(), font, deviceScale: .deviceScale()))
        let wanted = LeadingInset + width + CloseGap + CloseSize + TrailingInset
        return Math.min(Math.min(wanted, MaxWidth), Math.max(room, 0))
    }

    // Places the chip, with its cross at the end.
    mtd place(x, y, width: f32)
    {
        .setPosition({Math.round(x), Math.round(y), width, Height}, computeLayout: false)
        .close.setPosition({width - TrailingInset - CloseSize, Math.round((Height - CloseSize) * 0.5), CloseSize, CloseSize}, computeLayout: false)
    }
}

impl Explorer
{
    mtd layoutTools()
    {
        if .layingHeader or .grid == null
        {
            return
        }

        .layingHeader = true
        defer .layingHeader = false

        let metrics = .themeMetrics()
        let inset   = PageMargin
        .header.padding.x       = inset
        .header.padding.z       = inset
        .foot.padding.x         = inset
        .foot.padding.z         = inset
        .list.margin.x          = inset - ExplorerGrid.CellInset
        .list.margin.z          = inset - ExplorerGrid.CellInset
        .archiveHeader.margin.x = .list.margin.x
        .archiveHeader.margin.z = .list.margin.z
        .scroll.margin.x        = .list.margin.x
        .scroll.margin.z        = .list.margin.z
        if .folderTree
        {
            .folderTree.margin.x = .list.margin.x
            .folderTree.margin.z = .list.margin.z
        }

        .title.hide()
        .tools.show()
        .status.hide()
        .header.position.height = HeaderHeight
        .foot.position.height   = FootHeight
        .foot.margin.w          = ViewerReadingLine.BottomInset
        .applyLayout()
        .refreshFolderTreeSelection()
        let side   = metrics.spinner_Size
        let center = (.header.position.bottom() + .foot.position.y) * 0.5
        .loadingSpinner.setPosition({.clientRect().horzCenter() - side * 0.5, center - side * 0.5, side, side}, computeLayout: false)

        .refreshNavigation()

        let line  = unwrap .tools.parent
        let space = line.clientRect().width
        let top   = Math.round((HeaderHeight - ControlSize) * 0.5)

        let places    = .showingPlaces()
        let exploring = .window.isExploring()
        let listing   = not places and not .treeMode
        let open      = listing and .filterOpen and exploring
        let query     = .filter.text()
        .refreshPinnedFolderButton()
        .pinFolder.show(listing and .pinFolder.isLocallyVisible())
        .extractAll.show(listing and .listing.isArchive and not .listing.archive.entries.isEmpty())
        .modeMenu.show(not places)
        .sortButton.show(listing and exploring and .mode != .Details)
        let texts     = appStrings()
        let direction = .descending ? texts.cmd_SortDescending : texts.cmd_SortAscending
        .sortButton.setIcon(.sortDirectionIcon())
        .sortButton.toolTip = Format.toString("% · %", sortCommandName(.sortColumn), direction)
        .sortButton.setQuietText(.sortLabel())
        .sortButton.resize(Math.ceil(.sortButton.itf.measureContent({}).x), ControlSize)
        .searchButton.show(listing)

        // Among several panes, only the one the keys act on, or under the pointer, offers its
        // actions; an open search keeps its own.
        let acting = .window.paneActsShown() or open
        if not acting
        {
            .pinFolder.hide()
            .extractAll.hide()
            .modeMenu.hide()
            .sortButton.hide()
            .searchButton.hide()
        }

        .moreButton.show(acting and (.window.workspace != null or space >= 420))
        .closeButton.show(acting and (.window.workspace?.scene()?.views.count orelse 0) > 1)

        // A field or a filter chip needs the room the names of the forms would take.
        let filtering = listing and (open or query.count != 0 or .hasKindFilter())
        .paneForm.refresh(space < (filtering ? 960 : 640), folded: space < PaneSelector.FoldWidth)
        .paneForm.show()
        let modeIcon = .theme().icon(.Options, themeRowIconSize(metrics))
        .modeMenu.setIcon(modeIcon)
        .tools.spacing = ControlGap

        // Move archive extraction into View first, then the sort control if its label cannot fit.
        let wanted       = CrumbMinimum + (open ? 180.0 : 0.0)
        let historyCount = .treeMode and places and not .history.canGoForward() ? 0_u64 : 3_u64
        var toolsWidth   = 0.0
        let fieldMinimum = ViewerWindow.SearchFieldWidth * .deviceScale()
        .modeMenu.setArrowPosition(.None)
        .modeMenu.setQuietText("")
        .modeMenu.resize(ControlSize, ControlSize)
        for tier in 2
        {
            if tier >= 1
            {
                .extractAll.hide()
            }

            toolsWidth = Math.ceil(.tools.itf.measureContent({}).x)
            if space - .navigationWidth(historyCount) - 2 * HeaderGap - toolsWidth >= wanted
            {
                break
            }
        }

        // Then the form selector folds into one button.
        if space - .navigationWidth(historyCount) - 2 * HeaderGap - toolsWidth < wanted
        {
            .paneForm.refresh(true, folded: true)
        }

        // Then the history buttons leave, then the pin, the linked pane and the search glyph, which
        // the View menu, the lens and the keyboard still reach: the name of the folder is the last thing
        // the line keeps.
        var navCount = historyCount
        while navCount > 1 and space - .navigationWidth(navCount) - 2 * HeaderGap - toolsWidth < wanted
        {
            navCount -= 1
        }

        .pinFolder.show(.pinFolder.isLocallyVisible() and space - .navigationWidth(navCount) - 2 * HeaderGap - toolsWidth >= wanted)
        toolsWidth = Math.ceil(.tools.itf.measureContent({}).x)

        // A very narrow cell then gives up the pane controls, which the menu of the path still
        // offers.
        if space - .navigationWidth(navCount) - 2 * HeaderGap - toolsWidth < wanted
        {
            .moreButton.hide()
            toolsWidth = Math.ceil(.tools.itf.measureContent({}).x)
        }

        if space - .navigationWidth(navCount) - 2 * HeaderGap - toolsWidth < wanted
        {
            .paneForm.hide()
        }

        .searchButton.show(listing and
                           acting and
                           (open or space - .navigationWidth(navCount) - 2 * HeaderGap - toolsWidth >= wanted))
        toolsWidth = Math.ceil(.tools.itf.measureContent({}).x)
        .tools.setPosition({Math.max(space - toolsWidth, 0), top, toolsWidth, ControlSize})
        .tools.computeLayout()
        var right = .tools.position.x - HeaderGap

        // An open field takes room from history, then from its opener and View.
        var room = right - HeaderGap - .navigationWidth(navCount)
        while open and room < fieldMinimum and navCount > 0
        {
            navCount -= 1
            room     = right - HeaderGap - .navigationWidth(navCount)
        }

        if open and room < fieldMinimum
        {
            .paneForm.hide()
            room = right - HeaderGap - .navigationWidth(navCount)
        }

        for button in [.searchButton, .moreButton, .closeButton] where open and room < fieldMinimum
        {
            button.hide()
            toolsWidth = Math.ceil(.tools.itf.measureContent({}).x)
            .tools.setPosition({Math.max(space - toolsWidth, 0), top, toolsWidth, ControlSize})
            .tools.computeLayout()
            right = toolsWidth > 0 ? .tools.position.x - HeaderGap : space
            room  = right - .navigationWidth(navCount)
        }

        // The navigation of the cell keeps its place at the start of the line.
        var x = 0.0
        .backButton.show(navCount >= 2)
        .forwardButton.show(navCount == 3)
        .upButton.show(navCount >= 1)
        if .paneForm.isLocallyVisible()
        {
            .paneForm.setPosition({x, top, .paneForm.width(), ControlSize})
            x += .paneForm.width() + HeaderGap
        }

        for button in [.backButton, .forwardButton, .upButton] where button.isLocallyVisible()
        {
            button.setPosition({x, top, ControlSize, ControlSize})
            x += ControlSize + ControlGap
        }

        let leftEdge   = x != 0 ? x - ControlGap + HeaderGap : 0.0
        var fieldWidth = 0.0
        if open
        {
            fieldWidth = room - CrumbMinimum >= 120 ? Math.min(room - CrumbMinimum, 300) : Math.clamp(room - 40, Math.min(room, fieldMinimum), 300)
            fieldWidth = Math.max(fieldWidth, 0)
        }

        if exploring
        {
            let group = .window.searchGroup
            group.setParent(line)
            group.show(open)
            if open
            {
                right -= fieldWidth
                group.setPosition({right, Math.round((HeaderHeight - FieldHeight) * 0.5), fieldWidth, FieldHeight})
                .window.searchCloseButton.hide()
                .window.searchNavigation.hide()

                // Keep match options next to the query, even when its placeholder gets shorter.
                let compact = fieldWidth < 200
                let options = Math.min(themeActionButtonSize(metrics), fieldWidth)
                .window.searchOptionsButton.show(options > 0)
                .window.searchOptionsButton.setPosition({fieldWidth - options, 0, options, FieldHeight})
                let field = .window.searchBox
                field.setPosition({0, 0, Math.max(fieldWidth - options - ViewerWindow.SearchGroupSpacing, 0), FieldHeight})
                let full        = appStrings().ui_FilterFiles
                let font        = field.font().regular orelse .theme().createDefaultFont(metrics.defaultFontSize)
                let textWidth   = Painter.measureStringSnapped(full, font, deviceScale: .deviceScale())
                let room        = field.paddedClientRect().width - field.icon.sizeX - metrics.iconText_Margin
                let placeholder = compact or textWidth > room ? appStrings().ui_FilterMode : full
                if field.name.text != placeholder
                {
                    field.setPlaceholder(placeholder)
                }

                right -= 8
            }
        }

        // One chip per filter in force, between the path and the tools; a narrow cell squeezes
        // them, then drops them, before it squeezes the path any further.
        .kindChip.setLabel(.filterKindName())
        let criteria = parseExplorerFilterCriteria(query)
        .queryChip.setLabel(criteria.name)
        .labelFactChips(ref criteria.facts)
        let before = right
        .scopeChip.setLabel(texts.explore_Folders)
        .placeChip(.scopeChip, listing and .search.below and query.count != 0, ref right, leftEdge)
        for index in reversed(.factChips.count)
        {
            .placeChip(.factChips[index], listing and index < criteria.facts.count and not open, ref right, leftEdge)
        }

        .placeChip(.queryChip, listing and not criteria.name.isEmpty() and not open, ref right, leftEdge)
        .placeChip(.kindChip, listing and .hasKindFilter(), ref right, leftEdge)

        // The path takes what remains and ellipsizes in it.
        let crumbRight = right < before ? right + ChipGap : right
        .address.setPosition({leftEdge, top, Math.max(crumbRight - leftEdge, 0), ControlSize})
        .address.refreshPath()
        .address.show()
        .layoutFoot()
        .layoutEmptyActions()
    }

    // Names a chip after each fact, creating those the header does not have yet.
    private mtd labelFactChips(facts: *const Array!{String})
    {
        while .factChips.count < facts.count
        {
            let chip = ExplorerChip.create(unwrap .tools.parent)
            chip.sigCleared += func|view = me|(cleared) { discard view.removeCriterion(cleared.text) }
            .factChips.add(chip)
        }

        for ref fact, index in deref facts
        {
            .factChips[index].setLabel(fact.toString())
        }
    }

    // Stands the two ways out of an empty filter result under the sentence that announces it.
    private mtd layoutEmptyActions()
    {
        let empty = .listingMatchesRequest and
                    not .treeMode and
                    not .showingPlaces() and
                    not .search.running and
                    not .failure.isLocallyVisible() and
                    .shown.isEmpty() and
                    (.filter.text().count != 0 or .hasKindFilter())
        .emptyBelow.show(empty and .filter.text().count != 0 and not .search.below and .canSearchBelow())
        .emptyClear.show(empty)
        if not empty
        {
            return
        }

        let text = appStrings()
        .emptyBelow.setQuietText(text.explore_SearchBelow)
        .emptyClear.setQuietText(text.explore_ClearFilters)

        // Each page writes its sentence at its own height.
        let rows  = .list.isLocallyVisible()
        let page  = rows ? .list.listView.surfaceRect() : .scroll.surfaceRect()
        let start = .surfaceToLocal(Math.Point{page.x, page.y})
        let line  = rows ? .list.lineHeight() * 2.5 : .themeMetrics().floating_Inset * 2
        let below = .emptyBelow.isLocallyVisible()
        let width = .emptyClear.position.width + (below ? .emptyBelow.position.width + HeaderGap : 0)
        var x     = Math.round(start.x + (page.width - width) * 0.5)
        for button in [.emptyBelow, .emptyClear] where button.isLocallyVisible()
        {
            button.setPosition({x, Math.round(start.y + line + ControlSize * 0.5), button.position.width, ControlSize})
            x += button.position.width + HeaderGap
        }
    }

    // Give quick listings no progress mark and keep a shown mark up for the minimum reading time.
    mtd updateFolderSpinner(now: u64)
    {
        let visible = .isLocallyVisible() and not .showingPlaces() and not .treeMode
        let waiting = visible and .load.started and not .listingMatchesRequest
        if waiting and not .loadingWantedSince
        {
            .loadingWantedSince = now
        }
        else if not waiting
        {
            .loadingWantedSince = 0
        }

        if waiting and
           not .loadingShownSince and
           now >= .loadingWantedSince + ViewerWindow.LoadingShowDelayMicroseconds
        {
            .loadingShownSince = now
        }

        let shown = visible and
                    .loadingShownSince != 0 and
                    (waiting or now < .loadingShownSince + ViewerWindow.LoadingMinVisibleMicroseconds)
        .loadingSpinner.show(shown)
        if not shown
        {
            .loadingShownSince = 0
        }

        if waiting or shown
        {
            if not .loadingTimer
            {
                .loadingTimer = .addTimer(ViewerWindow.LoadingPollInterval)
            }
        }
        else
        {
            .stopTimer(ref .loadingTimer)
        }
    }

    mtd refreshPinnedFolderButton()
    {
        let eligible = .window.canPinCurrentFolder()
        let pinned   = eligible and .window.isFolderPinned(.listing.path)
        let texts    = appStrings()
        .pinFolder.show(eligible)
        .pinFolder.setIcon(.theme().icon(pinned ? .StarFilled : .Star, themeRowIconSize(.themeMetrics())))
        .pinFolder.setQuietText("")
        .pinFolder.toolTip = pinned ? texts.explore_UnpinFolder : texts.explore_PinFolder
    }

    // Stands `chip` at the end of the room left to the path when it is wanted and fits.
    private mtd placeChip(chip: *ExplorerChip, wanted: bool, right: *f32, leftEdge: f32)
    {
        let room = deref right - leftEdge - ChipCrumbMinimum
        let fits = wanted and room >= ChipMinimum
        chip.show(fits)
        if not fits
        {
            return
        }

        let width = chip.widthFor(room)
        deref right -= width
        chip.place(deref right, Math.round((HeaderHeight - ExplorerChip.Height) * 0.5), width)
        deref right -= ChipGap
    }

    // Returns the width of the form selector and the visible history buttons.
    private mtd navigationWidth(historyCount: u64)->f32
    {
        let history = historyCount != 0 ? cast(f32, historyCount) * ControlSize + cast(f32, historyCount - 1) * ControlGap : 0
        if not .paneForm.isLocallyVisible()
        {
            return history
        }

        return .paneForm.width() + (history != 0 ? HeaderGap + history : 0)
    }

    // Enables the navigation of the cell as far as its own history goes.
    mtd refreshNavigation()
    {
        let text = appStrings()
        .backButton.enable(.history.canGoBack())
        .forwardButton.enable(.history.canGoForward())
        .upButton.enable(.canGoUp())
        .backButton.toolTip    = text.explore_Back
        .forwardButton.toolTip = text.explore_Forward
        let path = .requested.toString()
        .upButton.toolTip = path.count and Path.rootLength(path) == path.count ? text.home_Places : text.explore_Up
    }

    // Reports whether a typed character belongs to a name: a printable one that no shortcut of the
    // cell already uses. `i` belongs to the information sheet, and `p` plays an album or a cover,
    // unless they come inside a word.
    mtd typesName(evt: *KeyEvent, now: u64)->bool
    {
        if not .isLocallyVisible() or
           .treeMode or
           .showingPlaces() or
           .address.edit.isVisible() or
           .window.searchBox.hasFocus() or
           evt.modifiers.has(.Control) or
           evt.modifiers.has(.Alt)
        {
            return false
        }

        let character = evt.character
        if .jump.isLive(now)
        {
            return character >= 0x20_rune and character != 0x7F_rune
        }

        if character <= 0x20_rune or character == 0x2F_rune or character == 0x7F_rune
        {
            return false
        }

        if character == 0x69_rune or character == 0x49_rune
        {
            return false
        }

        let plays = .grid.board == .Album or .grid.board == .Covers
        return not (plays and (character == 0x70_rune or character == 0x50_rune))
    }

    // Opens the filename field in the header and gives it the keyboard.
    mtd openFilter()
    {
        if not .window.searchBox.isEnabled()
        {
            return
        }

        .filterOpen = true
        .layoutTools()
        .window.searchBox.setFocus()
        .window.searchBox.selectAll()
    }

    // Puts the field away and gives the keyboard back to the listing. A query in force stays on
    // its chip.
    mtd closeFilter()
    {
        .filterOpen = false
        .layoutTools()
        .focusContent()
    }

    // Puts an empty field away without moving the keyboard, which has already gone elsewhere. A
    // query in force keeps its field open.
    mtd foldFilter()
    {
        if .filterOpen and .filter.text().count == 0
        {
            .filterOpen = false
            .layoutTools()
        }
    }

    mtd toggleFilter()
    {
        if .filterOpen
        {
            .closeFilter()
        }
        else
        {
            .openFilter()
        }
    }

    // Lifts the text query: the field, the chip and the filter of the listing.
    mtd clearQuery()
    {
        .search.below = false
        .window.searchBox.setText("")
        .filter.setText("")
        .filterOpen = false
        .layoutTools()
    }

    // Lifts one criterion of the query, the last one when `criterion` is empty, and keeps the others
    // with the folders they look through. Returns whether the query held it.
    mtd removeCriterion(criterion: string)->bool
    {
        let criteria = parseExplorerFilterCriteria(.filter.text())
        var removed  = String.from(criterion)
        if removed.isEmpty() and criteria.facts.count
        {
            removed = criteria.facts[criteria.facts.count - 1]
        }
        else if removed.isEmpty()
        {
            removed = criteria.name
        }

        let query = explorerQueryWithout(.filter.text(), removed)
        if query == .filter.text()
        {
            return false
        }

        if query.isEmpty()
        {
            .clearQuery()
            return true
        }

        .window.searchBox.setText(query, notify: false)
        .filter.setText(query)
        .layoutTools()
        return true
    }

    // Builds the quiet line under the listing: what it holds, what is chosen, and what to do
    // with several files chosen.
    private mtd createFoot()
    {
        with .foot = Wnd.create!{Wnd}(me, Math.Rectangle{0, 0, 0, FootHeight}, "scope.explorer.foot")
        {
            .dockStyle       = .Bottom
            .backgroundStyle = .Transparent
            .padding         = Math.Vector4{PageMargin, 0, PageMargin, 0}
        }

        with .footLabel = Label.create(.foot, "", {0, 0, 0, FootHeight}, null, .SecondaryText | .Ellipsis)
        {
            .style.setFont(me.theme().createDefaultFontFs(ViewerReadingLine.FontSize), .Regular)
            .style.addStyleSheetColors("label_TextLight $label_TextFaint")
            .setTextAlignment(.Left, .OpticalCenter)
        }

        with .footSpace = Label.create(.foot, "", {0, 0, 0, FootHeight}, null, .SecondaryText)
        {
            .style.setFont(me.theme().createDefaultFontFs(ViewerReadingLine.FontSize), .Regular)
            .style.addStyleSheetColors("label_TextLight $label_TextFaint")
            .setTextAlignment(.Right, .OpticalCenter)
            .hide()
        }

        with .openLink = IconButton.createQuiet(.foot, menu: false)
        {
            .style.setStyleSheetColors("btnIcon_Text $link")
            .sigPressed += func|view = me|(_) { discard view.window.runCommand(ViewerCommands.OpenChosen) }
            .hide()
        }

        with .compareLink = IconButton.createQuiet(.foot, menu: false)
        {
            .style.setStyleSheetColors("btnIcon_Text $link")
            .sigPressed += func|view = me|(_) { discard view.window.runCommand(SceneCommands.CompareSelection) }
            .hide()
        }

        with .stopLink = IconButton.createQuiet(.foot, menu: false)
        {
            .style.setStyleSheetColors("btnIcon_Text $link")
            .sigPressed += func|view = me|(_) { discard view.window.runCommand(ViewerCommands.StopSearch) }
            .hide()
        }

        with .filesLink = IconButton.createQuiet(.foot, menu: false, id: "scope.tree.files")
        {
            .style.setStyleSheetColors("btnIcon_Text $link")
            .sigPressed += func|view = me|(_) { discard view.window.runCommand(ViewerCommands.TreeFiles) }
            .hide()
        }

        .linkButton = createPaneLinkButton(.foot, .window)
        .lockMark   = createPaneMark(.foot, "scope.explorer.private")
        .storeMark  = createPaneMark(.foot, "scope.explorer.filestore")
        .readButton = createPaneToolButton(.foot, .window, ViewerCommands.ExploreContents, "scope.explorer.read")

        // The tools of the listing end the line: views without column headers choose their sort here,
        // and one quiet glyph opens the options of the page.
        with .sortButton = IconButton.createQuiet(.foot, menu: false, id: "scope.explorer.sort")
        {
            .resize(0, ControlSize)
            .setTextPosition(.Left)
            .sigPressed += func|view = me|(_) { view.showSortMenu() }
            .hide()
        }

        with .modeMenu = IconButton.createQuiet(.foot, id: "scope.explorer.view")
        {
            .resize(0, ControlSize)
            .toolTip    = appStrings().explore_View
            .sigPressed += func|view = me|(_) { view.showModeMenu() }
        }

        with .skippedLink = IconButton.createQuiet(.foot, menu: true)
        {
            .sigPressed += func|view = me|(_) { discard view.window.runCommand(ViewerCommands.SkippedPlaces) }
            .hide()
        }
    }

    // Counts what is chosen: every file or folder, and the weight of the files.
    private mtd chosenTotals(count, weight: *u64)
    {
        deref count  = 0
        deref weight = 0
        let rows = .list.isLocallyVisible()
        for index, row in .shown
        {
            let chosen = rows ? (cast(u32, row) < .list.lineCount() and .list.isLineSelected(cast(u32, row))) : .isSelected(index)
            if not chosen
            {
                continue
            }

            deref count += 1
            if not .entries[index].directory
            {
                deref weight += .entries[index].size
            }
        }
    }

    // Writes the foot: the count of the listing, the choice, and the two ways to act on several
    // files at once.
    mtd refreshFoot()
    {
        if .foot == null
        {
            return
        }

        if .treeMode or .showingPlaces() or (.failure != null and .failure.isLocallyVisible())
        {
            .footLabel.setText("")
            .footLabel.toolTip = ""
            .footSpace.hide()
            .openLink.hide()
            .compareLink.hide()
            .stopLink.hide()
            .skippedLink.hide()
            let tree = .treeMode and (.failure == null or not .failure.isLocallyVisible())
            .filesLink.setQuietText(.treeShowsFiles() ? appStrings().explore_HideFiles : appStrings().explore_ShowFiles)
            .filesLink.show(tree)
            .layoutFoot()
            return
        }

        .filesLink.hide()

        let text         = appStrings()
        var line: String = .status.text()
        var count, weight: u64
        if not .footCount.isEmpty() and not .listing.isArchive
        {
            .chosenTotals(ref count, ref weight)
            if count
            {
                var chosen: String
                switch
                {
                case count == 1 and weight != 0: chosen = Format.toString(text.explore_OneSelectedSize, displaySize(weight))
                case count == 1:  chosen = String.from(text.explore_OneSelected)
                case weight != 0: chosen = Format.toString(text.explore_SelectedSize, count, displaySize(weight))
                default:          chosen = Format.toString(text.explore_Selected, count)
                }

                line = Format.toString("% · %", .footCount, chosen)
            }
        }

        .footLabel.setText(line)
        .footLabel.toolTip = line
        .refreshFreeSpace()
        let several = .window.workspace != null and .listingMatchesRequest and .selectedEntries().count > 1
        .openLink.setQuietText(text.cmd_OpenChosen)
        .compareLink.setQuietText(text.scene_Compare)
        .openLink.show(several)
        .compareLink.show(several)
        .stopLink.setQuietText(text.explore_Stop)
        .stopLink.show(.search.running)
        .skippedLink.setQuietText(Format.toString(text.explore_Skipped, .search.progress.skipped))
        .skippedLink.show(.search.active and .search.progress.skipped != 0)
        .layoutFoot()
    }

    // Writes the room left on the volume of the folder, read once per folder: a viewer that
    // stands in for the system's file explorer answers how much is left without being asked.
    private mtd refreshFreeSpace()
    {
        let folder = .listing.isArchive or not .window.isExploring() ? "" : .folder.toString()
        if folder != .freeSpaceFolder
        {
            .freeSpaceFolder = folder
            .freeSpace       = folder.count and g_ExplorerReadsFreeSpace ? (catch Directory.freeSpace(folder) orelse 0) : 0
        }

        let text = .freeSpace ? Format.toString(appStrings().explore_FreeSpace, displaySize(.freeSpace)) : String{}
        .footSpace.setText(text)
        .footSpace.show(text.count != 0)
    }

    // Places the line of the foot and its links, which stand at its end.
    mtd layoutFoot()
    {
        if .foot == null
        {
            return
        }

        // The link of the pane starts the line, its glyph where the words would start.
        var left = .foot.padding.x
        .window.refreshPaneLinkButton(.linkButton)
        if .linkButton.isLocallyVisible()
        {
            let x = left - ViewerReadingLine.LinkOverhang
            .linkButton.setPosition({x, Math.round((FootHeight - ControlSize) * 0.5), ControlSize, ControlSize})
            left = x + ControlSize + ControlGap
        }

        let top = Math.round((FootHeight - ControlSize) * 0.5)
        for mark in [.lockMark, .storeMark] where mark and mark.isLocallyVisible()
        {
            mark.setPosition({left, top, ControlSize, ControlSize})
            left += ControlSize + ControlGap
        }

        var right = Math.max(.clientRect().width - .foot.padding.z, left)
        for tool in [.modeMenu, .sortButton] where tool.isLocallyVisible()
        {
            let width = tool.position.width
            right -= width
            tool.setPosition({Math.max(right, left), top, width, ControlSize})
            right -= ControlGap
        }

        if .readButton
        {
            let inContents = .window.exploredDocument().count != 0
            .readButton.show(inContents and not .window.fullScreen)
            .readButton.setIcon(.theme().icon(.ExploreFolder, themeRowIconSize(.themeMetrics())))
            .readButton.setToolTip(appStrings().cmd_ReadDocument, Input.formatKeyShortcut(.Alt, .Down))
            .readButton.setChecked(true)
            if inContents
            {
                right -= ControlSize
                .readButton.setPosition({Math.max(right, left), top, ControlSize, ControlSize})
                right -= HeaderGap
            }
        }

        if .footSpace.isLocallyVisible()
        {
            let width = Math.ceil(.footSpace.itf.measureContent({}).x)
            right -= width
            .footSpace.setPosition({Math.max(right, left), 0, width, FootHeight})
            right -= HeaderGap
        }

        for link in [.compareLink, .openLink, .skippedLink, .stopLink, .filesLink] where link.isLocallyVisible()
        {
            let width = link.position.width
            right -= width
            link.setPosition({Math.max(right, left), top, width, ControlSize})
            right -= HeaderGap
        }

        .footLabel.setPosition({left, 0, Math.max(right - left, 0), FootHeight})
    }
}
