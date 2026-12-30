#global public

using Core, Pixel

// The mark between the sentence of a toast and the name after it.
private const ToastDetailMark = "·"

// Keeps a line whole when its nominal width fits; only overlong text is elided at draw scale.
private func paintToastTextLine(painter: *Painter, x, centerY: f32, text: string, font: *Font, color: Color, maxWidth, deviceScale: f32)->f32
{
    if text.count == 0 or maxWidth <= 0
    {
        return 0
    }

    let nominalWidth = Painter.measureString(text, font).width
    if nominalWidth <= maxWidth
    {
        painter.drawString(x, font.opticalLineTop(centerY), text, font, color)
        return nominalWidth
    }

    return paintTextLine(painter, x, centerY, text, font, color, maxWidth, deviceScale)
}

// Selects the status mark a [[Gui.Toast]] leads with: a badge filled with the color of the tone.
enum ToastTone
{
    None        // The sentence alone.
    Done        // An Arc check mark confirms the operation.
    Info        // An information glyph marks something worth knowing.
    Warning     // A caution glyph marks something that needs attention.
    Failure     // A critical glyph reports that the operation stopped.
}

// Confirms briefly what the hand just did — copied, saved, removed — or reports a failure that needs no answer.
//
// One floating card, centred above the foot of its parent or its placement bounds: an optional
// status glyph, a prominent sentence, an optional name or path, and one optional action. It arrives and leaves
// like every floating surface, stays [[Gui.ThemeMetrics.toast_Seconds]] — longer with an action,
// and as long as the pointer is over it — and never takes the keyboard. A new message replaces
// the one on screen. Anything that needs an answer is a dialog, not a toast.
//
// ```swag
// let toast = Toast.create(view)
// toast.show("Copied to the clipboard")
// ```
struct Toast
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        sigAction: SigArray!{func||(*Toast)}     // Emitted when the toast's action is clicked.

        readonly
        {
            message: String        // The sentence.
            detail:  String        // A name or a path after it, in secondary ink.
            action:  String        // The word of the action, or empty for none.
            tone:    ToastTone     // The status mark it leads with.
            icon:    Icon          // The picture that replaces the glyph of the tone, when valid.
        }
    }

    #[Swag.View]
    timer:           maybe *Timer       // Pending departure, removed while the pointer is over the toast.
    hovered:         bool               // Whether the pointer is over the toast.
    hotAction:       bool               // Whether the pointer is over the action.
    actionRect:      Math.Rectangle     // Where the action stands, in local coordinates.
    barTop:          f32                // Top of a bar floating at the foot of the parent, or zero.
    placementBounds: Math.Rectangle

    wrapText:       bool     // Keep the text readable when the toast does not fit on one line.
    wrapped:        bool     // The current placement uses stacked text.
    presented:      u32      // Counts the messages, so an action can replace the one it came from.
    wrappedMessage: RichString
    wrappedDetail:  RichString
}

