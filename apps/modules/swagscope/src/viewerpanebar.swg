#global internal

using Core, Gui, Pixel

// Gives a menu row the arguments its command parses, written as the command line writes them.
func setMenuArguments!{T}(item: *PopupMenuItem, values: T)
{
    let tokens = Commands.arguments!{T}(values)
    item.setArguments(CommandLine.argumentViews(tokens.toSlice()).toSlice())
}

// The room the picture over a column of the add pane menu takes.
const PaneArtSize = Math.Vector2{47, 26}

// Draws the two panes of a split over a column of the add pane menu, the new one marked with a
// cross on its side.
func paintAddPaneArt(menu: *Wnd, painter: *Painter, rect: Math.Rectangle, left: bool)
{
    let colors = menu.themeColors()
    let corner = menu.themeMetrics().corner_Chip * 0.5
    let height = rect.height - 4
    let old    = Math.Rectangle{left ? rect.x + 23 : rect.x, rect.y, rect.width - 23, height}
    let added  = Math.Rectangle{left ? rect.x : rect.right() - 20, rect.y, 20, height}
    painter.setAntialiased(true)
    painter.drawRoundRect(old, corner, corner, Pen.createSolid(colors.faintText))
    painter.fillRoundRect(added, corner, corner, colors.selection)
    painter.drawRoundRect(added, corner, corner, Pen.createSolid(colors.arc))
    let center = Math.Point{Math.floor(added.horzCenter()) + 0.5, Math.floor(added.vertCenter()) + 0.5}
    painter.drawLine(center.x - 3, center.y, center.x + 4, center.y, Pen.createSolid(colors.arc))
    painter.drawLine(center.x, center.y - 3, center.x, center.y + 4, Pen.createSolid(colors.arc))
}

// Keep a path together. Each chevron still owns a separate 16 px menu target.
func configurePanePath(path: *BreadcrumbCtrl, home: *IconButton)
{
    path.maxVisibleItems = 3
    path.overflowCommand = ViewerCommands.ChooseFolder
    path.sigFillOverflowMenu += func(_, menu)
    {
        menu.addItem(ViewerCommands.Places)
        menu.addSeparator()
    }
    path.bindOverflowButton(home)
    path.setLayoutMetrics(2, 5, 2)
}

// Leads the pane with its navigation menu and the current form.
struct PaneSelector
{
    using wnd:   Wnd
    late window: *ViewerWindow
    late home:   *IconButton
    late button: *IconButton
}

impl PaneSelector
{
    const Forms = [PaneForm.Tree, .Folder, .File]

    const DividerSpace = 8.0
    const MenuWidth    = 40.0
    const HomeWidth    = Explorer.ControlSize
    const Width        = HomeWidth + MenuWidth + DividerSpace

    func create(parent: *Wnd, window: *ViewerWindow)->*PaneSelector
    {
        let selector = Wnd.create!{PaneSelector}(parent, "scope.pane.selector")
        selector.window          = window
        selector.backgroundStyle = .Transparent
        selector.resize(Width, Explorer.ControlSize)
        with selector.home = IconButton.createQuiet(selector, "scope.pane.homeMenu", menu: false)
        {
            let size = .themeMetrics().fileBrowser_GlyphSize
            .setIcon(.theme().icon(.PathRoot, size))
            .resize(HomeWidth, Explorer.ControlSize)
        }

        with selector.button = IconButton.createQuiet(selector, "scope.pane.formMenu")
        {
            .updateFlags(add: .Radio)
            .setCheckIndicator(.Ink)
            .setChecked(true)
            .setPosition({HomeWidth, 0, MenuWidth, Explorer.ControlSize})
            .sigPressed += func|selector|(_) { selector.showMenu() }
        }

        selector.refresh()
        return selector
    }

    private mtd showMenu()
    {
        let text    = appStrings()
        let names   = [text.scene_FormTree, text.scene_FormFolder, text.scene_FormFile]
        let current = .window.paneForm()
        let menu    = MenuCtrl.createPopup(.button, owner: .window)
        let size    = .themeMetrics().menuPopup_IconSize
        for form, index in Forms
        {
            let enabled = .window.workspace?.canSetPaneForm(.window, form) orelse (form == current)
            let item    = menu.addItem(names[index], PaneCommands.SetKind, .window.paneFormIcon(form, size), disabled: not enabled, checked: form == current)
            item.rg = .ExclusiveGroup
            setMenuArguments!{PaneKindOptions}(item, {kind: form})
        }

        discard menu.doModal(.button, autoDestroy: true)
    }

