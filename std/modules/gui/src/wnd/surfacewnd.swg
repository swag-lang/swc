using Core, Pixel, Serialization

// Identifies the edges of a surface a pointer position resizes; a corner combines two.
#[Swag.EnumFlags]
public enum SizingBorder
{
    None = 0     // Not over a sizing border.
    Left         // Left edge.
    Top          // Top edge.
    Right        // Right edge.
    Bottom       // Bottom edge.
}

// Reports whether a surface position, under the strip, is ground of the window that drags it.
public alias GroundHitTest = func||(Math.Point)->bool

// Provides the root GUI frame and the window chrome of a [[Gui.Surface]].
//
// The chrome follows the charter: no caption band, no rail and no glow. The top strip carries
// only a faint application glyph, the title centred in small faint type, and faint window
// buttons, and it stays draggable wherever no control sits.
//
// On an application window ([[Gui.SurfaceFlags.LargeCaption]]) the view takes the whole body and
// the strip floats over it, so a document can start under the title. A part of the content that
// must keep clear of the chrome — a band of controls, a page header, a form — insets itself by
// [[Gui.Wnd.stripInset]]. A dialog or a tool window ([[Gui.SurfaceFlags.SmallCaption]]) keeps its
// compact strip above the view.
public struct SurfaceWnd
{
    public
    {
        using base:            FrameWnd                // Frame hosting the surface view.
        icon:                  Icon                    // Glyph at the leading corner, drawn in the chrome's one ink; an invalid one shows the application glyph.
        minimizeBtn:           maybe *IconButton       // Caption minimize button, present with [[Gui.SurfaceFlags.MinimizeButton]].
        maximizeBtn:           maybe *IconButton       // Caption maximize button, present with [[Gui.SurfaceFlags.MaximizeButton]].
        closeBtn:              maybe *IconButton       // Caption close button, present with [[Gui.SurfaceFlags.CloseButton]].
        movingSurface:         bool                    // Whether a pointer drag is moving or resizing the surface.
        groundHitTest:         maybe GroundHitTest     // Answers, under the strip, whether a surface position is ground that drags the window.
        sizingBorder:          SizingBorder = None     // Border under the pointer, or being dragged.
        captionActionMinWidth: f32                     // Minimum width of an application action in logical pixels; zero uses the theme width.

        sigCaptionPressed: SigArray!{func||(*SurfaceWnd)}     // Emitted when the primary button presses the draggable title strip, before a possible window move.

        readonly titleHidden: bool     // Whether the document writes the title itself, so the strip does not.
    }

    captionButtons:             Array!{*IconButton}         // Application actions immediately before the native caption controls.
    leadingCaptionButtons:      Array!{*IconButton}         // Application actions after the app glyph and before the title.
    appearanceButton:           maybe *AppearanceButton     // Appearance command owner on this surface, if present.
    appearanceActionRegistered: bool                        // Whether this surface already routes appearance commands.
    stripLeadingRoom:           f32                         // Room the view's own strip controls take after the leading actions.
    captionConcealed:           bool
    stripTrailingRoom:          f32              // Room the view's own strip controls take before the trailing actions.
    controlsRuleX:              f32              // Position of the rule before the window buttons, or 0 without one.
    chromePalette:              ThemePalette     // Document palette copied by setChromePalette.
    hasChromePalette:           bool             // Whether chrome follows the document rather than the application.
}

