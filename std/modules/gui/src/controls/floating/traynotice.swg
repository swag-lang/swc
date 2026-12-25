#global public

using Core, Pixel

// A nonmodal notification beside an application's notification-area icon.
//
// The floating card contains a status dot, title, close button, optional message and preview,
// and an optional “do not show again” check button. It leaves after `lifetime` unless dismissed
// sooner. The owning application keeps the returned pointer only until `sigDismissed` fires.
struct TrayNotice
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        sigOptionChanged: SigArray!{func||(*TrayNotice, bool)}     // Emits the checked state of the optional preference.
        sigDismissed:     SigArray!{func||(*TrayNotice)}           // Emitted when the notice's surface is destroyed.

        readonly
        {
            optionCheck:      maybe *CheckButton     // Optional preference control, or `null` when no label was given.
            late closeButton: *IconButton            // Dismisses this notice without changing the preference.
        }
    }

    late dot: *Label
    timer:    maybe *Timer
}

impl IWnd for TrayNotice
{
    mtd impl onTimerEvent(_: *TimerEvent)
    {
        .close()
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .stopTimer(ref .timer)
        .sigDismissed.call(me)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .ThemeChanged
        {
            .dot.setIconColor(.themeColors().arc)
            .closeButton.setIconColor(.themeColors().label_TextFaint)
        }

        evt.accepted = false
    }
}

