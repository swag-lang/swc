#global internal

using Core, Gui, Pixel

private struct SceneTabFrame
{
    id:       u64
    rect:     Math.Rectangle
    label:    String
    glyph:    Icon
    hover:    f32 = 1
    opacity:  f32 = 1
    more:     bool
    raised:   bool
    active:   bool
    close:    bool
    closeHot: bool
}

// Paints the strip independently of its hit rectangles, even as the last tab leaves.
struct SceneTabsPresentation
{
    using wnd:  Wnd
    hoverOpacity: f32 = 1
    late tabs:  *SceneTabs
    origin:     Array!{SceneTabFrame}
    painted:    Array!{SceneTabFrame}
    animation:  AnimationHandle
    progress:   f32 = 1
    sceneCount: u64
}

impl SceneTabsPresentation
{
    func create(tabs: *SceneTabs)->*SceneTabsPresentation
        where ends any Wnd.children
    {
        let result = Wnd.create!{SceneTabsPresentation}(tabs.parent, "scope.scene.tabs.presentation")
        result.tabs = tabs
        result.backgroundStyle = .Transparent

        // The hit strip and the new-tab button are painted above this layer.
        result.wndFlags.add(.Disabled)
        result.hide()
        return result
    }

    mtd layoutChanged(room: Math.Rectangle, sceneCount: u64)
    {
        let changed = .sceneCount != sceneCount
        .sceneCount = sceneCount
        .setPosition(room, computeLayout: false)
        if room.isEmpty() or .tabs.workspace.stripInset() <= 0
        {
            .app().animator.cancel(.animation)
            .setProgress(1)
            .finishMotion()
            return
        }

        if changed and not .app().isReducedMotion() and (.painted.count or .tabs.items.count)
        {
            // Retarget from the last painted frame, including any departure still visible.
            let animator = ref .app().animator
            animator.cancel(.animation)
            .origin = .painted
            .show()
            .setProgress(0)
            let options = AnimationOptions{duration: Time.Duration.fromSeconds(.themeMetrics().motion_PanelSeconds), easing: .Linear}
            var group   = AnimationGroup.concurrent()
            group.addF32(me, AnimationChannel.from("Scope.SceneTabs.Layout"), 0, 1, func(view, progress) { view.setProgress(progress) }, options)
            group.setCompletion(func|view = me|(result)
            {
                if result == .Completed and not view.isPendingDestroy
                {
                    view.finishMotion()
                }
            })
            .animation = animator.start(#move group)
        }
        else if .tabs.isLocallyVisible() or .progress < 1
        {
            .show()
            .invalidate()
        }
        else
        {
            .finishMotion()
        }
    }

    private mtd setProgress(progress: f32)
    {
        .progress = progress
        .invalidate()
    }

    private mtd finishMotion()
    {
        // Hiding a window cancels its animations. Wait until the scheduler releases the group.
        .origin.clear()
        if not .tabs.isLocallyVisible()
        {
            .painted.clear()
            .hide()
        }
    }

    private mtd frame(item: *const SceneTabItem, index: u64)->SceneTabFrame
    {
        let tabs = .tabs
        let more = item.scene == Swag.U64.Max
        var result: SceneTabFrame
        result.id   = item.tabId
        result.rect = item.rect
        result.rect.offset(tabs.position.x, tabs.position.y)
        result.label    = more ? tabs.moreText : tabs.label(item.scene)
        result.more     = more
        result.active   = not more and item.scene == tabs.workspace.active
        result.raised   = result.active or index == tabs.hovered
        result.hover    = result.active ? 1 : .hoverOpacity
        result.close    = tabs.showsClose(index)
        result.closeHot = index == tabs.hovered and tabs.closeHot
        if more
        {
            result.glyph = .theme().icon(.ChevronDown, SceneTabs.GlyphSize)
        }
        else if tabs.hasGlyph(item.scene)
        {
            result.glyph = tabs.glyph(item.scene)
        }

        return result
    }

    private mtd paintTab(painter: *Painter, font: *Font, frame: *const SceneTabFrame)
    {
        using SceneTabs

        if frame.opacity <= 0
        {
            return
        }

        func ink(color: Color, opacity: f32)->Color => opacity < 1 ? color.withAlphaF32(color.a / 255.0 * opacity) : color

        let rect    = Math.Rectangle{frame.rect.x - .position.x, frame.rect.y - .position.y, frame.rect.width, frame.rect.height}
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let corner  = metrics.corner_Chip
        let label   = frame.more ? (frame.raised ? colors.text : colors.faintText) : colors.softText
        let textInk = ink(label, frame.opacity)
        if frame.raised
        {
            let ground = frame.active ? colors.tabItem_PushButtonSelected : colors.raised
            painter.fillRoundRect(rect, corner, corner, ink(ground, frame.opacity * frame.hover))
        }

        let stroke = metrics.wnd_BorderSize
        if frame.active and rect.width > stroke and rect.height > stroke
        {
            let outline = colors.tabItem_PushButtonSelectedBorder
            painter.drawRoundRect(rect, corner, corner, ink(outline, frame.opacity), stroke)
        }

        var x     = rect.x + Leading
        let close = .tabs.closeRect(rect)
        var right = frame.more ? rect.right() - Leading : close.x - CloseGap
        if frame.close
        {
            if frame.closeHot
            {
                painter.fillRoundRect(close, corner, corner, ink(colors.pressed, frame.opacity))
            }

            var icon = .theme().icon(.WndClose, metrics.chevron_Size)
            icon.color = ink(icon.color, frame.opacity)
            icon.paint(painter, Math.round(close.horzCenter() - icon.sizeX * 0.5), Math.round(close.vertCenter() - icon.sizeY * 0.5), ink(colors.softText, frame.opacity))
        }

        var tabGlyph = frame.glyph
        tabGlyph.color = ink(tabGlyph.color, frame.opacity)
        if frame.more
        {
            right -= GlyphSize
            tabGlyph.paint(painter, Math.round(right + GlyphGap), Math.round(rect.vertCenter() - tabGlyph.sizeY * 0.5), textInk)
        }
        else if tabGlyph.isValid()
        {
            tabGlyph.paint(painter, Math.round(x), Math.round(rect.vertCenter() - tabGlyph.sizeY * 0.5), textInk)
            x += GlyphSize + GlyphGap
        }

        let text = Tab.fitLabel(me, frame.label, font, Math.max(right - x, 0))
        painter.drawString(x, font.opticalLineTop(rect.vertCenter()), text, font, textInk)
    }
}

impl IWnd for SceneTabsPresentation
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let font    = .tabs.font()
        let ease    = Math.Curve.shared(.EaseOut).evaluateNormalized(.progress)
        .painted.clear()
        if .progress >= 1
        {
            var strip = .tabs.position
            strip.offset(-.position.x, -.position.y)
            painter.pushClippingRect(strip)
        }

