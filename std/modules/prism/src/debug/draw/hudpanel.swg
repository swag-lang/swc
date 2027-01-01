#global #[Swag.StrictSafety]
#global namespace DebugDraw
#global internal

using Core, Core.Math, Swag

// Space in the view reserved for a panel and the edge it aligns to.
struct HudPanelPlacement
{
    edge:   Vector2
    width:  f32
    height: f32
    anchor: HudAnchor
}

impl HudPanelPlacement
{
    mtd const isTop()->bool => cast(u32, .anchor) < 3

    mtd const bounds(width, height: f32)->Rectangle
    {
        let index = cast(u32, .anchor)
        var x     = .edge.x
        switch index % 3
        {
        case 1: x -= width * 0.5
        case 2: x -= width
        }

        let y = .isTop() ? .edge.y : .edge.y - height
        return {x, y, width, height}
    }
}

// The writer, style, clock and pointer of one frame of a HUD, and what it makes react to the pointer.
struct HudDraw
{
    #[Swag.View]
    writer:   *Writer
    style:    HudStyle
    now:      u64
    pointer:  Vector2
    pointing: bool
    #[Swag.View]
    areas:    maybe *Array!{HudArea}
    animating: bool     // Whether a warning of this frame still has to fade or move.
}

impl HudDraw
{
    mtd const hovers(bounds: Rectangle)->bool => .pointing and bounds.contains(.pointer.x, .pointer.y)

    // Draws a close mark centered in `bounds`, and makes `bounds` react to the pointer as `target`
    // when it `reacts`.
    mtd closeMark(bounds: Rectangle, target: HudTarget, opacity: f32, reacts = true)
        where ends any Array!{HudArea}.buffer
    {
        let size = Math.min(bounds.width, bounds.height) * 0.62
        var ink  = .style.softInk
        if reacts and opacity >= 0.5 and .hovers(bounds)
        {
            .writer.screenRoundedRect(bounds.x, bounds.y, bounds.width, bounds.height, .style.radius * 0.7, fadedInk(.style.track, opacity))
            ink = .style.ink
        }

        .writer.screenIcon(bounds.x + (bounds.width - size) * 0.5, bounds.y + (bounds.height - size) * 0.5, .Close, size, fadedInk(ink, opacity))
        if reacts and opacity >= 0.5 and .areas
        {
            .areas.add({bounds, target})
        }
    }
}

func drawHudPanels(draw: *HudDraw, content: *const HudContent, width, height: f32, logPanel: *HudLogPanel, warningPanel: *HudWarningPanel)
    where ends any Array!{HudArea}.buffer
    where ends logPanel.rows
    where ends warningPanel.rows
{
    let style      = draw.style
    let inset      = style.margin
    let freeWidth  = width - inset * 2
    let freeHeight = (height - style.gap) * 0.5 - inset
    if freeWidth <= 0 or freeHeight <= 0 or style.size <= 0
    {
        return
    }

    const Anchors: [HudAnchorCount] HudAnchor = [.TopLeft, .TopCenter, .TopRight, .BottomLeft, .BottomCenter, .BottomRight]
    let hasBadges   = not content.badges.items.isEmpty()
    let hasWarnings = not content.warnings.isEmpty() or warningPanel.isVisible()
    for row in 2_u32
    {
        let first     = row * 3
        let hasLeft   = not content.lines[first].isEmpty() or (row == 0 and hasBadges)
        let hasCenter = not content.lines[first + 1].isEmpty()
        let hasRight  = not content.lines[first + 2].isEmpty() or
                        (row == 0 and hasWarnings) or
                        (row == 1 and (logPanel.isVisible() or not content.groups.isEmpty()))
        let sharesRow = (hasLeft and hasRight) or (hasCenter and (hasLeft or hasRight))
        let columns   = sharesRow ? (hasCenter ? 3.0_f32 : 2.0_f32) : 1.0_f32
        let room      = (freeWidth - (columns - 1) * style.gap) / columns
        if room <= 0
        {
            continue
        }

        let y = row == 0 ? inset : height - inset
        let edges: [3] f32 = [inset, width * 0.5, width - inset]
        for x, column in edges
        {
            let index     = first + column
            let anchor    = Anchors[index]
            let placement = HudPanelPlacement{{x, y}, room, freeHeight, anchor}
            switch
            {
            case anchor == .BottomRight:
                if hasRight
                {
                    logPanel.draw(draw, content.lines[index].toSlice(), content.groups.toSlice(), placement)
                }

            case anchor == .TopLeft and hasBadges:
                drawBadgePanel(draw, ref content.badges, placement)

            case anchor == .TopRight:
                drawStatsPanel(draw, content, placement, warningPanel)

            case not content.lines[index].isEmpty():
                drawTextPanel(draw.writer, content.lines[index].toSlice(), placement, style)

            default:
                break
            }
        }
    }
}

private func hudTextHeight(size: f32)->f32 => Math.ceil(Math.max(size, measureText("M", {size: size, padding: 0}).y))

private func drawTextPanel(writer: *Writer, lines: [..] const HudLine, placement: HudPanelPlacement, style: HudStyle)
{
    let size       = style.size
    let textHeight = hudTextHeight(size)
    let rowHeight  = textHeight + style.gap
    let textRoom   = placement.width - style.padding.x * 2
    let bodyRoom   = placement.height - style.padding.y * 2
    if textRoom < measureText("...", {size: size, padding: 0}).x or bodyRoom < textHeight
    {
        return
    }

    let count   = Math.min(lines.count, cast(u64, Math.floor((bodyRoom + style.gap) / rowHeight)))
    let visible = lines[lines.count - count until lines.count]
    var textWidth: f32
    for ref line in visible
    {
        textWidth = Math.max(textWidth, measureHudRuns(line.runs.toSlice(), size).x)
    }

    if textWidth <= 0
    {
        return
    }

    textWidth = Math.min(textRoom, textWidth)
    let bodyHeight = cast(f32, count) * rowHeight - style.gap
    let bounds     = placement.bounds(textWidth + style.padding.x * 2, bodyHeight + style.padding.y * 2)
    writer.screenRoundedRect(bounds.x, bounds.y, bounds.width, bounds.height, style.radius, style.veil)
    let x   = bounds.x + style.padding.x
    var y   = bounds.y + style.padding.y
    let top = placement.isTop()
    for i in visible.count
    {
        let line = ref visible[top ? visible.count - 1 - i : i]
        let ink  = line.fresh ? style.ink : style.softInk
        drawHudRuns(writer, line.runs.toSlice(), {x, y}, textWidth, size, ink)
        y += rowHeight
    }
}

