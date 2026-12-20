#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

private enum Drag
{
    None
    Trace
    Tracks
    Scrollbar
}

#[Swag.ReflectPublic]
struct Timeline
{
    using wnd: Wnd

    document:     Document
    start, span:  f64
    selection:    Location
    hovered:      Location
    rowOffset:    f32
    drag:         Drag
    dragPoint:    Math.Point
    dragTime:     f64
    moved:        bool
    thumbnail:    bool
    sigSelection: SigArray!{func||(*Wnd)}
    sigViewport:  SigArray!{func||(*Wnd)}

    late
    {
        labelFont, headingFont, monoFont: *Font
    }
}

impl Timeline
{
    func create(parent: *Wnd, document: #move Document, thumbnail = false)->*Timeline
    {
        with let result = Wnd.create!{Timeline}(parent, "scope.trace.timeline")
        {
            .dockStyle       = .Center
            .backgroundStyle = .View
            .focusPolicy     = thumbnail ? .None : .Tab
            .thumbnail       = thumbnail
            .document        = #move document
            .span            = .document.duration
            .refreshFonts()
        }

        return result
    }

    mtd setRange(start, length: f64)
    {
        if not .document.count
        {
            return
        }

        let span = Math.clamp(length, .minimumSpan(), .document.duration)
        let left = Math.clamp(start, 0.0, .document.duration - span)
        if left == .start and span == .span
        {
            return
        }

        .span  = span
        .start = left
        .hovered = {}
        .toolTip.clear()
        .sigViewport.call(me)
        .invalidate()
    }

    mtd const minimumSpan()->f64 => Math.max(0.001, .document.duration * 1e-14)

    mtd fit() => .setRange(0, .document.duration)

    mtd zoom(scale: f64, anchor = 0.5_f64)
    {
        if not .document.count
        {
            return
        }

        let span = Math.clamp(.span * scale, .minimumSpan(), .document.duration)
        .setRange(.start + (.span - span) * anchor, span)
    }

    mtd frame()
    {
        if not .document.contains(.selection)
        {
            return
        }

        let event = .document.event(.selection)
        var start = event.start
        var end   = event.end
        if .document.tracks[.selection.track].isFrame and event.frame >= 0
        {
            if let gpu = .document.gpuBounds.tryFind(event.frame)
            {
                start = Math.min(start, gpu.value.start)
                end   = Math.max(end, gpu.value.end)
            }
        }

        let duration = end - start
        let range    = duration > 0 ? duration * 2.7 : .span * 0.10
        .setRange(start + (end - start - range) * 0.5, range)
    }

    mtd select(location: Location, reveal = false)
    {
        .selection = location
        if reveal and .document.contains(location)
        {
            let track  = ref .document.tracks[location.track]
            let row    = ref .document.rows[track.firstRow + track.events[location.event].row]
            let top    = cast(f32, row.top) * .rowUnit()
            let bottom = top + cast(f32, row.units) * .rowUnit()
            let height = .plot().height
            if top < .rowOffset
            {
                .scrollRows(top)
            }
            else if bottom > .rowOffset + height
            {
                .scrollRows(bottom - height)
            }

            .frame()
        }

        .sigSelection.call(me)
        .invalidate()
    }

    private mtd refreshFonts()
    {
        let sizes = .themeMetrics()
        .labelFont   = .theme().createDefaultFont(sizes.defaultFontSize)
        .headingFont = .theme().createDefaultFont(sizes.defaultFontSize, .SemiBold)
        .monoFont  = .theme().createDefaultFontFs(sizes.defaultFixedFontSize - 2)
    }

    private mtd rowUnit()->f32 => .themeMetrics().inspector_RowGap

    private mtd contentHeight()->f32 => cast(f32, .document.contentUnits) * .rowUnit()

    private mtd plot()->Math.Rectangle
    {
        let box  = .clientRect()
        let size = .themeMetrics()
        let top  = box.y + size.control_InspectorHeight + 2 * size.inspector_RowGap
        let left = Math.min(2 * size.inspector_LabelWidth, box.width * 0.28)
        return {box.x + left, top, Math.max(0, box.width - left - size.scrollBar_HitSize), Math.max(0, box.bottom() - top)}
    }

    private mtd scrollRows(offset: f32)
    {
        let maximum = Math.max(0, .contentHeight() - .plot().height)
        let next = Math.clamp(offset, 0, maximum)
        if next != .rowOffset
        {
            .rowOffset = next
            .hovered = {}
            .toolTip.clear()
            .invalidate()
        }
    }

    private mtd scrollbar()->Math.Rectangle
    {
        let plot = .plot()
        let size = .themeMetrics()
        if plot.height <= 0 or .contentHeight() <= plot.height
        {
            return {}
        }

        let height = Math.min(plot.height, Math.max(size.scrollBar_BoxMinSize, plot.height * plot.height / .contentHeight()))
        let fraction = .rowOffset / (.contentHeight() - plot.height)
        let width = size.scrollBar_Size - 2 * size.scrollBar_BoxPadding
        return {plot.right() + (size.scrollBar_HitSize - width) * 0.5,
                plot.y + fraction * (plot.height - height), width, height}
    }

    private mtd const timeAt(plot: Math.Rectangle, x: f32)->f64
    {
        return .start + .span * cast(f64, (x - plot.x) / plot.width)
    }

    private mtd const xAt(plot: Math.Rectangle, time: f64)->f32
    {
        return plot.x + plot.width * cast(f32, (time - .start) / .span)
    }

    private mtd hit(position: Math.Point)->Location
    {
        let plot = .plot()
        if not .document.count or not plot.contains(position) or plot.width <= 0
        {
            return {}
        }

        let rowIndex = .document.rowAt((position.y - plot.y + .rowOffset) / .rowUnit())
        if rowIndex >= .document.rows.count
        {
            return {}
        }

        let row = .document.rows[rowIndex]
        if row.row == NoIndex
        {
            return {}
        }

        let track   = ref .document.tracks[row.track]
        let time    = .timeAt(plot, position.x)
        let pad     = .span / plot.width * 2
        let indexes = ref track.rows[row.row].events
        let index   = track.firstEndingAt(row.row, time - pad)
        if index < indexes.count and track.events[indexes[index]].start <= time + pad
        {
            return {row.track, indexes[index]}
        }

        return {}
    }

    private mtd startDrag(position: Math.Point)->bool
    {
        if not .document.count
        {
            return false
        }

        let plot = .plot()
        .dragPoint = position
        .moved     = false
        let thumb = .scrollbar()
        if thumb.height and position.x >= plot.right() and position.y >= plot.y
        {
            .drag = .Scrollbar
            if not thumb.contains(position)
            {
                let fraction = (position.y - plot.y) / plot.height
                .scrollRows(fraction * .contentHeight() - plot.height * 0.5)
            }

            .dragTime = .rowOffset
        }
        else if plot.contains(position) and plot.width > 0
        {
            .drag     = .Trace
            .dragTime = .start
        }
        else if position.y >= plot.y and position.x < plot.x
        {
            .drag     = .Tracks
            .dragTime = .rowOffset
        }
        else
        {
            return false
        }

        .setFocus()
        .captureMouse()
        return true
    }

    private mtd moveDrag(position: Math.Point)
    {
        let plot     = .plot()
        let delta    = position - .dragPoint
        .moved = .moved or Math.abs(delta.x) + Math.abs(delta.y) >= .themeMetrics().action_Gap
        switch .drag
        {
        case .Scrollbar where plot.height > 0:
            let travel = Math.max(1, plot.height - .scrollbar().height)
            .scrollRows(cast(f32, .dragTime) + delta.y * (.contentHeight() - plot.height) / travel)

        case .Trace where .moved and plot.width > 0:
            .setRange(.dragTime - .span * cast(f64, delta.x / plot.width), .span)

        case .Tracks where .moved:
            .scrollRows(cast(f32, .dragTime) - delta.y)

        case .None:
            let hit = .hit(position)
            if hit.track != .hovered.track or hit.event != .hovered.event
            {
                .hovered = hit
                if .document.contains(hit)
                {
                    let event = .document.event(hit)
                    .toolTip = Format.toString("% · %", .document.eventName(hit), timeText(event.end - event.start))
                }
                else
                {
                    .toolTip.clear()
                }

                .invalidate()
            }

        default:
            break
        }
    }

    private mtd releaseDrag(position: Math.Point)
    {
        let pick = .drag == .Trace and not .moved
        .drag = .None
        .releaseMouse()
        if pick
        {
            let location = .hit(position)
            if .document.contains(location)
            {
                sendSelection(me, location, false)
            }
        }
    }

    private mtd wheel(position, delta: Math.Point, modifiers: Input.KeyModifiers)->bool
    {
        let plot = .plot()
        if not .document.count or plot.width <= 0
        {
            return false
        }

        if not plot.contains(position)
        {
            .scrollRows(.rowOffset - delta.y * .rowUnit() / 12)
        }
        else if modifiers & .Shift or Math.abs(delta.x) > Math.abs(delta.y)
        {
            let amount = delta.x != 0 ? delta.x : delta.y
            .setRange(.start - .span * cast(f64, amount / plot.width), .span)
        }
        else
        {
            .zoom(Math.pow(1.0025, cast(f64, -delta.y)), cast(f64, (position.x - plot.x) / plot.width))
        }

        return true
    }

    private mtd paintRuler(painter: *Painter, plot: Math.Rectangle)
    {
        let box    = .clientRect()
        let colors = .themeColors()
        let size   = .themeMetrics()
        let gap    = size.action_Gap
        let left   = box.x + size.inspector_LabelGap
        let top    = box.y + 2 * gap
        let y      = plot.y - .monoFont.height - 2 * gap
        painter.fillRoundRect({box.x, box.y, box.width, plot.y - box.y}, size.corner_Control, size.corner_Control,
                              0, 0, colors.surface)
        let room    = Math.max(0, plot.x - left - gap)
        let title   = Painter.elideString(texts().ui_Tracks, .headingFont, room)
        let count   = Painter.elideString(Format.toString(texts().ui_TrackCount, .document.tracks.count), .monoFont, room)
        painter.drawString(left, top, title, .headingFont, colors.text)
        if not .thumbnail
        {
            painter.drawString(left, y, count, .monoFont, colors.softText)
        }
        painter.fillRect({plot.x - 1, box.y, 1, plot.y - box.y}, colors.line)
        painter.pushClippingRect({plot.x, box.y, plot.width, plot.height + plot.y - box.y})
        painter.drawString(plot.x + gap, top, texts().ui_Elapsed, .headingFont, colors.softText)
        defer painter.popClippingRect()

        let target = .span * cast(f64, size.inspector_LabelWidth / plot.width)
        let order  = Math.pow(10.0, Math.floor(Math.log10(target)))
        var step   = order
        for multiplier in [1.0_f64, 2, 5, 10]
        {
            step = multiplier * order
            if step >= target
            {
                break
            }
        }

        let first = Math.floor(.start / step) * step
        let marks = cast(u32, Math.ceil(plot.width / size.inspector_LabelWidth)) + 2
        for index in marks
        {
            let time = first + step * cast(f64, index)
            if time > .start + .span
            {
                break
            }

            let x = Math.round(.xAt(plot, time))
            if x >= plot.x
            {
                painter.fillRect({x, plot.y - gap, 1, plot.height + gap}, colors.line)
                let label = axisTimeText(time, step, .start >= 1_000_000.0)
                let width = Painter.measureString(label, .monoFont).width
                if x + gap + width <= plot.right()
                {
                    painter.drawString(x + gap, y, label, .monoFont, colors.softText)
                }
            }

            for minor in 1 until 5
            {
                let mark = Math.round(.xAt(plot, time + step * cast(f64, minor) / 5))
                painter.fillRect({mark, plot.y - gap * 0.5, 1, gap * 0.5}, colors.line)
            }
        }

        painter.fillRect({plot.x, plot.y - 1, plot.width, 1}, colors.line)
    }

    private mtd paintRows(painter: *Painter, plot: Math.Rectangle)
    {
        let colors = .themeColors()
        let box    = .clientRect()
        let size   = .themeMetrics()
        let unit   = .rowUnit()
        let gap    = size.action_Gap
        let low    = .document.rowAt(.rowOffset / unit)
        let high   = Math.min(.document.rows.count, .document.rowAt((.rowOffset + plot.height) / unit) + 1)
        let room   = Math.max(0, plot.x - box.x - 2 * size.inspector_LabelGap)
        painter.pushClippingRect({box.x, plot.y, box.width, plot.height})
        for index in low until high
        {
            let row    = ref .document.rows[index]
            let track  = ref .document.tracks[row.track]
            let y      = plot.y + cast(f32, row.top) * unit - .rowOffset
            let height = cast(f32, row.units) * unit
            if row.row == NoIndex
            {
                let title = Painter.elideString(track.group, .monoFont, room)
                painter.fillRect({box.x, y, box.width, height}, colors.surface)
                painter.drawString(box.x + size.inspector_LabelGap, y + (height - .monoFont.height) * 0.5, title, .monoFont, colors.softText)
                continue
            }

            if row.track % 2
            {
                painter.fillRect({box.x, y, box.width, height}, Color.lerp(colors.ground, colors.raised, 0.26))
            }

            if row.track == .selection.track
            {
                painter.fillRect({box.x, y, plot.x - box.x, height}, colors.selection)
                painter.fillRect({box.x, y, 2, height}, colors.arc)
            }

            if not row.row
            {
                painter.fillRect({box.x, y, box.width, 1}, colors.line)
                let dot   = size.corner_Control
                let color = colors.series[track.palette]
                let left  = box.x + size.inspector_LabelGap
                let extra = track.displayDetail()
                let top   = extra.isEmpty() ? y + (height - .labelFont.height) * 0.5 : y + gap
                painter.fillRoundRect({left, top + (.labelFont.height - dot) * 0.5, dot, dot}, size.corner_Chip, size.corner_Chip, color)
                let label = Painter.elideString(track.label, .headingFont, Math.max(0, room - dot - 2 * gap))
                painter.drawString(left + dot + 2 * gap, top, label, .headingFont, colors.text)
                if not extra.isEmpty()
                {
                    let detail = Painter.elideString(extra, .monoFont, Math.max(0, room - dot - 2 * gap))
                    painter.drawString(left + dot + 2 * gap, top + .labelFont.height, detail, .monoFont, colors.softText)
                }
            }
        }

        var rows = plot
        rows.height = Math.min(rows.height, .contentHeight() - .rowOffset)
        painter.fillRect({plot.x - 1, plot.y, 1, rows.height}, colors.line)
        painter.fillRect({box.x, rows.bottom(), box.width, 1}, colors.line)
        painter.popClippingRect()
        .paintRuler(painter, rows)
        painter.pushClippingRect(rows)

        var linked: Location
        var selectedFrame = -1_s64
        if .document.contains(.selection)
        {
            let selected = .document.event(.selection)
            let left     = Math.max(plot.x, .xAt(plot, selected.start))
            let right    = Math.min(plot.right(), .xAt(plot, selected.end))
            if right > left
            {
                painter.fillRect({left, rows.y, right - left, rows.height}, colors.arc.withAlphaF32(0.10))
                let border = colors.arc.withAlphaF32(0.48)
                let dash   = 2 * gap
                var mark   = rows.y
                while mark < rows.bottom()
                {
                    painter.fillRect({left, mark, 1, gap}, border)
                    painter.fillRect({right - 1, mark, 1, gap}, border)
                    mark += dash
                }
            }

            if let frame = .document.frames.tryFind(selected.frame)
            {
                linked = frame.value
                if .document.tracks[.selection.track].isFrame
                {
                    selectedFrame = selected.frame
                }
            }
        }

        for index in low until high
        {
            let row = ref .document.rows[index]
            if row.row != NoIndex
            {
                let y = plot.y + cast(f32, row.top) * unit - .rowOffset
                .paintEvents(painter, plot, deref row, y, linked, selectedFrame)
            }
        }

        painter.popClippingRect()
        let thumb = .scrollbar()
        if not .thumbnail and thumb.height
        {
            painter.fillRoundRect(thumb, size.corner_Chip, size.corner_Chip, .drag == .Scrollbar ? colors.softText : colors.strongLine)
        }

        painter.drawRoundRect(box, size.corner_Control, size.corner_Control, colors.line)
    }

    private mtd paintEvents(painter: *Painter, plot: Math.Rectangle, row: DisplayRow, y: f32, linked: Location, selectedFrame: s64)
    {
        let colors  = .themeColors()
        let size    = .themeMetrics()
        let track   = ref .document.tracks[row.track]
        let indexes = ref track.rows[row.row].events
        let end     = .start + .span
        let pixel   = .span / plot.width
        let inset   = size.action_Gap
        let height  = cast(f32, row.units) * .rowUnit()
        let band    = Math.min(height - 2 * inset, size.keycap_Height)
        let top     = y + (height - band) * 0.5
        let radius  = size.corner_Chip
        let stripe  = row.track % 2 ? Color.lerp(colors.ground, colors.raised, 0.26) : colors.ground
        let series  = colors.series[track.palette]
        let tint    = Color.lerp(stripe, series, row.row ? 0.29 : 0.46)
        let hoverTint = Color.lerp(stripe, series, 0.62)
        var ink = colors.text
        ink.ensureContrast(tint, 4.5)
        var hoverInk = colors.text
        hoverInk.ensureContrast(hoverTint, 4.5)
        let waitTint = Color.lerp(stripe, colors.softText, 0.18)
        let hoverWait = Color.lerp(stripe, colors.softText, 0.30)
        var at      = track.firstEndingAt(row.row, .start)
        while at < indexes.count
        {
            let index = indexes[at]
            let event = ref track.events[index]
            if event.start > end
            {
                break
            }

            let selected = row.track == .selection.track and index == .selection.event
            let hover    = row.track == .hovered.track and index == .hovered.event
            let left     = Math.max(plot.x, .xAt(plot, event.start))
            let right    = Math.min(plot.right(), .xAt(plot, event.end))
            if track.role == .Opening and event.start == event.end
            {
                let center = y + height * (at % 2 ? 0.73 : 0.27)
                let marker = selected ? colors.arc : hover ? colors.text : series
                painter.fillRect({left, center - 2 * inset, 1, 4 * inset}, marker)
                painter.fillRoundRect({left - inset * 0.5, center - inset * 0.5, inset, inset}, radius, radius, marker)
                let next = at + 2 < indexes.count ? Math.min(plot.right(), .xAt(plot, track.events[indexes[at + 2]].start)) : plot.right()
                let room = next - left - 2 * inset
                if room > 5 * size.keycap_Padding
                {
                    let label = Painter.elideString(.document.names[event.name], .monoFont, room)
                    painter.drawString(left + inset, center - .monoFont.height * 0.5, label, .monoFont, colors.text)
                }

                at += 1
                continue
            }

            let width    = Math.max(Math.isFinite(event.value) or (event.end == event.start and (selected or hover)) ? 3 : 1, right - left)
            let color = selected ? colors.arc : event.wait ? (hover ? hoverWait : waitTint) : hover ? hoverTint : tint
            let box = Math.Rectangle{left, top, Math.max(1, width - (width >= 3 ? 1 : 0)), band}
            if box.width >= 2 * radius
            {
                painter.fillRoundRect(box, radius, radius, color)
            }
            else
            {
                painter.fillRect(box, color)
            }

            let related = (row.track == linked.track and index == linked.event) or
                          (selectedFrame >= 0 and track.role == .Queue and event.frame == selectedFrame)
            if not selected and related
            {
                if box.width >= 2 * radius
                {
                    painter.drawRoundRect(box, radius, radius, colors.arc)
                }
                else
                {
                    painter.fillRect({box.x, box.y, box.width, 1}, colors.arc)
                }
            }

            if width > 5 * size.keycap_Padding
            {
                let label   = .document.names[event.name].toString()
                let clipped = Painter.elideString(label, .monoFont, width - 2 * inset)
                painter.drawString(left + inset, top + (band - .monoFont.height) * 0.5, clipped, .monoFont,
                                   selected ? colors.onArc : event.wait ? colors.text : hover ? hoverInk : ink)
            }

            at += 1
            if width <= 1 and at < indexes.count and track.events[indexes[at]].end < event.end + pixel
            {
                at = Math.max(at, track.firstEndingAt(row.row, event.end + pixel))
            }
        }
    }
}

private impl IWnd for Timeline
{
    mtd impl onResizeEvent(_: *ResizeEvent) => .scrollRows(.rowOffset)

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .ThemeChanged
        {
            .refreshFonts()
        }

