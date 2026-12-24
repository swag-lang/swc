#global internal

using Core, Gui

// What the bar of a pane says of its link, and the glyph on the edge two panes share that cuts
// or restores it.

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

    // Cuts the link of the pane, or offers the panes it can follow.
    mtd togglePaneLink(anchor: *Wnd)
    {
        if not .paneSourceName().isEmpty()
        {
            .sendCommand!{PaneFollowOptions}(PaneCommands.Follow, {source: 0})
        }
        else
        {
            .showFollowMenu(anchor)
        }
    }
}

// The two panes an edge parts, and which of them the glyph on it acts on.
struct PaneEdge
{
    first:  u64     // View on the left of the edge, or above it.
    second: u64
}

impl ViewerWorkspace
{
    const LinkGlyphSize = 24.0

    // Puts a glyph in the middle of every edge two linkable panes share.
    mtd placeLinkGlyphs()
    {
        .linkEdges.clear()
        let scene = .scene()
        if scene and
           .isTiled() and
           not scene.compared and
           not scene.maximized and
           not .primary.fullScreen and
           not .vacancy
        {
            for _, first in scene.views
            {
                for _, second in scene.views where first != second
                {
                    let at = .sharedEdge(scene, first, second)
                    if at.x < 0 or not (scene.views[first].isBrowsing() or scene.views[second].isBrowsing())
                    {
                        continue
                    }

                    .showLinkGlyph({first, second}, at)
                }
            }
        }

        for index in .linkEdges.count until .linkGlyphs.count
        {
            .linkGlyphs[index].hide()
        }
    }

    // The middle of the edge where `second` begins and `first` ends, or a point left of the window.
    private mtd sharedEdge(scene: *const ViewerScene, first, second: u64)->Math.Point
    {
        let a = .cellRect(scene, first)
        let b = .cellRect(scene, second)
        if a.isEmpty() or b.isEmpty()
        {
            return {-1, -1}
        }

        let reach = 2 * .themeMetrics().splitView_HotRule + 8
        let top   = Math.max(a.y, b.y)
        let low   = Math.min(a.bottom(), b.bottom())
        if Math.abs(a.right() - b.x) <= reach and low - top > 2 * ViewerWorkspace.LinkGlyphSize
        {
            return {(a.right() + b.x) * 0.5, (top + low) * 0.5}
        }

        let left  = Math.max(a.x, b.x)
        let right = Math.min(a.right(), b.right())
        if Math.abs(a.bottom() - b.y) <= reach and right - left > 2 * ViewerWorkspace.LinkGlyphSize
        {
            return {(left + right) * 0.5, (a.bottom() + b.y) * 0.5}
        }

        return {-1, -1}
    }

    // Tells which of the two panes follows the other, as `first` or `second`, or nothing.
    private mtd const edgeFollower(scene: *const ViewerScene, edge: PaneEdge)->u64
    {
        if not scene.linked or not scene.links.explorer
        {
            return Swag.U64.Max
        }

        if scene.sourceOf(edge.second) == edge.first
        {
            return edge.second
        }

        return scene.sourceOf(edge.first) == edge.second ? edge.first : Swag.U64.Max
    }

    private mtd showLinkGlyph(edge: PaneEdge, at: Math.Point)
    {
        let number = .linkEdges.count
        .linkEdges.add(edge)
        if number == .linkGlyphs.count
        {
            let result  = me
            let created = IconButton.create(me, Icon{}, id: "scope.pane.edgeLink")
            .linkGlyphs.add(created)
            with created
            {
                .setForm(.RoundedRectangle)
                .focusPolicy = .None
                .updateFlags(add: .IconOnly)
                .wndFlags.add(.TopMost)
                .sigPressed += func|workspace = result, number|(_) { discard workspace.toggleEdgeLink(number) }
            }
        }

        let scene    = unwrap .scene()
        let follower = .edgeFollower(scene, edge)
        let button   = .linkGlyphs[number]
        let size     = ViewerWorkspace.LinkGlyphSize
        button.setIcon(.theme().icon(.Link, themeRowIconSize(.themeMetrics()) * 0.75))
        button.setIconColor(follower == Swag.U64.Max ? .themeColors().faintText : .themeColors().signature)
        button.toolTip = follower == Swag.U64.Max ? String.from(appStrings().scene_PaneLink) : String.from(appStrings().scene_PaneUnlink)
        button.setPosition({Math.round(at.x - size * 0.5), Math.round(at.y - size * 0.5), size, size})
        button.show()
        button.bringToFront()
    }

    // Cuts the link across an edge, or links the two panes: the browsing one drives, and a tree
    // drives what is beside it.
    mtd toggleEdgeLink(number: u64)->bool
    {
        let scene = .scene()
        if not scene or number >= .linkEdges.count
        {
            return false
        }

        let edge = .linkEdges[number]
        if edge.first >= scene.views.count or edge.second >= scene.views.count
        {
            return false
        }

        let linked   = .edgeFollower(scene, edge)
        var follower = linked
        var source: u64
        if linked == Swag.U64.Max
        {
            var lead = edge.first
            follower = edge.second
            let second     = scene.views[edge.second].document
            let first      = scene.views[edge.first].document
            let secondTree = second != null and second.paneForm() == .Tree
            let firstTree  = first != null and first.paneForm() == .Tree
            if not scene.views[edge.first].isBrowsing() or secondTree and not firstTree
            {
                lead     = edge.second
                follower = edge.first
            }

            source = scene.cellOf(lead) + 1
        }

        let document = unwrap scene.views[follower].document
        document.sendCommand!{PaneFollowOptions}(PaneCommands.Follow, {source: source})
        return true
    }
}