// Draws the title of the badges and its link, then one panel per badge, down from the top left.
private func keyCapsWidth(shortcut: string, size, gap: f32)->f32
{
    let style = TextStyle{size: size, padding: 0}
    let inset = size * 0.35
    var width = 0_f32
    for key in Tokenize.split(shortcut, ' '_u8) where key.count
    {
        width += measureText(key, style).x + inset * 2
        width += gap
    }

    return Math.max(0, width - gap)
}

private func drawKeyCaps(writer: *Writer, shortcut: string, x, y, height, size, gap: f32, style: HudStyle)->f32
{
    let textStyle = TextStyle{size: size, padding: 0}
    let inset     = size * 0.35
    let keyHeight = Math.min(height, hudTextHeight(size) + size * 0.4)
    let top       = y + (height - keyHeight) * 0.5
    var left      = x
    for key in Tokenize.split(shortcut, ' '_u8) where key.count
    {
        let label = key[key.count - 1] == ',' ? key[until key.count - 1] : key
        let width = measureText(label, textStyle).x + inset * 2
        writer.screenRoundedRect(left, top, width, keyHeight, Math.min(style.radius * 0.55, keyHeight * 0.25),
                                 fadedInk(style.accent, 0.18))
        writer.screenText(left + inset, y + (height - hudTextHeight(size)) * 0.5, label,
                          {size: size, color: style.accent, padding: 0})
        left += width + gap
    }

    return Math.max(0, left - x - gap)
}

private func drawBadgePanel(draw: *HudDraw, badges: *const HudBadges, placement: HudPanelPlacement)
{
    let style      = draw.style
    let size       = style.size
    let padX       = style.padding.x
    let padY       = style.padding.y
    let textHeight = hudTextHeight(size)
    let rowHeight  = textHeight + padY * 2
    let markSize   = textHeight + padY
    let dot        = Math.round(size * 0.5)
    let bottom     = placement.edge.y + placement.height
    var y          = placement.edge.y

    // The title reads on its own panel, the link after it.
    let showReset  = badges.items.count > 1 and not badges.reset.isEmpty()
    let titleStyle = TextStyle{size: size, padding: 0}
    let titleWidth = measureText(badges.title, titleStyle).x
    let resetWidth = showReset ? measureText(badges.reset, titleStyle).x : 0
    if not badges.title.isEmpty() or showReset
    {
        let width  = Math.min(placement.width, titleWidth + (showReset ? style.gap * 3 + resetWidth : 0) + padX * 2)
        let bounds = placement.bounds(width, rowHeight)
        draw.writer.screenRoundedRect(bounds.x, y, bounds.width, rowHeight, style.radius, style.veil)
        let titleRuns: [1] HudRun = [{String.from(badges.title)}]
        drawHudRuns(draw.writer, titleRuns, {bounds.x + padX, y + padY}, Math.max(0, bounds.width - padX * 2 - resetWidth), size, style.softInk)
        if showReset
        {
            let link = Rectangle{bounds.right() - padX - resetWidth, y, resetWidth, rowHeight}
            let ink  = draw.hovers(link) ? style.ink : style.accent
            draw.writer.screenText(link.x, y + padY, badges.reset, {size: size, color: ink, padding: 0})
            if draw.areas
            {
                draw.areas.add({link, HudTarget{kind: .ResetBadges}})
            }
        }

        y += rowHeight + style.gap
    }

    for badge in badges.items
    {
        if y + rowHeight > bottom
        {
            break
        }

        let valueWidth = badge.value.isEmpty() ? 0 : measureText(badge.value, titleStyle).x + style.gap
        let shortcutWidth = badge.shortcut.isEmpty() ? 0 : keyCapsWidth(badge.shortcut, size, style.gap * 0.6) + style.gap
        let markRoom   = badge.dismissible ? markSize + style.gap * 0.5 : 0
        let labelWidth = measureText(badge.label, titleStyle).x
        let content    = dot + style.gap * 1.5 + labelWidth + valueWidth + shortcutWidth + markRoom
        let width      = Math.min(placement.width, content + padX * 2 - (badge.dismissible ? padX * 0.6 : 0))
        let bounds     = placement.bounds(width, rowHeight)
        draw.writer.screenRoundedRect(bounds.x, y, bounds.width, rowHeight, style.radius, style.veil)

        let tone = badge.tone == .Inspection ? style.accent : style.softInk
        draw.writer.screenRoundedRect(bounds.x + padX, y + (rowHeight - dot) * 0.5, dot, dot, dot * 0.5, tone)
        let textX    = bounds.x + padX + dot + style.gap * 1.5
        let markX    = bounds.right() - (badge.dismissible ? padX * 0.4 + markSize : padX)
        let textRoom = Math.max(0, markX - (badge.dismissible ? style.gap * 0.5 : 0) - textX)
        let labelRuns: [1] HudRun = [{String.from(badge.label)}]
        let labelRoom = Math.max(0, textRoom - valueWidth - shortcutWidth)
        drawHudRuns(draw.writer, labelRuns, {textX, y + padY}, labelRoom, size, style.ink)
        let labelShown = Math.min(labelWidth, labelRoom)
        if valueWidth > 0 and textRoom > valueWidth + shortcutWidth
        {
            let valueRuns: [1] HudRun = [{String.from(badge.value)}]
            drawHudRuns(draw.writer, valueRuns, {textX + labelShown + style.gap, y + padY}, valueWidth - style.gap, size, style.softInk)
        }

        if shortcutWidth > 0 and textRoom > shortcutWidth
        {
            let shortcutX = textX + labelShown + (valueWidth > 0 ? valueWidth : style.gap)
            discard drawKeyCaps(draw.writer, badge.shortcut, shortcutX, y, rowHeight, size, style.gap * 0.6, style)
        }

        if badge.dismissible
        {
            draw.closeMark({markX, y + (rowHeight - markSize) * 0.5, markSize, markSize}, HudTarget{kind: .Badge, key: badge.key}, 1)
        }

        y += rowHeight + style.gap
    }
}