impl IWnd for Toast
{
    mtd impl onBeforePaint(evt: *PaintEvent)
    {
        paintFloatingShadow(me, evt.paintContext.painter, .clientRect(), .themeMetrics().toast_Corner)
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let body    = .clientRect()
        if body.isEmpty()
        {
            return
        }

        let corner = metrics.toast_Corner
        painter.setParams(.Antialiased)
        painter.fillRoundRect(body, corner, corner, colors.surface)
        painter.drawRoundRect(body, corner, corner, colors.strongLine, metrics.separator_HairlineSize)
        if .wrapped
        {
            painter.drawRichString(.wrappedMessage.layoutRect, ref .wrappedMessage, .wrappedTextFormat(false))
            if not .detail.isEmpty()
            {
                painter.drawRichString(.wrappedDetail.layoutRect, ref .wrappedDetail, .wrappedTextFormat(true))
            }

            return
        }

        let font         = .theme().createDefaultFont(metrics.toast_MessageSize, .Bold)
        let mono         = .theme().createDefaultFontFs(metrics.defaultFontSize - 1)
        let centerY      = body.vertCenter()
        let scale        = .deviceScale()
        let contentRight = .action.length ? .actionRect.x - metrics.toast_ActionGap : body.right() - metrics.toast_Padding
        var x            = metrics.toast_Padding

        if .hasStatus() and x + .statusSize() + metrics.toast_Gap <= contentRight
        {
            .paintStatus(painter, x, centerY)
            x += .statusSize() + metrics.toast_Gap
        }

        let textRoom    = Math.max(contentRight - x, 0)
        let messageRoom = .messageRoom(textRoom, font, mono)
        x += paintToastTextLine(painter, x, centerY, .message.toString(), font, colors.text, messageRoom, scale)
        if .detail.length
        {
            let markWidth = Painter.measureString(ToastDetailMark, font).width
            if contentRight - x > 2 * metrics.toast_DetailGap + markWidth
            {
                x += metrics.toast_DetailGap
                x += paintToastTextLine(painter, x, centerY, ToastDetailMark, font, colors.softText, markWidth, scale)
                x += metrics.toast_DetailGap
                discard paintToastTextLine(painter, x, centerY, .detail.toString(), mono, colors.softText, contentRight - x, scale)
            }
        }

        if not .actionRect.isEmpty()
        {
            let bold         = .theme().createDefaultFont(metrics.defaultFontSize, .Bold)
            let actionCorner = metrics.corner_Control
            let padding      = metrics.toast_ActionPadding
            painter.fillRoundRect(.actionRect, actionCorner, actionCorner, .hotAction ? colors.pressed : colors.raised)
            discard paintToastTextLine(painter,
                                       .actionRect.x + padding,
                                       centerY,
                                       .action.toString(),
                                       bold,
                                       .hotAction ? colors.text : colors.link,
                                       .actionRect.width - 2 * padding,
                                       scale)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let pos = .surfaceToLocal(evt.surfacePos)
        switch evt.kind
        {
        case .Move:

            // The toast stays as long as it is read.
            if not .hovered
            {
                .hovered = true
                .cancelTimer()
            }

            let hot = .action.length != 0 and .actionRect.contains(pos)
            if hot != .hotAction
            {
                .hotAction = hot
                if hot
                {
                    .cursor = Cursor.from(CursorShape.Hand)
                }
                else
                {
                    .cursor.clear()
                }

                .invalidate()
            }

        case .Leave:
            .hovered   = false
            .hotAction = false
            .cursor.clear()
            .invalidate()
            .startTimer()

        case .Pressed:
            if evt.button == .Left and not .actionRect.isEmpty() and .actionRect.contains(pos)
            {
                let shown = .presented
                .sigAction.call(me)
                if .presented == shown
                {
                    .dismiss()
                }
            }

        default:
            break
        }
    }

    // A floating child is placed after its docked siblings, so the toast follows its parent's size.
    mtd impl onLayout()
    {
        if .isLocallyVisible()
        {
            .place()
        }
    }

    mtd impl onTimerEvent(_: *TimerEvent)
    {
        .timer = null
        .dismiss()
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .cancelTimer()
    }
}

private impl Toast
{
    internal mtd statusSize()->f32 => 2 * .themeMetrics().toast_DotSize + .themeMetrics().toast_DetailGap

    // Whether something leads the sentence.
    mtd hasStatus()->bool => .tone != .None or .icon.isValid()

    mtd paintStatus(painter: *Painter, x, centerY: f32)
    {
        let colors = .themeColors()
        let theme  = .theme()
        let size   = .statusSize()
        let glyph  = 2 * .themeMetrics().toast_DotSize
        let center = x + size * 0.5
        let rect   = Math.Rectangle{center - glyph * 0.5, centerY - glyph * 0.5, glyph, glyph}

        // A picture that brings its own colors stands alone, at the size of the badge.
        var mark = .icon
        if mark.isValid() and mark.color.a
        {
            mark.sizeX = size
            mark.sizeY = size
            mark.paint(painter, x, centerY - size * 0.5, mark.color)
            return
        }

        var ground = colors.arc
        switch .tone
        {
        case .Info:    ground = colors.info
        case .Warning: ground = colors.caution
        case .Failure: ground = colors.critical
        default:       break
        }

        painter.fillCircle(center, centerY, size * 0.5, ground)
        if mark.isValid()
        {
            mark.sizeX = glyph
            mark.sizeY = glyph
            mark.paint(painter, rect.x, rect.y, colors.surface)
            return
        }

        switch .tone
        {
        case .Info:    theme.icon(.Information, glyph).paint(painter, rect.x, rect.y, colors.surface)
        case .Warning: theme.icon(.Warning, glyph).paint(painter, rect.x, rect.y, colors.surface)
        case .Failure: theme.icon(.Critical, glyph).paint(painter, rect.x, rect.y, colors.surface)
        default:       theme.drawSubRect(painter, rect, ref theme.rects.btnCheck_CheckedMark, colors.surface)
        }
    }

