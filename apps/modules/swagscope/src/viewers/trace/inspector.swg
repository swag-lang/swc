#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

private struct InspectorRow
{
    label, value: String
    target:       Location
    flow:         u32 = NoIndex
    heading:      bool
    wide:         bool
}

private struct InspectorReadings
{
    using wnd:      Wnd
    late inspector: *Inspector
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
        scroll:   *ScrollWnd
        readings: *InspectorReadings
        titleFont, labelFont, monoFont, durationFont: *Font
    }

    rows:  Array!{InspectorRow}
    title: String
    hover: u32 = NoIndex
    ready: bool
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
            .margin.x        = 2 * TraceSpacing
            .backgroundStyle = .View
            .refreshFonts()
        }

        with result.close = Viewer.createReadingButton(result, .WndClose)
        {
            .dockStyle  = .None
            .toolTip    = texts().cmd_Clear
            .sigPressed += func|view = result|(_) { view.sendCommandEvent(TraceCommands.Clear) }
        }

        with result.frame = PushButton.create(result, texts().ui_FrameEvent, form: .Strong)
        {
            .sigPressed += func|view = result|(_) { view.sendCommandEvent(TraceCommands.Frame) }
        }

        with result.scroll = Wnd.create!{ScrollWnd}(result, "scope.trace.inspector.scroll", {})
        {
            .updateFlags(.TransparentBars | .DisableHorizontal)
        }

        with result.readings = result.scroll.createView!{InspectorReadings}()
        {
            .inspector       = result
            .backgroundStyle = .Transparent
        }

        result.ready = true
        result.hide()
        return result
    }

    mtd refresh(resetScroll = true)
    {
        .rows.clear()
        .hover = NoIndex
        .readings.toolTip.clear()
        let location = .timeline.selection
        if not .timeline.document.contains(location)
        {
            return
        }

        let event   = .timeline.document.event(location)
        let track   = ref .timeline.document.tracks[location.track]
        let details = catch .timeline.document.eventArguments(location) orelse Array!{EventArgument}{}
        let name    = .timeline.document.eventName(location)
        .title = name
        for field in ["asset_type", "asset", "read_bytes"]
        {
            for ref detail in details where detail.name == field
            {
                if field == "asset"
                {
                    .rows.add({value: safeMediaText(detail.value), wide: true})
                    let separator = Utf8.indexOf(name, " · ")
                    if separator != Swag.U64.Max and Utf8.endsWith(name, detail.value)
                    {
                        .title = name[until separator]
                    }
                }
                else
                {
                    .rows.add({label: String.from(argumentLabel(field)), value: safeMediaText(detail.value)})
                }
            }
        }

        if not .isFlowMarker(event)
        {
            .rows.add({label: String.from(texts().ui_Start), value: timeText(event.start)})
            if track.role != .Counter
            {
                .rows.add({label: String.from(texts().ui_End), value: timeText(event.end)})
            }
        }

        if event.isFrame
        {
            if let timing = .timeline.document.timingAt(location)
            {
                .appendFrameReadings(timing)
            }
        }

        if Math.isFinite(event.value) and track.role != .Counter
        {
            .rows.add({label: String.from(texts().ui_Value), value: Format.toString("%", event.value)})
        }

        if event.child != NoIndex
        {
            .rows.add({label: String.from(texts().ui_Self), value: timeText(track.selfTime(location.event))})
        }

        if event.frame >= 0 and not event.isFrame
        {
            var frame = InspectorRow{label: String.from(texts().ui_Frame), value: Format.toString("%", event.frame)}
            if let link = .timeline.document.timing(event.frame)
            {
                frame.target = link.location
                frame.value  = .timeline.document.eventName(frame.target)
            }

            .rows.add(#move frame)
        }

        .appendFlowReadings(location)
        var hasDetails = false
        for ref detail in details
        {
            if detail.name == "asset" or
               detail.name == "asset_type" or
               detail.name == "read_bytes" or
               (detail.name == "frame_index" and event.frame >= 0)
            {
                continue
            }

            if not hasDetails
            {
                .rows.add({label: String.from(texts().ui_Arguments), heading: true})
                hasDetails = true
            }

            .rows.add({label: safeMediaText(argumentLabel(detail.name)), value: safeMediaText(detail.value)})
        }

        if event.child != NoIndex
        {
            .rows.add({label: String.from(texts().ui_Children), heading: true})
            var child = event.child
            while child != NoIndex
            {
                let item = ref track.events[child]
                .rows.add({label: .timeline.document.names[item.name], value: timeText(item.end - item.start),
                           target: {location.track, child}})
                child = item.sibling
            }
        }

        .positionButtons()
        if resetScroll
        {
            .scroll.setScrollPos(0, 0)
        }

        .invalidate()
    }

    private mtd isFlowMarker(event: *const Event)->bool
    {
        return event.flowNode < .timeline.document.flows.nodes.count and event.start == event.end
    }

    private mtd appendFlowReadings(location: Location)
    {
        let report = .timeline.document.inspectFlows(location, 64)
        if not (report.incoming.count or report.outgoing.count)
        {
            return
        }

        for outgoing in [false, true]
        {
            let items = outgoing ? report.outgoing.toSlice() : report.incoming.toSlice()
            if not items.count
            {
                continue
            }

            let title = outgoing ? texts().ui_FlowOutgoing : texts().ui_FlowIncoming
            .rows.add({label: String.from(title), heading: true})
            for ref endpoint in items
            {
                if endpoint.available
                {
                    .rows.add({label: endpoint.track, value: endpoint.name, target: endpoint.location, flow: endpoint.link})
                }
                else
                {
                    .rows.add({value: String.from(texts().ui_FlowMissing), wide: true})
                }
            }
        }

        if report.hasMore
        {
            .rows.add({value: String.from(texts().ui_FlowMore), wide: true})
        }
    }

    private mtd appendFrameReadings(timing: *const FrameTiming)
    {
        let words    = texts()
        let document = ref .timeline.document
        let stats    = ref document.frameStats
        .rows.add({label: words.ui_FramePeriod, value: timing.periodUs > 0 ? timeText(timing.periodUs) : String.from(words.ui_TimingUnavailable)})
        if timing.gpuCount
        {
            .rows.add({label: words.ui_GpuExtent, value: timeText(timing.gpuEndUs - timing.gpuStartUs)})
            .rows.add({label: words.ui_GpuBusy, value: timeText(timing.gpuBusyUs)})
            let mode        = timing.clock.kind
            var calibration = String.from(words.ui_GpuClockUnknown)
            if mode == .Estimated
            {
                calibration = timing.submissionEnd ? words.ui_GpuEstimatedFromSubmission : words.ui_GpuEstimated
            }
            else if mode == .Calibrated
            {
                calibration = timing.clock.hasDeviation ?
                              Format.toString(words.ui_GpuCalibratedDeviation, timeText(cast(f64, timing.clock.deviationNs) / 1000.0)) :
                              String.from(words.ui_GpuCalibrated)
            }

            .rows.add({label: words.ui_GpuClock, value: calibration})
        }
        else
        {
            .rows.add({label: words.ui_GpuBusy, value: String.from(words.ui_GpuUnmeasured)})
        }

        if timing.waitCount
        {
            .rows.add({label: words.ui_FrameWaits, heading: true})
            for ref link in stats.waits[timing.waitFirst until timing.waitFirst + timing.waitCount]
            {
                let event = document.event(link.location)
                .rows.add({label: document.eventName(link.location), value: timeText(event.end - event.start), target: link.location})
            }
        }

        var heading   = false
        let spanEndUs = timing.startUs + timing.durationUs
        for index in stats.firstWaitAfter(timing.startUs) until stats.unlinkedWaits.count
        {
            let wait = ref stats.unlinkedWaits[index]
            if wait.startUs >= spanEndUs
            {
                break
            }

            let overlap = Math.min(wait.endUs, spanEndUs) - Math.max(wait.startUs, timing.startUs)
            if overlap <= 0
            {
                continue
            }

            if not heading
            {
                .rows.add({label: timing.submissionEnd ? words.ui_SubmissionOverlappingWaits : words.ui_FrameOverlappingWaits, heading: true})
                heading = true
            }

            .rows.add({label: document.eventName(wait.location), value: timeText(overlap), target: wait.location})
        }

        if timing.gpuCount
        {
            .rows.add({label: words.ui_FrameGpuPasses, heading: true})
            for ref link in stats.gpu[timing.gpuFirst until timing.gpuFirst + timing.gpuCount]
            {
                let event    = document.event(link.location)
                let track    = ref document.tracks[link.location.track]
                let label    = Format.toString("% · %", track.label, document.eventName(link.location))
                let interval = gpuIntervalText(event.start, event.end)
                .rows.add({label: label, value: interval, target: link.location})
            }
        }
    }

    private func gpuIntervalText(start, end: f64)->String
    {
        if end >= 1_000_000
        {
            return Format.toString("%{f3}–%{f3} s", start / 1_000_000.0, end / 1_000_000.0)
        }

        if end >= 1_000
        {
            return Format.toString("%{f2}–%{f2} ms", start / 1_000.0, end / 1_000.0)
        }

        if end >= 1
        {
            return Format.toString("%{f1}–%{f1} µs", start, end)
        }

        return Format.toString("%{f0}–%{f0} ns", start * 1000, end * 1000)
    }

    private func argumentLabel(name: string)->string
    {
        let copy = texts()
        switch name
        {
        case "asset_type": return copy.ui_AssetType
        case "read_bytes": return copy.ui_BytesRead
        case "replaced_frame_timings":   return copy.ui_ReplacedFrames
        case "replaced_streaming_spans": return copy.ui_ReplacedStreaming
        default: return name
        }
    }

    private mtd refreshFonts()
    {
        let size = .themeMetrics()
        .titleFont    = .theme().createDefaultFont(size.inspector_TitleFontSize + cast(u32, TraceSpacing), .SemiBold)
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
        .scroll.setPosition(0, .rowsTop(), box.width, Math.max(0, y - .rowsTop()))
        .scroll.setScrollSize(0, cast(f32, .rows.count) * .rowHeight())
    }

    private mtd rowAt(point: Math.Point)->u32
    {
        let box = .readings.clientRect()
        let gap = .themeMetrics().inspector_Padding
        if point.x < gap or point.x >= box.width - gap or point.y < 0 or point.y >= box.height
        {
            return NoIndex
        }

        let index = cast(u64, (point.y + .scroll.scrollPosition().y) / .rowHeight())
        return index < .rows.count and not .rows[index].heading ? cast(u32, index) : NoIndex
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
        let heading = Painter.elideString(texts().ui_Selection, .monoFont, Math.max(0, .close.position.x - left - TraceSpacing))
        painter.drawString(left, y + TraceSpacing, heading, .monoFont, colors.softText)
        let title = Painter.elideStringMiddle(.title.isEmpty() ? texts().ui_Unnamed : .title.toString(), .titleFont, width)
        painter.drawString(left, y + row + TraceSpacing, title, .titleFont, colors.text)
        let dot       = size.corner_Control
        let detail    = track.displayDetail()
        let tag       = detail.isEmpty() ? String.from(track.label) : Format.toString("% · %", track.label, detail)
        let trackText = Painter.elideString(tag, .labelFont, Math.max(0, width - dot - 2 * TraceSpacing))
        let tagY      = y + 2 * row
        painter.fillRoundRect({left, tagY + (.labelFont.height - dot) * 0.5, dot, dot}, size.corner_Chip, size.corner_Chip, colors.series[track.palette])
        painter.drawString(left + dot + 2 * TraceSpacing, tagY, trackText, .labelFont, colors.softText)

        let durationY = y + 3 * row
        let isCounter = track.role == .Counter
        let marker    = .isFlowMarker(event)
        let reading   = isCounter ? counterValueText(event.value, track.counter.unit) :
                        timeText(marker ? event.start : event.end - event.start)
        let label = isCounter ? texts().ui_Value : marker ? texts().ui_Start :
                    event.submissionEnd ? texts().ui_CpuSubmission : texts().ui_Duration
        painter.drawString(left, durationY, Painter.elideString(reading, .durationFont, width), .durationFont, colors.text)
        painter.drawString(left, durationY + .durationFont.height + TraceSpacing, label, .labelFont, colors.softText)
        painter.fillRect({left, .rowsTop() - TraceSpacing, width, 1}, colors.line)
    }

    private mtd paintReadings(painter: *Painter)
    {
        let colors = .themeColors()
        let size   = .themeMetrics()
        let box    = .readings.clientRect()
        let offset = .scroll.scrollPosition().y
        let height = .rowHeight()
        let left   = size.inspector_Padding
        let width  = Math.max(0, box.width - 2 * left)
        let first  = cast(u64, offset / height)
        let last   = Math.min(.rows.count, cast(u64, Math.ceil((offset + box.height) / height)))
        painter.pushClippingRect({box.x, offset, box.width, box.height})
        defer painter.popClippingRect()
        for index in first until last
        {
            let reading = ref .rows[index]
            let bounds  = Math.Rectangle{left, cast(f32, index) * height, width, height}
            let top     = bounds.y + (height - .labelFont.height) * 0.5
            if reading.heading
            {
                painter.fillRect({left, bounds.y, width, 1}, colors.line)
                painter.drawString(left, top, reading.label, .monoFont, colors.softText)
                continue
            }

            if reading.wide
            {
                let measured = Painter.measureString(reading.value, .monoFont).width
                let scale    = measured > width ? Math.max(0.8, width / measured) : 1.0
                let text     = Painter.elideStringMiddle(reading.value, .monoFont, width / scale)
                painter.drawString(left, bounds.y + (height - .monoFont.height * scale) * 0.5, text, .monoFont, colors.text, zoom: scale)
                continue
            }

            let linked = reading.target.track != NoIndex
            if linked and index == .hover
            {
                painter.fillRoundRect(bounds, size.corner_Chip, size.corner_Chip, colors.selection)
            }

            let value      = Painter.elideStringMiddle(reading.value, .monoFont, bounds.width * 0.56)
            let valueWidth = Painter.measureString(value, .monoFont).width
            let field      = Painter.elideString(reading.label, .labelFont, Math.max(0, bounds.width - valueWidth - TraceSpacing))
            let frameLink  = linked and reading.target.track != .timeline.selection.track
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
            .positionButtons()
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
        case .ThemeChanged:
            .refreshFonts()

        case .LanguageChanged:
            .close.toolTip = texts().cmd_Clear
            .frame.setText(texts().ui_FrameEvent)

        default:
            evt.accepted = false
            return
        }

        .refresh(resetScroll: false)
        evt.accepted = false
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        if .timeline.document.contains(.timeline.selection)
        {
            .paintDetails(evt.paintContext.painter, .timeline.selection)
        }
    }
}

private impl IWnd for InspectorReadings
{
    mtd impl onPaint(evt: *PaintEvent) => .inspector.paintReadings(evt.paintContext.painter)

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let view = .inspector
        switch evt.kind
        {
        case .Move:
            let row = view.rowAt(.surfaceToLocal(evt.surfacePos))
            if row != view.hover
            {
                view.hover = row
                .toolTip.clear()
                if row != NoIndex
                {
                    .toolTip = view.rows[row].value
                }

                .invalidate()
            }

        case .Leave:
            if view.hover != NoIndex
            {
                view.hover = NoIndex
                .toolTip.clear()
                .invalidate()
            }

        case .Released where evt.button == .Left:
            let row = view.rowAt(.surfaceToLocal(evt.surfacePos))
            if row != NoIndex and view.rows[row].target.track != NoIndex
            {
                let reading = ref view.rows[row]
                if reading.flow != NoIndex
                {
                    .sendCommand!{FollowFlowRequest}(TraceCommands.FollowFlow, {link: reading.flow})
                }
                else
                {
                    sendSelection(me, reading.target, true)
                }

                return
            }

        default:
            break
        }

        evt.accepted = false
    }
}