// Draws the top-right panel: the warnings of the exceeded budgets, each a band on the ground of its
// severity, larger than the other text so that it is seen at once, then the heading and one row per
// reading, with its icon and category on the left and its value aligned to the right, as in the log.
//
// The bands are drawn over the readings, which make room for them while they fade in.
private func drawStatsPanel(draw: *HudDraw, content: *const HudContent, placement: HudPanelPlacement, panel: *HudWarningPanel)
    where ends any Array!{HudArea}.buffer
    where ends panel.rows
{
    let writer        = draw.writer
    let style         = draw.style
    let lines         = content.lines[cast(u32, HudAnchor.TopRight)].toSlice()
    let warnings      = content.warnings.toSlice()
    let size          = style.size
    let padX          = style.padding.x * 0.75
    let padY          = style.padding.y * 0.75
    let textHeight    = hudTextHeight(size)
    let rowHeight     = textHeight + style.gap
    let bandSize      = size * 1.15
    let bandText      = hudTextHeight(bandSize)
    let bandPadX      = padX * 1.25
    let bandPadY      = padY * 1.1
    let bandHeight    = bandText + bandPadY * 2
    let ellipsisWidth = measureText("...", {size: size, padding: 0}).x
    let bandChrome    = bandPadX * 2 + bandText + style.gap * 1.5
    if placement.height < bandHeight
    {
        panel.clear(draw.now)
        return
    }

    // The panel stands above the log: the same width lines their edges up.
    let inset = lines.count == 0 ? 0.0_f32 : style.gap
    let width = Math.min(placement.width, style.logWidth)
    if width < bandChrome + ellipsisWidth
    {
        panel.clear(draw.now)
        return
    }

    // The bands come first and keep their room; the readings take what is left.
    let bandRoom = placement.height - inset * 2 + style.gap
    let bands    = Math.min(warnings.count, cast(u64, Math.floor(Math.max(0, bandRoom) / (bandHeight + style.gap))))
    var bandsBlock = cast(f32, bands) * (bandHeight + style.gap)
    if bands != 0
    {
        bandsBlock += inset * 2 - style.gap
    }

    let heading    = content.heading.toString()
    let headHeight = heading.count ? textHeight + style.gap * 1.5 : 0.0_f32
    let listRoom   = placement.height - bandsBlock - padY * 2 - headHeight
    let slots      = listRoom >= textHeight ? cast(u64, Math.floor((listRoom + style.gap) / rowHeight)) : 0
    let rows       = Math.min(lines.count, slots)
    panel.advance(warnings[0 until bands], bandHeight + style.gap, bandsBlock, draw.now)
    draw.animating = draw.animating or panel.moving
    if rows == 0 and not panel.isVisible()
    {
        return
    }

    let listHeight = rows != 0 ? padY * 2 + headHeight + cast(f32, rows) * rowHeight - style.gap : 0.0_f32
    let bounds     = placement.bounds(width, panel.height + listHeight)
    if rows != 0
    {
        writer.screenRoundedRect(bounds.x, bounds.y, bounds.width, bounds.height, style.radius, style.veil)
    }

    if rows != 0
    {
        drawReadings(writer, content.heading, lines[0 until rows], {bounds.x + padX, bounds.y + panel.height + padY, width - padX * 2, headHeight}, style)
    }

    // A band that leaves fades behind those that take its place.
    for shown in [false, true]
    {
        for ref row in panel.rows where row.visible == shown
        {
            drawWarningBand(draw, row, {bounds.x + inset, bounds.y + inset + row.top, width - inset * 2, bandHeight}, {bandPadX, bandPadY}, bandSize)
        }
    }
}

// Draws a warning on the ground of its severity: its icon, its text, and a close mark unless it is an error.
private func drawWarningBand(draw: *HudDraw, row: *const HudWarningRow, band: Rectangle, padding: Vector2, size: f32)
    where ends any Array!{HudArea}.buffer
{
    let style      = draw.style
    let warning    = ref row.warning
    let isError    = warning.severity == .Error
    let textHeight = hudTextHeight(size)
    let textInset  = padding.x + textHeight + style.gap * 1.5
    let room       = Math.max(0, band.width - textInset - padding.x - (isError ? 0 : textHeight + style.gap))
    let icon       = warning.icon != .None ? warning.icon : isError ? HudIcon.Error : HudIcon.Warning
    let ground     = isError ? style.errorGround : style.warningGround
    let ink        = fadedInk(style.warningInk, row.opacity)
    draw.writer.screenRoundedRect(band.x, band.y, band.width, band.height, style.radius, fadedInk(ground, row.opacity))
    draw.writer.screenIcon(band.x + padding.x, band.y + padding.y, icon, textHeight, ink)
    drawWarningText(draw, warning, {band.x + textInset, band.y + padding.y}, room, size, ink)

    // An error stays: it cannot be closed.
    if not isError
    {
        let target = HudTarget{kind: .Warning, key: warning.key}
        draw.closeMark({band.right() - padding.x * 0.5 - textHeight, band.y + padding.y, textHeight, textHeight}, target, row.opacity, row.visible)
    }
}