        .invalidate()
        evt.accepted = false
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        if not .document.count
        {
            let area = .clientRect()
            painter.drawStringCenter(area.center().x, area.center().y, texts().ui_NoEvents, .labelFont, .themeColors().softText)
            return
        }

        let plot = .plot()
        if plot.width <= 0 or plot.height <= 0
        {
            return
        }

        .paintRows(painter, plot)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let position = .surfaceToLocal(evt.surfacePos)
        switch evt.kind
        {
        case .Pressed where evt.button == .Left: evt.accepted = .startDrag(position)
        case .Move:                              .moveDrag(position)
        case .Released where .drag != .None:     .releaseDrag(position)
        case .Wheel:                             evt.accepted = .wheel(position, evt.delta, evt.modifiers)

        case .Leave: .hovered = {}
            .invalidate()

        default: evt.accepted = false
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind != .Pressed or evt.modifiers != .None
        {
            evt.accepted = false
            return
        }

        switch evt.key
        {
        case .Left:                .setRange(.start - .span * 0.15, .span)
        case .Right:               .setRange(.start + .span * 0.15, .span)
        case .Up:                  .scrollRows(.rowOffset - 6 * .rowUnit())
        case .Down:                .scrollRows(.rowOffset + 6 * .rowUnit())
        case .Oem2, .Divide:       .sendCommandEvent(ViewerCommands.Find)
        case .Home:                .sendCommandEvent(TraceCommands.Fit)
        case .Add, .OemPlus:       .sendCommandEvent(TraceCommands.ZoomIn)
        case .Subtract, .OemMinus: .sendCommandEvent(TraceCommands.ZoomOut)
        case .F:                   .sendCommandEvent(TraceCommands.Frame)
        case .Escape where .selection.track != NoIndex: .sendCommandEvent(TraceCommands.Clear)
        default:                   evt.accepted = false
        }
    }
}

func timeText(microseconds: f64)->String
{
    let value = Math.abs(microseconds)
    if value >= 1_000_000
    {
        return Format.toString("%{f3} s", microseconds / 1_000_000.0)
    }

    if value >= 1_000
    {
        return Format.toString("%{f2} ms", microseconds / 1_000.0)
    }

    if value >= 1
    {
        return Format.toString("%{f1} µs", microseconds)
    }

    return Format.toString("%{f0} ns", microseconds * 1_000.0)
}

private func axisTimeText(time, step: f64, seconds: bool)->String
{
    if step >= 1_000_000.0
    {
        return Format.toString("%{f0} s", time / 1_000_000.0)
    }

    if step >= 1_000.0
    {
        if seconds
        {
            return Format.toString("%{f3} s", time / 1_000_000.0)
        }

        return Format.toString("%{f0} ms", time / 1_000.0)
    }

    if step >= 1.0
    {
        return Format.toString("%{f0} µs", time)
    }

    return Format.toString("%{f0} ns", time * 1_000.0)
}