    mtd refresh()
    {
        let text  = appStrings()
        let names = [text.scene_FormTree, text.scene_FormFolder, text.scene_FormFile]
        let form  = .window.paneForm()
        let size  = themeRowIconSize(.themeMetrics())
        .button.setIcon(.window.paneFormIcon(form, size))
        .button.toolTip = names[cast(u64, form)]
        .home.toolTip   = text.home_Places
    }

    mtd width()->f32 => .button.isLocallyVisible() ? Width : HomeWidth
}

impl IWnd for PaneSelector
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        .wnd.IWnd.onPaint(evt)
        if not .button.isLocallyVisible()
        {
            return
        }

        let area = .clientRect()
        let x    = area.right() - PaneSelector.DividerSpace * 0.5
        evt.paintContext.painter.fillRect({x, area.vertCenter() - 8, 1, 16}, .themeColors().line)
    }
}

// Below this width a pane bar keeps the viewer choice in the menu of the pane.
const PaneChipMinWidth = 340.0

// The bar across the top of a pane that reads a file: its form, its place, and what applies to
// it.
struct PaneBar
{
    using wnd:    Wnd
    late window:  *ViewerWindow
    late form:    *PaneSelector
    late address: *PathBar
    late choices: *IconButton     // The chip naming the viewer that reads the file.
    late more:    *IconButton     // The other actions of the pane.
    late back:    *IconButton     // Goes back to the listing this file was opened from.
    late close:   *IconButton
    shown:        String     // The path the breadcrumb names.
}

impl PaneBar
{
    const BackWidth = 24.0

    func create(parent: *Wnd, window: *ViewerWindow)->*PaneBar
    {
        let bar = Wnd.create!{PaneBar}(parent, Math.Rectangle{0, 0, 0, Explorer.HeaderHeight}, "scope.pane.bar")
        bar.window          = window
        bar.dockStyle       = .Top
        bar.backgroundStyle = .Transparent
        bar.form            = PaneSelector.create(bar, window)

        func glyph(bar: *PaneBar, icon: Icon, id: WndId)->*IconButton
        {
            with let button = IconButton.createQuiet(bar, menu: false, id: id)
            {
                .setIcon(icon)
                .resize(Explorer.ControlSize, Explorer.ControlSize)
                .updateFlags(add: .IconOnly)
                return button
            }
        }

        let size = themeRowIconSize(bar.themeMetrics())
        bar.back = glyph(bar, bar.theme().icon(.ChevronLeft, size), "scope.pane.back")
        bar.back.resize(BackWidth, Explorer.ControlSize)
        bar.back.sigPressed += func|bar|(_) { discard bar.window.runCommand(ViewerCommands.ReturnToExplorer) }

        with bar.address = PathBar.create(bar, "scope.pane.address")
        {
            .focusPolicy     = .Click
            configurePanePath(.breadcrumb, bar.form.home)
            .breadcrumb.ancestorReserve = 36
            .breadcrumb.sigFillOverflowMenu += func(_, menu)
            {
                menu.addItem(ViewerCommands.Locate)
                menu.addItem(ViewerCommands.CopyPath)
            }

            .position.height = Explorer.ControlSize
            .sigNavigate     += func|window|(_, path)
            {
                window.openExplorer(path)
            }

            .breadcrumb.hookOnEvent = func|window|(_, evt)
            {
                if evt is MouseEvent as mouse
                {
                    return window.dragPathLevel(window.paneBar.address, mouse)
                }

                return false
            }
        }

        with bar.choices = IconButton.createQuiet(bar, id: "scope.pane.viewAs")
        {
            .resize(Explorer.ControlSize, Explorer.ControlSize)
            .toolTip    = appStrings().lens_ViewAs
            .sigPressed += func|window|(_) { window.showViewerChoicesMenu() }
        }

        bar.more             = glyph(bar, window.scopeIcon(.PaneMenu, size), "scope.pane.more")
        bar.more.sigPressed  += func|bar|(_) { bar.window.showPaneMenu(bar.more) }
        bar.close            = glyph(bar, bar.theme().icon(.WndClose, size), "scope.pane.close")
        bar.close.sigPressed += func|bar|(_)
        {
            let window = bar.window
            if window.workspace
            {
                window.workspace.closeDocument(window, removePane: true)
            }
            else
            {
                window.closeFile()
            }
        }

        bar.hide()
        return bar
    }