// Draws the heading, when `place` gives it a height, then one row per reading down from it.
private func drawReadings(writer: *Writer, heading: string, lines: [..] const HudLine, place: Rectangle, style: HudStyle)
{
    let size          = style.size
    let textHeight    = hudTextHeight(size)
    let iconSize      = Math.min(textHeight, size + style.padding.y * 0.375)
    let ellipsisWidth = measureText("...", {size: size, padding: 0}).x
    let left          = place.x
    let right         = place.right()
    var y             = place.y
    if place.height > 0
    {
        let title: [1] HudRun = [{String.from(heading), .Bold}]
        drawHudRuns(writer, title, {left, y}, place.width, size, style.ink)
        y += place.height
    }

    let categoryX     = left + iconSize + style.gap
    let textSpace     = right - categoryX
    let categoryWidth = Math.min(size * 7.5, Math.min(textSpace * 0.40, textSpace - style.gap - ellipsisWidth))
    let showCategory  = categoryWidth >= ellipsisWidth
    let valueX        = showCategory ? categoryX + categoryWidth + style.gap : categoryX
    for ref line in lines
    {
        let icon = line.icon == .None ? HudIcon.Message : line.icon
        writer.screenIcon(left, y + (textHeight - iconSize) * 0.5, icon, iconSize, hudIconColor(icon))
        if showCategory
        {
            let category: [1] HudRun = [{line.category, .Regular}]
            drawHudRuns(writer, category, {categoryX, y}, categoryWidth, size, style.softInk)
        }

        drawHudRunsRight(writer, line.runs.toSlice(), {valueX, y}, right - valueX, size, style.ink)
        y += textHeight + style.gap
    }
}

// A warning of the top-right panel, as the last frame drew it.
struct HudWarningRow
{
    warning: HudWarning
    top:     f32     // Distance under the first band.
    opacity: f32
    visible: bool     // Whether the warning still holds; otherwise it fades away.
}

// Animation state of the warnings at the top right. Only the emitter accesses it.
struct HudWarningPanel
{
    rows:    Array!{HudWarningRow}
    height:  f32     // Room the bands take above the readings.
    updated: u64
    moving:  bool     // Whether the next frame differs from the last one.
}

impl HudWarningPanel
{
    mtd const isVisible()->bool => not .rows.isEmpty()

    mtd clear(now: u64)
        where ends .rows
    {
        .rows.clear()
        .height  = 0
        .moving  = false
        .updated = now
    }

    // Brings the bands of `warnings`, `step` pixels apart, closer to their place, and their block to `height`.
    //
    // The first frame of a HUD shows them settled. A long time between two frames, as when the view
    // stood still, does not skip the animation.
    mtd advance(warnings: [..] const HudWarning, step, height: f32, now: u64)
        where ends .rows
    {
        const LongestStepMs = 100_u64
        let first   = .updated == 0
        let elapsed = cast(f32, Math.min(now - Math.min(now, .updated), LongestStepMs))
        let motion  = first ? 1.0_f32 : 1 - Math.exp(-elapsed / 70)
        let fade    = first ? 1.0_f32 : elapsed / cast(f32, HudLogFadeMs)
        .updated = Math.max(now, 1_u64)
        .moving  = false
        for ref row in .rows
        {
            row.visible = false
        }

        for ref warning, index in warnings
        {
            let target = cast(f32, index) * step
            var found  = false
            for ref row in .rows where row.warning.key == warning.key
            {
                row.warning = deref warning
                row.visible = true
                row.top     = .approach(row.top, target, motion)
                row.opacity = Math.min(1, row.opacity + fade)
                .moving     = .moving or row.opacity < 1
                found       = true
                break
            }

            if not found
            {
                .rows.add({warning: deref warning, top: target, opacity: Math.min(1, fade), visible: true})
                .moving = .moving or fade < 1
            }
        }

        for index in reversed(.rows.count) where not .rows[index].visible
        {
            let row = ref .rows[index]
            row.opacity = Math.max(0, row.opacity - fade)
            .moving     = true
            if row.opacity == 0
            {
                .rows.removeAtOrdered(index)
            }
        }

        .height = .approach(.height, height, motion)
    }

    // Returns `value` moved toward `target`, which it reaches within half a pixel.
    private mtd approach(value, target, motion: f32)->f32
    {
        let next = Math.lerp(value, target, motion)
        if Math.abs(next - target) < 0.5
        {
            return target
        }

        .moving = true
        return next
    }
}

private struct HudLogPanelRow
{
    line:      HudLine
    slot:      f32     // Rows of text below it, up from the bottom of the log.
    span:      u64 = 1 // Rows of text it takes; a long message wraps on several.
    opacity:   f32
    holdUntil: u64
    visible:   bool     // Whether this row still has a place in the log.
}

// Animation state for the bottom-right log. Only the emitter accesses it.
struct HudLogPanel
{
    rows:    Array!{HudLogPanelRow}
    updated: u64
    height:  f32
    footer:  f32     // Visibility of the hidden-line count.
    hidden:  u64
}

impl HudLogPanel
{
    mtd const isVisible()->bool => .rows.count != 0 or .footer > 0

