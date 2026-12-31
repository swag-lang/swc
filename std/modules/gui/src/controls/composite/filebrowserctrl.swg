#global public

using Core, Pixel, File, Directory

// Stores linear string locations for back and forward navigation.
//
// Pushing a location after moving backward discards the abandoned forward branch.
struct NavigationHistory
{
    public readonly
    {
        entries: Array!{String}     // Locations in visit order.
        index = Swag.U64.Max        // Current entry index, or `Swag.U64.Max` when empty.
    }
}

impl NavigationHistory
{
    // Removes every location and resets the current position.
    mtd clear()
        where ends .entries
    {
        .entries.clear()
        .index = Swag.U64.Max
    }

    // Appends `path`, discarding any forward branch after the current position.
    mtd push(path: string)
        where ends .entries
    {
        if .index != Swag.U64.Max and .entries[.index] == path
        {
            return
        }

        while .index != Swag.U64.Max and .entries.count > .index + 1
        {
            .entries.removeBack()
        }

        .entries.add(String.from(path))
        .index = .entries.count - 1
    }

    // Returns whether a location exists before the current one.
    mtd canGoBack()->bool => .index != Swag.U64.Max and .index > 0

    // Returns whether a location exists after the current one.
    mtd canGoForward()->bool => .index != Swag.U64.Max and .index + 1 < .entries.count

    // Moves backward and returns the new current location.
    //
    // The caller must first check [[Gui.NavigationHistory.canGoBack]].
    mtd goBack()->String
    {
        Swag.assert(.canGoBack(), "file-browser history has no previous folder")
        .index -= 1
        return .entries[.index]
    }

    // Moves forward and returns the new current location.
    //
    // The caller must first check [[Gui.NavigationHistory.canGoForward]].
    mtd goForward()->String
    {
        Swag.assert(.canGoForward(), "file-browser history has no next folder")
        .index += 1
        return .entries[.index]
    }
}

// One stop of a row of text the browser lays out itself: a place, or a step of the path.
struct FileBrowserStop
{
    public
    {
        name: String             // Words shown for the stop.
        path: String             // Folder the stop leads to.
        rect: Math.Rectangle     // Where the words stand, in local coordinates.
    }

    kind: Env.SpecialDirectory     // The folder of the system it stands for, or `Temp` for none.
}

// The places of a file browser, set as text tabs: preferred locations, built-in folders, then drives.
//
// The place the current folder lies in carries the Arc underline; a click browses to a place.
struct FilePlacesBar
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.
    }

    #[Swag.View]
    late browser:         *FileBrowserCtrl            // Browser the places lead.
    stops:                Array!{FileBrowserStop}     // Places in display order.
    private primaryCount: u64                         // Preferred locations kept on the row before built-in folders.
    hotIdx = Swag.U64.Max                             // Place under the pointer.
    visibleCount:         u64                         // Places that fit before the overflow button.
    #[Swag.View]
    moreButton:           maybe *IconButton           // Opens built-in folders, drives and preferred places that do not fit.
}

// Browses folders with places as text tabs, a path field that filters, a quiet file list, and name and type editors.
struct FileBrowserCtrl
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        readonly
        {
            options:       FileDlgOptions           // Effective browsing and selection options.
            currentFolder: String                   // Normalized folder currently displayed.
            #[Swag.View]
            placesBar:     maybe *FilePlacesBar     // Places, unless [[Gui.FileDlgOptions.showLocationsPane]] is off.

            late
            {
                #[Swag.View]
                listCtrl:        *ListCtrl       // Sortable file and folder list.
                #[Swag.View]
                pathBar:         *PathBar        // Shared editable breadcrumbs for the current folder.
                #[Swag.View]
                pathField:       *EditBox        // The current folder as a path, then a filter or a path typed after it.
                #[Swag.View]
                editFile:        *EditBox        // Name of the file a save creates; in the other modes, the chosen names.
                #[Swag.View]
                comboType:       *ComboBox       // Active file-type filter selector.
                #[Swag.View]
                choiceLabel:     *Label          // What the box will answer with, in faint mono beside the type filter.
                #[Swag.View]
                upButton:        *IconButton     // Navigates to the parent folder.
                #[Swag.View]
                historyButton:   *IconButton     // Opens the recent-folders drop-down menu.
                #[Swag.View]
                newFolderButton: *IconButton     // Creates a folder in the current location.
            }
        }

        sigAccepted:           SigArray!{func||(*Wnd)}     // Emitted when the current selection is activated.
        sigFolderChanged:      SigArray!{func||(*Wnd)}     // Emitted after [[Gui.FileBrowserCtrl.currentFolder]] changes.
        sigNewFolderRequested: SigArray!{func||(*Wnd)}     // Emitted when the user requests a new folder.
        sigChoiceChanged:      SigArray!{func||(*Wnd)}     // Emitted after what the browser would answer with changes.
    }

    #[Swag.View]
    late typeRow:   *Wnd                  // Row holding the type filter when the browser keeps it.
    currentEntries: Array!{FileInfo}      // Filesystem entries backing visible rows.
    chosenNames:    Array!{String}        // Names of the chosen rows, which may hold a semicolon.
    history:        NavigationHistory     // Folder-navigation history.
    dateScale:      f32                   // Device scale used to fit the date column.
    #[Swag.View]
    dateFont:       maybe *Pixel.Font     // Font used for its last measurement.
}

impl IWnd for FileBrowserCtrl
{
    mtd impl onBeforePaint(_: *PaintEvent)
    {
        if .listCtrl != null and (.dateScale != .deviceScale() or .dateFont != .listCtrl.font().regular)
        {
            .fitDateColumn()
        }
    }
}

impl IWnd for FilePlacesBar
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .arrange()
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let font    = .theme().createDefaultFont(.themeMetrics().defaultFontSize)
        let current = .currentIndex()

        // The chosen place reads in the body ink over the Arc underline; the others stay soft, and
        // the one under the pointer comes up to the body ink without the underline.
        for idx in 0 until .visibleCount
        {
            let stop   = .stops[idx]
            let chosen = idx == current
            let color  = chosen or idx == .hotIdx ? colors.text : colors.softText
            let side   = .themeMetrics().menuPopup_IconSize
            let glyph  = .stopIcon(idx, side)
            glyph.paint(painter, stop.rect.x, Math.round(stop.rect.vertCenter() - side * 0.5), color)
            let textX = stop.rect.x + side + .themeMetrics().iconText_Margin
            painter.drawString(textX, font.opticalLineTop(stop.rect.vertCenter()), stop.name.toString(), font, color)
            if chosen
            {
                painter.fillRect(Math.Rectangle{stop.rect.x, .clientRect().bottom() - 2, stop.rect.width, 2}, colors.arc)
            }
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let hit = hitStop(.stops.toSlice()[until .visibleCount], .surfaceToLocal(evt.surfacePos))
        switch evt.kind
        {
        case .Move:
            if hit != .hotIdx
            {
                .hotIdx = hit
                .invalidate()
            }

        case .Leave:
            .hotIdx = Swag.U64.Max
            .invalidate()

        case .Pressed:
            if evt.button == .Left and hit != Swag.U64.Max
            {
                .browser.setCurrentFolder(.stops[hit].path)
            }

        default:
            break
        }
    }
}