    // Shows the bar for a file pane, with what its width has room for.
    mtd refresh()
    {
        // A resize can reach the bar while its controls are still being built.
        if .close == null
        {
            return
        }

        let window = .window
        var path   = window.currentFile.isEmpty() ? window.desiredFile() : window.logicalFile()
        if window.isLocationViewer()
        {
            path = window.locationRequest.paths[0]
        }

        let card = not window.cardFolder.isEmpty()
        if card
        {
            path = window.cardFolder
        }

        // Over a film, a picture that takes the whole window, and in full screen, the bar floats
        // and comes and goes with the viewer's commands. Elsewhere it holds its place.
        let tiled = window.workspace?.isTiled() orelse false
        let overlay = not tiled and (window.fullScreen or window.isEdgeToEdge() or window.currentView is Viewers.Film.Panel)
        let below   = visibleViewerCommands(window.currentCommands) != null
        let resting = overlay and (not below or window.concealsViewerBar() and not window.viewerBarShown)
        // In a shallow grid Find temporarily occupies the caption row.
        let shown   = not window.isExploring() and path.count != 0 and not resting and not window.shortSearch()
        let dock    = overlay ? DockStyle.None : DockStyle.Top
        if shown != .isVisible() or dock != .dockStyle
        {
            .dockStyle       = dock
            .backgroundStyle = overlay ? .Window : .Transparent
            .show(shown)
            .parent?.applyLayout()
        }

        if not shown
        {
            return
        }

        if overlay
        {
            let host = unwrap .parent
            .setPosition({0, host.padding.y, host.clientRect().width, Explorer.HeaderHeight})
            .bringToFront()
        }

        let width = .clientRect().width
        let workspace = window.workspace

        let chip = width >= PaneChipMinWidth and
                     not card and
                     window.activeChoiceIndex < window.choices.count
        .choices.show(chip)
        .more.toolTip    = appStrings().scene_PaneMenu
        .close.toolTip   = workspace ? appStrings().scene_CloseView : appStrings().ui_CloseFile
        .more.show()
        .close.show()
        .form.refresh()
        .back.toolTip = appStrings().cmd_ReturnToExplorer
        .back.show(window.canReturnToExplorer())
        .back.enable(window.acceptsViewCommands())
        .choices.enable(not (workspace?.focusOnGrid orelse false))
        if chip
        {
            .refreshChip(path)
            let reserved = 2 * Explorer.PageMargin + Explorer.HeaderGap + PaneSelector.Width + Explorer.CrumbMinimum +
                           2 * (Explorer.ControlSize + Explorer.ControlGap) +
                           (.back.isLocallyVisible() ? BackWidth + Explorer.ControlGap : 0)
            .choices.show(width >= reserved + .choices.position.width)
        }

        // Linked media say how far this one stands from the others beside its name.
        let name  = Path.fileName(path) orelse path
        let label = workspace ? workspace.mediaCaption(window, name) : String.from(name)
        let size  = themeRowIconSize(.themeMetrics())
        var icon: Icon
        if card or window.isLocationViewer()
        {
            icon = window.directoryGlyph(path, size)
        }
        else if not .choices.isLocallyVisible()
        {
            // Keep one file glyph when the viewer choice moves into the pane menu.
            icon       = window.fileNameIcon(name, size)
            icon.color = .theme().fileGlyph(path, false, size).color
        }
        let key   = Format.toString("%\n%\n%\n%", path, label, icon.color.argb, .choices.isLocallyVisible())
        if .shown != key
        {
            .shown = key
            .fillBreadcrumb(path, label, icon)
        }

        .layout()
    }