    mtd draw(draw: *HudDraw, lines: [..] const HudLine, groups: [..] const HudGroup, placement: HudPanelPlacement)
        where ends .rows
        where ends any Array!{HudArea}.buffer
    {
        let style         = draw.style
        let now           = draw.now
        let writer        = draw.writer
        let width         = Math.min(placement.width, style.logWidth)
        let size          = style.size
        let padX          = style.padding.x
        let padY          = style.padding.y
        let textHeight    = hudTextHeight(size)
        let rowHeight     = textHeight + style.gap
        let iconSize      = Math.min(textHeight, size + padY * 0.5)
        let ellipsisWidth = measureText("...", {size: size, padding: 0}).x
        if width < padX * 2 + iconSize + style.gap + ellipsisWidth or placement.height - padY * 2 < textHeight
        {
            .rows.clear()
            .height = 0
            .footer = 0
            return
        }

        // Groups take the bottom of the panel; messages share the room left above them.
        let groupsHeight = Math.min(hudGroupsHeight(groups, style, textHeight), placement.height - padY * 2)
        let separator    = groupsHeight > 0 ? style.gap * 2 : 0
        let bodyRoom     = placement.height - padY * 2 - groupsHeight - separator
        let slots        = bodyRoom >= textHeight ? cast(u64, Math.floor((bodyRoom + style.gap) / rowHeight)) : 0
        let categoryX     = padX + iconSize + style.gap
        let textSpace     = width - padX - categoryX
        let categoryWidth = Math.min(size * 7.5, Math.min(textSpace * 0.40, textSpace - style.gap - ellipsisWidth))
        let showCategory  = categoryWidth >= ellipsisWidth
        let messageX      = showCategory ? categoryX + categoryWidth + style.gap : categoryX
        let markSize      = textHeight
        let elapsed = .updated ? cast(f32, now - .updated) : 280.0_f32
        .updated = now
        let motion = 1 - Math.exp(-elapsed / 55)
        let fade   = Math.min(elapsed / cast(f32, HudLogFadeMs), 1)
        // A message that does not fit its column wraps, up to three rows.
        var spans: Array!{u64}
        var needed: u64
        for ref line in lines
        {
            let room    = width - padX - messageX - (line.closable ? markSize + style.gap : 0)
            let wrapped = wrapHudRuns(line.runs.toSlice(), room, size, Math.min(3_u64, Math.max(1_u64, slots)))
            spans.add(wrapped.count)
            needed += wrapped.count
        }

        // Keep one row for the count of hidden lines when some stay out.
        var room = slots
        if slots > 1 and (needed > slots or lines.count > Hud.MaxLines)
        {
            room = slots - 1
        }

        for ref span in spans
        {
            deref span = Math.min(deref span, Math.max(1_u64, room))
        }

        let visible = .updateRows(lines, spans.toSlice(), room, now, motion, fade)
        let hidden  = lines.count - visible

        if slots <= 1
        {
            .footer = 0
        }
        else if hidden
        {
            .hidden = hidden
            .footer = Math.min(1, .footer + fade)
        }
        else
        {
            .footer = Math.max(0, .footer - fade)
        }

        var rows: f32
        var opacity = .footer
        for group in groups
        {
            opacity = Math.max(opacity, hudGroupOpacity(group))
        }

        for row in .rows
        {
            rows    = Math.max(rows, row.slot + cast(f32, row.span))
            opacity = Math.max(opacity, row.opacity)
        }

        if opacity <= 0
        {
            .height = 0
            return
        }

        let footerHeight   = .footer * rowHeight
        let bodyHeight     = Math.max(0, Math.min(rows * rowHeight, bodyRoom + style.gap - footerHeight))
        let messagesHeight = bodyHeight + footerHeight
        let between        = messagesHeight > 0 ? separator : 0
        let targetHeight   = padY * 2 + messagesHeight - (messagesHeight > 0 ? style.gap : 0) + between + groupsHeight
        .height = Math.min(placement.height, Math.max(targetHeight, Math.lerp(.height, targetHeight, motion)))
        let bounds = placement.bounds(width, .height)
        writer.screenRoundedRect(bounds.x, bounds.y, bounds.width, bounds.height, style.radius, fadedInk(style.veil, opacity))

        let left       = bounds.x + padX
        let textRight  = bounds.right() - padX
        let groupsTop  = bounds.bottom() - padY - groupsHeight
        let messagesAt = groupsTop - between
        if groupsHeight > 0
        {
            drawHudGroups(draw, groups, {left, groupsTop, textRight - left, groupsHeight}, textHeight)
            if messagesHeight > 0
            {
                writer.screenRect(left, groupsTop - style.gap - 1, textRight - left, 1, fadedInk(style.track, opacity))
            }
        }

        let rowsBottom    = messagesAt + style.gap - footerHeight

        // Departing rows fade behind the live ones to keep the newest text readable.
        for visibleRows in [false, true]
        {
            for ref row in .rows where row.visible == visibleRows
            {
                let top = rowsBottom - (row.slot + cast(f32, row.span)) * rowHeight
                if top < rowsBottom - bodyHeight - 0.01
                {
                    continue
                }

                let icon     = row.line.icon == .None ? HudIcon.Message : row.line.icon
                let grounded = row.line.ground != .None
                if grounded
                {
                    // The ground reaches halfway to the next rows, and into the padding of the panel.
                    let margin = Math.min(padX, style.gap * 1.5)
                    let height = cast(f32, row.span) * rowHeight
                    writer.screenRoundedRect(left - margin, top - style.gap * 0.5, textRight - left + margin * 2, height, style.radius, fadedInk(hudGroundColor(row.line.ground, style), row.opacity))
                }

                let iconInk = grounded ? style.warningInk : hudIconColor(icon)
                writer.screenIcon(left, top + (textHeight - iconSize) * 0.5, icon, iconSize, fadedInk(iconInk, row.opacity))
                var messageRight = textRight
                if row.line.closable
                {
                    messageRight -= markSize + style.gap
                    let target = HudTarget{kind: .Message, key: row.line.key, id: row.line.id}
                    draw.closeMark({textRight - markSize, top, markSize, markSize}, target, row.visible ? row.opacity : 0)
                }

                // A short value on one row leaves its room to the category.
                var start = bounds.x + messageX
                if showCategory
                {
                    let category: string = row.line.category.isEmpty() ? "Log" : row.line.category.toString()
                    var width            = categoryWidth
                    if row.span == 1
                    {
                        var value = 0.0_f32
                        for ref run in row.line.runs
                        {
                            value += measureText(run.text, {size: size, padding: 0, face: run.face}).x
                        }

                        let needed = measureText(category, {size: size, padding: 0}).x
                        width = Math.max(width, Math.min(Math.ceil(needed), messageRight - value - style.gap - bounds.x - categoryX))
                        start = bounds.x + categoryX + width + style.gap
                    }

                    let runs: [1] HudRun = [{String.from(category)}]
                    drawHudRuns(writer, runs, {bounds.x + categoryX, top}, width, size, fadedInk(grounded ? style.warningInk : style.softInk, row.opacity))
                }

                let ink   = grounded ? style.warningInk : row.line.fresh ? style.ink : style.softInk
                let inked = fadedInk(ink, row.opacity)
                let wrapped = wrapHudRuns(row.line.runs.toSlice(), messageRight - start, size, row.span)
                if wrapped.count <= 1
                {
                    drawHudRunsRight(writer, row.line.runs.toSlice(), {start, top}, messageRight - start, size, inked)
                    continue
                }

                for index in wrapped.count
                {
                    let runs: [1] HudRun = [{String.from(wrapped.lines[index]), row.line.runs[0].face}]
                    drawHudRuns(writer, runs, {start, top + cast(f32, index) * rowHeight}, messageRight - start, size, inked)
                }
            }
        }

        if .footer > 0
        {
            let text = .hidden == 1 ? String.from("1 hidden line") : Format.toString("% hidden lines", .hidden)
            let runs: [1] HudRun = [{text, .Italic}]
            drawHudRuns(writer, runs, {left, messagesAt - textHeight}, textRight - left, size, fadedInk(style.softInk, .footer))
        }
    }

