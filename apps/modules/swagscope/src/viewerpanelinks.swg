#global internal

using Core, Gui, Pixel

// The link of a pane: the glyph that starts its bottom line, and what clicking it does. It is the
// one place of the window where a link is seen, cut and restored.

impl ViewerWindow
{
    // The pane whose choices this one shows, or nothing. A link whose source reads a file for
    // the moment sleeps: it shows again once the source browses.
    mtd paneSource()->maybe *ViewerWindow
    {
        let scene = .workspace?.scene()
        if not scene or not scene.linked or not scene.links.explorer or scene.compared
        {
            return null
        }

        let index = scene.viewIndex(me)
        if index == Swag.U64.Max
        {
            return null
        }

        let source = scene.drivingView(index)
        return source == Swag.U64.Max ? null : scene.views[source].document
    }

    // Names the pane in `cell` by where it stands from this one. What it shows changes under the
    // link, so its folder or file would name it wrongly.
    mtd sourceName(cell: u64)->String
    {
        let texts = appStrings()
        if let scene = .workspace?.scene()
        {
            let index = scene.viewIndex(me)
            if index != Swag.U64.Max
            {
                let own     = scene.cellOf(index)
                let columns = Math.max(cast(u64, scene.dimensions(useMaximized: false).x), 1)
                switch
                {
                case cell + 1 == own and own % columns != 0:  return texts.scene_SourceLeft
                case own + 1 == cell and cell % columns != 0: return texts.scene_SourceRight
                case cell + columns == own:                   return texts.scene_SourceAbove
                case own + columns == cell:                   return texts.scene_SourceBelow
                default:                                      break
                }
            }
        }

        return Format.toString(texts.scene_SourceNumber, cell + 1)
    }

    // The panes that could drive this one, by their cells.
    mtd paneSourceCells()->Array!{u64}
    {
        var result: #returntype
        let scene = .workspace?.scene()
        if not scene or scene.compared
        {
            return result
        }

        let index = scene.viewIndex(me)
        for cell in scene.cellCount()
        {
            let view = scene.viewInCell(cell)
            if view != Swag.U64.Max and index != Swag.U64.Max and scene.canDrive(view, index)
            {
                result.add(cell)
            }
        }

        return result
    }

    // Tells whether another pane of the tab could drive this one.
    mtd canFollowPane()->bool
    {
        if let workspace = .workspace where workspace.vacancy == me
        {
            return workspace.canLinkEmptyCell()
        }

        return not .paneSourceCells().isEmpty()
    }

    // Cuts the link of the pane, or restores it: to the pane it was last cut from, to the only
    // candidate, or to the one chosen in the menu.
    mtd togglePaneLink(anchor: *Wnd)
    {
        let workspace = .workspace
        let scene     = workspace?.scene()
        if not workspace or not scene
        {
            return
        }

        // An empty cell joins the tab as an empty pane, which can hold a link.
        if workspace.vacancy == me
        {
            workspace.fillVacancy(me, "")
        }

        let index = scene.viewIndex(me)
        if index == Swag.U64.Max
        {
            return
        }

        if .paneSource()
        {
            .cutPaneSource = scene.paneId(scene.drivingView(index))
            .sendCommand!{PaneFollowOptions}(PaneCommands.Follow, {source: 0})
            return
        }

        let cells = .paneSourceCells()
        for cell in cells where scene.paneId(scene.viewInCell(cell)) == .cutPaneSource
        {
            .sendCommand!{PaneFollowOptions}(PaneCommands.Follow, {source: cell + 1})
            return
        }

        if cells.count == 1
        {
            .sendCommand!{PaneFollowOptions}(PaneCommands.Follow, {source: cells[0] + 1})
        }
        else if cells.count
        {
            .showFollowMenu(anchor)
        }
    }

    // Brings the link glyph to the state of the pane: the chain while it follows one, the chain
    // struck through while it could, and nothing where no pane can drive it.
    mtd refreshPaneLinkButton(button: *IconButton)
    {
        var source: String
        if let pane = .paneSource()
        {
            let scene = unwrap .workspace?.scene()
            source = .sourceName(scene.cellOf(scene.viewIndex(pane)))
        }

        showPaneLink(button, source, .canFollowPane())
    }
}

const PaneLinkGlyphSize = 14.0

// Brings the link glyph `button` to a pane that follows the one named `source`, or, when it is
// empty, that `available` tells could follow one.
func showPaneLink(button: *IconButton, source: string, available: bool)
{
    let following = source.count != 0
    button.show(following or available)
    button.toolTip     = following ? Format.toString(appStrings().scene_PaneUnlink, source) : String.from(appStrings().scene_PaneLink)
    button.iconPainter = func|following|(button, bc, _, flags)
    {
        let colors = button.themeColors()
        let ink    = flags.has(.Hot) ? colors.text : (following ? colors.softText : colors.faintText)
        let area   = button.clientRect()
        var icon   = button.theme().icon(.Link, PaneLinkGlyphSize)
        let x      = Math.round(area.horzCenter() - icon.sizeX * 0.5)
        let y      = Math.round(area.vertCenter() - icon.sizeY * 0.5)
        icon.paint(bc.painter, x, y, ink)
        if not following
        {
            bc.painter.drawLine(x, y, x + icon.sizeX, y + icon.sizeY, Pen.createSolid(ink))
        }
    }

    button.invalidate()
}

// A tool of the document on the bottom line of its pane, which runs the command `id` and keeps a
// frame while what it opens is open.
func createPaneToolButton(parent: *Wnd, window: *ViewerWindow, command: WndId, id: WndId)->*IconButton
{
    with let button = IconButton.createQuiet(parent, menu: false, id: id)
    {
        .resize(Explorer.ControlSize, Explorer.ControlSize)
        .updateFlags(add: .IconOnly | .Checkable)
        .setCheckIndicator(.Frame)
        .focusPolicy = .None
        .sigPressed  += func|window, command|(_) { discard window.runCommand(command) }
        .hide()
        return button
    }
}

// A mark on the bottom line of a pane: it says where the file comes from and does nothing.
func createPaneMark(parent: *Wnd, id: WndId)->*IconButton
{
    with let button = IconButton.createQuiet(parent, menu: false, id: id)
    {
        .resize(Explorer.ControlSize, Explorer.ControlSize)
        .updateFlags(add: .IconOnly)
        .focusPolicy = .None
        .hide()
        return button
    }
}

// The glyph that starts the bottom line of a pane.
func createPaneLinkButton(parent: *Wnd, window: *ViewerWindow)->*IconButton
{
    with let button = IconButton.createQuiet(parent, menu: false, id: "scope.pane.link")
    {
        .resize(Explorer.ControlSize, Explorer.ControlSize)
        .updateFlags(add: .IconOnly)
        .sigPressed += func|window|(self) { window.togglePaneLink(self) }
        .hide()
        return button
    }
}