        defer if .progress >= 1
        {
            painter.popClippingRect()
        }

        painter.setAntialiased(true)

        // Keep departing artwork underneath live tabs. Only the logical strip handles input.
        let metrics = .themeMetrics()
        let fade    = metrics.motion_LeaveSeconds > 0 ? 1 - Math.saturate(.progress * metrics.motion_PanelSeconds / metrics.motion_LeaveSeconds) : 0
        for ref frame in .origin where fade > 0
        {
            var present = false
            for item in .tabs.items
            {
                if item.tabId == frame.id
                {
                    present = true
                    break
                }
            }

            if not present
            {
                var leaving = deref frame
                leaving.active  = false
                leaving.opacity *= fade
                .paintTab(painter, font, ref leaving)
                .painted.add(#move leaving)
            }
        }

        for ref item, index in .tabs.items
        {
            var next = .frame(item, index)
            next.opacity = ease
            for previous in .origin where previous.id == next.id
            {
                next.rect.x     = Math.lerp(previous.rect.x, next.rect.x, ease)
                next.rect.width = Math.lerp(previous.rect.width, next.rect.width, ease)
                next.opacity    = Math.lerp(previous.opacity, 1, ease)
                break
            }

            .paintTab(painter, font, ref next)
            .painted.add(#move next)
        }
    }
}