    // Places the lines that fit `room` rows of text, `spans` rows each, and returns their count.
    private mtd updateRows(lines: [..] const HudLine, spans: [..] const u64, room, now: u64, motion, fade: f32)->u64
    {
        var selected: [Hud.MaxLines] u64
        var count:    u64
        var used:     u64
        for ref row in .rows
        {
            if row.visible and now < row.holdUntil and count < Hud.MaxLines
            {
                for ref line, index in lines where line.id == row.line.id and used + spans[index] <= room
                {
                    selected[count] = index
                    count += 1
                    used  += spans[index]
                    break
                }
            }

            row.visible = false
        }

        // Fill unprotected rows with recent messages, then lay them out in arrival order.
        while count < Math.min(lines.count, cast(u64, Hud.MaxLines))
        {
            let picked = selected[0 until count]
            var latest: u64
            var next:   u64
            for ref line, index in lines where line.serial > latest and not Slice.contains(picked, index)
            {
                latest = line.serial
                next   = index
            }

            if used + spans[next] > room
            {
                break
            }

            selected[count] = next
            count += 1
            used  += spans[next]
        }

        var slot = 0_u64
        for index in reversed(lines.count) where Slice.contains(selected[0 until count], index)
        {
            let line   = ref lines[index]
            let span   = spans[index]
            let target = cast(f32, slot)
            slot += span
            if let row = .find(line.id)
            {
                row.visible = true
                row.span    = span
                row.slot    = Math.lerp(row.slot, target, motion)
                row.opacity = Math.min(1, row.opacity + fade)
                if row.line.serial != line.serial or row.line.fresh != line.fresh
                {
                    row.line = deref line
                }
            }
            else
            {
                .rows.add({line: deref line, slot: target, span: span, opacity: Math.clamp(fade, 0.35, 0.6),
                           holdUntil: now + HudLogFadeMs + HudLogHoldMs, visible: true})
            }
        }

        for index in reversed(.rows.count) where not .rows[index].visible
        {
            let row = ref .rows[index]
            row.opacity = Math.max(0, row.opacity - fade)
            if row.opacity == 0
            {
                .rows.removeAtOrdered(index)
            }
        }

        return count
    }

    private mtd find(id: u64)->maybe *HudLogPanelRow
    {
        for ref row in .rows where row.line.id == id
        {
            return row
        }

        return null
    }
}

private func fadedInk(color: Vector4, opacity: f32)->Vector4 => {color.x, color.y, color.z, color.w * opacity}

private func hudGroupOpacity(group: *const HudGroup)->f32
{
    var opacity = group.rows.isEmpty() ? 1.0_f32 : 0
    for row in group.rows
    {
        opacity = Math.max(opacity, row.opacity)
    }

    return opacity
}

private func hudGroundColor(ground: HudGround, style: HudStyle)->Vector4
{
    switch #complete ground
    {
    case .None:    return {}
    case .Warning: return style.warningGround
    case .Error:   return style.errorGround
    case .Capture: return style.captureGround
    }
}

private func hudIconColor(icon: HudIcon)->Vector4
{
    switch #complete icon
    {
    case .Shaders:     return {0.42, 0.68, 0.96, 1}
    case .Meshes:      return {0.76, 0.60, 0.92, 1}
    case .Textures:    return {0.39, 0.81, 0.80, 1}
    case .Environment: return {0.95, 0.76, 0.48, 1}
    case .Ready:       return {0.50, 0.86, 0.64, 1}
    case .VideoMemory, .Storage: return {0.94, 0.75, 0.25, 1}
    case .Timing, .Processor, .Graphics: return {0.50, 0.71, 0.96, 1}
    case .Materials:   return {0.76, 0.60, 0.92, 1}
    case .Memory:      return {0.94, 0.75, 0.25, 1}
    case .Resolution:  return {0.50, 0.71, 0.96, 1}
    case .Warning:     return {1, 0.73, 0.32, 1}
    case .Error:       return {1, 0.53, 0.51, 1}
    case .None, .Message, .Close: return {0.75, 0.79, 0.84, 1}
    }
}

