#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

private struct InspectorRow
{
    label, value: String
    target:       Location
    heading:      bool
}

#[Swag.ReflectPublic]
struct Inspector
{
    using wnd: Wnd

    late
    {
        timeline: *Timeline
        close:    *IconButton
        frame:    *PushButton
        titleFont, labelFont, monoFont, durationFont: *Font
    }

    rows:        Array!{InspectorRow}
    hover:       u32 = NoIndex
    ready:       bool
}

impl Inspector
{
    func create(parent: *Wnd, timeline: *Timeline)->*Inspector
    {
        let size        = parent.themeMetrics()
        with let result = Wnd.create!{Inspector}(parent, "scope.trace.inspector", {0, 0, size.inspector_Width, 0})
        {
            .timeline        = timeline
            .dockStyle       = .Right
            .margin.x        = 2 * size.action_Gap
            .backgroundStyle = .View
            .refreshFonts()
        }

        with result.close = Viewer.createReadingButton(result, .WndClose)
        {
            .dockStyle   = .None
            .toolTip     = texts().cmd_Clear
            .sigPressed += func|view = result|(_) { view.sendCommandEvent(TraceCommands.Clear) }
        }

        with result.frame = PushButton.create(result, texts().ui_FrameEvent, form: .Strong)
        {
            .sigPressed += func|view = result|(_) { view.sendCommandEvent(TraceCommands.Frame) }
        }

        result.ready = true
        result.hide()
        return result
    }

