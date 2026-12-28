#global public
#global namespace Viewer

using Core, Gui, Pixel

// Turns a paged document from the sides of its stage.
//
// A click in the margin beside the page goes back on the left and on at the right, as the arrows
// of [[Viewer.PageSteps]] do, and a faint chevron shows the way while the pointer rests there. A
// zone takes the margin beside the page up to `pageEdge_Width`; when the page fills the stage it
// keeps only `pageEdge_MinWidth` at the very edge, so text selection, links and the page's own
// gestures keep the rest. The zones answer a free pointer only: a drag that started on the page
// keeps its pointer, and the keys still turn the page as before.
struct PageEdges
{
    late
    {
        stage: *Wnd
        steps: *PageSteps
        cue:   *PageEdgeCue
        page:  func||()->Math.Rectangle     // The page as shown, in surface coordinates.
    }

    mirrored: bool     // Whether the left side turns on, as a book read from right to left does.
    hovered:  s32      // Side under the pointer whose way is open: -1 left, 1 right, 0 none.
    pressed:  s32      // Side a press turned from, whose release the zones take as well.
}

// The faint chevron of the side the pointer rests in. It is never hit: the stage answers for it.
struct PageEdgeCue
{
    using wnd: Wnd
    side:      s32
}

impl IWnd for PageEdgeCue
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let size   = themeActionIconSize(.themeMetrics())
        let icon   = .theme().icon(.side < 0 ? .ChevronLeft : .ChevronRight, size)
        let client = .clientRect()
        icon.paint(evt.paintContext.painter,
                   Math.round(client.horzCenter() - size * 0.5),
                   Math.round(client.vertCenter() - size * 0.5),
                   .themeColors().faintText)
    }
}

impl PageEdges
{
    // Lets `stage` turn the pages `steps` navigates; `page` reports the page as shown, in surface
    // coordinates, or an empty rectangle when the page fills the stage.
    //
    // The stage's own events reach the zones through its event hook. A stage whose page view is a
    // child also calls [[Viewer.PageEdges.claim]] first from its child hook.
    mtd attach(stage: *Wnd, steps: *PageSteps, page: func||()->Math.Rectangle)
        where .page keeps page
        where .stage keeps stage
        where .steps keeps steps
        where stage.hookOnEvent keeps me
        where ends stage.children
    {
        Swag.assert(stage.hookOnEvent == null)
        .stage = stage
        .steps = steps
        .page  = page
        with .cue = Wnd.create!{PageEdgeCue}(stage, "scope.page.edge")
        {
            .wndFlags        |= WndFlags.TopMost | WndFlags.Disabled
            .backgroundStyle = .Transparent
            .hide()
        }

        stage.hookOnEvent = func|edges = me|(_, evt) => edges.claim(evt)
    }

    // Returns the reach of the left and right zones.
    mtd reach()->struct {left: f32, right: f32}
    {
        let lane    = .stage.surfaceRect()
        let metrics = .stage.themeMetrics()
        let widest  = Math.min(metrics.pageEdge_Width, lane.width * 0.25)
        let least   = Math.min(metrics.pageEdge_MinWidth, widest)
        var page    = .page()
        if page.width <= 0
        {
            page = lane
        }

        return {Math.clamp(page.x - lane.x, least, widest), Math.clamp(lane.right() - page.right(), least, widest)}
    }

    // Returns the side of the stage under `surfacePos`: -1 left, 1 right, 0 for the page between.
    mtd sideAt(surfacePos: Math.Point)->s32
    {
        let lane = .stage.surfaceRect()
        if not lane.contains(surfacePos)
        {
            return 0
        }

        let reach = .reach()
        if surfacePos.x < lane.x + reach.left
        {
            return -1
        }

        if surfacePos.x >= lane.right() - reach.right
        {
            return 1
        }

        return 0
    }

    // Returns the way the page turns from `side`.
    mtd direction(side: s32)->s32 => .mirrored ? -side : side

    // Shows the chevron of `side`, or none for zero.
    mtd hover(side: s32)
    {
        if .hovered == side
        {
            return
        }

        .hovered = side
        if not side
        {
            .cue.hide()
            return
        }

        let reach = .reach()
        let local = .stage.clientRect()
        let width = side < 0 ? reach.left : reach.right
        .cue.side = side
        .cue.setPosition({side < 0 ? local.x : local.right() - width, local.y, width, local.height}, computeLayout: false)
        .cue.show()
        .cue.bringToFront()
        .cue.invalidate()
    }

    // Takes a pointer event in a zone and leaves every other event to the stage. Returns whether
    // the event was taken.
    mtd claim(evt: IEvent)->bool
    {
        if evt is MouseEvent as mouse
        {
            return .claimMouse(mouse)
        }

        return false
    }

    private mtd claimMouse(mouse: *MouseEvent)->bool
    {
        // A pointer a drag on the page holds belongs to that drag.
        if .pressed == 0 and .stage.surface and .stage.mouseCapture()
        {
            .hover(0)
            return false
        }

        let side = .sideAt(mouse.surfacePos)
        let open = side != 0 and .steps.canTurn(.direction(side))
        switch mouse.kind
        {
        case .Move, .Enter:
            .hover(open ? side : 0)
            return false

        case .Leave:
            .hover(0)
            return false

        case .Pressed, .DoubleClick where mouse.button == .Left and mouse.modifiers == .None and open:
            .pressed = side
            .steps.turn(.direction(side))
            .hover(.steps.canTurn(.direction(side)) ? side : 0)
            return true

        case .Released where .pressed != 0:
            .pressed = 0
            return true

        default:
            return false
        }
    }
}