    // Names the viewer on the chip, in the hue of the file kind; the signature ink says the file
    // is read by another viewer than its own.
    private mtd refreshChip(path: string)
    {
        let window = .window
        let plugin = ref window.index.plugins[window.choices[window.activeChoiceIndex].pluginIndex]
        let size   = themeRowIconSize(.themeMetrics())
        var icon   = window.pluginIcon(plugin)
        icon.sizeX, icon.sizeY = size
        icon.color = .theme().fileGlyph(path, false, size).color
        .choices.setIcon(icon)
        .choices.setIconColor(window.activeChoiceIndex != 0 ? .themeColors().signature : Color{})
        .choices.toolTip = Format.toString("% · %", appStrings().lens_ViewAs, plugin.displayName())
        .choices.setQuietText("")
    }

    // Fills the path of the file, its glyph before its name.
    private mtd fillBreadcrumb(path: string, leaf: string, leafIcon: Icon)
    {
        let breadcrumb = .address.breadcrumb
        breadcrumb.clear()
        var parts: Array!{String}
        var current = path
        while current.count
        {
            parts.add(current)
            let parent = Path.directoryName(current) orelse ""
            if not parent.count or parent == current
            {
                break
            }

            current = parent
        }

        var left = parts.count
        for part in parts.reversed()
        {
            left -= 1
            let name = left != 0 ? (Path.fileName(part.toString()) orelse part.toString()) : leaf
            breadcrumb.addItem(name, left != 0 ? Icon{} : leafIcon, hasArrow: left != 0, tag: part.toString(), menuOnly: part == "/")
        }

        .address.setText(path)
        .address.refreshPath()
    }

    private mtd layout()
    {
        // The same line as the Explorer header: one height, one inset, one set of gaps.
        let area  = .clientRect()
        let top   = Math.round((Explorer.HeaderHeight - Explorer.ControlSize) * 0.5)
        let inset = Explorer.PageMargin

        var right = area.width - inset
        for button in [.close, .more, .choices] where button.isLocallyVisible()
        {
            let width = Math.max(button.position.width, Explorer.ControlSize)
            if right - width < inset + Explorer.ControlSize + Explorer.HeaderGap
            {
                button.hide()
                continue
            }

            right -= width
            button.setPosition({right, top, width, Explorer.ControlSize})
            right -= Explorer.ControlGap
        }

        right += Explorer.ControlGap - Explorer.HeaderGap
        let back = BackWidth + Explorer.ControlGap
        .back.show(.back.isLocallyVisible() and right - inset >= PaneSelector.Width + back + Explorer.ControlSize)
        var x = inset
        .form.setPosition({x, top, PaneSelector.Width, Explorer.ControlSize})
        x += PaneSelector.Width
        if .back.isLocallyVisible()
        {
            .back.setPosition({x, top, BackWidth, Explorer.ControlSize})
            x += back
        }

        // Keep 36 px beside the file, including HeaderGap. Ancestors need another
        // 36 px, which the leaf can reclaim once the last parent folds.
        let room = Math.max(right - x, 0)
        let gap  = Math.clamp(room - Explorer.CrumbMinimum, 0, 36 - Explorer.HeaderGap)
        .address.show(room > 0)
        .address.setPosition({x, top, room - gap, Explorer.ControlSize})
    }
}

impl IWnd for PaneBar
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        .wnd.IWnd.onPaint(evt)
        .window.paintPaneFocusMark(evt.paintContext.painter, me)
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .refresh()
    }
}

impl ViewerWindow
{
    // Reports whether the pane reads a file under its own top bar.
    mtd hasPaneBar()->bool
    {
        return not .isExploring() and
               (.isLocationViewer() or
                not .cardFolder.isEmpty() or
                (.currentFile.isEmpty() ? .desiredFile() : .logicalFile()).count != 0)
    }

