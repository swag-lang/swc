#global namespace DebugDraw
#global internal

using Core, Core.Math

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

func drawHudPanels(writer: *Writer, lines: [..] const Array!{HudLine}, width, height: f32, style: HudStyle, logPanel: *HudLogPanel, now: u64)
{
    let inset      = style.margin
    let freeWidth  = width - inset * 2
    let freeHeight = (height - style.gap) * 0.5 - inset
    if freeWidth <= 0 or freeHeight <= 0 or style.size <= 0
    {
        return
    }

    const Anchors: [HudAnchorCount] HudAnchor = [.TopLeft, .TopCenter, .TopRight, .BottomLeft, .BottomCenter, .BottomRight]
    for row in 2
    {
        let first     = row * 3
        let hasLeft   = not lines[first].isEmpty()
        let hasCenter = not lines[first + 1].isEmpty()
        let hasRight  = not lines[first + 2].isEmpty() or (row == 1 and logPanel.isVisible())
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
            if anchor == .BottomRight
            {
                if hasRight
                {
                    logPanel.draw(writer, lines[index].toSlice(), placement, style, now)
                }
            }
            else if not lines[index].isEmpty()
            {
                drawTextPanel(writer, lines[index].toSlice(), placement, style)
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

private struct HudLogPanelRow
{
    line:    HudLine
    slot:    f32     // Rows measured up from the bottom of the log.
    opacity: f32
    visible: bool     // Whether this row is still among the newest entries.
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

    mtd draw(writer: *Writer, lines: [..] const HudLine, placement: HudPanelPlacement, style: HudStyle, now: u64)
    {
        let width         = Math.min(placement.width, style.logWidth)
        let size          = style.size
        let padX          = style.padding.x
        let padY          = style.padding.y
        let textHeight    = hudTextHeight(size)
        let rowHeight     = textHeight + style.gap
        let bodyRoom      = placement.height - padY * 2
        let iconSize      = Math.min(textHeight, size + padY * 0.5)
        let ellipsisWidth = measureText("...", {size: size, padding: 0}).x
        if width < padX * 2 + iconSize + style.gap + ellipsisWidth or bodyRoom < textHeight
        {
            .rows.clear()
            .height = 0
            .footer = 0
            return
        }

        let slots   = cast(u64, Math.floor((bodyRoom + style.gap) / rowHeight))
        var visible = Math.min(lines.count, Math.min(slots, cast(u64, Hud.MaxLines)))
        if slots > 1 and lines.count > visible
        {
            visible = Math.min(visible, slots - 1)
        }

        let hidden  = lines.count - visible
        let elapsed = .updated ? cast(f32, now - .updated) : 280.0_f32
        .updated = now
        let motion = 1 - Math.exp(-elapsed / 55)
        let fade   = Math.min(elapsed / 220, 1)
        .updateRows(lines, visible, motion, fade)

        if slots == 1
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
        for row in .rows
        {
            rows    = Math.max(rows, row.slot + 1)
            opacity = Math.max(opacity, row.opacity)
        }

        if opacity <= 0
        {
            .height = 0
            return
        }

        let footerHeight = .footer * rowHeight
        let bodyHeight   = Math.min(rows * rowHeight, bodyRoom + style.gap - footerHeight)
        let targetHeight = padY * 2 + bodyHeight + footerHeight - style.gap
        .height = Math.min(placement.height, Math.max(targetHeight, Math.lerp(.height, targetHeight, motion)))
        let bounds = placement.bounds(width, .height)
        writer.screenRoundedRect(bounds.x, bounds.y, bounds.width, bounds.height, style.radius, fadedInk(style.veil, opacity))

        let iconX         = bounds.x + padX
        let categoryX     = iconX + iconSize + style.gap
        let textRight     = bounds.right() - padX
        let textSpace     = textRight - categoryX
        let categoryWidth = Math.min(size * 7.5, Math.min(textSpace * 0.40, textSpace - style.gap - ellipsisWidth))
        let showCategory  = categoryWidth >= ellipsisWidth
        let messageX      = showCategory ? categoryX + categoryWidth + style.gap : categoryX
        let rowsBottom    = bounds.bottom() - padY + style.gap - footerHeight

        // Departing rows fade behind the live ones to keep the newest text readable.
        for visibleRows in [false, true]
        {
            for ref row in .rows where row.visible == visibleRows
            {
                let top = rowsBottom - (row.slot + 1) * rowHeight
                if top < rowsBottom - bodyHeight - 0.01
                {
                    continue
                }

                let icon = row.line.icon == .None ? HudIcon.Message : row.line.icon
                writer.screenIcon(iconX, top + (textHeight - iconSize) * 0.5, icon, iconSize, fadedInk(hudIconColor(icon), row.opacity))
                if showCategory
                {
                    let category: string     = row.line.category.isEmpty() ? "Log" : row.line.category.toString()
                    let runs:     [1] HudRun = [{String.from(category)}]
                    drawHudRuns(writer, runs, {categoryX, top}, categoryWidth, size, fadedInk(style.softInk, row.opacity))
                }

                let ink = row.line.fresh ? style.ink : style.softInk
                drawHudRuns(writer, row.line.runs.toSlice(), {messageX, top}, textRight - messageX, size, fadedInk(ink, row.opacity))
            }
        }

        if .footer > 0
        {
            let text = .hidden == 1 ? String.from("1 hidden line") : Format.toString("% hidden lines", .hidden)
            let runs: [1] HudRun = [{text, .Italic}]
            drawHudRuns(writer, runs, {iconX, bounds.bottom() - padY - textHeight}, textRight - iconX, size, fadedInk(style.softInk, .footer))
        }
    }

    private mtd updateRows(lines: [..] const HudLine, visible: u64, motion, fade: f32)
    {
        for ref row in .rows
        {
            row.visible = false
        }

        // Keep recently updated lines eligible for display. Lay them out in arrival order.
        var cutoff = Swag.U64.Max
        for visible
        {
            var latest = 0_u64
            for ref line in lines where line.serial < cutoff
            {
                latest = Math.max(latest, line.serial)
            }

            cutoff = latest
        }

        var slot = 0_u64
        for index in reversed(lines.count) where visible and lines[index].serial >= cutoff
        {
            let line   = ref lines[index]
            let target = cast(f32, slot)
            slot += 1
            if let row = .find(line.id)
            {
                row.visible = true
                row.slot    = Math.lerp(row.slot, target, motion)
                row.opacity = Math.min(1, row.opacity + fade)
                if row.line.serial != line.serial or row.line.fresh != line.fresh
                {
                    row.line = deref line
                }
            }
            else
            {
                .rows.add({line: deref line, slot: target, opacity: Math.max(fade, 0.35), visible: true})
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

private func hudIconColor(icon: HudIcon)->Vector4
{
    switch #complete icon
    {
    case .Shaders:        return {0.42, 0.68, 0.96, 1}
    case .Meshes:         return {0.76, 0.60, 0.92, 1}
    case .Textures:       return {0.39, 0.81, 0.80, 1}
    case .Environment:    return {0.95, 0.76, 0.48, 1}
    case .Ready:          return {0.50, 0.86, 0.64, 1}
    case .Warning:        return {1, 0.73, 0.32, 1}
    case .Error:          return {1, 0.53, 0.51, 1}
    case .None, .Message: return {0.75, 0.79, 0.84, 1}
    }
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
