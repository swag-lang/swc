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
    {
        with let result = Wnd.create!{ExplorerChip}(parent, "scope.explorer.chip")
        {
            .backgroundStyle = .Transparent
            .toolTip         = appStrings().explore_ClearFilter
            .style.setFont(parent.theme().createDefaultFontFs(12), .Regular)
            .hide()
        }

        with result.close = IconButton.create(result, parent.theme().icon(.WndClose, parent.themeMetrics().chevron_Size), flags: .Overlay | .CenterContent)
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
    // Keeps the path, the chips, the filename field and the tools on the one line of the header.
    mtd fitHeader() => .layoutTools()

    mtd layoutTools()
    {
        if .layingHeader or .grid == null
        {
            return
        }

        .layingHeader = true
        defer .layingHeader = false

        let metrics = .themeMetrics()
        let inset   = Math.clamp(.clientRect().width / 40, MinPageMargin, PageMargin)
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
        .title.hide()
        .tools.show()
        .status.hide()
        .header.position.height = HeaderHeight
        .foot.position.height   = FootHeight
        .foot.margin.w          = ViewerReadingLine.BottomInset
        .applyLayout()
        .refreshNavigation()

        let line  = unwrap .tools.parent
        let space = line.clientRect().width
        let top   = Math.round((HeaderHeight - ControlSize) * 0.5)

        let exploring = .window.isExploring()
        let open      = .filterOpen and exploring
        let query     = .filter.text()
        .refreshPinnedFolderButton()
        .extractAll.show(.listing.isArchive)
        .modeMenu.show()
        .sortButton.show(exploring and .mode != .Details)
        .sortButton.setQuietText(.sortAnchorText())
        .searchButton.show()
        .paneButton.show(.window.workspace?.canToggleExplorerPane(.window) orelse false)
        .paneButton.setChecked(.window.workspace?.explorerPaneOpen(.window) orelse false)
        let modeIcon = .window.explorerModeIcon(.mode)
        .modeMenu.setIcon(modeIcon)
        .tools.spacing = 4

        // The sort anchor leaves first, then the View button keeps its glyph as the path shrinks.
        // The narrowest tier uses the same square as Search so Back and Up can still fit once
        // Forward has left the line.
        let name       = .viewModeName()
        let wanted     = CrumbMinimum + (open ? 180.0 : 0.0)
        var toolsWidth = 0.0
        for tier in 5
        {
            let square  = tier == 4
            let padding = square ? Math.max((ControlSize - modeIcon.sizeX) * 0.5, 0) : metrics.btnIcon_Padding
            .modeMenu.padding.x = padding
            .modeMenu.padding.z = padding
            .modeMenu.setArrowPosition(square ? .None : .RightDownward)
            .modeMenu.setQuietText(tier <= 1 ? name : (tier == 2 ? firstWord(name) : ""))
            if tier >= 1
            {
                .sortButton.hide()
            }

            if tier >= 3
            {
                .extractAll.hide()
            }

            toolsWidth = Math.ceil(.tools.itf.measureContent({}).x)
            if space - navigationWidth(3) - 2 * HeaderGap - toolsWidth >= wanted
            {
                break
            }
        }

        // Then the history buttons leave, then the pin, the linked pane and the search glyph, which
        // the View menu, the lens and typing still reach: the name of the folder is the last thing
        // the line keeps.
        var navCount = 3
        while navCount > 1 and space - navigationWidth(navCount) - 2 * HeaderGap - toolsWidth < wanted
        {
            navCount -= 1
        }

        .pinFolder.show(.pinFolder.isLocallyVisible() and space - navigationWidth(navCount) - 2 * HeaderGap - toolsWidth >= wanted)
        toolsWidth = Math.ceil(.tools.itf.measureContent({}).x)
        .paneButton.show(.paneButton.isLocallyVisible() and space - navigationWidth(navCount) - 2 * HeaderGap - toolsWidth >= wanted)
        toolsWidth = Math.ceil(.tools.itf.measureContent({}).x)
        .searchButton.show(open or space - navigationWidth(navCount) - 2 * HeaderGap - toolsWidth >= wanted)
        toolsWidth = Math.ceil(.tools.itf.measureContent({}).x)

        // An open field is worth more than the history buttons, and at the last extreme more than
        // the View button: it takes their room before it gives up its own.
        var room = space - toolsWidth - HeaderGap - navigationWidth(navCount) - HeaderGap
        while open and room < FieldMinimum and navCount > 0
        {
            navCount -= 1
            room     = space - toolsWidth - HeaderGap - navigationWidth(navCount) - HeaderGap
        }

        if open and room < FieldMinimum
        {
            .modeMenu.hide()
            toolsWidth = Math.ceil(.tools.itf.measureContent({}).x)
            room       = space - toolsWidth - HeaderGap - HeaderGap
        }

        // The navigation of the cell keeps its place at the start of the line.
        var x = 0.0
        .backButton.show(navCount >= 2)
        .forwardButton.show(navCount == 3)
        .upButton.show(navCount >= 1)
        for button in [.backButton, .forwardButton, .upButton] where button.isLocallyVisible()
        {
            button.setPosition({x, top, ControlSize, ControlSize})
            x += ControlSize + 4
        }

        let leftEdge   = navCount != 0 ? x - 4 + HeaderGap : 0.0
        var fieldWidth = 0.0
        if open
        {
            fieldWidth = room - CrumbMinimum >= 120 ? Math.min(room - CrumbMinimum, 300) : Math.clamp(room - 40, Math.min(room, FieldMinimum), 300)
            fieldWidth = Math.max(fieldWidth, 0)
        }

        .tools.setPosition({Math.max(space - toolsWidth, 0), top, toolsWidth, ControlSize})
        .tools.computeLayout()

        var right = space - toolsWidth - HeaderGap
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

                // A field too narrow for the match options leaves them to the view options.
                let compact = fieldWidth < 200
                let options = compact ? 0.0 : themeDropDownButtonWidth(metrics)
                .window.searchOptionsButton.show(not compact)
                .window.searchOptionsButton.setPosition({fieldWidth - options, 0, options, FieldHeight})
                let field = .window.searchBox
                field.setPosition({0, 0, Math.max(fieldWidth - (compact ? 0.0 : options + ViewerWindow.SearchGroupSpacing), 0), FieldHeight})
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
        .queryChip.setLabel(query)
        let before = right
        .placeChip(.queryChip, query.count != 0 and not open, ref right, leftEdge)
        .placeChip(.kindChip, .hasKindFilter(), ref right, leftEdge)

        // The path takes what remains and ellipsizes in it.
        let crumbRight = right < before ? right + ChipGap : right
        .address.setPosition({leftEdge, top, Math.max(crumbRight - leftEdge, 0), ControlSize})
        .address.refreshPath()
        .address.show()
        .layoutFoot()
    }

    mtd refreshPinnedFolderButton()
    {
        let eligible = .window.isExploring() and not .listing.isArchive and not .listing.isFileStore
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

    // Returns the width the first `count` buttons of the navigation take.
    private func navigationWidth(count: u64)->f32 => count != 0 ? cast(f32, count) * Explorer.ControlSize + cast(f32, count - 1) * 4 : 0

    // Names how the listing is shown, on the View button.
    mtd viewModeName()->string
    {
        let text = appStrings()
        switch .mode
        {
        case .Names:   return text.explore_Names
        case .Details: return text.explore_Details
        case .Small:   return text.explore_Small
        case .Medium:  return text.explore_Medium
        default:       return text.explore_Large
        }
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
        .upButton.toolTip      = text.explore_Up
    }

    // Reports whether a typed character starts a query: a printable one that no shortcut of the
    // cell already uses. `i` belongs to the information sheet, and `p` plays an album or a cover.
    mtd typesQuery(evt: *KeyEvent)->bool
    {
        if not .isLocallyVisible() or
           .address.edit.isVisible() or
           .window.searchBox.hasFocus() or
           evt.modifiers.has(.Control) or
           evt.modifiers.has(.Alt)
        {
            return false
        }

        let character = evt.character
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
        .window.searchBox.setText("")
        .filter.setText("")
        .filterOpen = false
        .layoutTools()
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
                case count == 1:                 chosen = String.from(text.explore_OneSelected)
                case weight != 0:                chosen = Format.toString(text.explore_SelectedSize, count, displaySize(weight))
                default:                         chosen = Format.toString(text.explore_Selected, count)
                }

                line = Format.toString("% · %", .footCount, chosen)
            }
        }

        .footLabel.setText(line)
        .footLabel.toolTip = line
        .refreshFreeSpace()
        let several = .window.workspace != null and .selectionPaths().count > 1
        .openLink.setQuietText(text.cmd_OpenChosen)
        .compareLink.setQuietText(text.scene_Compare)
        .openLink.show(several)
        .compareLink.show(several)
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

        let left  = .foot.padding.x
        var right = Math.max(.clientRect().width - .foot.padding.z, left)
        let top   = Math.round((FootHeight - ControlSize) * 0.5)
        if .footSpace.isLocallyVisible()
        {
            let width = Math.ceil(.footSpace.itf.measureContent({}).x)
            right -= width
            .footSpace.setPosition({Math.max(right, left), 0, width, FootHeight})
            right -= HeaderGap
        }

        for link in [.compareLink, .openLink] where link.isLocallyVisible()
        {
            let width = link.position.width
            right -= width
            link.setPosition({Math.max(right, left), top, width, ControlSize})
            right -= HeaderGap
        }

        .footLabel.setPosition({left, 0, Math.max(right - left, 0), FootHeight})
    }
}

// Returns the first word of `text`.
private func firstWord(text: string)->string
{
    for index in text.count where text[index] == ' '_u8
    {
        return text[0 until index]
    }

    return text
}