impl FilePlacesBar
{
    // Opens the built-in folders, drives and any preferred places that do not fit in the row.
    internal mtd openOverflowMenu()
        where ends any SurfaceWnd
    {
        let menu = MenuCtrl.createPopup(.browser)
        for idx in .visibleCount until .stops.count
        {
            let icon = .stopIcon(idx, .themeMetrics().menuPopup_IconSize)
            discard menu.addItem(.stops[idx].name.toString(), .stops[idx].path.toString(), icon)
        }

        if menu.items.isEmpty()
        {
            menu.destroy()
            return
        }

        let chosen = String.from(menu.doModal(unwrap .moreButton) orelse "")
        menu.destroy()
        if chosen.count
        {
            .browser.setCurrentFolder(chosen.toString())
        }
    }

    // Returns the place the current folder lies in: the deepest one whose path starts it, or `Swag.U64.Max`.
    mtd currentIndex()->u64
    {
        var result = Swag.U64.Max
        var length = 0_u64
        for ref stop, idx in .stops
        {
            if stop.path.length > length and isInside(.browser.currentFolder.toString(), stop.path.toString())
            {
                result = idx
                length = stop.path.length
            }
        }

        return result
    }

    // Places the words of every place from the leading edge, a gap apart.
    mtd arrange()
    {
        if not .moreButton
        {
            return
        }

        let font        = .theme().createDefaultFont(.themeMetrics().defaultFontSize)
        let height      = .clientRect().height
        let buttonWidth = .moreButton.position.width
        var totalWidth  = 0_f32
        for idx in 0 until .primaryCount
        {
            let stop = .stops[idx]
            totalWidth += .stopWidth(stop.name.toString(), font) + .themeMetrics().fileBrowser_PlaceGap
        }

        if totalWidth and .primaryCount
        {
            totalWidth -= .themeMetrics().fileBrowser_PlaceGap
        }

        if .primaryCount == .stops.count and totalWidth <= .clientRect().width
        {
            .moreButton.hide()
            .visibleCount = .stops.count
        }
        else
        {
            .moreButton.show()
            let available = Math.max(0_f32, .clientRect().width - buttonWidth - .themeMetrics().fileBrowser_PlaceGap)
            .visibleCount = 0
            var used = 0_f32
            for idx in 0 until .primaryCount
            {
                let stop  = .stops[idx]
                let width = .stopWidth(stop.name.toString(), font)
                if used + width > available
                {
                    break
                }

                used += width + .themeMetrics().fileBrowser_PlaceGap
                .visibleCount += 1
            }
        }

        var x = 0_f32
        for idx in 0 until .visibleCount
        {
            let stop  = .stops[idx]
            let width = .stopWidth(stop.name.toString(), font)
            .stops[idx].rect = Math.Rectangle{x, 0, width, height - 2}
            x += width + .themeMetrics().fileBrowser_PlaceGap
        }

        .updateSelection()
        .invalidate()
    }

    // The width of a place: its glyph, then its name.
    private mtd stopWidth(name: string, font: *Font)->f32
    {
        let metrics = .themeMetrics()
        return metrics.menuPopup_IconSize + metrics.iconText_Margin + Painter.measureString(name, font).width
    }

    // Marks the overflow control when the current folder belongs to a hidden place.
    internal mtd updateSelection()
    {
        let current = .currentIndex()
        .moreButton?.setIconColor(current != Swag.U64.Max and current >= .visibleCount ? .themeColors().arc : Color{})
    }

    // The glyph of a place: the one of the folder of the system it stands for, else the one its
    // path says.
    private mtd stopIcon(index: u64, size: f32)->Icon
        where waits
    {
        let stop = ref .stops[index]
        return stop.kind != .Temp ? .theme().specialFolderGlyph(stop.kind, size) : .theme().folderGlyph(stop.path.toString(), size)
    }

    // Adds a place leading to `path`, named `name`.
    mtd addPlace(name, path: string, kind = Env.SpecialDirectory.Temp)
        where ends .stops
    {
        var normalized = String.from(path)
        Path.normalize(ref normalized)
        .stops.add({name: String.from(name), path: normalized, kind: kind})
    }
}

// Reports whether `folder` is `place` or lies under it; both are normalized.
private func isInside(folder, place: string)->bool
{
    if not place.count or folder.count < place.count
    {
        return false
    }

    if not Path.equals(folder[until place.count], place)
    {
        return false
    }

    if folder.count == place.count or place[place.count - 1] == '/'_u8
    {
        return true
    }

    return folder[place.count] == '/'_u8
}

// Returns the stop whose words are under `pos`, or `Swag.U64.Max`.
private func hitStop(stops: [..] const FileBrowserStop, pos: Math.Point)->u64
{
    for ref stop, idx in stops where pos.x >= stop.rect.x and pos.x < stop.rect.right()
    {
        return idx
    }

    return Swag.U64.Max
}

private impl FileBrowserCtrl
{
    // Returns the chosen names as the name field shows them.
    mtd const chosenText()->String
    {
        var result: String
        for ref name, idx in .chosenNames
        {
            if idx
            {
                result += ";"
            }

            result += name.toString()
        }

        return result
    }

    // Reports whether the name field shows the chosen rows, rather than a name typed over them.
    mtd showsChosenNames()->bool => not .chosenNames.isEmpty() and .chosenText() == .editFile.text()

    // Lets go of the chosen rows, and of what they put in the name field.
    //
    // A save keeps the name: it goes with the reader into another folder.
    mtd forgetChosenNames()
    {
        if .options.mode == .SelectFolder or (.options.mode != .CreateFile and .showsChosenNames())
        {
            .editFile.setText(null, notify: false)
        }

        .chosenNames.clear()
    }

    mtd fillPathMenu(index: u64, menu: *MenuCtrl)
    {
        let folder  = .pathBar.breadcrumb.items[index].tag
        var entries = catch Directory.enumerateDirectories(folder)
        {
            return
        }

        entries.sort(func(a, b) => Text.compareNames(a.fullName, b.fullName))
        for ref entry in entries where entry.isDirectory()
        {
            let name     = Path.fileName(entry.fullName) orelse entry.fullName.toString()
            let selected = index + 1 < .pathBar.breadcrumb.items.count and .pathBar.breadcrumb.items[index + 1].tag == entry.fullName
            menu.addItem(name, entry.fullName, .theme().folderGlyph(entry.fullName, .themeMetrics().menuPopup_IconSize), checked: selected)
        }
    }

