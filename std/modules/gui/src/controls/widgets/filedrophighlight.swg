#global public

using Core, Pixel

// Shows where a dragged file goes: a light wash over the place that takes it, with its result in a chip.
//
// The content under the wash stays readable. The wash fades in and out, glides from one place to
// another of the same area, and fades from one area to the next. Every application uses this
// control, so a drop looks the same everywhere.
//
// The layer ignores input. Its parent continues to receive the drag and decides whether to accept
// the file. Show it only for a supported file, and call [[Gui.FileDropHighlight.leave]] when the
// drag leaves, drops, or is refused.
struct FileDropHighlight
{
    public
    {
        using wnd: Wnd                 // Embedded window behavior and presentation.
        prompt:    String              // Invitation that [[Gui.FileDropHighlight.showTarget]] can display.
        label:     String              // Words of the chip now, or an empty string for no chip.
        icon:      ThemeIcons = .File  // Symbol before the words of the chip.
        target:    Math.Rectangle      // Place that takes the file, in local coordinates; empty when none does.
    }

    internal
    {
        area:       Math.Rectangle     // The wash only glides inside one area.
        fillsWnd:   bool               // The target follows the size of the parent.
        shown:      Math.Rectangle     // The wash on screen.
        shownAlpha: f32
        ghost:      Math.Rectangle     // The wash that leaves the previous area.
        ghostAlpha: f32
        labelAlpha: f32 = 1
    }
}

impl IWnd for FileDropHighlight
{
    mtd impl onLayout()
    {
        .setPosition(.parent!.clientRect(), computeLayout: false)
        if .fillsWnd and .target != .clientRect()
        {
            .area, .target, .shown = .clientRect()
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        .paintWash(evt.paintContext.painter)
        .paintLabel(evt.paintContext.painter)
    }
}

impl FileDropHighlight
{
    private const ChipGap    = 8.0      // Air around the symbol and the words of the chip.
    private const ChipHeight = 28.0
    private const SmallSide  = 48.0     // Below it, the wash fills its place without an inset.

    // Creates a hidden layer over `parent`, with `prompt` as its invitation.
    func create(parent: *Wnd, prompt: string, id: maybe WndId = null)->*FileDropHighlight
    {
        let result = Wnd.create!{FileDropHighlight}(parent, null, {}, id)
        result.prompt = String.from(prompt)
        result.setupLayer()
        return result
    }

    // Prepares the window of a control that embeds this one, and hides it.
    mtd setupLayer()
    {
        .dockStyle       = .Float
        .backgroundStyle = .Transparent
        .wndFlags        |= WndFlags.TopMost | WndFlags.Disabled
        .hide()
    }

    // Shows that the whole parent takes the file.
    //
    // Pass true in `showPrompt` when the content underneath does not already invite the drop.
    mtd showTarget(showPrompt: bool)
    {
        let bounds = .parent!.clientRect()
        .aim(bounds, bounds, showPrompt ? .prompt.toString() : "")
        .fillsWnd = true
    }

    // Shows that `bounds`, in the parent's local coordinates, takes the file.
    mtd showTargetIn(bounds: Math.Rectangle, showPrompt = false)->void => .aim(bounds, bounds, showPrompt ? .prompt.toString() : "")

    // Moves the wash to `target`, a place of `area`, and names the result with `label`.
    //
    // Both rectangles are in the parent's local coordinates. The wash starts from what is on
    // screen, or grows from `origin` when the area shows none. An empty `target` takes the wash
    // away and keeps the layer. Calling it again with the same values changes nothing.
    mtd aim(area, target: Math.Rectangle, label: string = "", icon = ThemeIcons.File, origin: Math.Rectangle = {})
    {
        let animator = ref .app().animator
        let metrics  = .themeMetrics()
        let quick    = AnimationOptions{duration: Time.Duration.fromSeconds(metrics.motion_QuickSeconds), easing: .EaseOut}
        let glide    = AnimationOptions{duration: Time.Duration.fromSeconds(metrics.motion_PageSeconds), easing: .EaseOut}
        let visible  = .isLocallyVisible()
        let leaving  = not visible and animator.isActive(me, AnimationChannel.from("Gui.Float.Opacity"))
        if not visible
        {
            .setPosition(.parent!.clientRect(), computeLayout: false)
            discard animator.fadeIn(me, glide.duration)
            .bringToFront()
        }

        // Leaving stopped the motions of the wash on their way: they start again from where they went.
        if leaving
        {
            .shown      = .target
            .shownAlpha = .target.isEmpty() ? 0 : 1
            .ghostAlpha = 0
            .labelAlpha = 1
        }

        let newArea   = .area != area
        let newTarget = .target != target
        .area     = area
        .fillsWnd = false
        if .label != label or .icon != icon
        {
            .label = String.from(label)
            .icon  = icon
            .invalidate()
            if visible
            {
                discard animator.animateF32(me, AnimationChannel.from("Gui.Drop.Label"), 0, 1, func(wnd, value) { wnd.labelAlpha = value }, glide)
            }
        }

        if not visible and not leaving
        {
            .ghostAlpha = 0
            .labelAlpha = 1
            .shown      = target
            .shownAlpha = target.isEmpty() ? 0 : 1
            .target     = target
            .invalidate()
            return
        }

        if not newTarget and not newArea
        {
            return
        }

        .target = target
        let shape   = AnimationChannel.from("Gui.Drop.Shape")
        let opacity = AnimationChannel.from("Gui.Drop.Opacity")
        if target.isEmpty()
        {
            discard animator.animateF32(me, opacity, .shownAlpha, 0, func(wnd, value) { wnd.shownAlpha = value }, quick)
            return
        }

        if newArea
        {
            // Nothing travels across the window.
            .ghost      = .shown
            .shown      = target
            .ghostAlpha = .shownAlpha
            .shownAlpha = 0
            discard animator.animateRectangle(me, shape, target, target, func(wnd, value) { wnd.shown = value }, quick)
            discard animator.animateF32(me, AnimationChannel.from("Gui.Drop.Ghost"), .ghostAlpha, 0, func(wnd, value) { wnd.ghostAlpha = value }, quick)
        }
        else
        {
            if .shownAlpha == 0
            {
                .shown = origin.isEmpty() ? target : origin
            }

            // The update writes `shown`: the animator gets where it starts as a copy.
            let from = .shown
            discard animator.animateRectangle(me, shape, from, target, func(wnd, value) { wnd.shown = value }, glide)
        }

        discard animator.animateF32(me, opacity, .shownAlpha, 1, func(wnd, value) { wnd.shownAlpha = value }, glide)
    }