// The lines of a text wrapped to a width, views of the text.
private struct HudWrap
{
    lines: [HudWrapLines] string = ["", "", "", ""]
    count: u64                   = 1
}

private const HudWrapLines = 4_u64

// Breaks `text` between words into at most `limit` lines of `width` pixels. A word wider than a
// line breaks anywhere, and the last line keeps the rest, which its drawing cuts with an ellipsis.
private func wrapHudText(text: string, width, size: f32, face: TextFace, limit: u64)->HudWrap
{
    var result = HudWrap{}
    var rest   = text
    let most   = Math.min(Math.max(limit, 1_u64), HudWrapLines)
    let style  = TextStyle{size: size, padding: 0, face: face}
    while result.count < most and measureText(rest, style).x > width
    {
        let fit = fitTextPrefix(rest, width, style)
        if not fit.count
        {
            break
        }

        var cut = fit.count
        if rest[cut] != ' '
        {
            for index in reversed(fit.count) where rest[index] == ' ' and index
            {
                cut = index
                break
            }
        }

        result.lines[result.count - 1] = rest[0 until cut]
        rest = rest[cut until rest.count]
        while rest.count and rest[0] == ' '
        {
            rest = rest[1 until rest.count]
        }

        if not rest.count
        {
            return result
        }

        result.count += 1
    }

    result.lines[result.count - 1] = rest
    return result
}

// Wraps the text of a line of one face. A line of several faces, such as a reading with a bold
// part, keeps one row.
private func wrapHudRuns(runs: [..] const HudRun, width, size: f32, limit: u64)->HudWrap
{
    if runs.count != 1
    {
        return {}
    }

    return wrapHudText(runs[0].text, width, size, runs[0].face, limit)
}

private func measureHudRuns(runs: [..] const HudRun, size: f32)->Vector2
{
    var result: Vector2
    for run in runs
    {
        let box = measureText(run.text, {size: size, padding: 0, face: run.face})
        result.x += box.x
        result.y = Math.max(result.y, box.y)
    }

    return result
}

private func drawHudRuns(writer: *Writer, runs: [..] const HudRun, origin: Vector2, width, size: f32, color: Vector4)
{
    let ellipsis = "..."
    let dots     = measureText(ellipsis, {size: size, padding: 0}).x
    let clipped  = measureHudRuns(runs, size).x > width
    if clipped and width < dots
    {
        return
    }

    var remaining = clipped ? width - dots : width
    var x         = origin.x
    for run in runs
    {
        let style = TextStyle{size: size, color: color, padding: 0, face: run.face}
        let text  = clipped ? fitTextPrefix(run.text, remaining, style) : run.text.toString()
        writer.screenText(x, origin.y, text, style)
        let advance = measureText(text, style).x
        x         += advance
        remaining -= advance
        if text.count < run.text.length
        {
            break
        }
    }

    if clipped
    {
        writer.screenText(x, origin.y, ellipsis, {size: size, color: color, padding: 0})
    }
}

// How long a warning too long for its line scrolls before it rests, cut with an ellipsis. Without an
// end, one long warning would keep a view that stands still drawing.
const WarningScrollMs = 30_000_u64

// Returns how far a line that exceeds its room by `excess` pixels has scrolled after `elapsed` milliseconds:
// it holds, moves to its end at `speed` pixels per second, holds again and moves back.
private func scrollOffset(elapsed: u64, excess, speed: f32)->f32
{
    const HoldMs = 1500.0_f32
    let travel = excess / Math.max(speed, 1) * 1000
    let phase  = cast(f32, elapsed % Math.max(cast(u64, (HoldMs + travel) * 2), 1))
    return phase < HoldMs + travel ? Math.clamp((phase - HoldMs) / travel, 0, 1) * excess : (1 - Math.clamp((phase - HoldMs * 2 - travel) / travel, 0, 1)) * excess
}

// Draws the text of `warning` on one line of `width` pixels, and scrolls it when it is longer.
//
// The characters fade out across the edges: the overlay has no clip rectangle to cut them.
private func drawWarningText(draw: *HudDraw, warning: *const HudWarning, origin: Vector2, width, size: f32, ink: Vector4)
{
    let style   = TextStyle{size: size, color: ink, padding: 0, face: .Bold}
    let text    = warning.text.toString()
    let excess  = measureText(text, style).x - width
    let elapsed = draw.now - Math.min(draw.now, warning.shownAt)
    if excess <= 0 or elapsed >= WarningScrollMs
    {
        let runs: [1] HudRun = [{warning.text, .Bold}]
        drawHudRuns(draw.writer, runs, origin, width, size, style.color)
        return
    }

    draw.animating = true
    var x     = -scrollOffset(elapsed, excess, size * 4)
    var start = 0_u64
    while start < text.count
    {
        var next = start + 1
        while next < text.count and (text[next] & 0xC0) == 0x80
        {
            next += 1
        }

        let glyph   = text[start until next]
        let advance = measureText(glyph, style).x
        let inside  = Math.min(x + advance, width - x) / Math.max(advance, 1)
        if inside > 0
        {
            var faded = style
            faded.color = fadedInk(style.color, Math.min(inside, 1))
            draw.writer.screenText(origin.x + x, origin.y, glyph, faded)
        }

        x     += advance
        start = next
    }
}

// Draws `runs` against the right edge of the `width` pixels from `origin`, or from `origin` when
// they need more room than that.
private func drawHudRunsRight(writer: *Writer, runs: [..] const HudRun, origin: Vector2, width, size: f32, color: Vector4)
{
    let extent = measureHudRuns(runs, size).x
    let x      = extent < width ? origin.x + width - extent : origin.x
    drawHudRuns(writer, runs, {x, origin.y}, Math.min(width, extent + 1), size, color)
}