    mtd updateNavigationState()
    {
        .historyButton.enable(.options.state != null and not .options.state.recentFolders.isEmpty())
        let parent = Path.directoryName(.currentFolder.toString()) orelse ""
        .upButton.enable(parent.count != 0 and parent != .currentFolder.toString())
    }

    // Opens the recent-folders menu below the history button and navigates to the choice.
    mtd openRecentMenu()
    {
        let state = .options.state
        if not state
        {
            return
        }

        let menu = MenuCtrl.createPopup(me)

        // History is already in memory. Probe only the chosen location when navigating;
        // a disconnected network volume must not delay opening the whole menu.
        for ref recent in state.recentFolders
        {
            var name = Path.fileName(recent.toString()) orelse ""
            if not name.count
            {
                name = recent.toString()
            }

            let icon = .theme().folderGlyph(recent.toString(), .themeMetrics().menuPopup_IconSize)
            discard menu.addItem(name, recent.toString(), icon)
        }

        // Nothing to show: drop the empty popup rather than flashing an empty box.
        if menu.items.isEmpty()
        {
            menu.destroy()
            return
        }

        let chosen = String.from(menu.doModal(.historyButton) orelse "")
        menu.destroy()
        if chosen.count
        {
            .setCurrentFolder(chosen.toString())
        }
    }

    mtd showFolder(folder: string)->bool
    {
        if not folder.count or not Directory.exists(folder)
        {
            return false
        }

        var normalized = String.from(folder)
        Path.normalize(ref normalized)
        if normalized.back() == '/' and normalized.length > Path.rootLength(normalized.toString())
        {
            normalized.removeBack()
        }

        if .currentFolder == normalized
        {
            return true
        }

        .currentFolder = #move normalized
        .pathField.setText(null, notify: false)
        .placesBar?.invalidate()
        .placesBar?.updateSelection()
        .pathBar.setPath(.currentFolder)
        .placeCrumbs()
        .fillFileList()
        .sigFolderChanged.call(me)
        return true
    }

    // Writes the path of the current folder at the start of the path field, and starts the typing after it.
    mtd placeCrumbs()
    {
        let field = .pathField
        if field.hasFocus() or field.text().count
        {
            .pathBar.hide()
            field.setLeadingMargin(0)
            return
        }

        .pathBar.show()
        let inset = field.padding.x

        // The field's atlas ring starts one hairline inside its rectangle.
        let border = .themeMetrics().wnd_BorderSize + .themeMetrics().focusRing_Size
        let height = Math.max(field.position.height - border * 2, 0)
        let room   = Math.max(field.position.width * 0.5, 0)
        .pathBar.setPosition(Math.Rectangle{inset, border, room, height})
        .pathBar.refreshPath()
        let items   = .pathBar.breadcrumb.items
        let content = items.isEmpty() ? 0.0 : items.back().arrowRect.right()
        let width   = Math.min(content + .themeMetrics().fileBrowser_GlyphGap, room)
        .pathBar.resize(width, height)
        field.setLeadingMargin(width)
    }

    // Reports whether what is typed in the path field names a path rather than filters the list.
    mtd typedIsPath()->bool
    {
        let typed = .pathField.text()
        return Utf8.indexOfAny(typed, "/\\:") != Swag.U64.Max
    }

    // Answers Enter in the path field: a typed path browses or chooses, a filter takes its first row.
    mtd submitPath()
    {
        var typed = String.from(.pathField.text())
        typed.trim()
        if typed.isEmpty()
        {
            return
        }

        if .typedIsPath()
        {
            var candidate: String
            if Path.rootLength(typed.toString()) > 0
            {
                candidate = typed
            }
            else
            {
                candidate = Path.combine(.currentFolder, typed.toString())
            }

            if Directory.exists(candidate)
            {
                .setCurrentFolder(candidate.toString())
                return
            }

            if .options.mode != .SelectFolder and File.exists(candidate)
            {
                .setCurrentFolder(Path.directoryName(candidate.toString()) orelse "")
                .editFile.setText(Path.fileName(candidate.toString()) orelse "")
                .sigAccepted.call(me)
            }

            return
        }

        if .listCtrl.lines.isEmpty()
        {
            return
        }

        .listCtrl.selectLine(0)
        let fi = cast(*const FileInfo, unwrap .listCtrl.lines[0]!.userData0)
        if fi.isDirectory()
        {
            .setCurrentFolder(fi.fullName)
        }
        else if .options.mode != .SelectFolder
        {
            .sigAccepted.call(me)
        }
    }

    // Answers the browsing keys wherever the keyboard is in the browser, and reports whether `key` was one.
    mtd browseKey(key: Input.Key, modifiers: Input.KeyModifiers)->bool
    {
        switch key
        {
        case .BrowserBack:
            discard .goBack()
            return true

        case .BrowserForward:
            discard .goForward()
            return true

        case .BrowserRefresh, .F5:
            .refresh()
            return true

        case .Left where modifiers.equals(.Alt):
            discard .goBack()
            return true

        case .Right where modifiers.equals(.Alt):
            discard .goForward()
            return true

        case .Up where modifiers.equals(.Alt):
            discard .goUp()
            return true

        default:
            break
        }

        return false
    }

    // Checks exactly the checkable rows that are selected.
    mtd syncChecks()
    {
        if .options.mode != .SelectFiles
        {
            return
        }

        let selected = .listCtrl.selectedLines()
        for line, idx in .listCtrl.lines where line and line.canCheck
        {
            var chosen = false
            for s in selected where s == line
            {
                chosen = true
            }

            .listCtrl.setLineChecked(cast(u32, idx), chosen, notify: false)
        }
    }

    // Writes what the box will answer with beside the type filter, and tells the host.
    //
    // Only an explicit folder choice is repeated here. Multiple-file selection keeps its count and weight.
    mtd updateChoice()
    {
        var text: String
        switch .options.mode
        {
        case .SelectFolder:
            if .editFile.text().count
            {
                text = .selectedPath()
            }

        case .SelectFiles:
            var count = 0
            var bytes = 0_u64
            for line in .listCtrl.selectedLines()
            {
                let fi = cast(*const FileInfo, unwrap line!.userData0)
                if fi.isDirectory()
                {
                    continue
                }

                count += 1
                bytes += fi.size
            }

            if count
            {
                text = Format.toString(strings().browser_Chosen, count, Format.byteSize(bytes))
            }

        case .CreateFile, .SelectFile:
            break
        }

        .choiceLabel.setText(text.toString())
        .choiceLabel.toolTip = text
        .sigChoiceChanged.call(me)
    }