impl IWnd for SurfaceWnd
{
    mtd impl onThemeEvent(evt: *ThemeEvent)
    {
        .applyChromeTheme(me, evt)
        #static if #os == Swag.TargetOs.Windows
        {
            .surface?.updateBorderResizeColor()
        }

        .invalidate()
        .sendResizeEvent()
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let srfn = unwrap .surface
        switch evt.kind
        {
        case .Pressed:
            if evt.button != .Left
            {
                break
            }

            srfn.bringToFront()
            if not srfn.isMaximized and srfn.flags.has(.Resizable)
            {
                .sizingBorder = .hitTestBorders(evt.surfacePos)
            }
            else
            {
                .sizingBorder = .None
            }

            #static if #os == Swag.TargetOs.Windows
            {
                // Native border presses are captured by USER32. A polled client press
                // must never start a second resize through the retained view.
                if .sizingBorder != .None and srfn.app.renderer.needsNativeWindow()
                {
                    break
                }
            }

            if .sizingBorder == .None and not .hitTestCaption(evt.surfacePos)
            {
                break
            }

            if .sizingBorder == .None
            {
                .notifyCaptionPress(evt.surfacePos)
            }

            if not srfn.isMaximized
            {
                .captureMouse()
                .movingSurface = true
            }

        case .DoubleClick:
            if evt.button == .Left
            {
                discard .editCaptionPath(evt.surfacePos)
            }

        case .Leave:
            .sizingBorder = .None

        case .Released:
            if evt.button != .Left
            {
                break
            }

            .releaseMouse()
            .movingSurface = false
            .sizingBorder  = .None
            fallthrough

        case .Move:
            if srfn.isMaximized
            {
                break
            }

            if .app().mouseEnterWnd != me
            {
                break
            }

            if not .movingSurface and srfn.flags.has(.Resizable)
            {
                let newSizingBorder = .hitTestBorders(evt.surfacePos)
                if newSizingBorder != .sizingBorder
                {
                    .sizingBorder = newSizingBorder
                }
            }

            switch .sizingBorder
            {
            case .Left, .Right:              srfn.app.setFrameCursor(Cursor.from(.ResizeHorizontal))
            case .Top, .Bottom:              srfn.app.setFrameCursor(Cursor.from(.ResizeVertical))
            case Right | Bottom, Left | Top: srfn.app.setFrameCursor(Cursor.from(.ResizeNorthwestSoutheast))
            case Right | Top, Left | Bottom: srfn.app.setFrameCursor(Cursor.from(.ResizeNortheastSouthwest))
            }

            if not .movingSurface
            {
                break
            }

            // The event delta is logical; the surface rectangle it moves is in
            // physical screen pixels.
            var hasChanged = false
            var pos        = srfn.position
            let dx         = evt.delta.x * srfn.dpiScale
            let dy         = evt.delta.y * srfn.dpiScale

            if .sizingBorder & .Left
            {
                pos.x      += dx
                pos.width  -= dx
                hasChanged = true
            }

            if .sizingBorder & .Top
            {
                pos.y      += dy
                pos.height -= dy
                hasChanged = true
            }

            if .sizingBorder & .Right
            {
                pos.width  += dx
                hasChanged = true
            }

            if .sizingBorder & .Bottom
            {
                pos.height += dy
                hasChanged = true
            }

            if .sizingBorder == .None
            {
                pos.offset(dx, dy)
                hasChanged = true
            }

            if hasChanged
            {
                srfn.setPosition(pos)
                srfn.invalidate()
            }

        default:
            break
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        let surface = unwrap .surface
        surface.app.destroySurface(surface)
    }

    mtd impl onSysCommandEvent(evt: *SysCommandEvent)
    {
        let srfn = unwrap .surface
        switch evt.kind
        {
        case .Maximize:
            srfn.showMaximized()

        case .Minimize:
            srfn.showMinimized()

        case .Restore:
            if srfn.isMinimized and srfn.isMaximized
            {
                srfn.showMaximized()
            }
            else
            {
                srfn.showNormal()
            }

        case .Close:
            srfn.destroy()

        default:
            break
        }
    }

    mtd impl onResizeEvent(evt: *ResizeEvent)
    {
        let clientRect = .clientRect()
        let metrics    = .themeMetrics()
        let surface    = unwrap .surface

        // The buttons keep one size whatever the height of the strip, and sit on its middle line
        // with the glyph and the title.
        let strip        = .stripHeight()
        let buttonHeight = Math.max(0, Math.min(strip - 2 * metrics.wnd_CaptionButtonMargin, metrics.wnd_CaptionButtonHeight))
        var windowWidth  = metrics.wnd_CaptionButtonMinWidth
        let aspectWidth  = buttonHeight * metrics.wnd_CaptionButtonAspect
        if aspectWidth > windowWidth
        {
            windowWidth = aspectWidth
        }

        let themeActionWidth = Math.max(metrics.wnd_CaptionButtonGlyph + 2 * metrics.wnd_CaptionButtonMargin, buttonHeight * 0.75)
        let actionWidth      = Math.max(.captionActionMinWidth, themeActionWidth)
        let buttonY          = Math.round((strip - buttonHeight) * 0.5)

        var leadingButtonX = clientRect.x + metrics.wnd_CaptionMarginTitle
        var icon = .icon
        if not icon.isValid()
        {
            icon = surface.app.appGlyph(metrics.wnd_CaptionIconSize)
        }

        if icon.isValid()
        {
            leadingButtonX += icon.sizeX + metrics.wnd_CaptionIconGap
        }

        for button in .leadingCaptionButtons where isShownCaptionButton(button)
        {
            let width = Math.max(button.preferredSize.x, actionWidth)
            button.setPosition(leadingButtonX, buttonY, width, buttonHeight)
            leadingButtonX += width + metrics.wnd_CaptionActionGap
        }

        // The window's own buttons, from the trailing edge.
        let trailingEdge = clientRect.right() - metrics.wnd_CaptionButtonMargin
        var right        = trailingEdge
        for button in [.closeBtn, .maximizeBtn, .minimizeBtn] where button
        {
            let left = right - windowWidth
            button.setPosition(left, buttonY, windowWidth, buttonHeight)
            right = left - metrics.wnd_CaptionButtonGap
        }

        // The application actions stand apart from them, across a rule centred in the gap.
        .controlsRuleX = 0
        if right < trailingEdge and .hasShownCaptionButton()
        {
            let nativeLeft = right + metrics.wnd_CaptionButtonGap
            .controlsRuleX = Math.round(nativeLeft - metrics.wnd_CaptionControlsGap * 0.5)
            right = nativeLeft - metrics.wnd_CaptionControlsGap
        }

        for button in .captionButtons where isShownCaptionButton(button)
        {
            let width = Math.max(button.preferredSize.x, actionWidth)
            let left  = right - width
            button.setPosition(left, buttonY, width, buttonHeight)
            right = left - metrics.wnd_CaptionActionGap
        }

        .base.IWnd.onResizeEvent(evt)
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let srfn = unwrap .surface
        if .isPendingDestroy
        {
            return
        }

        let painter    = evt.paintContext.painter
        let clientRect = .clientRect()
        let radius     = srfn.cornerRadius()

        // The ground follows the silhouette the surface stamps into its alpha channel, so a
        // rounded surface never lays opaque ink outside its own corner. The outline is not
        // drawn here either: the surface strokes it above the whole hierarchy, see
        // Surface.paintBorder.
        if radius > 0
        {
            painter.fillRoundRect(clientRect, radius, radius, .themeColors().wnd_Bk)
        }
        else
        {
            painter.fillRect(clientRect, .themeColors().wnd_Bk)
        }
    }

    // The glyph and the title are drawn once the view has painted, since the strip floats over
    // it: a document reaching the top edge passes under them.
    mtd impl onAfterPaint(evt: *PaintEvent)
    {
        if .isPendingDestroy or .stripHeight() <= 0
        {
            return
        }

        .paintTopStrip(evt.paintContext.painter)
    }
}

impl SurfaceWnd
{
    // Draws the chrome of the top strip on the ground the content sits on.
    //
    // There is no band to draw: the strip is the window's own ground, so the work reads as
    // starting at the top edge. What remains is quiet enough to read past — the application glyph
    // in its brand colors at the leading corner, and the title centred in small faint type, kept
    // clear of both the glyph and the buttons and cut with an ellipsis rather than run under them.
    private mtd paintTopStrip(painter: *Painter)
    {
        let srfn    = unwrap .surface
        let metrics = .themeMetrics()
        let colors  = .themeColors()

        var strip = .clientRect()
        strip.height = .stripHeight()

        var leading = strip.x + metrics.wnd_CaptionMarginTitle
        var icon    = .icon
        if not icon.isValid()
        {
            icon = srfn.app.appGlyph(metrics.wnd_CaptionIconSize)
        }

        if icon.isValid()
        {
            icon.paint(painter, leading, strip.vertCenter() - icon.sizeY * 0.5, colors.wnd_CaptionMark)
            leading += icon.sizeX + metrics.wnd_CaptionIconGap
        }

        if .controlsRuleX > 0
        {
            let ruleHeight = metrics.wnd_CaptionRuleHeight
            painter.fillRect(Math.Rectangle{.controlsRuleX, Math.round(strip.vertCenter() - ruleHeight * 0.5), metrics.wnd_BorderSize, ruleHeight}, colors.wnd_ControlsRule)
        }

        let content  = .captionContentRect()
        let center   = strip.horzCenter()
        let halfSpan = Math.min(center - content.x, content.right() - center)
        if halfSpan <= 0 or .name.isEmpty() or .titleHidden
        {
            return
        }

        var sf: RichStringFormat
        sf.font          = .theme().createDefaultFontFamily(metrics.wnd_TitleFontSize)
        sf.horzAlignment = .Center
        sf.vertAlignment = .Center
        sf.flags         = .Ellipsis
        sf.palette[0]    = colors.wnd_CaptionText
        painter.drawRichString(Math.Rectangle{center - halfSpan, strip.y, 2 * halfSpan, strip.height}, ref .name, sf)
    }