    // Hides the layer at once for the application and lets its picture fade out.
    mtd leave()
    {
        discard .app().animator.leave(me)
    }

    // Replaces the invitation, for example after a language switch.
    mtd setPrompt(text: string)
    {
        let displayed = not .label.isEmpty() and .label == .prompt
        .prompt = String.from(text)
        if displayed
        {
            .label = String.from(text)
            .invalidate()
        }
    }

    // Paints the wash. A control that embeds this one calls it from its own paint method.
    mtd paintWash(painter: *Painter)
    {
        .paintPlace(painter, .ghost, .ghostAlpha)
        .paintPlace(painter, .shown, .shownAlpha)
    }

    // Paints the chip over the wash. A place too narrow for the words only shows the symbol.
    mtd paintLabel(painter: *Painter)
    {
        let alpha = .shownAlpha * .labelAlpha
        if .label.isEmpty() or alpha <= 0
        {
            return
        }

        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let corner  = metrics.corner_Control
        let font    = .theme().createDefaultFont(metrics.defaultFontSize)
        let size    = metrics.menuPopup_IconSize
        let room    = .target.width - 2 * ChipGap
        let words   = Math.ceil(Painter.measureString(.label.toString(), font).width)
        let full    = size + 3 * ChipGap + words
        let fits    = full <= room
        let width   = fits ? full : size + 2 * ChipGap
        if width > room or ChipHeight > .shown.height
        {
            return
        }

        // The words keep a ground of their own, so the content never has to be hidden.
        let x    = Math.round(.shown.horzCenter() - width * 0.5)
        let y    = Math.round(.shown.vertCenter() - ChipHeight * 0.5)
        let chip = Math.Rectangle{x, y, width, ChipHeight}
        painter.fillRoundRect(chip, corner, corner, colors.menuPopup_Bk.withAlphaF32(alpha))
        var line = Pen.createSolid(colors.menuPopup_Border.withAlphaF32(alpha * cast(f32, colors.menuPopup_Border.a) / 255), painter.hairline(1))
        line.borderPos = .Inside
        painter.drawRoundRect(chip, corner, corner, line)
        .theme().icon(.icon, size).paint(painter, x + ChipGap, Math.round(chip.vertCenter() - size * 0.5), colors.arc.withAlphaF32(alpha))
        if fits
        {
            painter.drawStringCenter(x + size + 2 * ChipGap + words * 0.5, chip.vertCenter(), .label.toString(), font, colors.text.withAlphaF32(alpha))
        }
    }

    private mtd paintPlace(painter: *Painter, bounds: Math.Rectangle, alpha: f32)
    {
        let small = Math.min(bounds.width, bounds.height) < SmallSide
        var place = bounds
        place.inflate(small ? 0 : -ChipGap * 0.5)
        if alpha <= 0 or place.isEmpty()
        {
            return
        }

        let colors = .themeColors()
        let corner = .themeMetrics().corner_Control
        painter.fillRoundRect(place, corner, corner, colors.arc.withAlphaF32(0.14 * alpha))
        var pen = Pen.createSolid(colors.arc.withAlphaF32(0.45 * alpha), painter.hairline(1))
        pen.borderPos = .Inside
        painter.drawRoundRect(place, corner, corner, pen)
    }
}