    // Answers the keys the path field leaves to the browser, and keeps the written path fitted to the field.
    mtd handlePathEvent(evt: IEvent)->bool
    {
        switch evt
        {
        case ResizeEvent:
            .placeCrumbs()

        case FocusEvent as focus:
            if focus.kind == .Gained or focus.kind == .Lost
            {
                .placeCrumbs()
            }

        case KeyEvent as key:
            if key.kind != .Pressed
            {
                break
            }

            // Down leaves the field for the rows it filtered; Backspace at its start climbs.
            if key.key == .Down and key.modifiers.equals(.None)
            {
                .listCtrl.setFocus()
                if not .listCtrl.lines.isEmpty() and not .listCtrl.selectedLine()
                {
                    .listCtrl.selectLine(0)
                }

                return true
            }

            if key.key == .Back and key.modifiers.equals(.None) and .pathField.text().count == 0
            {
                discard .goUp()
                return true
            }

            return .browseKey(key.key, key.modifiers)
        }

        return false
    }

    mtd createPathRow(parent: *Wnd)
    {
        let metrics = .themeMetrics()
        let side    = metrics.control_DialogHeight

        with let row = Wnd.create!{Wnd}(parent, {0, 0, 0, side})
        {
            .dockStyle = .Top
            if me.placesBar
            {
                .margin.y = metrics.fileBrowser_RowGap
            }
        }

        // Quiet glyphs at the end of the field, each named by its tooltip.
        let iconSize = metrics.fileBrowser_GlyphSize
        with .newFolderButton = IconButton.create(row, .theme().icon(.Plus, iconSize), {0, 0, side, side})
        {
            .dockStyle  = .Right
            .toolTip    = strings().browser_NewFolder
            .sigPressed += func|fileBrowser = me|(_) { fileBrowser.sigNewFolderRequested.call(fileBrowser) }
        }

        with .historyButton = IconButton.create(row, .theme().icon(.History, iconSize), {0, 0, side, side})
        {
            .dockStyle  = .Right
            .toolTip    = strings().browser_TipRecent
            .sigPressed += func|fileBrowser = me|(_) { fileBrowser.openRecentMenu() }

            // Without reusable state there is never a history to show.
            if not me.options.state
            {
                .hide()
            }
        }

        with .upButton = IconButton.create(row, .theme().icon(.ParentFolder, iconSize), {0, 0, side, side})
        {
            .dockStyle = .Right
            .margin.z  = metrics.fileBrowser_GlyphGap
            .setToolTip(strings().browser_TipUp, Input.formatKeyShortcut(.Alt, .Up))
            .sigPressed += func|fileBrowser = me|(_) { discard fileBrowser.goUp() }
        }

        with .pathField = EditBox.create(row, "")
        {
            .dockStyle = .Center
            .setPlaceholder(strings().browser_FilterHint)
            .sigTextChanged += func|fileBrowser = me|(_)
            {
                fileBrowser.placeCrumbs()
                fileBrowser.fillFileList()
            }

            .sigCancelled += func|fileBrowser = me|(_)
            {
                fileBrowser.pathField.setText(null)
            }

            .sigSubmitted += func|fileBrowser = me|(_)
            {
                fileBrowser.submitPath()
            }

            .hookOnEvent = func|fileBrowser = me|(_, evt) => fileBrowser.handlePathEvent(evt)
        }

        with .pathBar = PathBar.create(.pathField)
        {
            .externalEditor = me.pathField
            .sigNavigate    += func|browser = me|(_, path)
            {
                browser.setCurrentFolder(path)
            }

            .sigSubmitted += func|browser = me|(_, path)
            {
                browser.pathField.setText(path)
                browser.submitPath()
            }

            .sigEditFinished += func|browser = me|(_)
            {
                browser.pathField.setFocus()
            }

            .breadcrumb.sigFillMenu += func|browser = me|(_, index, menu)
            {
                browser.fillPathMenu(index, menu)
            }
        }
    }