    mtd cancelTimer()
    {
        if not .timer
        {
            return
        }

        .app().removeTimer(.timer)
        .timer = null
    }

    mtd startTimer()
    {
        .cancelTimer()
        if not .isLocallyVisible()
        {
            return
        }

        let metrics = .themeMetrics()
        .timer = .addTimer(Time.Duration.fromSeconds(.action.length ? metrics.toast_ActionSeconds : metrics.toast_Seconds))
    }

    mtd wrappedTextFormat(mono: bool)->RichStringFormat
    {
        var result: #returntype
        let size   = .themeMetrics().defaultFontSize
        let colors = .themeColors()
        .theme().setTextColors(ref result, mono ? colors.softText : colors.text)
        result.font  = mono ? .theme().createDefaultFontFamilyFs(size - 1) : .theme().createDefaultFontFamily(size)
        result.flags = .WordWrap
        return result
    }

    mtd layoutWrappedText(text: *RichString, value: string, top, width: f32, mono: bool)->f32
    {
        text.set(value)
        text.compute()
        let rect = Math.Rectangle{.themeMetrics().toast_Padding, top, width, Swag.F32.Max}
        Painter.computeLayout(rect, text, .wrappedTextFormat(mono), .deviceScale())
        return Math.ceil(text.boundRect.height)
    }

    // Returns the width the sentence may take. A detail leaves it all it does not need itself, and
    // gives up to seven tenths when both are long.
    internal mtd messageRoom(textRoom: f32, font, mono: *Font)->f32
    {
        if .detail.length == 0
        {
            return textRoom
        }

        let mark   = 2 * .themeMetrics().toast_DetailGap + Painter.measureString(ToastDetailMark, font).width
        let detail = Painter.measureString(.detail.toString(), mono).width
        // The card is sized to the exact sum, which rounding must not take back.
        const Slack = 0.1_f32
        return Math.max(textRoom * 0.7, textRoom - mark - detail + Slack)
    }