    // Marks keyboard focus in the leading margin, clear of the mode buttons.
    mtd paintPaneFocusMark(painter: *Painter, wnd: *Wnd)
    {
        let workspace = .workspace
        if not workspace
        {
            return
        }

        let scene = workspace.scene()
        if not scene or
           scene.cellCount() <= 1 or
           workspace.activeDocument() != me or
           workspace.focusOnGrid
        {
            return
        }

        let top = Math.round((Explorer.HeaderHeight - 16) * 0.5)
        painter.fillRoundRect({4, top, 3, 16}, 1.5, 1.5, wnd.themeColors().arc)
    }

    mtd describeWindowMenu(page: *OptionSheet.Page, paths: [..] const String)
    {
        let appearance = .appearanceButton
        let texts      = Gui.strings()
        const themes   = [AppearanceTheme.Dark, .Light, .System, .Document]
        let labels     = [texts.appearance_Dark, texts.appearance_Light, texts.appearance_System, appStrings().scene_DocumentThemeShort]
        let selected   = Slice.findLinear(themes, appearance.appearanceTheme)
        page.addHeading(texts.appearance_Theme)
        page.addSegments(texts.appearance_Theme, labels, cast(u32, selected),
                         func|appearance|(index) { appearance.setAppearanceTheme(themes[index], notify: true) })

        var choices: Array!{string}
        choices.add(texts.appearance_System)
        var language = 0_u32
        for ref one, index in Gui.languages()
        {
            choices.add(one.nativeName.toString())
            if one.tag == appearance.language
            {
                language = cast(u32, index + 1)
            }
        }

        page.addHeading(texts.appearance_Language)
        page.addSegments(texts.appearance_Language, choices.toSlice(), language,
                         func|appearance|(index)
                         {
                             let tag = index ? Gui.languages()[index - 1].tag.toString() : ""
                             discard catch appearance.setAppearanceLanguage(tag, notify: true)
                         })

        let hasViewer = .recentViewerKey().count != 0
        if hasViewer
        {
            .describeViewerRecent(page, paths)
        }

        page.addHeading(texts.lens_Application)
        if hasViewer and not .recentViewerPrivate()
        {
            page.addCommand(ViewerCommands.ViewerRecent, me, accented: false, closesSheet: true)
        }

        for id in [ViewerCommands.FullScreen, ViewerCommands.GeneralOptions, ViewerCommands.About]
        {
            page.addCommand(id, me, accented: false, closesSheet: true)
        }
    }

    mtd showWindowMenu()
    {
        .historyWindow().recentPopupOwner?.hideViewerRecent(restoreFocus: true)
        let anchor = ref .windowMenuCaptionButton.button
        let paths  = .viewerRecentMenuPaths()
        let sheet  = OptionSheet.View.create(anchor,
                                             func|window = me, paths = paths.toSlice()|(page) { window.describeWindowMenu(page, paths) },
                                             owner: me)
        sheet.preferredWidth = 344
        sheet.doModal(anchor, autoDestroy: true)
    }

    // Offers what else applies to the pane.
    mtd showPaneMenu(anchor: *Wnd)
    {
        let menu      = MenuCtrl.createPopup(me, owner: me)
        let card      = not .cardFolder.isEmpty()
        let exploring = .isExploring()
        let archive   = exploring and .explorer and .explorer.listing.isArchive
        if exploring and .explorer
        {
            .explorer.addNavigationItems(menu)
            menu.addSeparator()
            menu.addItem(ViewerCommands.PinFolder)
            menu.addItem(ViewerCommands.ChooseFolder)
            if .workspace
            {
                menu.addItem(ViewerCommands.FolderTree)
            }

            menu.addItem(ViewerCommands.TreeMode)
            menu.addItem(ViewerCommands.Places)
            if .explorer.treeMode
            {
                menu.addItem(ViewerCommands.TreeFiles)
            }

            menu.addSeparator()
        }

        if archive or not exploring and not card and not (.paneBar.choices.isLocallyVisible())
        {
            menu.addItem(ViewerCommands.ViewAs)
        }

        if not card
        {
            menu.addItem(ViewerCommands.Information)
        }

        menu.addItem(ViewerCommands.Find)
        if not card and (not exploring and .holdsContents() or .exploredDocument().count != 0)
        {
            menu.addItem(ViewerCommands.ExploreContents)
        }

        if not exploring and .currentSidePanelButton and .currentSidePanelButton.id == OutlineToggleId
        {
            menu.addItem(ViewerCommands.Outline)
        }

        if .workspace?.canAddPane() orelse false
        {
            menu.addSeparator()
            menu.addPopup(appStrings().scene_PaneAdd, .createAddPaneMenu(), .theme().icon(.Plus, .themeMetrics().menuPopup_IconSize))
        }

        discard menu.doModal(anchor.localToSurface(Math.Point{0, anchor.position.height}), autoDestroy: true)
    }