    mtd createFileList(view: *Wnd)
    {
        let metrics = .themeMetrics()
        with me.listCtrl = ListCtrl.createMultiColumns(view)
        {
            .setSelectionMode(me.options.mode == FileDlgMode.SelectFiles ? ListSelectionMode.Multi : ListSelectionMode.Single)
            .dockStyle = .Center
            .margin.y  = metrics.fileBrowser_RowGap
            .updateFlags(.HotTrack | .StretchFirstColumn | .Ellipsis)
            .setLineHeight(metrics.fileBrowser_LineHeight)
            .backgroundStyle = .Transparent

            // NOTE: both branches are kept explicitly f32. A runtime conditional
            // whose unified result is integer, fed to an f32 parameter, is currently
            // mis-lowered to a bit-reinterpret (see reference_conditional_int_to_float_miscompile).
            .addColumn(strings().browser_ColName, me.options.state ? cast(f32, me.options.state.nameColumnWidth) : 220.0)
            .addColumn(strings().browser_ColModified, me.options.state ? cast(f32, me.options.state.modifiedColumnWidth) : 110.0, align: .Right)
            .addColumn(strings().browser_ColSize, me.options.state ? cast(f32, me.options.state.sizeColumnWidth) : 72.0, align: .Right)
            if me.options.mode == .SelectFolder
            {
                .setColumnWidth(2, 0)
            }

            .header.form = .Transparent

            // The rows say what they are without a header: a name, a readable date and a size.
            .header.hide()

            // A key the browsing gesture claims is marked handled, so the list does not read it a
            // second time as a movement of its own: Enter opens what is selected instead of also
            // folding the row, and Alt and an arrow browse instead of also folding it.
            .sigKeyPressed += func|fileBrowser = me|(list, evt)
            {
                if fileBrowser.browseKey(evt.key, evt.modifiers)
                {
                    evt.accepted = true
                    return
                }

                switch evt.key
                {
                case .Back:
                    if evt.modifiers.equals(.None)
                    {
                        if not fileBrowser.goBack()
                        {
                            discard fileBrowser.goUp()
                        }

                        evt.accepted = true
                    }

                case .Return, .Enter:
                    let folderOnly = fileBrowser.options.mode == .SelectFolder
                    let line       = folderOnly ? list.selectedLine() : (list.focusedLine() orelse list.selectedLine())
                    if not line
                    {
                        // In folder mode an empty selection keeps the dialog open.
                        evt.accepted = folderOnly
                        break
                    }

                    let fi = cast(*const FileInfo, unwrap line.userData0)
                    if fi.isDirectory()
                    {
                        evt.accepted = true
                        fileBrowser.setCurrentFolder(fi.fullName)
                    }
                    else if evt.key == .Enter
                    {
                        fileBrowser.sigAccepted.call(fileBrowser)
                        list.setFocus()
                        evt.accepted = true
                    }

                default:
                    break
                }
            }

            .sigLeftDoubleClicked += func|fileBrowser = me|(list, _)
            {
                var l = list.selectedLine()
                if not l
                {
                    return
                }

                var fi = cast(*const FileInfo, unwrap l.userData0)
                if fi.isDirectory()
                {
                    fileBrowser.setCurrentFolder(fi.fullName)
                }
                else if fileBrowser.options.mode != .SelectFolder
                {
                    fileBrowser.sigAccepted.call(fileBrowser)
                    list.setFocus()
                }
            }

            .sigSelectionChanged += func|fileBrowser = me|(list)
            {
                fileBrowser.forgetChosenNames()
                for l in list.selectedLines()
                {
                    let fi = cast(*const FileInfo, unwrap l!.userData0)
                    if fi.isDirectory()
                    {
                        if fileBrowser.options.mode != .SelectFolder
                        {
                            continue
                        }
                    }
                    else
                    {
                        if fileBrowser.options.mode == .SelectFolder
                        {
                            continue
                        }
                    }

                    fileBrowser.chosenNames.add(String.from(Path.fileName(fi.fullName) orelse ""))
                }

                if not fileBrowser.chosenNames.isEmpty()
                {
                    fileBrowser.editFile.setText(fileBrowser.chosenText())
                }

                fileBrowser.syncChecks()
                fileBrowser.updateChoice()
            }

            // A checkbox is another way to hold the same choice.
            .sigCheckedChanged += func|fileBrowser = me|(list)
            {
                for line, idx in list.lines where line and line.canCheck
                {
                    list.selectLine(cast(u32, idx), list.isLineChecked(cast(u32, idx)))
                }

                discard fileBrowser
            }

            .compareLines = func(l1, l2, col, down)
            {
                if not l1 or not l2
                {
                    return 0
                }

                var fi1 = cast(*FileInfo, unwrap l1.userData0)
                var fi2 = cast(*FileInfo, unwrap l2.userData0)
                if fi1.isDirectory() and not fi2.isDirectory()
                {
                    return -1
                }

                if not fi1.isDirectory() and fi2.isDirectory()
                {
                    return 1
                }

                let byName = Text.compareNames(fi1.fullName.toString(), fi2.fullName.toString())
                switch col
                {
                case 0:
                    return byName * (down ? -1 : 1)

                case 1:
                    return (fi1.lastWriteTime <=> fi2.lastWriteTime) * (down ? -1 : 1)

                case 2:

                    // Folders have no size: keep them in stable name order.
                    if fi1.isDirectory()
                    {
                        return byName
                    }

                    let bySize = fi1.size <=> fi2.size
                    return (bySize ? bySize : byName) * (down ? -1 : 1)
                }

                return 0
            }
        }
    }
}

impl FileBrowserCtrl
{
    // Copies the current browsing state into the optional borrowed state object.
    internal mtd saveState()
    {
        if not .options.state
        {
            return
        }

        let state = .options.state
        state.currentFolder       = .currentFolder
        state.nameColumnWidth     = cast(s32, .listCtrl.header.itemWidthForColumn(0))
        state.modifiedColumnWidth = cast(s32, .listCtrl.header.itemWidthForColumn(1))
        if .options.mode != .SelectFolder
        {
            state.sizeColumnWidth = cast(s32, .listCtrl.header.itemWidthForColumn(2))
        }
    }

    // Hands the foot — the type filter and the line of what is chosen — to a host that shows it elsewhere, such as the bottom-left slot of a dialog.
    //
    // It takes its own width, since the browser may not have been laid out yet when it is handed over.
    internal mtd detachFoot()->*Wnd
    {
        .typeRow.resize(.themeMetrics().fileBrowser_FootWidth, .themeMetrics().control_DialogHeight)
        return .typeRow
    }

    // Names the current folder relative to a known place when asking to create a folder.
    mtd displayPath()->String
    {
        if .placesBar
        {
            let index = .placesBar.currentIndex()
            if index != Swag.U64.Max
            {
                let place  = ref .placesBar.stops[index]
                var result = String.from(place.name)
                for part in Tokenize.split(.currentFolder.toString()[place.path.length to], '/'_rune) where part.count
                {
                    result += Format.toString(" / %", part)
                }

                return result
            }
        }

        return String.from(.currentFolder)
    }

    // Puts the keyboard where a name is chosen: the name field of a save, the path field otherwise.
    internal mtd focusNameEntry()
    {
        let entry = .options.mode == .CreateFile ? .editFile : .pathField
        entry.selectAll()
        entry.setFocus()
    }