impl TrayNotice
{
    // Opens a notice near `iconOwner`'s notification-area icon.
    //
    // `lifetime` must be positive. `dontShowAgainLabel` adds a real check button; toggling it
    // emits [[Gui.TrayNotice.sigOptionChanged]], and checking it dismisses the notice. The
    // returned notice is owned by its new surface and becomes invalid after `sigDismissed`.
    // The title wraps when the available width is narrow. An empty `message` omits the body
    // text. A valid [[Pixel.Image]] preview is displayed
    // below the text and scaled down to fit the card without changing its aspect ratio.
    // On desktops without icon geometry, the notice stands near the pointer's screen edge.
    #[Swag.Discardable]
    func open(iconOwner: *Surface, title, message: string, dontShowAgainLabel: maybe string = null, lifetime: Time.Duration = 10_s, preview: Image = {})->maybe *TrayNotice
        where result from nothing
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends any Theme.res.icons.lists
    {
        Swag.assert(lifetime.seconds > 0, "a tray notice needs a positive lifetime")

        var icon: Math.Rectangle
        let hasIcon = iconOwner.trayIconBounds(ref icon)
        let anchor  = hasIcon ? Math.Point{icon.horzCenter(), icon.vertCenter()} : Input.mousePosition()
        let work    = Env.monitorForPoint(anchor).physicalWorkArea
        let surface = catch iconOwner.app.createSurface(cast(s32, anchor.x), cast(s32, anchor.y), 420, 180, .ToolWindow | .TopMost | .NoActivate)
        {
            return null
        }

        surface.minSize = {}
        let theme       = iconOwner.app.theme
        let metrics     = ref theme.metrics
        let scale       = surface.dpiScale
        let shadow      = surface.shadowMargin()
        let inset       = metrics.embInfo_Padding
        let gap         = metrics.embInfo_DotGap
        let dotSize     = metrics.embInfo_DotSize
        let closeSize   = metrics.embInfo_CloseSize
        let titleFont   = theme.createDefaultFont(metrics.defaultFontSize, .Bold)
        let titleChrome = 2 * inset + dotSize + closeSize + 2 * gap
        var width       = Math.min(metrics.trayNotice_Width,
                                   Math.max(metrics.trayNotice_MinWidth, work.width / scale - 2 * inset))
        if preview.isValid() and not message.count and not dontShowAgainLabel
        {
            let titleWidth   = Math.ceil(Painter.measureString(title, titleFont).width) + titleChrome + gap
            let previewWidth = preview.width + 2 * inset + dotSize + gap
            width = Math.min(width, Math.max(metrics.trayNotice_MinWidth, Math.max(titleWidth, previewWidth)))
        }

        let content = width - 2 * inset

        with let result = Wnd.create!{TrayNotice}(surface.wnd)
        {
            .backgroundStyle = .Transparent
        }

        with let card = FloatingPanel.create(result)
        {
            .dockStyle = .Center
            .setShadow(false)
        }

        let titleX          = inset + dotSize + gap
        let titleWidth      = width - titleChrome
        with let titleLabel = Label.create(card, title, {titleX, inset, titleWidth, 0}, flags: .WordWrap)
        {
            .style.setFont(titleFont, .Regular)
            .setTextHorizontalAlignment(.Left)
        }

        let titleHeight = Math.max(titleLabel.itf.measureContent({titleWidth, 0}).y, closeSize)
        titleLabel.resize(titleWidth, titleHeight, false)
        with result.dot = Label.create(card, "", Math.Rectangle{x: inset, y: inset, width: dotSize, height: closeSize})
        {
            .setIcon(theme.icon(.Dot, dotSize))
            .setIconColor(result.themeColors().arc)
        }

        with result.closeButton = IconButton.create(card,
                                                    theme.icon(.WndClose, metrics.embInfo_CloseGlyph),
                                                    {width - inset - closeSize, inset, closeSize, closeSize},
                                                    flags: .Flat)
        {
            .setIconColor(result.themeColors().label_TextFaint)
            .sigPressed += func|notice = result|(_) { notice.dismissSoon() }
        }

        var bottom = inset + titleHeight
        if message.count
        {
            let bodyY     = bottom + gap
            with let body = Label.create(card, message, {inset, bodyY, content, 0}, flags: .WordWrap | .SecondaryText)
            {
                .setTextHorizontalAlignment(.Left)
                .setTextVerticalAlignment(.Top)
            }

            let bodyHeight = body.itf.measureContent({content, 0}).y
            body.resize(content, bodyHeight, false)
            bottom = bodyY + bodyHeight
        }

        if preview.isValid()
        {
            let shrink = Math.min(1.0, (width - inset - titleX) / Math.max(preview.width, preview.height))
            let size   = Math.Point{preview.width * shrink, preview.height * shrink}
            bottom += gap
            ImageRect.create(card, {titleX, bottom, size.x, size.y}, "gui.trayNotice.preview").setImage(preview)
            bottom += size.y
        }

        if let caption = dontShowAgainLabel
        {
            let choiceY = bottom + gap
            result.optionCheck = CheckButton.create(card, caption, {inset, choiceY, content, 0})
            let choice       = result.optionCheck
            let choiceHeight = choice.itf.measureContent({content, 0}).y
            choice.resize(content, choiceHeight, false)
            choice.sigChanged += func|notice = result|(button)
            {
                let checked = button.isChecked()
                notice.sigOptionChanged.call(notice, checked)
                if checked
                {
                    notice.dismissSoon()
                }
            }

            bottom = choiceY + choiceHeight
        }

        surface.setView(result)

        // A native surface reserves the reach of its shadow inside its outer rectangle.
        let physicalWidth  = (width + 2 * shadow) * scale
        let physicalHeight = (bottom + inset + 2 * shadow) * scale
        let margin         = inset * scale
        let x              = Math.clamp(anchor.x - physicalWidth * 0.5,
                                        work.x + margin,
                                        Math.max(work.right() - physicalWidth - margin, work.x + margin))
        var y = hasIcon ? icon.y - physicalHeight - margin : work.bottom() - physicalHeight - margin
        if y < work.y + margin and hasIcon
        {
            y = icon.bottom() + margin
        }

        y = Math.clamp(y, work.y + margin, Math.max(work.bottom() - physicalHeight - margin, work.y + margin))
        surface.setPosition({x, y, physicalWidth, physicalHeight})
        surface.show()
        result.timer = result.addTimer(lifetime)
        return result
    }

    // Dismisses this notice without changing its preference control.
    mtd close()
        where ends any Application.timersToDelete
        where ends any Timer
    {
        .stopTimer(ref .timer)
        .surface?.destroy()
    }

    private mtd dismissSoon()
    {
        .stopTimer(ref .timer)
        .timer = .addTimer(1_ms)
    }
}