    // Returns the logical caption area left between the application mark and visible buttons,
    // less the room the view keeps for its own controls there.
    //
    // Coordinates are local to this window. A document drawing its own title uses this same
    // area; an empty rectangle means the surface has no caption, as in full screen.
    public mtd captionContentRect()->Math.Rectangle
    {
        var room = .captionRoomRect()
        if room.height <= 0
        {
            return {}
        }

        let reserved = Math.min(.stripLeadingRoom + .stripTrailingRoom, room.width)
        room.x     += Math.min(.stripLeadingRoom, room.width)
        room.width = Math.max(room.width - reserved, 0)
        return room
    }

    // Keeps the title clear of controls the view sets in the strip itself.
    //
    // `leading` and `trailing` are the widths those controls take, air included, from each end
    // of [[Gui.SurfaceWnd.captionRoomRect]]. The title and [[Gui.SurfaceWnd.captionContentRect]]
    // leave them out; pass zeros when the controls go.
    public mtd reserveCaptionRoom(leading: f32, trailing: f32)
    {
        if .stripLeadingRoom == leading and .stripTrailingRoom == trailing
        {
            return
        }

        .stripLeadingRoom  = leading
        .stripTrailingRoom = trailing
        .invalidate()
    }

    // Returns the logical caption area between the application mark, with the actions after it,
    // and the actions before the window buttons.
    //
    // Coordinates are local to this window. A view setting controls of its own in the strip
    // places them here and keeps the title clear of them with
    // [[Gui.SurfaceWnd.reserveCaptionRoom]]; an empty rectangle means the surface has no caption.
    public mtd captionRoomRect()->Math.Rectangle
    {
        var room = .clientRect()
        room.height = .stripHeight()
        if room.height <= 0
        {
            return {}
        }

        let metrics = .themeMetrics()
        var leading = room.x + metrics.wnd_CaptionMarginTitle
        var icon    = .icon
        if not icon.isValid()
        {
            icon = .surface!.app.appGlyph(metrics.wnd_CaptionIconSize)
        }

        if icon.isValid()
        {
            leading += icon.sizeX + metrics.wnd_CaptionIconGap
        }

        for button in .leadingCaptionButtons where isShownCaptionButton(button)
        {
            leading = Math.max(leading, button.position.right() + metrics.wnd_CaptionActionGap)
        }

        room.x     = leading
        room.width = Math.max(.chromeButtonsLeft() - metrics.wnd_CaptionMarginTitle - leading, 0)
        return room
    }