    // The name a pane goes by where another one refers to it.
    mtd paneName()->String
    {
        if .isExploring()
        {
            let folder = .paneFolder()
            return String.from(folder.isEmpty() ? appStrings().home_Places : (Path.fileName(folder) orelse folder.toString()))
        }

        if not .cardFolder.isEmpty()
        {
            return String.from(Path.fileName(.cardFolder) orelse .cardFolder.toString())
        }

        return String.from(Path.fileName(.currentFile) orelse .currentFile.toString())
    }

    // One glyph per form: the folder form is not a folder, so it takes its own.
    mtd paneFormIcon(form: PaneForm, size: f32)->Icon
    {
        switch form
        {
        case .Tree:   return .theme().icon(.Outline, size)
        case .Folder: return .scopeIcon(.FolderView, size)
        case .File:   return .theme().icon(.File, size)
        }
    }

    // Builds the menu that adds a pane: a column for each side, under a picture of where the new
    // pane will stand, holding the three forms.
    mtd createAddPaneMenu(parent: maybe *Wnd = null)->*MenuCtrl
    {
        let text  = appStrings()
        let menu  = MenuCtrl.createPopup(parent orelse me, owner: me)
        let names = [text.scene_FormTree, text.scene_FormFolder, text.scene_FormFile]
        let size  = .themeMetrics().menuPopup_IconSize
        for side, sideIndex in [PaneSide.Left, .Right]
        {
            if sideIndex
            {
                menu.addColumnBreak()
            }

            let art: MenuArtPainter = side == .Left ?
                                      func(menu, painter, rect) { paintAddPaneArt(menu, painter, rect, left: true) } :
                                      func(menu, painter, rect) { paintAddPaneArt(menu, painter, rect, left: false) }
            menu.addColumnHeader(side == .Left ? text.scene_AddLeft : text.scene_AddRight, PaneArtSize, art)
            for form, index in PaneSelector.Forms
            {
                // Each form takes its hue here, where the glyphs are what tells the rows apart.
                var icon = .paneFormIcon(form, size)
                switch form
                {
                case .Tree:   icon.color = .themeColors().arc
                case .Folder: icon.color = .themeColors().fileKind_Folder
                case .File:   icon.color = .themeColors().softText
                }

                let item = menu.addItem(names[index], PaneCommands.Add, icon)
                setMenuArguments!{PaneAddOptions}(item, {side: side, kind: form})
            }
        }

        return menu
    }

    // Offers the three forms of a new pane on either side.
    mtd showAddPaneMenu(anchor: *Wnd)
    {
        discard .createAddPaneMenu().doModal(anchor.localToSurface(Math.Point{0, anchor.position.height}), autoDestroy: true)
    }

    // Offers the browsing panes this one can follow, numbered from the left.
    mtd showFollowMenu(anchor: *Wnd)
    {
        let scene = .workspace?.scene()
        if not scene
        {
            return
        }

        let menu = MenuCtrl.createPopup(me, owner: me)
        let self = scene.viewIndex(me)
        for cell in scene.cellCount()
        {
            let index = scene.viewInCell(cell)
            if index == Swag.U64.Max or index == self or not scene.views[index].isBrowsing()
            {
                continue
            }

            let document = unwrap scene.views[index].document
            let icon     = .theme().icon(.Link, .themeMetrics().menuPopup_IconSize)
            let item     = menu.addItem(Format.toString(appStrings().scene_Following, document.paneName()), PaneCommands.Follow, icon)
            setMenuArguments!{PaneFollowOptions}(item, {source: cell + 1})
        }

        discard menu.doModal(anchor.localToSurface(Math.Point{0, anchor.position.height}), autoDestroy: true)
    }
}
