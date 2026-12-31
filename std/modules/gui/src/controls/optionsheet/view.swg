#global public
#global namespace OptionSheet

using Core, Pixel

// Selects where an option sheet is presented.
enum Placement
{
    Anchored        // Joined to the button that opened it, like the menu of that button.
    BottomSheet     // Rises from the bottom edge of the window over a veil, for a touch screen.
    SidePanel       // Covers the trailing edge at full height over a veil, for a screen read from afar.
}

// Selects what choosing a value does on a page that holds nothing but choices.
//
// The default is [[Gui.OptionSheet.AfterChoice.Stay]]. A page that mixes choices with other rows
// always stays open, so several settings of one group can be adjusted in turn.
enum AfterChoice
{
    Back      // Returns to the previous page, which shows the new value.
    Stay      // Keeps the page open, for trying values in turn.
    Close     // Closes the sheet.
}

// Lists settings with their current values, and slides to the choices of the one the reader picks.
//
// A sheet replaces a row of drop-down buttons with one entry point. Its first page names each
// setting with the value in force; activating a row slides the page of its choices in from the
// trailing side, and the header of that page, Left, Backspace or Escape slide back to where the
// reader came from. The height of the sheet follows the page it shows.
//
// Pages are described by [[Gui.OptionSheet.Builder]] callbacks rather than stored: the sheet asks
// for a page each time it shows it, so a value changed by one row is already right on the page
// the reader returns to. A setting applies at once and keeps its page open by default. The
// application keeps painting behind the sheet, so the reader can try several values before
// leaving the page or pressing outside the sheet to dismiss it.
//
// ```swag
// let sheet = OptionSheet.View.create(button, func|player|(page)
// {
//     page.addLink("Speed", player.speedText(), func|player|(speeds)
//     {
//         for rate in Rates
//         {
//             speeds.addChoice(rateText(rate), rate == player.rate, func|player, rate|() { player.setRate(rate) })
//         }
//     })
// })
//
// sheet.doModal(button, autoDestroy: true)
// ```
struct View
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        placement:   Placement   = .Anchored     // Where the sheet is presented; read when it opens.
        afterChoice: AfterChoice = .Stay         // What choosing a value does on a page of choices.
        preferredWidth: f32                      // Anchored body width in logical pixels. Zero uses the theme width.

        readonly
        {
            page: Page     // Page on screen, as its builder last described it.
        }
    }

    levels:   Array!{Level}     // Pages from the first one to the one on screen.
    leaving:  Page              // Page sliding out while another one slides in.
    focusRow: s32               // Focused row of the page on screen, or `HeaderFocus` for its header.
    pressed:  HitPart           // Part under the pointer when its button went down.

    // Whether the pointer rests on the focused row. Like a menu, the sheet grounds a row under the
    // pointer or under the keyboard, and leaves the focused row bare otherwise.
    pointerOnRow: bool
    hotStep:      s32     // Part of that row under the pointer, as in `HitPart.step`.

    // Geometry, in the local coordinates of the sheet.
    body:              Math.Rectangle        // Visible part of the ground, which holds the pages.
    ground:            Math.Rectangle        // Ground of the sheet, which runs past the window edges it covers.
    #[Swag.View]
    tab:               Math.Rectangle        // Opening button identified beside the body.
    #[Swag.View]
    anchorButton:      maybe *IconButton     // Button the sheet is anchored to.
    anchorSurfaceRect: Math.Rectangle        // Bounds of that button, or the opening point, in surface coordinates.
    opensUp:           bool                  // Whether an anchored body stands above its button.
    bodyWidth:         f32                   // Width of the body.
    bodyHeight:        f32                   // Height of the body as currently drawn.
    maxBodyHeight:     f32                   // Tallest the body may grow on its side of the button.

    // Motion.
    slideProgress:  f32 = 1     // Progress of the page change, from zero to one.
    slideDirection: f32 = 1     // One when going deeper, minus one when coming back.
    openProgress:   f32 = 1     // Progress of the arrival of a sheet presented over a veil.
    glide:          RowGlide
    slideHandle:    AnimationHandle
    #[Swag.View]
    heightHandle:   AnimationHandle
    #[Swag.View]
    pendingTimer:   maybe *Timer       // Delay that lets a choice show its check before the sheet moves on.
    pendingClose:   bool               // Whether the pending delay closes the sheet rather than going back.
    deferredRun:    maybe func||()     // Action that closed the sheet, to run once it has left the screen.

    ended: bool     // Whether the modal loop must stop.
}

private struct Level
{
    build:  maybe Builder
    title:  String
    focus:  s32     // Row to focus again when the reader comes back to this page.
    scroll: f32     // Vertical scroll of the rows of this page.
}

// Part of a sheet under a point.
private struct HitPart
{
    row:  s32 = NoRow     // Row index, `HeaderFocus` for the header, or `NoRow`.
    step: s32             // Stepper direction or one-based segment under the point, or zero.
}

private const HeaderFocus = -1_s32
private const NoRow       = -2_s32

private const SlideChannel  = "Gui.OptionSheet.Slide"
private const HeightChannel = "Gui.OptionSheet.Height"
private const OpenChannel   = "Gui.OptionSheet.Open"

// How far the page leaving the sheet travels, as a fraction of the width the arriving page crosses.
private const LeavingTravel = 0.3_f32

// Opacity the arriving page starts from, so it is already legible while it slides.
private const ArrivingOpacity = 0.4_f32

// How long a chosen value stays on screen, checked, before the sheet moves on.
private const ChoiceHold: Time.Duration = 170_ms

