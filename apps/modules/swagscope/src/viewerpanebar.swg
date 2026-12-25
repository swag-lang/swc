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

// The Tree, Folder and File choice that starts the top bar of every pane.
struct PaneSelector
{
    using wnd:    Wnd
    late window:  *ViewerWindow
    buttons:      Array!{*IconButton}
    compact:      bool
    folded:       bool     // One button for the current form, the others in its menu.
}

impl PaneSelector
{
    const Forms = [PaneForm.Tree, .Folder, .File]

    func create(parent: *Wnd, window: *ViewerWindow, id: WndId = "scope.pane.selector")->*PaneSelector
    {
        let selector = Wnd.create!{PaneSelector}(parent, id)
        selector.window          = window
        selector.backgroundStyle = .Transparent
        let height               = Explorer.ControlSize
        for form in PaneSelector.Forms
        {
            with let button = IconButton.createQuiet(selector, menu: false)
            {
                .updateFlags(add: .Toggle)
                .setCheckIndicator(.Frame)
                .resize(height, height)
                .sigPressed += func|selector, form|(_)
                {
                    if selector.folded
                    {
                        selector.showMenu(selector)
                    }
                    else
                    {
                        selector.choose(form)
                    }
                }
                selector.buttons.add(button)
            }
        }

        selector.refresh()
        return selector
    }

    private mtd choose(form: PaneForm)
    {
        .window.sendCommand!{PaneKindOptions}(PaneCommands.SetKind, {kind: form})
        .refresh()
    }

    // Offers the three forms under the folded button.
    private mtd showMenu(anchor: *Wnd)
    {
        let text  = appStrings()
        let names = [text.scene_FormTree, text.scene_FormFolder, text.scene_FormFile]
        let menu  = MenuCtrl.createPopup(me, owner: .window)
        let size  = .themeMetrics().menuPopup_IconSize
        for form, index in PaneSelector.Forms
        {
            let item = menu.addItem(names[index], PaneCommands.SetKind, .window.paneFormIcon(form, size))
            setMenuArguments!{PaneKindOptions}(item, {kind: form})
        }

        .refresh(.compact, .folded)
        discard menu.doModal(anchor.localToSurface(Math.Point{0, anchor.position.height}), autoDestroy: true)
    }

    // Draws each form with its glyph and name, or its glyph alone when the pane is narrow, and marks
    // the current one. A narrower pane still keeps only the current one.
    mtd refresh(compact = false, folded = false)
    {
        .compact  = compact
        .folded   = folded
        let text  = appStrings()
        let names = [text.scene_FormTree, text.scene_FormFolder, text.scene_FormFile]
                let size  = themeRowIconSize(.themeMetrics())
        let form  = .window.paneForm()
        var x     = 0.0
        for button, index in .buttons
        {
            let target = PaneSelector.Forms[index]
            button.show(not folded or form == target)
            if folded and form != target
            {
                continue
            }

            button.setIcon(.window.paneFormIcon(target, size))
            button.toolTip = names[index]
            if compact
            {
                button.setQuietText("")
                button.resize(Explorer.ControlSize, Explorer.ControlSize)
            }
            else
            {
                button.setQuietText(names[index])
            }

            button.setChecked(form == target)
            button.enable(folded or (.window.workspace?.canSetPaneForm(.window, target) orelse (form == target)))
            button.setPosition({x, 0, button.position.width, Explorer.ControlSize})
            x += button.position.width + Explorer.ControlGap
        }

        .resize(x - Explorer.ControlGap, Explorer.ControlSize)
    }

    mtd width()->f32 => .position.width
}

// The bar across the top of a pane that reads a file: its form, its place, and what applies to
// it.
struct PaneBar
{
    using wnd:    Wnd
    late window:  *ViewerWindow
    late form:    *PaneSelector
    late previous: *IconButton
    late next:     *IconButton
    late address:  *PathBar
    late add:      *IconButton
    late choices:  *IconButton
    late contents: *IconButton
    late facts:    *IconButton
    late close:    *IconButton
    shown:         String     // The path the breadcrumb names.
}

