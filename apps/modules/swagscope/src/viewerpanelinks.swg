#global internal

using Core, Gui, Pixel

// The link of a pane: the glyph that starts its bottom line, and what clicking it does. It is the
// one place of the window where a link is seen, cut and restored.

impl ViewerWindow
{
    // The name of the pane this one follows, or nothing.
    mtd paneSourceName()->String
    {
        let scene = .workspace?.scene()
        if not scene or not scene.linked or not scene.links.explorer or scene.compared
        {
            return {}
        }

        let index = scene.viewIndex(me)
        if index == Swag.U64.Max
        {
            return {}
        }

        let source = scene.sourceOf(index)
        if source == Swag.U64.Max
        {
            return {}
        }

        return scene.views[source].document?.paneName() orelse String{}
    }

    // Tells whether another pane of the tab could drive this one.
    mtd canFollowPane()->bool
    {
        let scene = .workspace?.scene()
        if not scene or scene.compared
        {
            return false
        }

        let index = scene.viewIndex(me)
        if index == Swag.U64.Max
        {
            return false
        }

        for view, i in scene.views where i != index and view.isBrowsing() and not scene.followsPane(i, index)
        {
            return true
        }

        return false
    }

    // Cuts the link of the pane, or restores it: to the pane it was last cut from, to the only
    // candidate, or to the one chosen in the menu.
    mtd togglePaneLink(anchor: *Wnd)
    {
        let scene = .workspace?.scene()
        if not scene
        {
            return
        }

        let index = scene.viewIndex(me)
        if index == Swag.U64.Max
        {
            return
        }

        if not .paneSourceName().isEmpty()
        {
            let source = scene.sourceOf(index)
            .cutPaneSource = scene.views[source].document
            .sendCommand!{PaneFollowOptions}(PaneCommands.Follow, {source: 0})
            return
        }

        var candidates: u32
        var only:       u64
        var last:       u64
        for cell in scene.cellCount()
        {
            let view = scene.viewInCell(cell)
            if view == Swag.U64.Max or
               view == index or
               not scene.views[view].isBrowsing() or
               scene.followsPane(view, index)
            {
                continue
            }

            candidates += 1
            only       = cell + 1
            if scene.views[view].document == .cutPaneSource
            {
                last = cell + 1
            }
        }

        if last != 0 or candidates == 1
        {
            .sendCommand!{PaneFollowOptions}(PaneCommands.Follow, {source: last != 0 ? last : only})
        }
        else
        {
            .showFollowMenu(anchor)
        }
    }

    // Brings the link glyph to the state of the pane: the chain while it follows one, the chain
    // struck through while it could, and nothing where no pane can drive it.
    mtd refreshPaneLinkButton(button: *IconButton)
    {
        let source    = .paneSourceName()
        let following = not source.isEmpty()
        button.show(following or .canFollowPane())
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
}

const PaneLinkGlyphSize = 14.0

// A tool of the document on the bottom line of its pane, which runs the command `id` and keeps a
// frame while what it opens is open.
func createPaneToolButton(parent: *Wnd, window: *ViewerWindow, command: WndId, id: WndId)->*IconButton
{
    with let button = IconButton.createQuiet(parent, menu: false, id: id)
    {
        .resize(Explorer.ControlSize, Explorer.ControlSize)
        .updateFlags(add: .IconOnly | .Toggle)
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