impl IWnd for View
{
    // An anchored sheet stays with its button. A choice may reword it or move it, and the
    // opener is painted over the button: left where it was, it would be drawn twice.
    mtd impl onBeforePaint(_: *PaintEvent)
    {
        if .placement != .Anchored or .anchorButton == null or not .anchorButton.isLocallyVisible()
        {
            return
        }

        let rect = .anchorButton.surfaceRect()
        if rect == .anchorSurfaceRect
        {
            return
        }

        .anchorSurfaceRect = rect
        .decidePlacement()
        .place()
        .parent?.invalidate()
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let theme   = .theme()
        let colors  = .themeColors()
        let rects   = .themeRects()
        let metrics = .themeMetrics()

        // A sheet presented over the window dims what it covers, and arrives with its veil.
        if .placement != .Anchored
        {
            painter.fillRect(.clientRect(), fadeColor(colors.veilStrong, .openProgress))
            painter.pushTransform()
            painter.translateTransform(.arrivalOffset().x, .arrivalOffset().y)
        }

        let body       = .body
        let shadowRect = .placement == .Anchored ? .anchoredShadowRect() : .ground
        theme.drawSubRect(painter, shadowRect, ref rects.menuPopup_Shadow, colors.menuPopup_Shadow)
        theme.drawSubRect(painter, .ground, ref rects.menuPopup_Bk, .placement == .Anchored ? colors.menuPopup_Bk : colors.dlg_Bk)

        // Both pages are drawn inside the ground, so a page sliding out of it disappears under
        // its edge instead of crossing the outline.
        var clip = body
        clip.inflate(-metrics.wnd_BorderSize)
        painter.pushClippingRect(clip)
        let width = .bodyWidth
        if .slideProgress < 1
        {
            let leavingX      = -.slideProgress * LeavingTravel * width * .slideDirection
            let arrivingX     = (1 - .slideProgress) * width * .slideDirection
            let leavingLevels = .slideDirection > 0 ? .levels.count - 1 : .levels.count + 1

            // The leaving page fades faster than the arriving one gains, so the two never read as one.
            let leavingOpacity = (1 - .slideProgress) * (1 - .slideProgress)
            .paintPage(painter, ref .leaving, leavingLevels, leavingX, leavingOpacity, NoRow, .leavingScroll())
            .paintPage(painter, ref .page, .levels.count, arrivingX, Math.lerp(ArrivingOpacity, 1, .slideProgress), .focusRow, .levels.back().scroll)
        }
        else
        {
            .paintPage(painter, ref .page, .levels.count, 0, 1, .focusRow, .levels.back().scroll)
        }

        painter.popClippingRect()
        theme.drawSubRect(painter, .ground, ref rects.menuPopup_Border, colors.menuPopup_Border, interpol: .Pixel)

        if .placement == .Anchored
        {
            if not .tab.isEmpty()
            {
                paintPopupOpener(me, painter, .tab, .anchorButton)
                .anchorButton?.paintMenuAnchorContent(painter, .tab, colors.menuBar_SelectedText)
            }
        }
        else
        {
            painter.popTransform()
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind != .Pressed
        {
            return
        }

        let shift = evt.modifiers == .Shift
        if evt.modifiers != .None and not shift
        {
            return
        }

        let row = .focusedRow()
        switch evt.key
        {
        case .Down:                                      .moveFocus(1)
        case .Up:                                        .moveFocus(-1)
        case .Tab:                                       .moveFocus(shift ? -1 : 1)
        case .Home:                                      .focusEdge(first: true)
        case .End:                                       .focusEdge(first: false)
        case .Return, .Space:                            .activate(.focusRow, 0)
        case .Back, .BrowserBack:                        .back()
        case .Escape:                                    .back()
        case .Right where row and row.kind == .Segments: .moveSegment(unwrap row, 1)
        case .Left where row and row.kind == .Segments:  .moveSegment(unwrap row, -1)
        case .Right where row and row.kind == .Stepper:  .activate(.focusRow, shift ? 10 : 1)
        case .Right where row and row.kind == .Link:     .activate(.focusRow, 0)
        case .Left where row and row.kind == .Stepper:   .activate(.focusRow, shift ? -10 : -1)
        case .Left where .levels.count > 1:              .back()
        case .Right, .Left:                              break
        default:                                         return
        }

        evt.accepted  = true
        .pointerOnRow = false
        if .hasFocus() and (evt.key == .Tab or evt.key == .Up or evt.key == .Down or evt.key == .Home or evt.key == .End)
        {
            .app().setFocusVisible(true)
        }

        .invalidate()
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        evt.accepted = true
        let pos = .surfaceToLocal(evt.surfacePos) - .arrivalOffset()
        let hit = .hitTest(pos)

        switch evt.kind
        {
        case .Move:
            let moved = evt.delta.x != 0 or evt.delta.y != 0
            if not moved or .slideProgress < 1
            {
                break
            }

            let onRow = hit.row != NoRow
            if onRow == .pointerOnRow and hit.step == .hotStep and (not onRow or hit.row == .focusRow)
            {
                break
            }

            .pointerOnRow = onRow
            .hotStep      = hit.step
            if onRow
            {
                .focusRow = hit.row
            }

            .invalidate()

        case .Pressed, .DoubleClick:
            if not .body.contains(pos)
            {
                .close()
                break
            }

            if evt.kind == .Pressed and evt.button == .Left
            {
                .pressed = hit
            }

        case .Released:
            if evt.button != .Left
            {
                break
            }

            let pressed = .pressed
            .pressed = {}
            if pressed.row != NoRow and pressed.row == hit.row and pressed.step == hit.step
            {
                .focusRow = hit.row
                .activate(hit.row, hit.step)
            }

        case .Wheel:
            .scrollBy(-evt.delta.y * .themeMetrics().optionSheet_RowHeight, Math.trunc(evt.delta.y) == evt.delta.y)

        default:
            break
        }
    }

    mtd impl onHookEvent(evt: IEvent)
    {
        if evt is NotifyEvent as notice where notice.kind == .PressedElsewhere
        {
            .close()
        }
    }

    mtd impl onTimerEvent(_: *TimerEvent)
    {
        .removePendingTimer()
        if .pendingClose
        {
            .close()
        }
        else
        {
            .back()
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        // A sheet that changes the theme or the language describes itself again in the new one.
        if evt.kind == .ThemeChanged or evt.kind == .LanguageChanged
        {
            .refresh()
            .place()
        }

        evt.accepted = false
    }
}

impl View
{
    // Creates a hidden sheet whose first page `build` fills.
    //
    // The sheet joins the presentation layer of `parent`, above any chrome drawn over the
    // content. `owner`, or `parent` when omitted, routes its commands.
    #[Swag.Discardable]
    func create(parent: *Wnd, build: Builder, owner: maybe *Wnd = null)->*View
        where result keeps owner
        where result keeps parent
        where ends any SurfaceWnd.children
        where ends any Wnd.children
        where ends owner
        where ends parent
    {
        Swag.assert(parent != null)
        with let result = Wnd.create!{View}(parent.popupParent(), null, {})
        {
            .focusPolicy = .Click
            .owner       = owner orelse parent
            .wndFlags    |= .Hidden | .BeforeChildrenPaint
            .levels.add(Level{build: build})
        }

        return result
    }

    // Runs the sheet anchored to `button` until the reader closes it.
    //
    // With [[Gui.OptionSheet.Placement.Anchored]], the sheet is centred on its button with a
    // clear gap and window clearance, as for [[Gui.MenuCtrl.doModal]]. It opens above the button
    // when its marker is [[Gui.IconButtonArrowPosition.RightUpward]] or when it sits in the lower
    // half of the window, and below it otherwise. When `autoDestroy` is true, the sheet destroys
    // itself once closed.
    mtd doModal(button: *IconButton, autoDestroy = false)
        where .anchorButton keeps button
    {
        let returnFocus = button.hasFocus()
        let focused     = .focusedWindow()
        let hadFocus    = focused and focused.surface == .surface
        .anchorButton      = button
        .anchorSurfaceRect = button.surfaceRect()
        .runModal(autoDestroy, clearAfter: not hadFocus)

        // Return to the opener only when the keyboard opened the sheet. A pointer-opened sheet
        // must not leave its opener selected after it closes.
        if returnFocus and button.focusPolicy != .None and not button.isPendingDestroy
        {
            button.setFocus()
        }
    }

    // Runs the sheet from the surface position `surfacePos` until the reader closes it.
    //
    // An anchored sheet opens centred on that point. When `autoDestroy` is true, the sheet
    // destroys itself once closed.
    mtd doModal(surfacePos: Math.Point, autoDestroy = false)
    {
        let focused  = .focusedWindow()
        let hadFocus = focused and focused.surface == .surface
        .anchorButton      = null
        .anchorSurfaceRect = {surfacePos.x, surfacePos.y, 0, 0}
        .runModal(autoDestroy, clearAfter: not hadFocus)
    }

    // Closes the sheet and ends its modal loop.
    mtd close()
    {
        .removePendingTimer()
        .ended = true
    }

    // Reports whether the modal loop of the sheet has ended.
    mtd const isClosed()->bool => .ended

    // Returns how many pages deep the sheet is; the first page is depth one.
    mtd const depth()->u64 => .levels.count

    // Asks the builder of the page on screen to describe it again.
    //
    // Call it when something other than the sheet changed what the page shows. The focus stays on
    // the same row when the page still has it.
    mtd refresh()
        where ends .page
    {
        .rebuild()
        .fitHeight(animate: .isVisible())
        .invalidate()
    }

    // Opens the page of the link at `row` on the page on screen, as if the reader activated it.
    mtd openLink(row: u32)
        where ends .page
    {
        Swag.assert(row < .page.rows.count and .page.rows[row].kind == .Link)
        .activate(cast(s32, row), 0)
    }

    // Returns to the previous page, or closes the sheet from its first page.
    mtd back()
        where ends .page
    {
        .finishMotion()

        // The return that waits for the check to be seen is the one asked for now
        if not .pendingClose
        {
            .removePendingTimer()
        }

        if .levels.count == 1
        {
            .close()
            return
        }

        discard .levels.popBack()
        .leaving = #move .page
        .rebuild()
        .focusRow = .levels.back().focus
        .clampFocus()
        .startSlide(-1)
    }

    // Returns the index of the row worded `label` on the page on screen, or `Swag.U32.Max`.
    mtd const findRow(label: string)->u32
    {
        for row, index in .page.rows where row.label.text == label
        {
            return cast(u32, index)
        }

        return Swag.U32.Max
    }

    // Activates the row worded `label` as a click would, and reports whether it was found.
    //
    // For a stepper, `step` gives the direction; it is ignored by the other rows.
    mtd activateRow(label: string, step: s32 = 0)->bool
        where ends .page
    {
        let index = .findRow(label)
        if index == Swag.U32.Max or not .page.rows[index].isActive()
        {
            return false
        }

        .focusRow = cast(s32, index)
        .activate(cast(s32, index), step)
        return true
    }
}

private impl View
{
    mtd runModal(autoDestroy: bool, clearAfter: bool)
    {
        let metrics = .themeMetrics()

        .ended         = false
        .slideProgress = 1
        .levels.resize(1)
        .rebuild()
        .focusRow = .initialFocus()

        .decidePlacement()
        if .placement != .SidePanel
        {
            .bodyHeight = Math.min(.contentHeight(ref .page, 1), .maxBodyHeight)
        }

        .place()

        .bringToFront()
        .show()
        .captureMouse()
        .setFocus()
        .app().registerHookEvents(me)
        .startArrival(metrics)

        .app().inModalLoop += 1
        let surface = unwrap .surface
        while not .ended
        {
            surface.app.runModalFrame()
        }

        .app().inModalLoop -= 1

        .finishMotion()
        .removePendingTimer()
        .releaseMouse()
        .hide()
        .resetPresentation()
        if clearAfter
        {
            surface.clearFocus()
        }

        // An action that opens something else does it once nothing of the sheet is left on screen.
        if .deferredRun
        {
            let run = .deferredRun
            .deferredRun = null
            run()
        }

        if autoDestroy
        {
            .destroy()
        }
    }

    // Settles the width, the side and the tallest height of the sheet before it is shown.
    mtd decidePlacement()
    {
        let metrics = .themeMetrics()
        let parent  = unwrap .parent
        let bounds  = parent.clientRect()
        let margin  = metrics.menuPopup_WindowMargin

        switch .placement
        {
        case .Anchored:
            let anchor = .anchorSurfaceRect
            let local  = parent.surfaceToLocal(Math.Point{anchor.x, anchor.y})
            let shadow = metrics.menuPopup_ShadowSize
            let tab    = .anchorButton ? anchor.height + .anchorButton.menuAnchorGap(false) : 0
            let width  = .preferredWidth > 0 ? .preferredWidth : metrics.optionSheet_Width
            .bodyWidth = Math.min(Math.max(width, anchor.width), bounds.width - 2 * margin)

            let roomAbove = local.y - bounds.y - margin - shadow - (.anchorButton ? .anchorButton.menuAnchorGap(true) : 0)
            let roomBelow = bounds.bottom() - local.y - tab - margin - shadow
            let wanted    = .contentHeight(ref .page, 1)
            if .anchorButton and .anchorButton.arrowPosition == .RightUpward
            {
                .opensUp = true
            }
            else if .anchorButton and .anchorButton.arrowPosition == .RightDownward
            {
                .opensUp = false
            }
            else
            {
                .opensUp = local.y + anchor.height * 0.5 > bounds.vertCenter()
            }

            if .opensUp and wanted > roomAbove and roomBelow > roomAbove
            {
                .opensUp = false
            }
            else if not .opensUp and wanted > roomBelow and roomAbove > roomBelow
            {
                .opensUp = true
            }

            .maxBodyHeight = Math.max(.opensUp ? roomAbove : roomBelow, metrics.optionSheet_RowHeight * 3)

        case .BottomSheet:
            .bodyWidth     = Math.min(bounds.width, metrics.optionSheet_Width * 2)
            .maxBodyHeight = bounds.height * 0.8

        case .SidePanel:
            .bodyWidth     = Math.min(bounds.width * 0.9, metrics.optionSheet_SidePanelWidth)
            .maxBodyHeight = bounds.height
            .bodyHeight    = bounds.height
        }
    }

    // Moves the window of the sheet around its body, for the height the body has now.
    mtd place()
    {
        let metrics = .themeMetrics()
        let parent  = unwrap .parent
        let bounds  = parent.clientRect()

        switch .placement
        {
        case .Anchored:
            let margin    = metrics.menuPopup_WindowMargin
            let shadow    = metrics.menuPopup_ShadowSize
            let corner    = parent.surfaceToLocal(Math.Point{.anchorSurfaceRect.x, .anchorSurfaceRect.y})
            let anchor    = Math.Rectangle{corner.x, corner.y, .anchorSurfaceRect.width, .anchorSurfaceRect.height}
            let tabHeight = .anchorButton ? anchor.height : 0

            // A panel has several independent columns: centre it on the opener instead of
            // suggesting a text alignment which disappears on the next page.
            let left    = Math.clamp(anchor.horzCenter() - .bodyWidth * 0.5, bounds.x + margin, Math.max(bounds.x + margin, bounds.right() - margin - .bodyWidth))
            let gap     = .anchorButton ? .anchorButton.menuAnchorGap(.opensUp) : 0
            let bodyTop = .opensUp ? anchor.y - .bodyHeight - gap : anchor.y + tabHeight + gap
            let top     = Math.min(bodyTop, anchor.y) - shadow
            let bottom  = Math.max(bodyTop + .bodyHeight, anchor.y + tabHeight) + shadow
            .setPosition(Math.Rectangle{left - shadow, top, .bodyWidth + 2 * shadow, bottom - top})

            .body   = {shadow, bodyTop - top, .bodyWidth, .bodyHeight}
            .ground = .body
            .tab    = .anchorButton ? Math.Rectangle{anchor.x - left + shadow, anchor.y - top, anchor.width, anchor.height} : {}

        case .BottomSheet:

            // The body runs past the bottom edge so its lower corners and outline stay out of sight.
            .setPosition(bounds)
            let radius = .themeRects().menuPopup_Bk.radius
            .body   = {(bounds.width - .bodyWidth) * 0.5, bounds.height - .bodyHeight, .bodyWidth, .bodyHeight}
            .ground = {.body.x, .body.y, .body.width, .body.height + radius}
            .tab    = {}

        case .SidePanel:

            // The body runs past the trailing and both horizontal edges for the same reason.
            .setPosition(bounds)
            let radius = .themeRects().menuPopup_Bk.radius
            .body   = {bounds.width - .bodyWidth, 0, .bodyWidth, bounds.height}
            .ground = {.body.x, -radius, .bodyWidth + radius, bounds.height + 2 * radius}
            .tab    = {}
        }

        .invalidate()
    }

    // Shadow of the body only; the opener stays on its original surface.
    mtd anchoredShadowRect()->Math.Rectangle
    {
        var result = .body
        result.inflate(.themeMetrics().menuPopup_ShadowSize)
        return result
    }

    // Displacement of a sheet presented over a veil while it arrives.
    mtd arrivalOffset()->Math.Point
    {
        let remaining = 1 - .openProgress

        // The window carries text and icons, so a fractional paint transform would soften them.
        switch .placement
        {
        case .BottomSheet: return {0, Math.round(remaining * .bodyHeight)}
        case .SidePanel:   return {Math.round(remaining * .bodyWidth), 0}
        default:           return {}
        }
    }

    // Starts the arrival of the sheet: a fade beside its button, a slide from the edge over a veil.
    mtd startArrival(metrics: *const ThemeMetrics)
    {
        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(metrics.motion_PanelSeconds)
        options.easing   = .EaseOut

        if .placement == .Anchored
        {
            .setPresentationOpacity(0)
            discard .app().animator.animateF32(me, AnimationChannel.from(OpenChannel), 0, 1, func(wnd, value) { wnd.setPresentationOpacity(value) }, options)
            return
        }

        .openProgress = 0
        discard .app().animator.animateF32(me, AnimationChannel.from(OpenChannel), 0, 1, func(sheet, value) { sheet.openProgress = value }, options)
    }

    // Describes the page on screen again through its builder.
    mtd rebuild()
    {
        .app().animator.cancel(.glide.motion)
        let level = .levels.backPtr()
        var page: Page
        page.title = level.title
        let build = unwrap level.build
        build(ref page)
        if page.title.isEmpty() and .levels.count == 1
        {
            page.title = strings().optionSheet_Title
        }

        .page = #move page
        .clampFocus()
        .clampScroll()
    }

    // Row the keyboard lands on when a page opens: the value in force, else the first row.
    mtd initialFocus()->s32
    {
        for row, index in .page.rows where row.kind == .Choice and row.checked
        {
            return cast(s32, index)
        }

        for row, index in .page.rows where row.isFocusable()
        {
            return cast(s32, index)
        }

        return .levels.count > 1 ? HeaderFocus : NoRow
    }

    mtd clampFocus()
    {
        if .focusRow == HeaderFocus and .levels.count > 1
        {
            return
        }

        if .focusRow >= 0 and
           cast(u64, .focusRow) < .page.rows.count and
           .page.rows[.focusRow].isFocusable()
        {
            return
        }

        // A row that disappeared hands the focus to the closest row above it.
        var index = Math.min(.focusRow, cast(s32, .page.rows.count) - 1)
        while index >= 0
        {
            if .page.rows[index].isFocusable()
            {
                .focusRow = index
                return
            }

            index -= 1
        }

        .focusRow = .initialFocus()
    }

    mtd focusedRow()->maybe *const Row
    {
        if .focusRow < 0 or cast(u64, .focusRow) >= .page.rows.count
        {
            return null
        }

        return ref .page.rows[.focusRow]
    }

    // Moves the focus by `delta` stops, around the page, the header being the stop above the first row.
    mtd moveFocus(delta: s32)
    {
        .finishMotion()
        var stops: Array!{s32}
        if .levels.count > 1
        {
            stops.add(HeaderFocus)
        }

        for row, index in .page.rows where row.isFocusable()
        {
            stops.add(cast(s32, index))
        }

        if stops.isEmpty()
        {
            return
        }

        var current = 0_s64
        for stop, index in stops where stop == .focusRow
        {
            current = cast(s64, index)
        }

        let count = cast(s64, stops.count)
        let next  = ((current + delta) % count + count) % count
        .focusRow = stops[cast(u64, next)]
        .revealFocus()
        .invalidate()
    }

    mtd focusEdge(first: bool)
    {
        .finishMotion()
        if first and .levels.count > 1
        {
            .focusRow = HeaderFocus
        }
        else
        {
            for row, index in .page.rows where row.isFocusable()
            {
                .focusRow = cast(s32, index)
                if first
                {
                    break
                }
            }
        }

        .revealFocus()
        .invalidate()
    }

    mtd moveSegment(row: *const Row, delta: s32)
    {
        let current = row.selected < row.segments.count ? cast(s32, row.selected) : -1
        let next    = Math.clamp(current + delta, 0, cast(s32, row.segments.count) - 1)
        .activate(.focusRow, next + 1)
    }

    // Carries out what the row at `index` does. `step` is a stepper direction or a one-based segment.
    mtd activate(index: s32, step: s32)
    {
        .finishMotion()
        if .pendingTimer
        {
            return
        }

        if index == HeaderFocus
        {
            .back()
            return
        }

        if index < 0 or cast(u64, index) >= .page.rows.count
        {
            return
        }

        let row = ref .page.rows[index]
        if not row.isActive()
        {
            return
        }

        switch row.kind
        {
        case .Link:
            .levels.backPtr().focus = index
            .levels.add(Level{build: unwrap row.open, title: row.label.text})
            .leaving = #move .page
            .rebuild()
            .focusRow = .initialFocus()
            .startSlide(1)

        case .Choice:
            let wasChoiceList = .page.isChoiceList()
            let choose        = unwrap row.choose
            choose()
            .refresh()
            if not wasChoiceList
            {
                break
            }

            switch .afterChoice
            {
            case .Back where .levels.count > 1: .holdThen(close: false)
            case .Close: .holdThen(close: true)
            default:     break
            }

        case .Toggle:
            let toggle = unwrap row.toggle
            toggle(not row.checked)
            .refresh()

        case .Segments:
            if step > 0 and cast(u64, step) <= row.segments.count and step - 1 != row.selected
            {
                let select = unwrap row.select
                select(cast(u32, step - 1))
                .refresh()
            }

        case .Stepper:
            if step == 0
            {
                break
            }

            if (step < 0 and not row.canDecrease) or (step > 0 and not row.canIncrease)
            {
                break
            }

            let stepper = unwrap row.step
            stepper(step)
            .refresh()

        case .Action where row.closesSheet:
            .deferredRun = row.run
            .close()

        case .Action:
            let run = unwrap row.run
            run()
            .refresh()

        case .Heading:
            break
        }
    }

    // Leaves the checked value on screen for a moment, then goes back or closes.
    mtd holdThen(close: bool)
    {
        .pendingClose = close
        .pendingTimer = .app().addTimer(ChoiceHold, me)
    }

    mtd removePendingTimer()
    {
        if not .pendingTimer
        {
            return
        }

        .app().removeTimer(.pendingTimer)
        .pendingTimer = null
    }

    // Slides the page on screen in over the page that just left; `direction` is one going deeper.
    mtd startSlide(direction: f32)
    {
        let metrics = .themeMetrics()
        .slideDirection = direction
        .slideProgress  = 0
        .pressed        = {}

        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(metrics.motion_PanelSeconds)
        options.easing   = .EaseOut

        let completeSlide = func|me|(_: AnimationResult) { me.slideProgress = 1 }
        .slideHandle = .app().animator.animateF32(me, AnimationChannel.from(SlideChannel), 0, 1, func(sheet, value) { sheet.slideProgress = value }, options, completeSlide)

        .fitHeight(animate: true)
        .revealFocus()
        .invalidate()
    }

    // Brings the height of the body to what the page on screen needs.
    mtd fitHeight(animate: bool)
    {
        if .placement == .SidePanel
        {
            return
        }

        let target = Math.min(.contentHeight(ref .page, .levels.count), .maxBodyHeight)
        .clampScroll(target)
        .revealFocus(target)
        .app().animator.cancel(.heightHandle)
        if not animate or target == .bodyHeight
        {
            .bodyHeight = target
            .place()
            .clampScroll()
            .revealFocus()
            return
        }

        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_PanelSeconds)
        options.easing   = .EaseInOut

        func updateHeight(sheet: *View, value: f32)
        {
            // The body edge and its text move together; keep both aligned to the pixel grid.
            sheet.bodyHeight = Math.round(value)
            sheet.place()
            sheet.clampScroll()
            sheet.revealFocus()
        }

        let completeHeight = func|me, target|(_: AnimationResult)
        {
            if me.isPendingDestroy
            {
                return
            }

            me.bodyHeight = target
            me.place()
            me.clampScroll()
            me.revealFocus()
        }

        .heightHandle = .app().animator.animateF32(me,
                                                   AnimationChannel.from(HeightChannel),
                                                   .bodyHeight,
                                                   target,
                                                   ref updateHeight,
                                                   options,
                                                   completeHeight)
    }

    // Brings every running motion to its end, so input acts on the page as it will settle.
    mtd finishMotion()
    {
        .app().animator.cancel(.glide.motion)
        .app().animator.cancel(.slideHandle)
        .app().animator.cancel(.heightHandle)
        .slideProgress = 1
    }

    // Height the body needs to show every row of `page`, `levels` pages deep.
    internal mtd contentHeight(page: *const Page, levels: u64)->f32
    {
        var height = .headerHeight(levels) + .rowTopInset() + .rowBottomInset()
        for row in page.rows
        {
            height += .rowHeight(row)
        }

        return height
    }

    // The body's inset is independent of the clear space outside it.
    mtd rowTopInset()->f32    => .themeMetrics().optionSheet_Inset
    mtd rowBottomInset()->f32 => .themeMetrics().optionSheet_Inset

    // Height of the band above the header: the grip a bottom sheet is pulled by.
    mtd gripHeight()->f32 => .placement == .BottomSheet ? .themeMetrics().optionSheet_Inset * 2 : 0

    mtd headerHeight(levels: u64)->f32
    {
        if levels == 1 and .placement == .Anchored
        {
            return 0
        }

        return .gripHeight() + Math.round(.themeMetrics().optionSheet_HeaderHeight * .rowScale())
    }

    // How much taller a row is than beside a button: a finger and a remote need larger targets
    // than a pointer, and a screen read from afar needs more air between lines.
    mtd rowScale()->f32
    {
        switch .placement
        {
        case .BottomSheet: return 1.4
        case .SidePanel:   return 1.25
        default:           return 1
        }
    }

    internal mtd rowHeight(row: *const Row)->f32
    {
        let metrics = .themeMetrics()
        switch row.kind
        {
        case .Heading: return metrics.optionSheet_HeadingHeight
        case .Choice, .Action where not row.detail.isEmpty(): return Math.round(metrics.optionSheet_DetailRowHeight * .rowScale())
        default:       return Math.round(metrics.optionSheet_RowHeight * .rowScale())
        }
    }

    // Top of the row at `index` relative to the top of the scrolled list.
    internal mtd rowTop(page: *const Page, index: s32)->f32
    {
        var top = .rowTopInset()
        for i in index
        {
            top += .rowHeight(ref page.rows[i])
        }

        return top
    }

    internal mtd listRect(levels: u64)->Math.Rectangle
    {
        var result: #returntype = .body
        let header = .headerHeight(levels)
        result.y      += header
        result.height = Math.max(.bodyHeight - header, 0)
        return result
    }

    mtd leavingScroll()->f32 => .slideDirection > 0 and .levels.count > 1 ? .levels[.levels.count - 2].scroll : 0

    mtd scrollBy(delta: f32, smooth = false)
    {
        let limit = Math.max(.contentHeight(ref .page, .levels.count) - .bodyHeight, 0)
        .glide.step(me, .levels.back().scroll, delta, limit, smooth, func(view, value)
        {
            view.levels.backPtr().scroll = value
            view.clampScroll()
        })
    }

    mtd clampScroll()
    {
        .clampScroll(.bodyHeight)
    }

    // Clamps against the body height that a page is moving toward, before that height is visible.
    mtd clampScroll(bodyHeight: f32)
    {
        let overflow = Math.max(.contentHeight(ref .page, .levels.count) - bodyHeight, 0)
        let level    = .levels.backPtr()
        level.scroll = Math.clamp(level.scroll, 0, overflow)
    }

    // Scrolls the list so the focused row is entirely visible.
    mtd revealFocus()
    {
        .revealFocus(.bodyHeight)
    }

    // Reveals the focused row in the viewport the page is moving toward, not only its old height.
    mtd revealFocus(bodyHeight: f32)
    {
        .app().animator.cancel(.glide.motion)
        if .focusRow < 0
        {
            .levels.backPtr().scroll = 0
            return
        }

        let header     = .headerHeight(.levels.count)
        let listHeight = Math.max(bodyHeight - header, 0)
        let level      = .levels.backPtr()
        let top        = .rowTop(ref .page, .focusRow)
        let bottom     = top + .rowHeight(ref .page.rows[.focusRow]) + .rowBottomInset()
        if top - .rowTopInset() < level.scroll
        {
            level.scroll = top - .rowTopInset()
        }
        else if bottom > level.scroll + listHeight
        {
            level.scroll = bottom - listHeight
        }

        .clampScroll(bodyHeight)
    }

    // Finds the part of the page on screen under the local point `pos`.
    mtd hitTest(pos: Math.Point)->HitPart
    {
        var result: #returntype
        if .slideProgress < 1 or not .body.contains(pos)
        {
            return result
        }

        let levels = .levels.count
        let header = .headerHeight(levels)
        if pos.y < .body.y + header
        {
            if levels > 1
            {
                result.row = HeaderFocus
            }

            return result
        }

        let list = .listRect(levels)
        var y    = list.y + .rowTopInset() - .levels.back().scroll
        for row, index in .page.rows
        {
            let height = .rowHeight(row)
            if pos.y >= y and pos.y < y + height
            {
                if row.isFocusable()
                {
                    result.row = cast(s32, index)
                }

                if row.kind == .Stepper
                {
                    result.step = .stepperHit(.rowRect(list, y, height), pos)
                }
                else if row.kind == .Segments
                {
                    let part = .choiceStrip(row, .rowRect(list, y, height)).partAt(pos)
                    if part != Swag.U32.Max
                    {
                        result.step = cast(s32, part + 1)
                    }
                }

                return result
            }

            y += height
        }

        return result
    }

    // Ground of a row whose top is `y`, inset from the edges of the body.
    internal mtd rowRect(list: Math.Rectangle, y, height: f32)->Math.Rectangle
    {
        let inset = .themeMetrics().optionSheet_Inset
        return {list.x + inset, y, list.width - 2 * inset, height}
    }

    // Reports which arrow of a stepper row `rect` lies under `pos`: `-1`, `1`, or zero for neither.
    mtd stepperHit(rect: Math.Rectangle, pos: Math.Point)->s32
    {
        let parts = .stepperParts(rect)
        if parts.decrease.contains(pos)
        {
            return -1
        }

        if parts.increase.contains(pos)
        {
            return 1
        }

        return 0
    }

    // Lays out the two step buttons and the value between them at the trailing end of a row.
    internal mtd stepperParts(rect: Math.Rectangle)->struct {decrease: Math.Rectangle, value: Math.Rectangle, increase: Math.Rectangle}
    {
        let metrics = .themeMetrics()
        let side    = Math.round(rect.height * 0.75)
        let top     = Math.round(rect.vertCenter() - side * 0.5)
        let value   = metrics.optionSheet_ValueMaxWidth * 0.45
        let right   = rect.right() - metrics.optionSheet_Inset
        let inc     = Math.Rectangle{right - side, top, side, side}
        let val     = Math.Rectangle{inc.x - value, rect.y, value, rect.height}
        let dec     = Math.Rectangle{val.x - side, top, side, side}
        return {dec, val, inc}
    }

    // Reports whether the pointer holds down the step button of direction `step` on the focused row.
    mtd pressedStep(step: s32)->bool => .pressed.row == .focusRow and .pressed.step == step

    // Paints one step button: a square outline holding a minus or, when `increase`, a plus.
    mtd paintStepButton(painter: *Painter, box: Math.Rectangle, increase, enabled, hot: bool, opacity: f32)
    {
        let theme  = .theme()
        let colors = .themeColors()
        let rects  = .themeRects()

        // The steps are the stepper's: two glyphs in the soft ink, with a ground only under the
        // pointer, so the value between them is what the row shows.
        if hot and enabled
        {
            theme.drawSubRect(painter, box, ref rects.btnIcon_RoundSquareBk, fadeColor(colors.optionSheet_HotBk, opacity))
        }

        // The glyph is drawn rather than taken from the atlas, so its stroke stays crisp at every
        // size a row gives the button.
        let ink  = fadeColor(enabled ? colors.popupItem_RightText : colors.popupItem_DisabledText, opacity)
        let pen  = Pen.createSolid(ink, 1.5)
        let half = Math.round(box.width * 0.22)
        let cx   = Math.round(box.horzCenter())
        let cy   = Math.round(box.vertCenter())
        painter.drawLine(cx - half, cy, cx + half, cy, pen)
        if increase
        {
            painter.drawLine(cx, cy - half, cx, cy + half, pen)
        }
    }

    // Paints `page`, `levels` pages deep, shifted by `offsetX` and faded to `opacity`.
    mtd paintPage(painter: *Painter, page: *const Page, levels: u64, offsetX: f32, opacity: f32, focus: s32, scroll: f32)
    {
        // Slide progress is continuous; glyphs and icons still need whole-pixel coordinates.
        let pixelOffsetX = Math.round(offsetX)
        let theme        = .theme()
        let colors       = .themeColors()
        let rects        = .themeRects()
        let metrics      = .themeMetrics()
        let ring         = focus != NoRow and .showsFocusRing()
        let focused      = ring or (focus != NoRow and .pointerOnRow)

        // The header names the page and leads back from it.
        let header = .headerHeight(levels)
        if header
        {
            let grip = .gripHeight()
            if grip
            {
                let width = metrics.optionSheet_HeaderHeight
                let line  = Math.Rectangle{.body.horzCenter() - width * 0.5 + pixelOffsetX, .body.y + grip * 0.5, width, 4}
                painter.fillRoundRect(line, 2, 2, fadeColor(colors.optionSheet_StepBorder, opacity))
            }

            var band = Math.Rectangle{.body.x + pixelOffsetX, .body.y + grip, .body.width, header - grip}
            if focused and focus == HeaderFocus
            {
                var ground = band
                ground.inflate(-metrics.optionSheet_Inset, -metrics.optionSheet_Inset * 0.5)
                theme.drawSubRect(painter, ground, ref rects.menuPopup_HotBk, fadeColor(colors.optionSheet_HotBk, opacity))
            }

            var x = band.x + metrics.optionSheet_Inset + metrics.optionSheet_RowPadding
            if levels > 1
            {
                let chevron = theme.icon(.ChevronLeft, metrics.chevron_Size)
                chevron.paint(painter, x, opticalTop(.font(), band.vertCenter(), chevron.sizeY), fadeColor(colors.popupItem_SubmenuMarker, opacity))
                x += metrics.menuPopup_IconSize + metrics.menuPopup_IconTextMargin * 0.5
            }

            var title: RichString
            title.set(page.title)
            .drawText(painter, {x, band.y, band.right() - x - metrics.optionSheet_RowPadding, band.height}, ref title, fadeColor(colors.popupItem_Text, opacity), bold: true)
            painter.drawLine(band.x, band.bottom() - 0.5, band.right(), band.bottom() - 0.5, Pen.createSolid(fadeColor(colors.menuPopup_Separator, opacity)))
        }

        // The rows scroll under the header.
        var list = .listRect(levels)
        painter.pushClippingRect(list)
        list.x += pixelOffsetX
        var y    = list.y + .rowTopInset() - scroll
        let lead = pageNeedsLead(page)
        for row, index in page.rows
        {
            let height = .rowHeight(row)
            if y + height > list.y and y < list.bottom()
            {
                let rect = .rowRect(list, y, height)
                let hot  = focused and focus == cast(s32, index)
                .paintRow(painter, row, rect, hot, opacity, lead)
            }

            y += height
        }

        painter.popClippingRect()
    }

    mtd paintRow(painter: *Painter, row: *const Row, rect: Math.Rectangle, hot: bool, opacity: f32, lead: bool)
    {
        let theme   = .theme()
        let colors  = .themeColors()
        let rects   = .themeRects()
        let metrics = .themeMetrics()

        // A heading labels its group rather than being a row: small spaced capitals, quiet as a
        // caption, so the eye skips it on its way to the settings.
        if row.kind == .Heading
        {
            var label: RichString
            label.set(row.label.text.toUpper(.Unicode))
            var text = rect
            text.x      += metrics.optionSheet_RowPadding
            text.y      += metrics.optionSheet_Inset
            text.width  -= 2 * metrics.optionSheet_RowPadding
            text.height -= metrics.optionSheet_Inset

            var format = .textFormat(fadeColor(colors.popupItem_Heading, opacity), .Left)
            format.font          = theme.createDefaultFontFamily(metrics.defaultFontSize - 2)
            format.fontStyle     = .Bold
            format.letterSpacing = 0.8
            painter.drawRichString(text, ref label, format)
            return
        }

        // The words of an exclusive choice answer the pointer one by one, never as a whole row.
        if row.kind == .Segments
        {
            let keyboard = hot and not .pointerOnRow
            let pointed  = hot and not keyboard and .hotStep > 0 ? cast(u32, .hotStep - 1) : Swag.U32.Max
            .choiceStrip(row, rect).paint(me, painter, {selected: row.selected, hot: pointed, keyboard: keyboard, opacity: opacity})
            return
        }

        if hot
        {
            theme.drawSubRect(painter, rect, ref rects.menuPopup_HotBk, fadeColor(colors.optionSheet_HotBk, opacity))
        }

        let textColor   = fadeColor(row.disabled ? colors.popupItem_DisabledText : (row.critical ? colors.critical : (hot ? colors.popupItem_HotText : colors.popupItem_Text)), opacity)
        let valueColor  = fadeColor(row.disabled ? colors.popupItem_DisabledText : (hot ? colors.popupItem_HotRightText : colors.popupItem_RightText), opacity)
        let markerColor = fadeColor(row.disabled ? colors.popupItem_DisabledSubmenuMarker : (hot ? colors.popupItem_HotSubmenuMarker : colors.popupItem_SubmenuMarker), opacity)

        // The leading column holds the glyph of a link or the radio button of a choice, so the
        // wording of every row of a page starts at the same place. A page with neither starts its
        // words at the row's own edge.
        let leadX  = rect.x + metrics.optionSheet_RowPadding
        let iconSz = metrics.menuPopup_IconSize
        let center = row.detail.isEmpty() ? rect.vertCenter() : rect.y + rect.height * 0.32
        if (row.kind == .Link or row.kind == .Action or row.kind == .Toggle) and row.icon.isValid()
        {
            var icon = row.icon
            icon.sizeX, icon.sizeY = iconSz
            icon.paint(painter, leadX, opticalTop(.font(), center, iconSz), row.critical ? textColor : valueColor)
        }
        else if row.kind == .Choice
        {
            let mark = Math.Rectangle{leadX, opticalTop(.font(), center, iconSz), iconSz, iconSz}
            let ring = row.disabled ? colors.btnCheck_DisabledBorder : (row.checked ? colors.optionSheet_Marker : colors.btnCheck_Border)
            theme.drawSubRect(painter, mark, ref rects.btnRadio_NormalBorder, fadeColor(ring, opacity))
            if row.checked
            {
                let dot = row.disabled ? colors.popupItem_DisabledMarker : colors.optionSheet_Marker
                theme.drawSubRect(painter, mark, ref rects.btnRadio_CheckedMark, fadeColor(dot, opacity))
            }
        }

        // The trailing end says what the row holds and where it leads.
        var right = rect.right() - metrics.optionSheet_RowPadding
        switch row.kind
        {
        case .Link:
            let chevron = theme.icon(.ChevronRight, metrics.chevron_Size)
            right -= chevron.sizeX
            chevron.paint(painter, right, opticalTop(.font(), center, chevron.sizeY), markerColor)
            right -= metrics.menuPopup_IconTextMargin * 0.5
            right = .drawTrailingText(painter, row.value, right, rect, .textFormat(valueColor, .Right))

        case .Choice where row.icon.isValid():
            var icon = row.icon
            icon.sizeX, icon.sizeY = iconSz
            right -= iconSz
            icon.paint(painter, right, opticalTop(.font(), center, iconSz), row.critical ? textColor : valueColor)

        case .Toggle:
            right = .paintSwitch(painter, row, rect, right, hot, opacity)

        case .Stepper:
            let parts = .stepperParts(rect)
            .paintStepButton(painter, parts.decrease, increase: false, enabled: row.canDecrease, hot: .pressedStep(-1), opacity: opacity)
            .paintStepButton(painter, parts.increase, increase: true, enabled: row.canIncrease, hot: .pressedStep(1), opacity: opacity)
            var value = row.value
            .drawText(painter, parts.value, ref value, textColor, align: .Center)
            right = parts.decrease.x

        default:
            break
        }

        if not row.shortcut.isEmpty() or not row.reading.isEmpty()
        {
            let line = row.detail.isEmpty() ? rect : Math.Rectangle{rect.x, rect.y + 2, rect.width, rect.height * 0.5}
            if row.kind == .Toggle or row.icon.isValid() and row.kind == .Choice
            {
                right -= metrics.menuPopup_IconTextMargin
            }

            if not row.shortcut.isEmpty()
            {
                let ink = row.disabled ? colors.popupItem_DisabledText : (hot ? colors.popupItem_HotRightText : colors.softText)
                right -= keyCapsWidth(me, row.shortcut)
                paintKeyCaps(me, painter, right, line.vertCenter(), row.shortcut, fadeColor(ink, opacity))
            }

            var format = .textFormat(valueColor, .Right)
            format.font = theme.createDefaultFontFamilyFs(metrics.menuPopup_ShortcutSize)
            right       = .drawTrailingText(painter, row.reading, right, line, format)
        }

        // The wording fills what is left between the two ends.
        let labelX     = lead ? leadX + iconSz + metrics.menuPopup_IconTextMargin : leadX
        let labelW     = Math.max(right - metrics.menuPopup_IconTextMargin - labelX, 0)
        var label      = row.label
        let accented   = row.kind == .Action and not row.disabled and not row.critical and not row.plain
        let labelColor = accented ? fadeColor(colors.url_Text, opacity) : textColor
        if row.detail.isEmpty()
        {
            .drawText(painter, {labelX, rect.y, labelW, rect.height}, ref label, labelColor)
        }
        else
        {
            var detail = row.detail
            let half   = rect.height * 0.5
            .drawText(painter, {labelX, rect.y + 2, labelW, half}, ref label, labelColor)
            .drawText(painter, {labelX, rect.y + half - 2, labelW, half}, ref detail, valueColor)
        }
    }

    // Returns the values of an exclusive choice, placed in the ground of its row.
    internal mtd choiceStrip(row: *const Row, rect: Math.Rectangle)->ChoiceStrip
    {
        var strip: #returntype
        for name in row.segments
        {
            strip.values.add({name: name.toString()})
        }

        strip.layout(me, rect)
        return strip
    }

    // Writes trailing text before `right`, and returns where it starts.
    mtd drawTrailingText(painter: *Painter, text: RichString, right: f32, rect: Math.Rectangle, format: RichStringFormat)->f32
    {
        if text.isEmpty()
        {
            return right
        }

        // Measured the way it is drawn, at the density of the surface, so a value that fits is
        // never shortened by the rounding of a second measure.
        var value = text
        value.compute()
        Painter.computeLayout({0, 0, MaxTextLayoutExtent, MaxTextLayoutExtent}, ref value, format, .deviceScale())
        let width = Math.min(Math.ceil(value.boundRect.width) + 1, .themeMetrics().optionSheet_ValueMaxWidth)
        painter.drawRichString({right - width, rect.y, width, rect.height}, ref value, format)
        return right - width
    }

    // Paints the switch of a toggle row before `right`, and returns where it starts.
    mtd paintSwitch(painter: *Painter, row: *const Row, rect: Math.Rectangle, right: f32, hot: bool, opacity: f32)->f32
    {
        let theme   = .theme()
        let colors  = .themeColors()
        let rects   = .themeRects()
        let metrics = .themeMetrics()

        let height = Math.round(rect.height * 0.56)
        let width  = Math.round(height * metrics.btnToggle_Width / metrics.btnToggle_Height)
        let track  = Math.Rectangle{right - width, Math.round(rect.vertCenter() - height * 0.5), width, height}

        var ground, border, mark: Color
        switch
        {
        case row.disabled:
            ground = colors.btnToggle_DisabledBk
            border = colors.btnToggle_DisabledBorder
            mark   = colors.btnToggle_DisabledMark

        case hot:
            ground = row.checked ? colors.btnToggle_OnHotBk : colors.btnToggle_OffHotBk
            border = row.checked ? colors.btnToggle_OnHotBorder : colors.btnToggle_OffHotBorder
            mark   = row.checked ? colors.btnToggle_OnHotMark : colors.btnToggle_OffHotMark

        default:
            ground = row.checked ? colors.btnToggle_OnBk : colors.btnToggle_OffBk
            border = row.checked ? colors.btnToggle_OnBorder : colors.btnToggle_OffBorder
            mark   = row.checked ? colors.btnToggle_OnMark : colors.btnToggle_OffMark
        }

        theme.drawSubRect(painter, track, ref rects.btnToggle_Bk, fadeColor(ground, opacity))
        theme.drawSubRect(painter, track, ref rects.btnToggle_Border, fadeColor(border, opacity))
        let side = track.height
        var knob = Math.Rectangle{track.x, track.y, side, side}
        if row.checked
        {
            knob.x = track.right() - side
        }

        theme.drawSubRect(painter, knob, ref rects.btnToggle_Mark, fadeColor(mark, opacity))
        return track.x
    }

    mtd drawText(painter: *Painter, rect: Math.Rectangle, text: *RichString, color: Color, align = StringHorzAlignment.Left, bold = false)
    {
        if rect.width <= 0
        {
            return
        }

        var format = .textFormat(color, align)
        if bold
        {
            format.fontStyle = .Bold
        }

        painter.drawRichString(rect, text, format)
    }

    mtd textFormat(color: Color, align: StringHorzAlignment)->RichStringFormat
    {
        var result: #returntype
        .theme().setTextColors(ref result, color)
        result.horzAlignment = align
        result.vertAlignment = .OpticalCenter
        result.flags         = .Ellipsis
        result.font          = .font()
        return result
    }
}

// Scales the alpha of `color` by `opacity`.

// Reports whether a row of `page` uses the leading column for a radio button or a glyph.
private func pageNeedsLead(page: *const Page)->bool
{
    for row in page.rows
    {
        if row.kind == .Choice or ((row.kind == .Link or row.kind == .Action or row.kind == .Toggle) and row.icon.isValid())
        {
            return true
        }
    }

    return false
}
