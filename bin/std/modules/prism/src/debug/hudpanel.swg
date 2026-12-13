#global namespace DebugDraw
#global internal

using Core, Core.Math

private struct HudPanelRow
{
    line:    HudLine
    slot:    f32            // Rows measured up from the newest message.
    opacity: f32
    visible: bool           // Whether this row is still among the newest entries.
}

// Animation state for the bottom-right log. Only the emitter accesses it.
struct HudPanel
{
    rows:        Array!{HudPanelRow}
    updated:     u64
    height:      f32
    footer:      f32        // Visibility of the hidden-line count.
    hidden:      u64
}

impl HudPanel
{
    mtd const isVisible()->bool => .rows.count != 0 or .footer > 0

    mtd draw(writer: *Writer, lines: [..] const HudLine, right, bottom, room, available: f32, style: HudStyle, now: u64)
    {
        let width  = Math.min(room, style.logWidth)
        let size   = style.size
        let padX   = style.padding.x + style.gap
        let padY   = style.padding.y + style.gap
        let rowHeight = Math.ceil(Math.max(size, measureText("M", {size: size, padding: 0}).y) + style.gap)
        let bodyRoom  = available - padY * 2
        if width <= padX * 2 or bodyRoom < rowHeight
        {
            .rows.clear()
            .height = 0
            .footer = 0
            return
        }

        let slots = cast(u64, Math.floor(bodyRoom / rowHeight))
        var visible = Math.min(lines.count, Math.min(slots, cast(u64, Hud.MaxLines)))
        if lines.count > visible
        {
            visible = Math.min(visible, slots - 1)
        }

        let hidden = lines.count - visible
        let elapsed = .updated ? cast(f32, now - .updated) : 280.0_f32
        .updated = now
        let motion = 1 - Math.exp(-elapsed / 55)
        let fade = Math.min(elapsed / 220, 1)
        .updateRows(lines, visible, motion, fade)

        if hidden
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
            rows = Math.max(rows, row.slot + 1)
            opacity = Math.max(opacity, row.opacity)
        }

        if opacity <= 0
        {
            .height = 0
            return
        }

        let footerHeight = .footer * rowHeight
        let bodyHeight = Math.min(rows * rowHeight, bodyRoom - footerHeight)
        let targetHeight = padY * 2 + bodyHeight + footerHeight
        .height = Math.min(available, Math.max(targetHeight, Math.lerp(.height, targetHeight, motion)))
        let left = right - width
        writer.screenRoundedRect(left, bottom - .height, width, .height, style.gap + 1,
                                 fadedInk(style.veil, opacity))

        let iconSize      = Math.min(size + style.padding.y, width - padX * 2)
        let iconX         = left + padX
        let categoryX     = iconX + iconSize + style.gap
        let textSpace     = Math.max(0, right - padX - categoryX)
        let categoryWidth = Math.min(size * 7.5, textSpace * 0.40)
        let messageX      = categoryX + categoryWidth + style.gap
        let textOffset    = (rowHeight - measureText("M", {size: size, padding: 0}).y) * 0.5
        let rowsBottom    = bottom - padY - footerHeight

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
                writer.screenIcon(iconX, top + (rowHeight - iconSize) * 0.5, icon, iconSize,
                                  fadedInk(hudIconColor(icon), row.opacity))
                let y = top + textOffset
                let category: string = row.line.category.isEmpty() ? "Log" : row.line.category.toString()
                let label: [1] HudRun = [{String.from(category)}]
                drawHudRuns(writer, label, {categoryX, y}, categoryWidth, size, fadedInk(style.softInk, row.opacity))
                let ink = row.line.fresh ? style.ink : style.softInk
                drawHudRuns(writer, row.line.runs.toSlice(), {messageX, y}, right - padX - messageX, size, fadedInk(ink, row.opacity))
            }
        }

        if .footer > 0
        {
            let text = .hidden == 1 ? String.from("1 hidden line") : Format.toString("% hidden lines", .hidden)
            let label: [1] HudRun = [{text, .Italic}]
            drawHudRuns(writer, label, {iconX, bottom - padY - rowHeight + textOffset},
                        right - padX - iconX, size, fadedInk(style.softInk, .footer))
        }
    }

    private mtd updateRows(lines: [..] const HudLine, visible: u64, motion, fade: f32)
    {
        for ref row in .rows
        {
            row.visible = false
        }

        // A keyed progress update takes priority without changing the identity of its row.
        var before = Swag.U64.Max
        for slot in visible
        {
            var best = 0_u64
            var index = 0_u64
            for ref line, i in lines where line.serial < before and line.serial > best
            {
                best  = line.serial
                index = i
            }

            before = best
            let line = ref lines[index]
            let target = cast(f32, slot)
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

    private mtd find(id: u64)->maybe *HudPanelRow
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
    case .Shaders:     return {0.42, 0.68, 0.96, 1}
    case .Meshes:      return {0.76, 0.60, 0.92, 1}
    case .Textures:    return {0.39, 0.81, 0.80, 1}
    case .Environment: return {0.95, 0.76, 0.48, 1}
    case .Ready:       return {0.50, 0.86, 0.64, 1}
    case .Warning:     return {1, 0.73, 0.32, 1}
    case .Error:       return {1, 0.53, 0.51, 1}
    case .None, .Message: return {0.75, 0.79, 0.84, 1}
    }
}
