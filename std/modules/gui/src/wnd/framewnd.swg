#global public

using Core, Pixel

// Selects the background and border geometry of a frame window.
enum FrameWndForm
{
    Transparent     // Draws no frame background or border.
    Square          // Uses square corners and square-frame theme metrics.
    Round           // Uses rounded corners and rounded-frame theme metrics.
}

// Configures optional frame decoration.
#[Swag.EnumFlags]
enum FrameWndFlags
{
    None = 0        // Draws no optional decoration.
    Borders         // Draws the themed outer border.
    FocusBorder     // Uses the focused border while a descendant shows keyboard focus.
    SmallShadow     // Draws the compact themed shadow outside the frame.
}

// Selects the edge from which a popup callout anchor protrudes.
enum FrameWndAnchor
{
    None       // Draws no callout anchor.
    Left       // Draws an anchor on the left edge.
    Top        // Draws an anchor on the top edge.
    Right      // Draws an anchor on the right edge.
    Bottom     // Draws an anchor on the bottom edge.
}

// Hosts one view inside an optional themed frame, border, shadow, and callout anchor.
struct FrameWnd
{
    public
    {
        using wnd: Wnd     // Embedded wnd state.

        #[Swag.View]
        late view:      *Wnd                      // Hosted content view.
        frameForm  = FrameWndForm.Transparent     // Background and border geometry.
        frameFlags = FrameWndFlags.Borders        // Active optional decoration.
        anchor     = FrameWndAnchor.None          // Edge carrying the callout anchor.
        anchorPosition: f32                       // Anchor center along the selected edge.
    }

    usedBackgroundColor: Color     // Background color selected during the latest paint.
}

impl IWnd for FrameWnd
{
    mtd impl onBeforePaint(evt: *PaintEvent)
    {
        if .frameFlags.has(.SmallShadow)
        {
            let bc      = evt.paintContext
            let painter = bc.painter
            let theme   = .theme()
            let colors  = .themeColors()
            let metrics = .themeMetrics()

            var clientRect = .clientRect()
            clientRect.applyPadding(-metrics.frameWnd_SmallShadowSize)
            let subRect = ref theme.rects.frameWnd_SmallShadow
            theme.drawSubRect(painter, clientRect, subRect, colors.frameWnd_SmallShadow)
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        if .frameForm == .Transparent
        {
            return
        }

        let colors = .themeColors()
        let rects  = .themeRects()
        let ground = .frameForm == .Round ? ref rects.frameWnd_RoundBk : ref rects.frameWnd_SquareBk
        switch
        {
        case evt.paintContext.isDisabled: .usedBackgroundColor = colors.frameWnd_DisabledBk
        case .showsFocusBorder():         .usedBackgroundColor = colors.frameWnd_FocusBk
        default: .usedBackgroundColor = colors.frameWnd_Bk
        }

        .theme().drawSubRect(evt.paintContext.painter, .clientRect(), ground, .usedBackgroundColor)
    }

    mtd impl onAfterPaint(evt: *PaintEvent)
    {
        if .frameForm == .Transparent or not .frameFlags.has(.Borders)
        {
            return
        }

        let colors  = .themeColors()
        let rects   = .themeRects()
        let painter = evt.paintContext.painter
        let border  = .frameForm == .Round ? ref rects.frameWnd_RoundBorder : ref rects.frameWnd_SquareBorder
        var color: Color
        switch
        {
        case evt.paintContext.isDisabled: color = colors.frameWnd_DisabledBorder
        case .showsFocusBorder():         color = colors.frameWnd_FocusBorder
        default: color = colors.frameWnd_Border
        }

        .theme().drawSubRect(painter, .clientRect(), border, color, false)
        .paintAnchor(painter, color)
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .view == null
        {
            return
        }

        var rect = .paddedClientRect()
        rect.applyPadding(.view.margin)
        .view.setPosition(rect)
    }
}

impl FrameWnd
{
    // Creates and attaches a typed child as this frame's view.
    #[Swag.Discardable]
    mtd createView!{T}(hook: maybe HookEvent = null)->*T
        where result keeps hook
        where result keeps me
        where ends .children
        where ends me
    {
        // The view is born at its final laid-out rectangle — the frame minus its
        // caption and border paddings — because a hook may lay out its content from
        // the client rectangle it sees in the create event.
        let view = Wnd.create!{T}(me, "", .paddedClientRect(), hook: hook)
        .view = view
        .view.backgroundStyle = .Transparent
        .sendResizeEvent()
        return view
    }