    // Leaves the title out of the strip, or writes it there again.
    //
    // A document that takes the whole window — a film — writes the title itself where it can be
    // read over its picture, and only while the reader asks for it; the strip then keeps the glyph
    // and the window buttons alone. The surface keeps its title for the system all the same.
    public mtd showTitle(shown: bool)
    {
        if .titleHidden == not shown
        {
            return
        }

        .titleHidden = not shown
        .invalidate()
    }

    // Conceals the large application caption during a transient presentation.
    //
    // The native placement and surface flags stay in force. Call with false to restore the strip,
    // including the title and controls that were visible before it was concealed.
    public mtd setCaptionConcealed(concealed: bool)
    {
        if .captionConcealed == concealed
        {
            return
        }

        .captionConcealed = concealed
        .sendResizeEvent()
        .invalidate()
    }

    // Matches the window glyph, title and caption controls to a document palette.
    //
    // The palette is copied and affects only the chrome, including controls recreated after a
    // full-screen transition. Pass `null` to follow the application theme again. The content
    // and application theme remain independently styled.
    public mtd setChromePalette(palette: maybe *const ThemePalette)
    {
        if not palette and not .hasChromePalette
        {
            return
        }

        .hasChromePalette = palette != null
        if palette
        {
            .chromePalette = deref palette
        }

        .style.dirty = true
        .computeStyle()
        for button in [.minimizeBtn, .maximizeBtn, .closeBtn] where button
        {
            .styleChromeButton(button)
        }

        for button in .captionButtons
        {
            .styleChromeButton(button)
        }

        for button in .leadingCaptionButtons
        {
            .styleChromeButton(button)
        }

        .invalidate()
    }