    mtd refresh()
    {
        .rows.clear()
        .hover = NoIndex
        let location = .timeline.selection
        if not .timeline.document.contains(location)
        {
            return
        }

        let event = .timeline.document.event(location)
        let track = ref .timeline.document.tracks[location.track]
        .rows.add({label: String.from(texts().ui_Start), value: timeText(event.start)})
        .rows.add({label: String.from(texts().ui_End), value: timeText(event.end)})
        if Math.isFinite(event.value)
        {
            .rows.add({label: String.from(texts().ui_Value), value: Format.toString("%", event.value)})
        }

        if event.child != NoIndex
        {
            .rows.add({label: String.from(texts().ui_Self), value: timeText(track.selfTime(location.event))})
        }

        if event.frame >= 0 and not track.isFrame
        {
            var frame = InspectorRow{label: String.from(texts().ui_Frame), value: Format.toString("%", event.frame)}
            if let link = .timeline.document.frames.tryFind(event.frame)
            {
                frame.target = link.value
                frame.value  = .timeline.document.eventName(frame.target)
            }

            .rows.add(#move frame)
        }

        let size = .themeMetrics()
        let liveRows = cast(u64, Math.max(0, .clientRect().bottom() - .rowsTop() - size.control_InspectorHeight - 2 * size.inspector_RowGap) / .rowHeight())
        if event.child != NoIndex and liveRows > .rows.count + 1
        {
            .rows.add({label: String.from(texts().ui_Children), heading: true})
            var child = event.child
            while child != NoIndex and .rows.count < liveRows
            {
                let item = ref track.events[child]
                .rows.add({label: .timeline.document.names[item.name], value: timeText(item.end - item.start),
                           target: {location.track, child}})
                child = item.sibling
            }
        }

        .positionButtons()
        .invalidate()
    }

    private mtd refreshFonts()
    {
        let size = .themeMetrics()
        .titleFont    = .theme().createDefaultFont(size.inspector_TitleFontSize + cast(u32, size.action_Gap), .SemiBold)
        .labelFont    = .theme().createDefaultFont(size.defaultFontSize)
        .monoFont     = .theme().createDefaultFontFs(size.keycap_FontSize + 1)
        .durationFont = .theme().createDefaultFontFs(2 * size.defaultFixedFontSize)
    }

    private mtd rowHeight()->f32 => .themeMetrics().control_InspectorHeight

    private mtd rowsTop()->f32
    {
        let box  = .clientRect()
        let size = .themeMetrics()
        return box.y + size.inspector_Padding + 3 * .rowHeight() +
               .durationFont.height + .labelFont.height + 2 * size.inspector_RowGap
    }

    private mtd positionButtons()
    {
        let size   = .themeMetrics()
        let box    = .clientRect()
        let gap    = size.inspector_Padding
        let button = size.control_InspectorHeight
        .close.setPosition(box.right() - gap - button, box.y + gap, button, button)

        let width  = Math.min(Math.max(0, box.width - 2 * gap), Painter.measureString(texts().ui_FrameEvent, .labelFont).width + 2 * gap)
        let bottom = box.bottom() - gap - button
        let y      = Math.min(bottom, .rowsTop() + cast(f32, .rows.count) * .rowHeight() + size.inspector_RowGap)
        .frame.setPosition(box.x + gap, y, width, button)
    }

    private mtd rowBounds(index: u64)->Math.Rectangle
    {
        let box = .clientRect()
        let gap = .themeMetrics().inspector_Padding
        return {box.x + gap, .rowsTop() + cast(f32, index) * .rowHeight(), Math.max(0, box.width - 2 * gap), .rowHeight()}
    }

    private mtd linkAt(point: Math.Point)->u32
    {
        for ref row, index in .rows where row.target.track != NoIndex
        {
            let rect = .rowBounds(index)
            if rect.bottom() <= .frame.position.y and rect.contains(point)
            {
                return cast(u32, index)
            }
        }

        return NoIndex
    }

    private mtd paintDetails(painter: *Painter, location: Location)
    {
        let track  = ref .timeline.document.tracks[location.track]
        let event  = .timeline.document.event(location)
        let colors = .themeColors()
        let size   = .themeMetrics()
        let box    = .clientRect()
        let left   = box.x + size.inspector_Padding
        let width  = box.width - 2 * size.inspector_Padding
        let row    = .rowHeight()
        let y      = box.y + size.inspector_Padding
        let radius = size.corner_Control
        if width <= 0
        {
            return
        }

        painter.fillRoundRect(box, radius, radius, colors.surface)
        painter.drawRoundRect(box, radius, radius, colors.line)
        let heading = Painter.elideString(texts().ui_Selection, .monoFont, Math.max(0, .close.position.x - left - size.action_Gap))
        painter.drawString(left, y + size.action_Gap, heading, .monoFont, colors.softText)
        let label = .timeline.document.eventName(location)
        let title = Painter.elideStringMiddle(label.count ? label : texts().ui_Unnamed, .titleFont, width)
        painter.drawString(left, y + row + size.action_Gap, title, .titleFont, colors.text)
        let dot = size.corner_Control
        let detail = track.displayDetail()
        let tag = detail.isEmpty() ? String.from(track.label) : Format.toString("% · %", track.label, detail)
        let trackText = Painter.elideString(tag, .labelFont, Math.max(0, width - dot - 2 * size.action_Gap))
        let tagY = y + 2 * row
        painter.fillRoundRect({left, tagY + (.labelFont.height - dot) * 0.5, dot, dot}, size.corner_Chip, size.corner_Chip, colors.series[track.palette])
        painter.drawString(left + dot + 2 * size.action_Gap, tagY, trackText, .labelFont, colors.softText)

        let durationY = y + 3 * row
        painter.drawString(left, durationY, timeText(event.end - event.start), .durationFont, colors.text)
        painter.drawString(left, durationY + .durationFont.height + size.action_Gap, texts().ui_Duration, .labelFont, colors.softText)
        painter.fillRect({left, .rowsTop() - size.action_Gap, width, 1}, colors.line)

        for ref reading, index in .rows
        {
            let bounds = .rowBounds(index)
            if bounds.bottom() > .frame.position.y
            {
                break
            }

            let top = bounds.y + (.rowHeight() - .labelFont.height) * 0.5
            if reading.heading
            {
                painter.fillRect({left, bounds.y, width, 1}, colors.line)
                painter.drawString(left, top, reading.label, .monoFont, colors.softText)
                continue
            }

            let linked = reading.target.track != NoIndex
            if index == .hover
            {
                painter.fillRoundRect(bounds, size.corner_Chip, size.corner_Chip, colors.selection)
            }

            let value = Painter.elideString(reading.value, .monoFont, bounds.width * 0.46)
            let valueWidth = Painter.measureString(value, .monoFont).width
            let field = Painter.elideString(reading.label, .labelFont, Math.max(0, bounds.width - valueWidth - size.action_Gap))
            let frameLink = linked and reading.target.track != location.track
            painter.drawString(left, top, field, .labelFont, linked and not frameLink ? colors.link : colors.softText)
            painter.drawString(bounds.right() - valueWidth, top, value, .monoFont, frameLink ? colors.link : colors.text)
        }
    }
}

private impl IWnd for Inspector
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .ready
        {
            .refresh()
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if not .ready
        {
            evt.accepted = false
            return
        }

        switch evt.kind
        {
        case .ThemeChanged: .refreshFonts()
        case .LanguageChanged:
            .close.toolTip = texts().cmd_Clear
            .frame.setText(texts().ui_FrameEvent)
        default:
            evt.accepted = false
            return
        }

        .refresh()
        evt.accepted = false
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        if .timeline.document.contains(.timeline.selection)
        {
            .paintDetails(evt.paintContext.painter, .timeline.selection)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let point = .surfaceToLocal(evt.surfacePos)
        switch evt.kind
        {
        case .Move:
            let link = .linkAt(point)
            if link != .hover
            {
                .hover = link
                .invalidate()
            }

        case .Leave:
            if .hover != NoIndex
            {
                .hover = NoIndex
                .invalidate()
            }

        case .Released where evt.button == .Left:
            let link = .linkAt(point)
            if link != NoIndex
            {
                sendSelection(me, .rows[link].target, true)
                return
            }

        default: break
        }

        evt.accepted = false
    }
}