    // Creates an embedded file browser inside `parent`.
    //
    // From the top: the places as text tabs, the path field with the parent, recent and new
    // folder glyphs at its end, the list, the name field of a save, and the type filter.
    #[Swag.Discardable]
    func create(parent: *Wnd, opt: FileDlgOptions = {}, position: Math.Rectangle = {})->*FileBrowserCtrl
        where result from parent
    {
        Swag.assert(parent != null)
        let fileBrowser = Wnd.create!{FileBrowserCtrl}(parent, "", position)
        fileBrowser.options         = opt
        fileBrowser.backgroundStyle = .Transparent
        fileBrowser.wndFlags.add(.BeforeChildrenPaint)
        let metrics = fileBrowser.themeMetrics()

        let primaryShortcutCount = fileBrowser.options.shortcuts.count

        func addDefaultShortcut(browser: *FileBrowserCtrl, directory: Env.SpecialDirectory, name: string)
        {
            for ref shortcut in browser.options.shortcuts where shortcut.type == directory
            {
                return
            }

            browser.options.shortcuts.add({type: directory, name})
        }

        addDefaultShortcut(fileBrowser, .Desktop, strings().browser_Desktop)
        addDefaultShortcut(fileBrowser, .UserDocuments, strings().browser_Documents)
        addDefaultShortcut(fileBrowser, .Downloads, strings().browser_Downloads)
        addDefaultShortcut(fileBrowser, .UserPictures, strings().browser_Pictures)
        addDefaultShortcut(fileBrowser, .UserMusic, strings().browser_Music)
        addDefaultShortcut(fileBrowser, .UserVideos, strings().browser_Videos)

        if fileBrowser.options.mode != .SelectFolder and fileBrowser.options.filters.isEmpty()
        {
            fileBrowser.options.filters.add({name: strings().browser_AllFiles, extensions: ""})
        }

        // Places
        if fileBrowser.options.showLocationsPane
        {
            with let places = Wnd.create!{FilePlacesBar}(fileBrowser, "", {0, 0, 0, metrics.fileBrowser_PlacesHeight})
            {
                .dockStyle   = .Top
                .focusPolicy = .Click
                .browser     = fileBrowser
                with .moreButton = IconButton.create(places, .theme().icon(.More, metrics.fileBrowser_GlyphSize), {0, 0, metrics.fileBrowser_PlacesHeight, metrics.fileBrowser_PlacesHeight})
                {
                    .dockStyle  = .Right
                    .toolTip    = strings().browser_MorePlaces
                    .sigPressed += func|places|(_) { places.openOverflowMenu() }
                }

                for idx in 0 until primaryShortcutCount
                {
                    let v = fileBrowser.options.shortcuts[idx]
                    .addPlace(v.name, Env.getSpecialDirectory(v.type).toString(), v.type)
                }

                if fileBrowser.options.showDrives
                {
                    func addDrive(places: *FilePlacesBar, volume: string)
                    {
                        var name = String.from(volume)
                        if name.count > 1
                        {
                            name.removeBack()
                        }

                        places.addPlace(name.toString(), volume)
                    }

                    let fixed = ref fileBrowser.app().fixedDriveRoots
                    if fixed.isEmpty()
                    {
                        let volumes = catch Directory.drives() orelse {}
                        for volume in volumes
                        {
                            addDrive(places, volume.toString())
                        }
                    }
                    else
                    {
                        for volume in deref fixed
                        {
                            addDrive(places, volume.toString())
                        }
                    }
                }

                .primaryCount = .stops.count
                for idx in primaryShortcutCount until fileBrowser.options.shortcuts.count
                {
                    let v = fileBrowser.options.shortcuts[idx]
                    .addPlace(v.name, Env.getSpecialDirectory(v.type).toString(), v.type)
                }
            }

            fileBrowser.placesBar = places
        }

        fileBrowser.createPathRow(fileBrowser)

        // The type filter, at the bottom left, until a host takes it for a slot of its own.
        with fileBrowser.typeRow = Wnd.create!{Wnd}(fileBrowser, {0, 0, metrics.fileBrowser_FootWidth, metrics.control_DialogHeight})
        {
            .dockStyle = .Bottom
            .margin.y  = metrics.fileBrowser_RowGap
        }

        with fileBrowser.comboType = ComboBox.create(fileBrowser.typeRow, flags: .Flat)
        {
            .dockStyle = .Left
            if fileBrowser.options.mode == .SelectFolder
            {
                .hide()
            }

            if fileBrowser.options.mode == .SelectFolder
            {
                .addItem(strings().browser_Folders)
            }
            else
            {
                for f, idx in fileBrowser.options.filters
                {
                    .addItem(f.name, userData0: cast(maybe *void, idx))
                }
            }

            .setSelectedIndex(0)

            // As wide as its longest name, since it holds a slot of its own rather than a column.
            let font   = fileBrowser.theme().createDefaultFont(metrics.defaultFontSize)
            var widest = 0_f32
            for item in .items where item
            {
                widest = Math.max(widest, Painter.measureString(item.name.text.toString(), font).width)
            }

            .resize(widest + metrics.fileBrowser_TypeChrome, metrics.control_DialogHeight)
            .sigChanged += func|fileBrowser|(_, _)
            {
                fileBrowser.fillFileList()
                fileBrowser.updateSaveExtension()
            }
        }

        with fileBrowser.choiceLabel = Label.create(fileBrowser.typeRow, "")
        {
            .dockStyle = .Center
            if fileBrowser.options.mode != .SelectFolder
            {
                .margin.x = metrics.fileBrowser_PlaceGap
            }

            .style.setFont(fileBrowser.theme().createDefaultFontFs(metrics.defaultFontSize - 1), .Regular)
            .setTextColor(fileBrowser.themeColors().faintText)
            .setTextAlignment(.Left, .OpticalCenter)
            .updateFlags(add: .Ellipsis)
        }

        // The name a save creates, labelled above its field; in the other modes the names chosen
        // in the list are kept here, out of sight.
        if fileBrowser.options.mode == .CreateFile
        {
            with var formOptions: FormLayoutOptions
            {
                .fieldHeight = metrics.control_DialogHeight
            }

            with let form = FormLayoutCtrl.create(fileBrowser, formOptions)
            {
                .dockStyle = .Bottom
                .margin.y  = metrics.fileBrowser_RowGap
            }

            fileBrowser.editFile = EditBox.create(form, "")
            fileBrowser.editFile.sigTextChanged += func|fileBrowser|(_) { fileBrowser.updateSaveExtension() }
            discard form.addField(strings().browser_FileName, fileBrowser.editFile)
        }
        else
        {
            fileBrowser.editFile = EditBox.create(fileBrowser, "")
            fileBrowser.editFile.hide()
        }

        fileBrowser.createFileList(fileBrowser)
        fileBrowser.applyLayout()

        with fileBrowser
        {
            if fileBrowser.options.initialFolder.count
            {
                .setCurrentFolder(fileBrowser.options.initialFolder)
            }
            else if fileBrowser.options.state and not fileBrowser.options.state.currentFolder.isEmpty()
            {
                .setCurrentFolder(fileBrowser.options.state.currentFolder)
            }

            .listCtrl.sort(0)
            .editFile.setText(fileBrowser.options.initialName)
            if fileBrowser.options.mode == .CreateFile
            {
                // A save names its file without the extension its type adds: the extension
                // trails the name, faint, and follows the type chosen under it.
                let name = fileBrowser.options.initialName
                var stem = name.count
                for i in name.count where name[i] == '.'_u8 and i > 0
                {
                    stem = i
                }

                if stem < name.count and fileBrowser.typeAddsExtensionOf(name)
                {
                    .editFile.setText(name[0 until stem])
                }

                .updateSaveExtension()
                .editFile.setSelection(0, stem)
                .editFile.setFocus()
            }
            else
            {
                // Keep the location visible until the reader chooses to edit or filter it.
                .listCtrl.setFocus()
            }
        }

        // Default to the first place when nothing else chose a folder.
        if fileBrowser.currentFolder.isEmpty() and
           fileBrowser.placesBar and
           not fileBrowser.placesBar.stops.isEmpty()
        {
            fileBrowser.setCurrentFolder(fileBrowser.placesBar.stops[0].path)
        }

        fileBrowser.updateNavigationState()
        fileBrowser.updateChoice()
        return fileBrowser
    }

    // Navigates to `folder`; returns false when it does not name an existing directory.
    #[Swag.Discardable]
    mtd setCurrentFolder(folder: string)->bool
    {
        if not .showFolder(folder)
        {
            return false
        }

        .history.push(.currentFolder.toString())
        .updateNavigationState()
        return true
    }