    mtd applyChromeTheme(wnd: *Wnd, evt: *ThemeEvent)
        where ends any Theme
    {
        if not .hasChromePalette
        {
            return
        }

        evt.style.create(unwrap evt.parent)
        wnd.themeColors().apply(.chromePalette)
        evt.accepted = true
    }

    private mtd styleChromeButton(button: *IconButton)
    {
        button.style.dirty = true
        button.computeStyle()
        button.invalidate()
    }

    // Returns where the window buttons and the application actions beside them begin.
    private mtd chromeButtonsLeft()->f32
    {
        var result = .clientRect().right()
        if .closeBtn
        {
            result = Math.min(result, .closeBtn.position.x)
        }

        if .maximizeBtn
        {
            result = Math.min(result, .maximizeBtn.position.x)
        }

        if .minimizeBtn
        {
            result = Math.min(result, .minimizeBtn.position.x)
        }

        for button in .captionButtons where isShownCaptionButton(button)
        {
            result = Math.min(result, button.position.x)
        }

        return result
    }

    // The voice of the window's own buttons: a faint, light glyph that reaches full contrast on a
    // raised ground under the pointer. The application actions keep the voice of any icon button.
    private const ChromeButtonColors = """btnIcon_Icon         $wnd_BtnIcon
                                          btnIcon_HotIcon      $wnd_BtnHotIcon
                                          btnIcon_HotBk        $wnd_BtnHotBk
                                          btnIcon_PressedIcon  $wnd_BtnHotIcon
                                          btnIcon_PressedBk    $wnd_BtnPressedBk"""

    // Close has the same voice, but turns critical under the pointer, since it is the one that
    // destroys.
    private const CloseButtonColors = """btnIcon_Icon         $wnd_BtnIcon
                                         btnIcon_HotIcon      $wnd_BtnCloseHotIcon
                                         btnIcon_HotBk        $wnd_BtnCloseHotBk
                                         btnIcon_PressedIcon  $wnd_BtnCloseHotIcon
                                         btnIcon_PressedBk    $wnd_BtnClosePressedBk"""

    mtd hitTestCaptionButton(surfacePos: Math.Point)->bool
    {
        let pos = .surfaceToLocal(surfacePos)
        if .closeBtn and .closeBtn.position.contains(pos.x, pos.y)
        {
            return true
        }

        if .maximizeBtn and .maximizeBtn.position.contains(pos.x, pos.y)
        {
            return true
        }

        if .minimizeBtn and .minimizeBtn.position.contains(pos.x, pos.y)
        {
            return true
        }

        for button in .captionButtons where isShownCaptionButton(button)
        {
            if button.position.contains(pos.x, pos.y)
            {
                return true
            }
        }

        for button in .leadingCaptionButtons where isShownCaptionButton(button)
        {
            if button.position.contains(pos.x, pos.y)
            {
                return true
            }
        }

        return false
    }