    // Measures the card and centres it above the foot of its placement bounds.
    mtd place()
    {
        let parent  = unwrap .parent
        let metrics = .themeMetrics()
        let font    = .theme().createDefaultFont(metrics.toast_MessageSize, .Bold)
        let mono    = .theme().createDefaultFontFs(metrics.defaultFontSize - 1)

        var width = 2 * metrics.toast_Padding
        if .hasStatus()
        {
            width += .statusSize() + metrics.toast_Gap
        }

        width += Painter.measureString(.message.toString(), font).width
        if .detail.length
        {
            width += 2 * metrics.toast_DetailGap + Painter.measureString(ToastDetailMark, font).width + Painter.measureString(.detail.toString(), mono).width
        }

        .actionRect = {}
        var actionNominalWidth = 0_f32
        if .action.length
        {
            let bold = .theme().createDefaultFont(metrics.defaultFontSize, .Bold)
            actionNominalWidth = Painter.measureString(.action.toString(), bold).width + 2 * metrics.toast_ActionPadding
            width += metrics.toast_ActionGap + actionNominalWidth
        }

        let parentRect   = parent.clientRect()
        let bounds       = .placementBounds.isEmpty() ? parentRect : Math.Rectangle.intersect(parentRect, .placementBounds)
        let naturalWidth = Math.ceil(width)
        width = Math.clamp(naturalWidth, 0, bounds.width - 2 * metrics.floating_Inset)
        var height = metrics.toast_Height
        .wrapped = .wrapText and width < naturalWidth
        if .wrapped
        {
            let room    = Math.max(width - 2 * metrics.toast_Padding, 1)
            let padding = metrics.toast_DetailGap
            var bottom  = padding + .layoutWrappedText(ref .wrappedMessage, .message.toString(), padding, room, false)
            if not .detail.isEmpty()
            {
                bottom += padding * 0.5
                bottom += .layoutWrappedText(ref .wrappedDetail, .detail.toString(), bottom, room, true)
            }

            height = Math.max(height, bottom + padding)
        }

        if .action.length
        {
            let room    = Math.max(width - 2 * metrics.toast_Padding, 0)
            let clipped = Math.min(actionNominalWidth, Math.max(room - metrics.toast_ActionGap, 0))
            let actionX = Math.max(width - metrics.toast_Padding - clipped, 0)
            let button  = metrics.miniBar_ButtonSize
            .actionRect = Math.Rectangle{actionX, (height - button) * 0.5, clipped, button}
        }

        let x = Math.round(bounds.horzCenter() - width * 0.5)
        var y = bounds.bottom() - metrics.toast_Bottom - height
        if .barTop > 0
        {
            y = Math.min(y, .barTop - metrics.floating_Inset - height)
        }

        .setPosition(Math.Rectangle{x, Math.max(y, bounds.y), width, height})
    }
}

impl Toast
{
    // Creates a hidden toast over `parent`, which it stands centred above the foot of.
    #[Swag.Discardable]
    func create(parent: *Wnd, id: maybe WndId = null)->*Toast
        where result keeps parent
        where ends parent.children
    {
        with let result = Wnd.create!{Toast}(parent, null, {}, id)
        {
            .backgroundStyle = .Transparent
            .dockStyle       = .Float
            .focusPolicy     = .None
            .wndFlags.add(.Hidden)
        }

        liftFloating(result)
        return result
    }

    // Shows `message`, an optional `detail` and `action`, and the status mark of `tone`.
    //
    // A toast already on screen takes the new message in place, without leaving first.
    //
    // A valid `icon` replaces the glyph of the tone. One without a color of its own is drawn in
    // the badge of the tone; one with a color, such as [[Gui.Application.appIconAt]], stands alone.
    mtd show(message: string, detail: string = "", tone = ToastTone.Done, action: string = "", icon: Icon = {})
        where .icon keeps icon.imageList
        where ends .action
        where ends .detail
        where ends .message
    {
        .icon = icon
        .present(message, detail, tone, action, false)
    }

    // Places the toast above the foot of a rectangle within its parent.
    //
    // `bounds` is in the parent's logical coordinates and is clipped to its client rectangle.
    // Pass an empty rectangle to use the whole parent. A visible toast is repositioned immediately.
    mtd setPlacementBounds(bounds: Math.Rectangle = {})
    {
        if .placementBounds == bounds
        {
            return
        }

        .placementBounds = bounds
        if .isLocallyVisible()
        {
            .place()
        }
    }

    // Allows a neutral notice with essential text to grow vertically in a narrow parent.
    internal mtd showWrapped(message, detail: string, tone = ToastTone.None)
    {
        .icon = {}
        .present(message, detail, tone, "", true)
    }

    private mtd present(message, detail: string, tone: ToastTone, action: string, wrapText: bool)
    {
        .presented += 1
        .message   = String.from(message)
        .detail    = String.from(detail)
        .action    = String.from(action)
        .tone      = tone
        .hotAction = false
        .wrapText  = wrapText
        liftFloating(me)
        .place()
        .bringToFront()

        let travel = .themeMetrics().motion_EdgeTravel
        if not .isLocallyVisible()
        {
            discard .app().animator.arrive(me, {0, travel})
        }

        .invalidate()
        if not .hovered
        {
            .startTimer()
        }
    }

    // Keeps the card above a bar that floats at the foot of its parent.
    //
    // `top` is the bar's top edge in parent coordinates. Pass zero to restore the usual bottom inset.
    mtd keepAbove(top: f32)
    {
        if .barTop == top
        {
            return
        }

        .barTop = top
        if .isLocallyVisible()
        {
            .place()
        }
    }

    // Takes the toast away now, with the floating departure.
    mtd dismiss()
        where ends any Application.animator.animations
    {
        .cancelTimer()
        .hovered = false
        discard .app().animator.leave(me)
    }
}