    // Returns whether a previous folder is available in this browser session.
    mtd canGoBack()->bool => .history.canGoBack()

    // Returns whether a later folder is available in this browser session.
    mtd canGoForward()->bool => .history.canGoForward()

    // Navigates to the previous folder; returns false when history has no valid entry.
    #[Swag.Discardable]
    mtd goBack()->bool
    {
        if not .history.canGoBack()
        {
            return false
        }

        let oldIndex = .history.index
        let folder   = .history.goBack()
        if not .showFolder(folder.toString())
        {
            .history.index = oldIndex
            .updateNavigationState()
            return false
        }

        .updateNavigationState()
        return true
    }

    // Navigates to the next folder; returns false when history has no valid entry.
    #[Swag.Discardable]
    mtd goForward()->bool
    {
        if not .history.canGoForward()
        {
            return false
        }

        let oldIndex = .history.index
        let folder   = .history.goForward()
        if not .showFolder(folder.toString())
        {
            .history.index = oldIndex
            .updateNavigationState()
            return false
        }

        .updateNavigationState()
        return true
    }

    // Navigates to the parent folder; returns false at a root or when it is unavailable.
    #[Swag.Discardable]
    mtd goUp()->bool
    {
        let parent = Path.directoryName(.currentFolder.toString()) orelse ""
        if not parent.count or parent == .currentFolder.toString()
        {
            return false
        }

        return .setCurrentFolder(parent)
    }

    // Reloads the file list of the current folder.
    mtd refresh()
    {
        .fillFileList()
        .updateNavigationState()
    }

    // Fills the file list from the current folder, applying the type filter and the words typed in the path field.
    private mtd fillFileList()
    {
        .listCtrl.clear()
        .forgetChosenNames()

        with var options: EnumerationOptions
        {
            .skipAttributes  = .Hidden
            .wantFiles       = me.options.mode != .SelectFolder
            .wantDirectories = true
            .recurse         = false
        }

        .currentEntries = catch Directory.enumerate(.currentFolder, options) orelse {}

        let filterExtensions = .activeFilterExtensions()
        let tokens = Tokenize.split(filterExtensions orelse "", ';'_rune)

        var typed = String.from(.typedIsPath() ? "" : .pathField.text())
        typed.trim()
        var nameFilter = assume Text.NameFilter.create(typed.toString(), wildcards: true)
        let now        = Time.DateTime.now()

        for ref fi in .currentEntries
        {
            let fname = unwrap Path.fileName(fi.fullName)

            // Filter
            var show = true
            if not fi.isDirectory() and filterExtensions.count
            {
                show = false
                for t in tokens
                {
                    if Path.hasExtension(fname, t)
                    {
                        show = true
                        break
                    }
                }
            }

            if not show
            {
                continue
            }

            if not nameFilter.isMatch(fname)
            {
                continue
            }

            // Content. The date and the size are read at a glance and never acted on, so they
            // stand in the faint ink beside the names.
            let faint = .themeColors().faintText
            var icon  = .theme().fileGlyph(fi.isDirectory() ? fi.fullName.toString() : fname, fi.isDirectory())
            if not icon.color.a
            {
                icon.color = .themeColors().softText
            }

            let line = .listCtrl.createLine(fname, icon)
            line.userData0 = fi
            line.canCheck  = .options.mode == .SelectFiles and not fi.isDirectory()

            // The first words typed in the path field are marked where they were found in the name.
            let matches = nameFilter.findAll(fname)
            if not matches.isEmpty()
            {
                let nameItem = unwrap line.items[0]
                nameItem.matchStart = cast(u32, matches[0].start)
                nameItem.matchCount = cast(u32, matches[0].length)
            }

            // In a save the rows are context, not choices.
            if .options.mode == .CreateFile
            {
                line.colorFg = faint
            }

            let dateItem = line.setItem(1, fileBrowserTime(fi.lastWriteTime.toLocal(), now))
            dateItem.sortKey   = fi.lastWriteTime.toString(.DateTimeIso)
            dateItem.colorFg   = faint
            dateItem.horzAlign = .Right
            if not fi.isDirectory()
            {
                let sizeItem = line.setItem(2, Format.byteSize(fi.size).toString())
                sizeItem.horzAlign = .Right
                sizeItem.colorFg   = faint
                sizeItem.mono      = true
            }
        }

        .listCtrl.setEmptyText(typed.count ? strings().browser_NoMatch : strings().browser_EmptyFolder)
        .fitDateColumn()
        .listCtrl.computeLayout()
        .listCtrl.sort()
        .updateChoice()
    }

    // Fits the date column to every displayed timestamp.
    internal mtd fitDateColumn()
    {
        .dateScale = .deviceScale()
        .dateFont  = .listCtrl.font().regular
        var format: Pixel.RichStringFormat
        format.font = .listCtrl.font()
        var width = 0_f32
        for line in .listCtrl.lines
        {
            let item = unwrap line!.items[1]

            // Use the same shaped chunks and DPI-resolved advances as the cell painter.
            // Nominal font metrics can undercount a timestamp enough to trigger an ellipsis.
            item.name.compute()
            Painter.computeLayout({}, ref item.name, format, .dateScale)
            width = Math.max(width, item.name.boundRect.width)
        }

        .listCtrl.setColumnWidth(1, Math.ceil(width) + .listCtrl.header.itemPadding * 2)
    }

    // Creates a folder inside [[Gui.FileBrowserCtrl.currentFolder]] and refreshes the list on success.
    mtd createFolder(name: string)->bool
    {
        if .currentFolder.isEmpty() or not Path.isValidFileName(name)
        {
            return false
        }

        let path = Path.combine(.currentFolder, name)
        catch Directory.create(path)
        {
            return false
        }

        .fillFileList()
        return true
    }

    // Changes the contents of the file or folder name editor.
    mtd setFileName(name: maybe string)
    {
        .editFile.setText(name)
        .updateChoice()
    }

    // Returns the current contents of the file or folder name editor.
    mtd fileName()->string => .editFile.text()

    // Returns the folder the name editor points to, or an empty string.
    //
    // The editor targets a folder when it holds one single entry naming an existing
    // directory, either absolute or relative to [[Gui.FileBrowserCtrl.currentFolder]].
    // A file dialog uses this to navigate on confirmation instead of accepting.
    mtd typedFolderTarget()->String
    {
        var typed = String.from(.editFile.text())
        typed.trim()
        if typed.isEmpty() or typed.contains(";")
        {
            return String.from("")
        }

        var candidate: String
        if Path.rootLength(typed.toString()) > 0
        {
            candidate = typed
        }
        else
        {
            candidate = Path.combine(.currentFolder, typed.toString())
        }

        if not Directory.exists(candidate)
        {
            return String.from("")
        }

        return candidate
    }