    // Reports whether any application caption action is shown.
    private mtd hasShownCaptionButton()->bool
    {
        for button in .captionButtons where isShownCaptionButton(button)
        {
            return true
        }

        return false
    }

    // Registers an application action in the caption, immediately before the native controls.
    internal mtd registerCaptionButton(button: *IconButton)
        where .captionButtons keeps button
        where ends .captionButtons
        where ends any Theme
        where ends any ThemeStyleRef
    {
        Swag.assert(button.parent == me)
        .captionButtons.add(button)
        .styleChromeButton(button)
        .sendResizeEvent()
        .invalidate()
    }

    // Registers an application action after the app glyph and before the title.
    internal mtd registerLeadingCaptionButton(button: *IconButton)
        where .leadingCaptionButtons keeps button
        where ends .leadingCaptionButtons
        where ends any Theme
        where ends any ThemeStyleRef
    {
        Swag.assert(button.parent == me)
        .leadingCaptionButtons.add(button)
        .styleChromeButton(button)
        .sendResizeEvent()
        .invalidate()
    }

    // Removes an application caption action before its deferred storage release.
    internal mtd unregisterCaptionButton(button: *IconButton)
    {
        .captionButtons.remove(button)
        if not .isPendingDestroy
        {
            .sendResizeEvent()
        }

        .invalidate()
    }

    // Removes a leading caption action before its deferred storage release.
    internal mtd unregisterLeadingCaptionButton(button: *IconButton)
    {
        .leadingCaptionButtons.remove(button)
        if not .isPendingDestroy
        {
            .sendResizeEvent()
        }

        .invalidate()
    }

    // Returns the height of the top strip, measured from the top edge of the window.
    //
    // On an application window ([[Gui.SurfaceFlags.LargeCaption]]) it is
    // [[Gui.ThemeMetrics.wnd_StripHeight]], and the strip floats over the view. On a dialog or a
    // tool window ([[Gui.SurfaceFlags.SmallCaption]]) it is the compact strip kept above the view.
    // It is zero on a surface without a caption, such as a window in full screen.
    mtd stripHeight()->f32
    {
        let srfn = .surface
        if not srfn
        {
            return 0
        }

        if srfn.flags.has(.LargeCaption)
        {
            return .captionConcealed ? 0 : .themeMetrics().wnd_StripHeight
        }

        if srfn.flags.has(.SmallCaption)
        {
            return .padding.y
        }

        return 0
    }

    internal mtd notifyCaptionPress(point: Math.Point)
    {
        let y = .surfaceToLocal(point).y
        if y >= 0 and y < .stripHeight()
        {
            .sigCaptionPressed.call(me)
        }
    }

    // The empty tail of a path in the title strip belongs to the caption. The path still
    // owns its levels, chevrons, overflow menu, and editor.
    internal mtd captionPathAt(surfacePos: Math.Point, target: maybe *Wnd)->maybe *PathBar
    {
        if target is BreadcrumbCtrl as breadcrumb
        {
            let strip = .stripHeight()
            let pos   = .surfaceToLocal(surfacePos)
            if pos.y < 0 or pos.y >= strip or .hitTestCaptionButton(surfacePos)
            {
                return null
            }

            if breadcrumb.parent?.parent is PathBar as path where
                path.breadcrumb == breadcrumb and
                path.surfaceRect().bottom() <= .surfaceRect().y + strip and
                breadcrumb.isTrailingGround(surfacePos)
            {
                return path
            }
        }

        return null
    }

    internal mtd editCaptionPath(surfacePos: Math.Point)->bool
    {
        let target = .windowAt(surfacePos.x, surfacePos.y)
        if let path = .captionPathAt(surfacePos, target)
        {
            path.beginEdit()
            return true
        }

        return false
    }