    // Replaces and destroys the current view, then attaches `what` to this frame.
    mtd setView(what: *Wnd)
        where .children keeps what
        where .view keeps what
        where what.parent keeps me
        where ends .children
    {
        if .view != null and .view == what
        {
            return
        }

        if .view != null
        {
            .view.destroy()
        }

        what.setParent(me)
        .view = what
        .sendResizeEvent()
    }

    // Adds and removes frame decoration flags.
    mtd setFrameFlags(add = FrameWndFlags.None, remove = FrameWndFlags.None)
    {
        .frameFlags.add(add)
        .frameFlags.remove(remove)

        if .frameFlags.has(.SmallShadow)
        {
            .wndFlags.add(.BeforeChildrenPaint)
        }
        else
        {
            .wndFlags.remove(.BeforeChildrenPaint)
        }

        if .frameFlags.has(.SmallShadow)
        {
            .invalidatePadding = -.themeMetrics().frameWnd_SmallShadowSize
        }
        else
        {
            .invalidatePadding.setZero()
        }

        .invalidate()
    }

    // Changes the frame geometry and updates content padding.
    mtd setFrameForm(form: FrameWndForm)
    {
        if .frameForm == form
        {
            return
        }

        .frameForm = form

        switch #complete .frameForm
        {
        case .Square:
            .wndFlags.add(.AfterChildrenPaint)
            .setAllPaddings(.themeMetrics().frameWnd_SquarePadding)

        case .Round:
            .wndFlags.add(.AfterChildrenPaint)
            .setAllPaddings(.themeMetrics().frameWnd_RoundPadding)

        case .Transparent:
            .wndFlags.remove(.AfterChildrenPaint)
            .setAllPaddings(0)
        }

        .sendResizeEvent()
    }

    // Draws the callout anchor over the border it leaves.
    private mtd paintAnchor(painter: *Painter, border: Color)
    {
        let rects = .themeRects()
        var ground, outline: *const ThemeImageRect
        switch #complete .anchor
        {
        case .None:
            return

        case .Top:
            ground  = ref rects.frameWnd_AnchorTopBk
            outline = ref rects.frameWnd_AnchorTop

        case .Bottom:
            ground  = ref rects.frameWnd_AnchorBottomBk
            outline = ref rects.frameWnd_AnchorBottom

        case .Left:
            ground  = ref rects.frameWnd_AnchorLeftBk
            outline = ref rects.frameWnd_AnchorLeft

        case .Right:
            ground  = ref rects.frameWnd_AnchorRightBk
            outline = ref rects.frameWnd_AnchorRight
        }

        let theme = .theme()
        let rect  = .anchorRect()
        theme.drawSubRect(painter, rect, ground, .usedBackgroundColor)
        theme.drawSubRect(painter, rect, outline, border, false)
    }

    // Returns the box of the callout anchor, centered on [[Gui.FrameWnd.anchorPosition]] along its edge
    // and kept clear of the corners.
    private mtd anchorRect()->Math.Rectangle
    {
        let metrics    = .themeMetrics()
        let clientRect = .clientRect()
        let extent     = metrics.frameWnd_AnchorWidth
        let overlap    = metrics.frameWnd_AnchorOverlap
        let depth      = metrics.frameWnd_AnchorHeight + overlap
        let margin     = .frameForm == .Round ? metrics.frameWnd_AnchorRoundBorderMargin : metrics.frameWnd_AnchorSquareBorderMargin
        if .anchor == .Top or .anchor == .Bottom
        {
            let center = clientRect.x + Math.clamp(.anchorPosition, margin, clientRect.width - margin)
            let y      = .anchor == .Top ? clientRect.y + overlap - depth : clientRect.bottom() - overlap
            return {center - extent * 0.5, y, extent, depth}
        }

        let center = clientRect.y + Math.clamp(.anchorPosition, margin, clientRect.height - margin)
        let x      = .anchor == .Left ? clientRect.x + overlap - depth : clientRect.right() - overlap
        return {x, center - extent * 0.5, depth, extent}
    }

    // The frame shows the keyboard indicator of the descendant that receives keys.
    private mtd showsFocusBorder()->bool
    {
        let focus = .focusedWindow()
        return .frameFlags.has(.FocusBorder) and focus and focus.hasVisibleFocus() and .isAncestorOf(focus)
    }
}