    // Records the accepted selection into the reusable dialog state.
    //
    // The browsed folder (and the selected folder in folder mode) lands at the front of
    // [[Gui.FileDlgState.recentFolders]], served by the recent-folders drop-down.
    mtd noteAccepted()
        where ends .options.state.recentFolders
    {
        if not .options.state
        {
            return
        }

        if .options.mode == .SelectFolder
        {
            let sel = .selectedPath()
            if not sel.isEmpty()
            {
                .recordRecentFolder(sel.toString())
            }
        }

        .recordRecentFolder(.currentFolder.toString())
        .updateNavigationState()
    }

    // Puts `folder` at the front of the recent list, keeping at most eight unique entries.
    mtd recordRecentFolder(folder: string)
        where ends .options.state.recentFolders
    {
        let state = .options.state
        if not state or not folder.count or not Directory.exists(folder)
        {
            return
        }

        var normalized = String.from(folder)
        Path.normalize(ref normalized)
        for ref existing, idx in state.recentFolders
        {
            if Path.equals(existing.toString(), normalized.toString())
            {
                state.recentFolders.removeAtOrdered(idx)
                break
            }
        }

        state.recentFolders.insertAt(0, normalized)
        while state.recentFolders.count > 8
        {
            state.recentFolders.removeBack()
        }
    }

    // Returns the first selected full path, or an empty string when selection is invalid.
    mtd selectedPath()->String
    {
        let sel = .selectedPaths()
        if sel.isEmpty()
        {
            return String.from("")
        }

        return sel.front()
    }

    // Returns the extensions of the file-type filter chosen in the type selector, or null for none.
    //
    // Folder selection has no filters, so it lists and returns folders only.
    private mtd activeFilterExtensions()->maybe string
    {
        if .options.mode == .SelectFolder or .options.filters.isEmpty()
        {
            return null
        }

        let filterIndex = cast(u64, .comboType.selectedItem()!.userData0)
        if filterIndex >= .options.filters.count
        {
            return null
        }

        return .options.filters[filterIndex].extensions
    }

    // Returns all selected full paths in display order.
    //
    // Picking a folder with nothing chosen in the list picks the folder the browser shows.
    mtd selectedPaths()->Array!{String}
    {
        var result: #returntype
        if .options.mode == .SelectFolder and
           .editFile.text().count == 0 and
           not .currentFolder.isEmpty()
        {
            result.add(.currentFolder)
            return result
        }

        let filterExtensions = .activeFilterExtensions()
        var names: Array!{String}
        if .showsChosenNames()
        {
            names = .chosenNames
        }
        else
        {
            for typed in Tokenize.split(.editFile.text(), ';'_rune)
            {
                var name = String.from(typed)
                name.trim()
                let isValid = .options.mode == .SelectFolder ? Path.isValidPathName(name) : Path.isValidFileName(name)
                if isValid and not name.isEmpty()
                {
                    names.add(name)
                }
            }
        }

        for ref name in names
        {
            var val = Path.combine(.currentFolder, name.toString())

            // A filter can offer several extensions. Keep any one of them when it is already
            // present; otherwise append the first, preferred extension.
            var hasFilterExtension = false
            let extensions         = Tokenize.split(filterExtensions orelse "", ';'_rune)
            for extension in extensions where extension.count
            {
                if Path.hasExtension(val, extension)
                {
                    hasFilterExtension = true
                    break
                }
            }

            if .options.mode != .SelectFolder and
               filterExtensions.count and
               not hasFilterExtension and
               extensions.count
            {
                val += extensions[0]
            }

            result.add(val)
        }

        return result
    }

    // Reports whether the type chosen in a save adds one of its extensions to `name`, which then
    // already ends with it.
    private mtd typeAddsExtensionOf(name: string)->bool
    {
        let extensions = Tokenize.split(.activeFilterExtensions() orelse "", ';'_rune)
        for extension in extensions where extension.count
        {
            if Path.hasExtension(name, extension)
            {
                return true
            }
        }

        return false
    }

    // Writes, faint after the name of a save, the extension the chosen type will add to it; a
    // name that already ends with one of the type's extensions gets nothing more.
    private mtd updateSaveExtension()
    {
        if .options.mode != .CreateFile
        {
            return
        }

        let extensions = Tokenize.split(.activeFilterExtensions() orelse "", ';'_rune)
        if extensions.count == 0 or extensions[0].count == 0 or .typeAddsExtensionOf(.editFile.text())
        {
            .editFile.setUnit("")
            return
        }

        .editFile.setUnit(extensions[0])
    }

    // Returns whether the current selection satisfies the configured dialog mode.
    mtd hasValidSelection()->bool
    {
        let paths = .selectedPaths()
        if paths.isEmpty()
        {
            return false
        }

        switch #complete .options.mode
        {
        case .CreateFile:
            return paths.count == 1 and Directory.exists(.currentFolder)

        case .SelectFile:
            return paths.count == 1 and File.exists(paths[0])

        case .SelectFiles:
            for path in paths where not File.exists(path.toString())
            {
                return false
            }

            return true

        case .SelectFolder:
            return paths.count == 1 and Directory.exists(paths[0])
        }
    }
}

// Uses localized month names in the browser's spacious date column.
internal func fileBrowserTime(time, now: Time.DateTime)->String
{
    if time.year == now.year and time.month == now.month and time.day == now.day
    {
        return Format.toString(strings().browser_DateToday, time.toString(.TimeIsoHm))
    }

    let months = Tokenize.split(strings().browser_DateMonths, ';'_rune)
    let month  = months[time.month - 1]
    if time.year == now.year
    {
        return Format.toString("% % · %", time.day, month, time.toString(.TimeIsoHm))
    }

    return Format.toString("% % %", time.day, month, time.year)
}

// Writes `time` as briefly as a file list can still read it against `now`: "21:30" today,
// "10-26 21:30" within the year, "2025-03-01" before.
//
// Both are wall-clock times of the same zone: a file system's UTC times go through
// [[Core.Time.DateTime.toLocal]] first, with `now` from [[Core.Time.DateTime.now]].
//
// ```swag
// let when = briefFileTime(file.lastWriteTime.toLocal(), Time.DateTime.now())
// ```
func briefFileTime(time, now: Time.DateTime)->String
{
    if time.year == now.year and time.month == now.month and time.day == now.day
    {
        return time.toString(.TimeIsoHm)
    }

    if time.year == now.year
    {
        return Format.toString("%{02}-%{02} %", time.month, time.day, time.toString(.TimeIsoHm))
    }

    return time.toString(.DateIso)
}