    // Reports whether the surface position `surfacePos` drags the window.
    //
    // The strip drags the window wherever no control sits: over its own ground, the glyph and
    // the title, and over the content passing under it. A control placed in the strip — a window
    // that can hold the keyboard focus or is a button, lying within the strip, or an entry of a
    // menu bar — keeps its clicks. Content that only reaches up into the strip, such as a
    // document or a list continuing below it, drags the window there. The space after a caption
    // path's last level is also draggable. The window buttons keep their clicks.
    //
    // A [[Gui.SurfaceFlags.Sheet]] has no strip: its body's own ground — the title, the inset
    // around the content and the air beside the actions — drags it instead.
    //
    // Under the strip, the view may name more of its own ground through `groundHitTest`, such as
    // the empty ground around a picture in an editor whose whole body is otherwise the work.
    mtd hitTestCaption(surfacePos: Math.Point)->bool
    {
        let srfn = .surface
        if srfn and srfn.flags.has(.Sheet)
        {
            let target = .windowAt(surfacePos.x, surfacePos.y, true)
            if not target
            {
                return true
            }

            // A sheet has no visible caption. Its whole ground can move it, while controls keep
            // pointer input. Walk ancestors too: a child of an interactive composite is part of
            // that control even when the child itself does not take focus.
            var wnd: maybe *Wnd = target
            while wnd and wnd != me and wnd != .view
            {
                if wnd.focusPolicy != .None or wnd is Button
                {
                    return false
                }

                wnd = wnd.parent
            }

            return true
        }

        let strip = .stripHeight()
        if strip <= 0
        {
            return false
        }

        if .hitTestCaptionButton(surfacePos)
        {
            return false
        }

        let pos = .surfaceToLocal(surfacePos)
        if pos.x < 0 or pos.x >= .position.width
        {
            return false
        }

        if pos.y >= strip and .groundHitTest
        {
            return .groundHitTest(surfacePos)
        }

        if pos.y < 0 or pos.y >= strip
        {
            return false
        }

        // A window finds its children from a point in its parent's coordinates, the surface's
        // here: the local point would count the margin the shadow is cast into twice.
        let target = .windowAt(surfacePos.x, surfacePos.y, true)
        if not target or target == me or .captionPathAt(surfacePos, target)
        {
            return true
        }

        if target is MenuCtrl as menu where menu.bar
        {
            return menu.hitTestBar(surfacePos) == Swag.U32.Max
        }

        // A window keeps the pointer when it, or a composite it belongs to, is a control set in
        // the strip. The view itself is the ground the strip floats over, so it never counts.
        let stripBottom     = .surfaceRect().y + strip
        var wnd: maybe *Wnd = target
        while wnd and wnd != me and wnd != .view
        {
            let isControl = wnd.focusPolicy != .None or wnd is Button
            if isControl and wnd.surfaceRect().bottom() <= stripBottom
            {
                return false
            }

            wnd = wnd.parent
        }

        return true
    }

    mtd hitTestBorders(surfacePos: Math.Point)->SizingBorder
    {
        // `surfacePos` is logical, so the surface extent must be logical as well.
        let srfn    = unwrap .surface
        let metrics = .themeMetrics()
        let sdw     = srfn.shadowMargin()
        let size    = srfn.size()

        var newSizingBorder = SizingBorder.None
        if srfn.flags.has(.Resizable)
        {
            let SizeBorder    = metrics.wnd_SizingBorderSize
            let TopSizeBorder = Math.min(SizeBorder, metrics.wnd_TopSizingBorderSize)
            if surfacePos.x > sdw - SizeBorder and
               surfacePos.x < sdw + SizeBorder and
               surfacePos.y > sdw - SizeBorder and
               surfacePos.y < size.y - sdw + SizeBorder
            {
                newSizingBorder |= .Left
            }

            if surfacePos.y > sdw - TopSizeBorder and
               surfacePos.y < sdw + TopSizeBorder and
               surfacePos.x > sdw - SizeBorder and
               surfacePos.x < size.x - sdw + SizeBorder
            {
                newSizingBorder |= .Top
            }

            if surfacePos.x > size.x - sdw - SizeBorder and
               surfacePos.x < size.x - sdw + SizeBorder and
               surfacePos.y > sdw - SizeBorder and
               surfacePos.y < size.y - sdw + SizeBorder
            {
                newSizingBorder |= .Right
            }

            if surfacePos.y > size.y - sdw - SizeBorder and
               surfacePos.y < size.y - sdw + SizeBorder and
               surfacePos.x > sdw - SizeBorder and
               surfacePos.x < size.x - sdw + SizeBorder
            {
                newSizingBorder |= .Bottom
            }
        }

        return newSizingBorder
    }