// Pixels of the bar under a row of a group.
private func hudBarHeight(style: HudStyle)->f32 => Math.max(2, Math.round(style.size * 0.25))

// Height of a row of a group: its text, then its bar.
private func hudGroupRowHeight(style: HudStyle, textHeight: f32)->f32 => textHeight + style.gap * 0.75 + hudBarHeight(style) + style.gap * 1.5

// Height of the groups of the log, a header and its rows each, apart by twice the row gap.
private func hudGroupsHeight(groups: [..] const HudGroup, style: HudStyle, textHeight: f32)->f32
{
    var result: f32
    for group, index in groups
    {
        if index
        {
            result += style.gap * 2
        }

        result += textHeight + style.gap * 1.5 + cast(f32, group.rows.count) * hudGroupRowHeight(style, textHeight)
    }

    return Math.max(0, result - style.gap * 1.5)
}

// Draws each group in `bounds`: its title, time and counts, then one row and bar per kind of work.
private func drawHudGroups(draw: *HudDraw, groups: [..] const HudGroup, bounds: Rectangle, textHeight: f32)
{
    let style  = draw.style
    let writer = draw.writer
    let size   = style.size
    let bar    = hudBarHeight(style)
    let right  = bounds.right()
    var y      = bounds.y
    for group, index in groups
    {
        if index
        {
            y += style.gap * 2
        }

        if y + textHeight > bounds.bottom()
        {
            break
        }

        var done, total: u64
        for ref row in group.rows
        {
            done  += row.progress.done
            total += hudProgressTotal(row.progress)
        }

        let end               = group.finishedAt ? Math.min(draw.now, group.finishedAt) : draw.now
        let seconds           = cast(f32, end - Math.min(end, group.openedAt)) / 1000
        let headerOpacity     = hudGroupOpacity(group)
        let count             = Format.toString("% / %", done, total)
        let counted           = measureText(count, {size: size, padding: 0}).x
        let title: [1] HudRun = [{String.from(group.title), .Bold}]
        let time:  [1] HudRun = [{Format.toString("  %{f1} s", seconds)}]
        let headerWidth       = Math.max(0, bounds.width - counted - style.gap)
        let titleWidth        = measureHudRuns(title, size).x
        drawHudRuns(writer, title, {bounds.x, y}, headerWidth, size, fadedInk(style.ink, headerOpacity))
        if titleWidth < headerWidth
        {
            drawHudRuns(writer, time, {bounds.x + titleWidth, y}, headerWidth - titleWidth, size, fadedInk(style.faintInk, headerOpacity))
        }

        writer.screenText(right - counted, y, count, {size: size, color: fadedInk(style.ink, headerOpacity), padding: 0})
        y += textHeight + style.gap * 1.5

        let rowHeight = hudGroupRowHeight(style, textHeight)
        var activeRows: u32
        for ref row in group.rows where not row.finishedAt
        {
            activeRows += 1
        }

        for ref row in group.rows
        {
            let room = bounds.bottom() - y + style.gap * 1.5
            if room < rowHeight
            {
                break
            }

            if row.finishedAt and room < rowHeight * cast(f32, activeRows + 1)
            {
                continue
            }

            if not row.finishedAt
            {
                activeRows -= 1
            }

            let progress = row.progress
            let rowTotal = hudProgressTotal(progress)
            let finished = progress.active == 0 and progress.done + progress.failed >= rowTotal
            let opacity  = row.opacity * (finished and not progress.failed ? 0.55_f32 : 1)
            let amount   = Format.toString(progress.active ? " / % / %" : "% / %", progress.done, rowTotal)
            var countX   = right - measureText(amount, {size: size, padding: 0}).x
            writer.screenText(countX, y, amount, {size: size, color: fadedInk(style.ink, opacity), padding: 0})
            if progress.active
            {
                let active = Format.toString("x%", progress.active)
                countX -= measureText(active, {size: size, padding: 0}).x
                writer.screenText(countX, y, active, {size: size, color: fadedInk(style.accent, opacity), padding: 0})
            }

            // The color of the bar tells the failed units from the others, as for those in progress.
            if progress.failed
            {
                let separator = " / "
                countX -= measureText(separator, {size: size, padding: 0}).x
                writer.screenText(countX, y, separator, {size: size, color: fadedInk(style.ink, opacity), padding: 0})
                let failed = Format.toString("%", progress.failed)
                countX -= measureText(failed, {size: size, padding: 0}).x
                writer.screenText(countX, y, failed, {size: size, color: fadedInk(hudIconColor(.Error), opacity), padding: 0})
            }

            let labelRoom = Math.max(0, countX - bounds.x - style.gap)
            let labels: [1] HudRun = [{String.from(row.label)}]
            drawHudRuns(writer, labels, {bounds.x, y}, labelRoom, size, fadedInk(style.softInk, opacity))

            // The bar reads done, then in progress, then failed, over the ground of what remains.
            let barY = y + textHeight + style.gap * 0.75
            writer.screenRoundedRect(bounds.x, barY, bounds.width, bar, bar * 0.5, fadedInk(style.track, opacity))
            if rowTotal
            {
                let unit = bounds.width / cast(f32, rowTotal)
                var x    = bounds.x
                let parts: [3] struct {count: u32, color: Vector4} = [
                    {progress.done, style.ink}, {progress.active, style.accent}, {progress.failed, hudIconColor(.Error)}]
                for part in parts where part.count
                {
                    let length = Math.min(cast(f32, part.count) * unit, bounds.right() - x)
                    writer.screenRect(x, barY, length, bar, fadedInk(part.color, opacity))
                    x += length
                }
            }

            y += rowHeight
        }
    }
}

// Returns the units a progress counts, at least the sum of its states.
private func hudProgressTotal(progress: HudProgress)->u32 => Math.max(progress.total, progress.done + progress.active + progress.failed)