impl PaneBar
{
    func create(parent: *Wnd, window: *ViewerWindow)->*PaneBar
    {
        let bar = Wnd.create!{PaneBar}(parent, Math.Rectangle{0, 0, 0, Explorer.HeaderHeight}, "scope.pane.bar")
        bar.window           = window
        bar.dockStyle        = .Top
        bar.backgroundStyle  = .Transparent
        bar.form             = PaneSelector.create(bar, window)

        func glyph(bar: *PaneBar, icon: ThemeIcons, id: WndId)->*IconButton
        {
            with let button = IconButton.createQuiet(bar, menu: false, id: id)
            {
                .setIcon(bar.theme().icon(icon, themeRowIconSize(bar.themeMetrics())))
                .resize(Explorer.ControlSize, Explorer.ControlSize)
                .updateFlags(add: .IconOnly)
                return button
            }
        }

        bar.previous = glyph(bar, .ChevronLeft, "scope.pane.previous")
        bar.previous.sigPressed += func|window|(_) { window.postCommandEvent(ViewerCommands.PreviousFile) }
        bar.next = glyph(bar, .ChevronRight, "scope.pane.next")
        bar.next.sigPressed += func|window|(_) { window.postCommandEvent(ViewerCommands.NextFile) }

        with bar.address = PathBar.create(bar, "scope.pane.address")
        {
            .focusPolicy                = .Click
            .breadcrumb.maxVisibleItems = 3
            .breadcrumb.overflowAlways  = true
            .position.height            = Explorer.ControlSize
            .sigNavigate                += func|window|(_, path) { window.openExplorer(path) }
            .breadcrumb.hookOnEvent = func|window|(_, evt)
            {
                if evt is MouseEvent as mouse
                {
                    return window.dragPathLevel(window.paneBar.address, mouse)
                }

                return false
            }

            .breadcrumb.sigFillOverflowMenu += func|window|(_, menu)
            {
                if window.paneBar.clientRect().width < 300 and window.cardFolder.isEmpty()
                {
                    menu.addItem(ViewerCommands.ViewAs)
                    menu.addItem(ViewerCommands.Information)
                    if window.holdsContents()
                    {
                        menu.addItem(ViewerCommands.ExploreContents)
                    }
                }
            }
        }

        bar.add = glyph(bar, .Plus, "scope.pane.addButton")
        bar.add.toolTip    = appStrings().scene_PaneAdd
        bar.add.sigPressed += func|bar|(_) { bar.window.showAddPaneMenu(bar.add) }
        bar.choices = glyph(bar, .Duplicate, "scope.pane.viewAs")
        bar.choices.toolTip    = appStrings().lens_ViewAs
        bar.choices.sigPressed += func|window|(_) { window.showViewerChoicesMenu() }
        bar.contents = glyph(bar, .ExploreFolder, "scope.pane.contents")
        bar.contents.sigPressed += func|window|(_) { window.postCommandEvent(ViewerCommands.ExploreContents) }
        bar.facts = glyph(bar, .Information, "scope.pane.information")
        bar.facts.toolTip    = appStrings().cmd_Information
        bar.facts.sigPressed += func|window|(_) { discard window.runCommand(ViewerCommands.Information) }
        bar.close = glyph(bar, .WndClose, "scope.pane.close")
        bar.close.sigPressed += func|bar|(_)
        {
            let window = bar.window
            if window.workspace
            {
                window.workspace.closeDocument(window)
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
        let overlay = window.fullScreen or window.isEdgeToEdge() or window.currentView is Viewers.Film.Panel
        let below   = visibleViewerCommands(window.currentCommands) != null
        let resting = overlay and (not below or window.concealsViewerBar() and not window.viewerBarShown)
        let shown   = not window.isExploring() and path.count != 0 and not resting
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

        let width   = .clientRect().width
        .form.refresh(width < 600, width < 420)
        let workspace = window.workspace
        .add.show(workspace?.canAddPane() orelse false)
        // A narrow pane keeps these in the menu of the path.
        let wide = width >= 300
        .choices.show(wide and not card)
        .facts.show(wide and not card)
        .contents.show(wide and not card and window.holdsContents())
        .address.breadcrumb.overflowCommand = wide or card ? null : ViewerCommands.Information
        .contents.toolTip = appStrings().cmd_ExploreContents

        // A pane keeps the focus of the keys or leaves it to the grid; the signature ink says the
        // file is read by another viewer than its own.
        let acts = not (workspace?.focusOnGrid orelse false)
        .facts.enable(acts)
        .choices.enable(acts)
        .contents.enable(acts)
        .choices.setIconColor(window.activeChoiceIndex < window.choices.count and window.activeChoiceIndex != 0 ? .themeColors().signature : Color{})
        .facts.setChecked(window.informationOpen())
        let steps = width >= 420 and not card
        .previous.show(steps)
        .next.show(steps)

        // Linked media say how far this one stands from the others beside its name.
        let name  = Path.fileName(path) orelse path
        let label = workspace ? workspace.mediaCaption(window, name) : String.from(name)
        let key   = Format.toString("%\n%", path, label)
        if .shown != key
        {
            .shown = key
            .fillBreadcrumb(path, label)
        }

        .layout()
    }

    private mtd fillBreadcrumb(path: string, leaf: string)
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
            breadcrumb.addItem(name, hasArrow: left != 0, tag: part.toString())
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
        var x     = inset
        .form.setPosition({x, top, .form.width(), Explorer.ControlSize})
        x += .form.width() + Explorer.HeaderGap
        for button in [.previous, .next] where button.isLocallyVisible()
        {
            button.setPosition({x, top, Explorer.ControlSize, Explorer.ControlSize})
            x += Explorer.ControlSize + Explorer.ControlGap
        }

        var right = area.width - inset
        for button in [.close, .facts, .choices, .contents, .add] where button.isLocallyVisible()
        {
            let width = Math.max(button.position.width, Explorer.ControlSize)
            right -= width
            button.setPosition({right, top, width, Explorer.ControlSize})
            right -= Explorer.ControlGap
        }

        .address.setPosition({x, top, Math.max(right + Explorer.ControlGap - x - Explorer.HeaderGap, 0), Explorer.ControlSize})
    }
}

impl IWnd for PaneSelector
{
    // In a grid, the selector of the pane the keys act on is outlined.
    mtd impl onPaint(evt: *PaintEvent)
    {
        if .window.workspace?.marksActiveCell(.window) orelse false
        {
            paintActiveCellOutline(evt.paintContext.painter, me, .clientRect())
        }
    }
}

impl IWnd for PaneBar
{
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
        return not .isExploring() and (.isLocationViewer() or not .cardFolder.isEmpty() or (.currentFile.isEmpty() ? .desiredFile() : .logicalFile()).count != 0)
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

    // Three glyphs of one ink: the folder form is not a folder, so it takes its own.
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
    mtd createAddPaneMenu()->*MenuCtrl
    {
        let text  = appStrings()
        let menu  = MenuCtrl.createPopup(me, owner: me)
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
                let item = menu.addItem(names[index], PaneCommands.Add, .paneFormIcon(form, size))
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