    func onMinimize(btn: *Button)
        where ends any Wnd
    {
        btn.surface!.requestMinimize()
    }

    func onMaximize(btn: *Button)
        where ends any Wnd
    {
        let srfn = unwrap btn.surface
        if srfn.isMaximized
        {
            srfn.requestRestore()
        }
        else
        {
            srfn.requestMaximize()
        }
    }

    func onClose(btn: *Button)
        where ends any Wnd
    {
        btn.surface!.requestClose()
    }

    internal mtd applySurfaceFlags()
        where ends .children
    {
        // The glyph and the title are drawn after the view, which the strip floats over.
        .wndFlags.add(.AfterChildrenPaint)

        let srfn  = unwrap .surface
        let theme = srfn.app.theme
        if not theme.initialized
        {
            return
        }

        if srfn.flags.has(.MinimizeButton)
        {
            if not .minimizeBtn
            {
                with me.minimizeBtn = IconButton.create(me, theme.icon(ThemeIcons.WndMinimize, theme.metrics.wnd_WindowButtonGlyph), {0, 0, 0, 0})
                {
                    .setForm(.RoundedRectangle)
                    .focusPolicy = .None
                    .sigPressed  += ref onMinimize
                    .style.addStyleSheetColors(ChromeButtonColors)
                }
            }
        }
        else if .minimizeBtn
        {
            .minimizeBtn.destroy()
            .minimizeBtn = null
        }

        if srfn.flags.has(.MaximizeButton)
        {
            if not .maximizeBtn
            {
                with me.maximizeBtn = IconButton.create(me, theme.icon(ThemeIcons.WndMaximize, theme.metrics.wnd_WindowButtonGlyph), {0, 0, 0, 0})
                {
                    .setForm(.RoundedRectangle)
                    .focusPolicy = .None
                    .sigPressed  += ref onMaximize
                    .style.addStyleSheetColors(ChromeButtonColors)
                }
            }
        }
        else if .maximizeBtn
        {
            .maximizeBtn.destroy()
            .maximizeBtn = null
        }

        if srfn.flags.has(.CloseButton)
        {
            if not .closeBtn
            {
                with me.closeBtn = IconButton.create(me, theme.icon(ThemeIcons.WndClose, theme.metrics.wnd_WindowButtonGlyph), {0, 0, 0, 0})
                {
                    .setForm(.RoundedRectangle)
                    .focusPolicy = .None
                    .sigPressed  += ref onClose
                    .style.addStyleSheetColors(CloseButtonColors)
                }
            }
        }
        else if .closeBtn
        {
            .closeBtn.destroy()
            .closeBtn = null
        }

        for button in [.minimizeBtn, .maximizeBtn, .closeBtn] where button
        {
            .styleChromeButton(button)
        }
    }

    mtd create(userView: maybe *Wnd, hook: maybe HookEvent)
        where .children keeps userView
        where .view keeps userView
        where userView.hookOnEvent keeps hook
        where userView.parent keeps me
        where ends .children
        where ends any Theme
        where ends any ThemeStyleRef
        where ends any Wnd.children
    {
        .computeStyle()

        // The view is the first child, so the window buttons and the popups joined to them are
        // drawn above the part of it the strip floats over.
        if userView
        {
            .view = userView
            .view.hookOnEvent = hook
            .view.setParent(me)
            .view.sendToBack()
        }
        else
        {
            .createView!{Wnd}(hook)
        }

        .applySurfaceFlags()
    }
}

// Reports whether an application caption action is shown: an application may keep one hidden and
// still use it, as the appearance choice it offers through the lens.
private func isShownCaptionButton(button: *IconButton)->bool => not button.isPendingDestroy and button.isLocallyVisible()
