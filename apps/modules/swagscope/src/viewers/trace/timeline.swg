#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

// The unit the trace lays its rows, labels and grips out by.
const TraceSpacing = 4.0

private struct EventPaintColors
{
    tints, hoverTints, inks, hoverInks: [NameColorCount] Color
}

private enum Drag
{
    None
    Pick
    Measure
    Pan
    Scrollbar
}

private struct MeasurementBand
{
    bounds: Math.Rectangle
    startVisible, endVisible: bool
}

private enum MeasureEdge
{
    None
    Start
    End
}

struct TraceInterval
{
    #[CommandLine.ArgParams(help: "Start of the interval, in microseconds.")]
    startUs: f64

    #[CommandLine.ArgParams(help: "End of the interval, in microseconds.")]
    endUs: f64
}

impl TraceInterval
{
    mtd const hasDuration()->bool => .endUs > .startUs
}

#[Swag.ReflectPublic]
struct Timeline
{
    using wnd: Wnd

    document:         Document
    tracks:           Array!{TrackDisplay}
    rows:             Array!{DisplayRow}
    groups:           Array!{TrackGroup}
    trackFilter:      String
    pinnedHeight:     f32
    pinnedRowCount:   u64
    pinnedOffset:     f32
    dragPinned:       bool
    revealedTrack:    u32 = NoIndex
    contentHeight:    f32
    visibleTracks:    u32
    trackAnchor:      u32 = NoIndex
    start, span:      f64
    selection:        Location
    measurement:      TraceInterval
    previewEnd:       f64
    analyzeButton:    maybe *PushButton
    adjustEndpoint:   bool
    hovered:          Location
    rowOffset:        f32
    drag:             Drag
    dragPoint:        Math.Point
    dragTime:         f64
    dragOffset:       f32
    pendingPick:      Location
    pickTimer:        maybe *Timer
    moved:            bool
    thumbnail:        bool
    sigSelection:     SigArray!{func||(*Wnd)}
    sigViewport:      SigArray!{func||(*Wnd)}
    sigAnalysisInput: SigArray!{func||(*Wnd)}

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
            .tracks.resize(.document.tracks.count)
            .indexTrackGroups()
            .layoutTracks()
        }

        if not thumbnail
        {
            with result.analyzeButton = PushButton.create(result, "", id: "scope.trace.measurement.analyze")
            {
                .sigPressed += func|result|(_) { result.sendCommandEvent(TraceCommands.Analyze) }
                .hide()
            }
        }

        return result
    }

    mtd setRange(start, length: f64)
        where ends any Application.toolTip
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
        .arrangeMeasureAction()
        .clearHover()
        .sigViewport.call(me)
        .invalidate()
    }

    mtd const minimumSpan()->f64 => Math.max(0.001, .document.duration * 1e-14)

    mtd fit()
        where ends any Application.toolTip => .setRange(0, .document.duration)

    mtd zoom(scale: f64, anchor = 0.5_f64)
        where ends any Application.toolTip
    {
        if not .document.count
        {
            return
        }

        let span = Math.clamp(.span * scale, .minimumSpan(), .document.duration)
        .setRange(.start + (.span - span) * anchor, span)
    }

    mtd frame()
        where ends any Application.toolTip
    {
        if not .document.contains(.selection)
        {
            return
        }

        let event = .document.event(.selection)
        var start = event.start
        var end   = event.end
        if event.isFrame
        {
            if let timing = .document.timingAt(.selection) where timing.gpuCount != 0
            {
                start = Math.min(start, timing.gpuStartUs)
                end   = Math.max(end, timing.gpuEndUs)
            }
        }

        let duration = end - start
        let range    = duration > 0 ? duration * 2.7 : .span * 0.10
        .setRange(start + (end - start - range) * 0.5, range)
    }

    mtd select(location: Location, reveal = false, frame = true)
        where ends any Application
        where ends any Timer
    {
        .stopTimer(ref .pickTimer)
        .selection = location
        let previousReveal = .revealedTrack
        if previousReveal != NoIndex and previousReveal != location.track
        {
            .revealedTrack = NoIndex
            .layoutTracks()
        }

        if reveal and .document.contains(location)
        {
            .revealTrack(location)
            if frame
            {
                .frame()
            }
            else
            {
                let event = .document.event(location)
                if event.start >= .start + .span or (event.start < .start and event.end <= .start)
                {
                    .setRange(event.start - .span * 0.5, .span)
                }
            }
        }

        if previousReveal != NoIndex and
           previousReveal != location.track and
           not .tracks[previousReveal].shown
        {
            .sigAnalysisInput.call(me)
        }

        .sigSelection.call(me)
        .invalidate()
    }

    private mtd refreshFonts()
    {
        let sizes = .themeMetrics()
        .labelFont   = .theme().createDefaultFont(sizes.defaultFontSize)
        .headingFont = .theme().createDefaultFont(sizes.defaultFontSize, .SemiBold)
        .monoFont    = .theme().createDefaultFontFs(sizes.defaultFixedFontSize - 2)
    }

    mtd plot()->Math.Rectangle
    {
        let box  = .clientRect()
        let size = .themeMetrics()
        let top  = box.y + size.control_InspectorHeight + 2 * size.inspector_RowGap
        let left = Math.min(2 * size.inspector_LabelWidth, box.width * 0.28)
        return {box.x + left, top, Math.max(0, box.width - left - size.scrollBar_HitSize), Math.max(0, box.bottom() - top)}
    }

    private mtd ruler(plot: Math.Rectangle)->Math.Rectangle
    {
        let top = .clientRect().y
        return {plot.x, top, plot.width, plot.y - top}
    }

    mtd setMeasurement(range: TraceInterval)
    {
        if range.startUs != .measurement.startUs or range.endUs != .measurement.endUs
        {
            .measurement = range
            .arrangeMeasureAction()
            .sigAnalysisInput.call(me)
            .invalidate()
        }
    }

    private mtd displayedMeasurement()->TraceInterval
    {
        if .drag != .Measure
        {
            return .measurement
        }

        return TraceInterval{Math.min(.dragTime, .previewEnd), Math.max(.dragTime, .previewEnd)}
    }

    private mtd startMeasurement(plot: Math.Rectangle, position: Math.Point)
    {
        let time = .measurementTime(plot, position.x)
        .dragTime       = time
        .previewEnd     = time
        .adjustEndpoint = false
        .arrangeMeasureAction()
        let edge = .measurementEdge(plot, position)
        if edge != .None
        {
            .adjustEndpoint = true
            .dragTime       = edge == .Start ? .measurement.endUs : .measurement.startUs
            .previewEnd     = edge == .Start ? .measurement.startUs : .measurement.endUs
        }
    }

    private mtd measurementEdge(plot: Math.Rectangle, position: Math.Point)->MeasureEdge
    {
        let gap = TraceSpacing
        if not .measurement.hasDuration() or position.y < plot.y - 2 * gap
        {
            return .None
        }

        let first     = .xAt(plot, .measurement.startUs)
        let last      = .xAt(plot, .measurement.endUs)
        let fromStart = first >= plot.x ? Math.abs(position.x - first) : Swag.F32.Max
        let fromEnd   = last <= plot.right() ? Math.abs(position.x - last) : Swag.F32.Max
        if Math.min(fromStart, fromEnd) > gap
        {
            return .None
        }

        return fromStart <= fromEnd ? .Start : .End
    }

    private mtd measurementTime(plot: Math.Rectangle, x: f32)->f64
    {
        let clamped = Math.clamp(x, plot.x, plot.right())
        return Math.clamp(.timeAt(plot, clamped), 0.0, .document.duration)
    }

    mtd scrollRows(offset: f32, pinned = false)
        where ends any Application.toolTip
    {
        let area    = .rowsArea(.plot(), pinned)
        let content = pinned ? .pinnedHeight : .contentHeight - .pinnedHeight
        let current = pinned ? ref .pinnedOffset : ref .rowOffset
        let next    = Math.clamp(offset, 0, Math.max(0, content - area.height))
        if next != deref current
        {
            deref current = next
            .clearHover()
            .invalidate()
        }
    }

    private mtd scrollbar(pinned: bool)->Math.Rectangle
    {
        let area    = .rowsArea(.plot(), pinned)
        let size    = .themeMetrics()
        let content = pinned ? .pinnedHeight : .contentHeight - .pinnedHeight
        if area.height <= 0 or content <= area.height
        {
            return {}
        }

        let height   = Math.min(area.height, Math.max(size.scrollBar_BoxMinSize, area.height * area.height / content))
        let offset   = pinned ? .pinnedOffset : .rowOffset
        let fraction = offset / (content - area.height)
        let width    = size.scrollBar_Size - 2 * size.scrollBar_BoxPadding
        return {area.right() + (size.scrollBar_HitSize - width) * 0.5,
                area.y + fraction * (area.height - height), width, height}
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

        let rowIndex = .visibleRowAt(plot, position.y)
        if rowIndex >= .rows.count or .rows[rowIndex].row == NoIndex
        {
            return {}
        }

        let row   = .rows[rowIndex]
        let track = ref .document.tracks[row.track]
        let time  = .timeAt(plot, position.x)
        if track.role == .Counter
        {
            return .counterHit(row.track, time, .span / plot.width * (2 * TraceSpacing))
        }

        let pad     = .span / plot.width * 2
        let indexes = ref track.rows[row.row].events
        let y       = .rowTop(plot, rowIndex)
        let band    = .eventBand(row, y)
        var hit: Location
        let first   = track.firstEndingAt(row.row, time - pad)
        for at in first until indexes.count
        {
            let index = indexes[at]
            let event = ref track.events[index]
            if event.start > time + pad
            {
                break
            }

            var inside = position.y >= band.top and position.y < band.top + band.height
            if track.role == .Opening and
               event.start == event.end and
               event.flowNode >= .document.flows.nodes.count
            {
                let center = .markerCenter(row, y, at)
                inside = Math.abs(position.y - center) <= 2 * TraceSpacing
            }

            if not inside or event.end < time - pad
            {
                continue
            }

            hit = {row.track, index}
            if not track.isFrame
            {
                break
            }
        }

        return hit
    }

    mtd clearHover()
        where ends any Application.toolTip
    {
        if .hovered.track != NoIndex
        {
            .hovered = {}
            ToolTip.hide(me)
        }
    }

    private mtd updateHover(position, surfacePosition: Math.Point)
    {
        let hit = .hit(position)
        if hit.track == .hovered.track and hit.event == .hovered.event
        {
            return
        }

        .clearHover()
        .hovered = hit
        if .document.contains(hit)
        {
            let tip = .eventTip(hit)
            ToolTip.show(me, surfacePosition, tip.toString())
        }

        .invalidate()
    }

    mtd const eventTip(location: Location)->String
    {
        let event = .document.event(location)
        let name  = .document.eventName(location)
        let track = ref .document.tracks[location.track]
        if track.role == .Counter
        {
            return Format.toString("%\n%  %{g} µs", name, counterValueText(event.value, track.counter.unit), event.start)
        }

        var tip = Format.toString("% · %",
                                  name.count ? tipExcerpt(name, 256) : String.from(texts().ui_Unnamed),
                                  timeText(event.end - event.start))
        if Math.isFinite(event.value)
        {
            tip += Format.toString("\n%  %", texts().ui_Value, event.value)
        }

        if event.argsSize
        {
            let start = cast(u64, event.argsOffset)
            let args  = cast(string, .document.arguments[start until start + event.argsSize])
            tip += Format.toString("\n%", tipExcerpt(args, 768))
        }

        return tip
    }

    private mtd startDrag(position: Math.Point, modifiers: Input.KeyModifiers)->bool
    {
        if not .document.count
        {
            return false
        }

        let plot = .plot()
        .dragPinned = position.y < .rowsArea(plot, true).bottom()
        let area  = .rowsArea(plot, .dragPinned)
        let thumb = .scrollbar(.dragPinned)
        if thumb.height and position.x >= plot.right() and position.y >= plot.y
        {
            .drag = .Scrollbar
            if not thumb.contains(position)
            {
                let fraction = (position.y - area.y) / area.height
                let content  = .dragPinned ? .pinnedHeight : .contentHeight - .pinnedHeight
                .scrollRows(fraction * content - area.height * 0.5, pinned: .dragPinned)
            }
        }
        else if plot.contains(position) and plot.width > 0
        {
            .drag = .app().keyboard.isKeyPressed(.Space) ? .Pan : .Pick
        }
        else if plot.width > 0 and .ruler(plot).contains(position) and not .thumbnail
        {
            .drag = .Measure
        }
        else if not .thumbnail and position.x < plot.x and position.y < plot.y
        {
            .sendCommandEvent(TraceCommands.FindTracks)
            return true
        }
        else if let index = .visibleRowAt(plot, position.y) where position.x < plot.x and index < .rows.count and .rows[index].row == NoIndex
        {
            let group = .tracks[.rows[index].track].group
            .sendCommand!{GroupCollapseRequest}(TraceCommands.SetGroupCollapsed, {group: group, collapsed: not .groups[group].collapsed})
            return true
        }
        else if let track = .trackAt(position) where track != NoIndex
        {
            .setFocus()
            let row        = ref .rows[.tracks[track].firstRow]
            let disclosure = .trackDisclosure(track, .rowTop(plot, .tracks[track].firstRow), row.height)
            if disclosure.contains(position)
            {
                .selectTrack(track, .None)
                .sendCommandEvent(.tracks[track].expanded ? TraceCommands.CollapseTracks : TraceCommands.ExpandTracks)
            }
            else
            {
                .selectTrack(track, modifiers)
            }

            return true
        }
        else
        {
            return false
        }

        .stopTimer(ref .pickTimer)
        .dragPoint = position
        .dragTime  = .start
        if .drag == .Measure
        {
            .startMeasurement(plot, position)
        }

        .dragOffset = .dragPinned ? .pinnedOffset : .rowOffset
        .moved      = false
        .clearHover()
        .invalidate()
        .setFocus()
        .captureMouse()
        return true
    }

    private mtd movePointer(position, surfacePosition: Math.Point)
    {
        let plot       = .plot()
        let navigation = .drag == .Pan or (.app().keyboard.isKeyPressed(.Space) and plot.contains(position))
        if navigation
        {
            .app().setFrameCursor(Cursor.from(.Move))
        }
        else if .drag == .Measure or (.drag == .None and .document.count and .ruler(plot).contains(position))
        {
            var shape = CursorShape.Cross
            if (.drag == .Measure and .adjustEndpoint) or
               (.drag == .None and .measurementEdge(plot, position) != .None)
            {
                shape = .ResizeHorizontal
            }

            .app().setFrameCursor(Cursor.from(shape))
        }

        let delta = position - .dragPoint
        .moved = .moved or Math.abs(delta.x) + Math.abs(delta.y) >= TraceSpacing
        switch .drag
        {
        case .Scrollbar where plot.height > 0:
            let area    = .rowsArea(plot, .dragPinned)
            let travel  = Math.max(1, area.height - .scrollbar(.dragPinned).height)
            let content = .dragPinned ? .pinnedHeight : .contentHeight - .pinnedHeight
            .scrollRows(.dragOffset + delta.y * (content - area.height) / travel, pinned: .dragPinned)

        case .Pan where .moved and plot.width > 0:
            if not .app().keyboard.isKeyPressed(.Space)
            {
                .releaseDrag(position)
                return
            }

            .setRange(.dragTime - .span * cast(f64, delta.x / plot.width), .span)
            .scrollRows(.dragOffset - delta.y, pinned: .dragPinned)

        case .Measure where plot.width > 0:
            .previewEnd = .measurementTime(plot, position.x)
            .invalidate()

        case .None where not navigation:
            .updateHover(position, surfacePosition)

        case .None:
            .clearHover()
            .invalidate()

        default:
            break
        }
    }

    private mtd releaseDrag(position: Math.Point)
    {
        let drag = .drag
        .drag = .None
        .releaseMouse()
        if drag == .Measure
        {
            let plot = .plot()
            let end  = plot.width > 0 ? .measurementTime(plot, position.x) : .previewEnd
            if end != .dragTime and (not .adjustEndpoint or .moved)
            {
                sendMeasurement(me, Math.min(.dragTime, end), Math.max(.dragTime, end))
            }
            else if .measurement.hasDuration() and not .adjustEndpoint
            {
                .sendCommandEvent(TraceCommands.ClearMeasurement)
            }

            .arrangeMeasureAction()
            .invalidate()
            return
        }

        if drag == .Pick and not .moved
        {
            let location = .hit(position)
            if .document.contains(location)
            {
                if .document.contains(.selection)
                {
                    sendSelection(me, location, false)
                    return
                }

                // Opening the inspector moves the plot. Give a second click a chance to hit
                // the same box before the first one changes the layout.
                .pendingPick = location
                .stopTimer(ref .pickTimer)
                .pickTimer = .addTimer(Time.Duration.fromMilliseconds(.app().mouse.doubleClickTimeMs))
            }
        }
    }

    private mtd zoomEvent(position: Math.Point)->bool
    {
        if .app().keyboard.isKeyPressed(.Space) or .ruler(.plot()).contains(position)
        {
            return .startDrag(position, .None)
        }

        let location = .hit(position)
        if not .document.contains(location)
        {
            return false
        }

        .select(location)
        let event = .document.event(location)
        let span  = Math.max(event.end - event.start, .minimumSpan())
        .setRange((event.start + event.end - span) * 0.5, span)
        return true
    }

    private mtd wheel(position, delta: Math.Point, modifiers: Input.KeyModifiers)->bool
    {
        let plot = .plot()
        if not .document.count or plot.width <= 0
        {
            return false
        }

        if plot.contains(position) and .app().keyboard.isKeyPressed(.Space) and delta.y != 0
        {
            .zoom(Math.pow(1.25, cast(f64, -delta.y)), cast(f64, (position.x - plot.x) / plot.width))
            if .drag == .Pan
            {
                .dragPoint  = position
                .dragTime   = .start
                .dragOffset = .dragPinned ? .pinnedOffset : .rowOffset
            }
        }
        else if plot.contains(position) and (modifiers & .Shift or Math.abs(delta.x) > Math.abs(delta.y))
        {
            let amount = delta.x != 0 ? delta.x : delta.y
            .setRange(.start - .span * cast(f64, amount / plot.width), .span)
        }
        else
        {
            let area   = .rowsArea(plot, true)
            let pinned = position.y >= area.y and position.y < area.bottom() and .pinnedHeight > area.height
            let offset = pinned ? .pinnedOffset : .rowOffset
            .scrollRows(offset - delta.y * .themeMetrics().inspector_RowGap / 12, pinned: pinned)
        }

        return true
    }

    mtd eventHeight()->f32 => Math.ceil(Math.max(.themeMetrics().keycap_Height, .monoFont.height))

    mtd eventGap()->f32 => Math.ceil(TraceSpacing * 0.5)

    mtd eventBand(row: DisplayRow, y: f32)->{top, height: f32}
    {
        let height = .eventHeight()
        let inset  = not row.row and .tracks[row.track].expanded ?
                     row.height - height - .eventGap() * 0.5 :
                     (row.height - height) * 0.5
        return {y + Math.round(inset), height}
    }

    private mtd markerCenter(row: DisplayRow, y: f32, index: u64)->f32
    {
        return y + row.height * (index % 2 ? 0.73 : 0.27)
    }

    private mtd paintRuler(painter: *Painter, plot: Math.Rectangle)
    {
        let box    = .clientRect()
        let colors = .themeColors()
        let size   = .themeMetrics()
        let gap    = TraceSpacing
        let left   = box.x + size.inspector_LabelGap
        let top    = box.y + 2 * gap
        let y      = plot.y - .monoFont.height - 2 * gap
        painter.fillRoundRect({box.x, box.y, box.width, plot.y - box.y},
                              size.corner_Control,
                              size.corner_Control,
                              0,
                              0,
                              colors.surface)
        let room      = Math.max(0, plot.x - left - gap)
        let title     = Painter.elideString(texts().ui_Tracks, .headingFont, room)
        let countText = .visibleTracks == .document.tracks.count ?
                        Format.toString(texts().ui_TrackCount, .visibleTracks) :
                        Format.toString(texts().ui_VisibleTracks, .visibleTracks, .document.tracks.count)
        let count = Painter.elideString(countText, .monoFont, room)
        painter.drawString(left, top, title, .headingFont, colors.text)
        if not .thumbnail and room >= 4 * size.menuPopup_IconSize
        {
            let icon = .theme().icon(.Filter, size.menuPopup_IconSize)
            icon.paint(painter, Math.round(plot.x - gap - icon.sizeX), Math.round(top), .trackFilter.isEmpty() ? colors.softText : colors.link)
        }

        if not .thumbnail
        {
            painter.drawString(left, y, count, .monoFont, colors.softText)
        }

        painter.fillRect({plot.x - 1, box.y, 1, plot.y - box.y}, colors.line)
        painter.pushClippingRect({plot.x, box.y, plot.width, plot.height + plot.y - box.y})
        defer painter.popClippingRect()
        let hint    = .measurementPreview(plot)
        let action  = .analyzeButton and .analyzeButton.isLocallyVisible() ? .analyzeButton.position : hint.bounds
        let heading = Painter.elideString(texts().ui_Elapsed, .headingFont, Math.max(0, plot.width - 2 * gap))
        painter.drawString(plot.x + gap, top, heading, .headingFont, colors.softText)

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
                painter.fillRect({x, plot.y, 1, plot.height}, colors.line.withAlphaF32(0.65))
                painter.fillRect({x, plot.y - gap, 1, gap}, colors.strongLine)
                let label  = axisTimeText(time, step, .start >= 1_000_000.0)
                let width  = Painter.measureString(label, .monoFont).width
                let labelX = x + gap
                if labelX + width <= plot.right() and
                   (action.isEmpty() or
                    labelX + width + gap <= action.x or
                    labelX >= action.right() + gap)
                {
                    painter.drawString(labelX, y, label, .monoFont, colors.softText)
                }
            }

            for minor in 1 until 5
            {
                let mark = Math.round(.xAt(plot, time + step * cast(f64, minor) / 5))
                painter.fillRect({mark, plot.y - gap * 0.5, 1, gap * 0.5}, colors.line)
            }
        }

        painter.fillRect({plot.x, plot.y - 1, plot.width, 1}, colors.line)
        if not hint.bounds.isEmpty()
        {
            painter.fillRoundRect(hint.bounds, size.corner_Chip, size.corner_Chip, colors.selection)
            painter.drawString(hint.bounds.x + gap,
                               Math.round(hint.bounds.vertCenter() - .monoFont.height * 0.5),
                               hint.label,
                               .monoFont,
                               colors.link)
        }
    }

    private mtd measurementBounds(plot: Math.Rectangle, measure: TraceInterval, width, height: f32)->Math.Rectangle
    {
        let first = .xAt(plot, measure.startUs)
        let last  = .xAt(plot, measure.endUs)
        let left  = Math.clamp(first, plot.x, plot.right())
        let right = Math.clamp(last, plot.x, plot.right())
        let x     = Math.round(Math.clamp((left + right - width) * 0.5, plot.x, plot.right() - width))
        return {x, plot.y - height, width, height}
    }

    private func measurementText(measure: TraceInterval)->String
    {
        let duration = measure.endUs - measure.startUs
        return duration < 0.001 ? Format.toString("%{g3} ns", duration * 1_000.0) : timeText(duration)
    }

    private mtd measurementPreview(plot: Math.Rectangle)->{bounds: Math.Rectangle, label: String}
    {
        let measure = .displayedMeasurement()
        if .drag != .Measure or not measure.hasDuration()
        {
            return {Math.Rectangle{}, String{}}
        }

        let gap   = TraceSpacing
        let label = Painter.elideString(measurementText(measure), .monoFont, Math.max(0, plot.width - 2 * gap))
        let width = Math.min(plot.width, Painter.measureString(label, .monoFont).width + 2 * gap)
        return {.measurementBounds(plot, measure, width, .monoFont.height + gap), label}
    }

    private mtd arrangeMeasureAction()
    {
        if let button = .analyzeButton
        {
            let plot    = .plot()
            let visible = .drag != .Measure and .measurement.hasDuration() and plot.width > 0 and plot.height > 0
            if visible
            {
                let size    = .themeMetrics()
                let gap     = TraceSpacing
                let icon    = .theme().icon(.Histogram, themeRowIconSize(size))
                let padding = icon.sizeX + 5 * gap
                let full    = Format.toString("%  ·  %", measurementText(.measurement), texts().ui_Analyze)
                let label   = Painter.elideString(full, .labelFont, Math.max(0, plot.width - padding))
                let width   = Math.min(plot.width, Math.ceil(Painter.measureString(label, .labelFont).width) + padding)
                let height  = size.control_InspectorHeight - gap
                var bounds  = .measurementBounds(plot, .measurement, width, height)

                // Leave the ruler grips available even when both ends fit beneath the button.
                bounds.y -= gap
                if button.text() != label
                {
                    button.setText(label)
                }

                button.setIcon(icon)
                button.toolTip = texts().cmd_Analyze
                button.setPosition(bounds)
            }

            button.show(visible)
        }
    }

    private mtd measurementBand(plot: Math.Rectangle)->MeasurementBand
    {
        let measure = .displayedMeasurement()
        if not measure.hasDuration() or
           plot.width < 1 or
           measure.endUs <= .start or
           measure.startUs >= .start + .span
        {
            return {}
        }

        let x1    = Math.round(.xAt(plot, measure.startUs))
        let x2    = Math.round(.xAt(plot, measure.endUs))
        let top   = plot.y
        let left  = Math.clamp(x1, plot.x, plot.right() - 1)
        let right = Math.min(plot.right(), Math.max(left + 1, x2))
        return {{left, top, right - left, plot.bottom() - top}, x1 >= plot.x, x2 <= plot.right()}
    }

    private mtd paintMeasurementEdges(painter: *Painter, band: MeasurementBand)
    {
        let box = band.bounds
        if box.isEmpty()
        {
            return
        }

        let arc  = .themeColors().arc
        let gap  = TraceSpacing
        let grip = Math.min(gap, box.width)
        if let button = .analyzeButton where button.isLocallyVisible()
        {
            let x = Math.round(box.horzCenter())
            painter.fillRect({x, button.position.bottom(), 1, box.y - button.position.bottom()}, arc)
        }

        painter.fillRect({box.x, box.y, box.width, 1}, arc)
        painter.fillRect({box.x, box.bottom() - 1, box.width, 1}, arc)
        if band.startVisible
        {
            painter.fillRect({box.x, box.y, 1, box.height}, arc.withAlphaF32(0.65))
            painter.fillRect({box.x, box.y, grip, gap}, arc)
        }

        if band.endVisible
        {
            painter.fillRect({box.right() - 1, box.y, 1, box.height}, arc.withAlphaF32(0.65))
            painter.fillRect({box.right() - grip, box.y, grip, gap}, arc)
        }
    }

    private mtd paintRowHeaders(painter: *Painter, plot: Math.Rectangle, pinned: bool)
    {
        let area = .rowsArea(plot, pinned)
        if area.height <= 0
        {
            return
        }

        let box    = .clientRect()
        let size   = .themeMetrics()
        let colors = .themeColors()
        let room   = Math.max(0, plot.x - box.x - 2 * size.inspector_LabelGap)
        let left   = box.x + size.inspector_LabelGap
        let range  = .visibleRows(plot, pinned)
        painter.pushClippingRect({box.x, area.y, box.width, area.height})
        defer painter.popClippingRect()
        for index in range.first until range.end
        {
            let row    = ref .rows[index]
            let track  = ref .document.tracks[row.track]
            let y      = .rowTop(plot, index)
            let height = row.height
            if row.row == NoIndex
            {
                let icon  = .theme().icon(.groups[.tracks[row.track].group].collapsed ? .ChevronRight : .ChevronDown, size.chevron_Size)
                let inset = .thumbnail ? 0 : size.menuPopup_IconSize + TraceSpacing
                let title = Painter.elideString(track.group, .monoFont, Math.max(0, room - inset))
                painter.fillRect({box.x, y, box.width, height}, colors.surface)
                if not .thumbnail
                {
                    icon.paint(painter,
                               Math.round(left + (size.menuPopup_IconSize - icon.sizeX) * 0.5),
                               Math.round(y + (height - icon.sizeY) * 0.5),
                               colors.softText)
                }

                painter.drawString(left + inset, y + (height - .monoFont.height) * 0.5, title, .monoFont, colors.softText)
                continue
            }

            if row.track % 2
            {
                painter.fillRect({box.x, y, box.width, height}, Color.lerp(colors.ground, colors.raised, 0.26))
            }

            if .tracks[row.track].selected
            {
                painter.fillRect({box.x, y, plot.x - box.x, height}, colors.selection)
            }

            if row.track == .selection.track or .tracks[row.track].selected
            {
                painter.fillRect({box.x, y, size.focusRing_Size, height}, colors.arc)
            }

            if not row.row
            {
                painter.fillRect({box.x, y, box.width, 1}, colors.line)
                .paintTrackHeader(painter, row.track, left, y, room, height)
            }
        }
    }

    private mtd paintRows(painter: *Painter, plot: Math.Rectangle)
    {
        let colors   = .themeColors()
        let box      = .clientRect()
        let size     = .themeMetrics()
        let fixed    = .rowsArea(plot, true)
        let scrolled = .rowsArea(plot, false)
        .paintRowHeaders(painter, plot, false)
        .paintRowHeaders(painter, plot, true)
        var rows = plot
        rows.height = fixed.height + Math.min(scrolled.height, .contentHeight - .pinnedHeight - .rowOffset)
        painter.fillRect({plot.x - 1, plot.y, 1, rows.height}, colors.line)
        painter.fillRect({box.x, rows.bottom(), box.width, 1}, colors.line)
        .paintRuler(painter, rows)

        // Keep the last pixel inside the panel's own outline when rows extend to the edge.
        var measurePlot = rows
        measurePlot.height = Math.max(0, Math.min(rows.bottom(), box.bottom() - 1) - rows.y)
        let measure = .measurementBand(measurePlot)
        if not measure.bounds.isEmpty()
        {
            painter.fillRect(measure.bounds, colors.arc.withAlphaF32(0.10))
        }

        var linked: Location
        var selectedFrame = -1_s64
        if .document.contains(.selection)
        {
            let selected = .document.event(.selection)
            if let frame = .document.timing(selected.frame)
            {
                linked = frame.location
                if selected.isFrame
                {
                    selectedFrame = selected.frame
                }
            }
        }

        painter.pushClippingRect(rows)
        let eventColors = .eventPaintColors()
        for pinned in [false, true]
        {
            let area = .rowsArea(plot, pinned)
            if area.height <= 0
            {
                continue
            }

            let range = .visibleRows(plot, pinned)
            painter.pushClippingRect(area)
            for index in range.first until range.end
            {
                let row = ref .rows[index]
                if row.row != NoIndex
                {
                    let y = .rowTop(plot, index)
                    if .document.tracks[row.track].role == .Counter
                    {
                        .paintCounter(painter, plot, deref row, y)
                    }
                    else
                    {
                        .paintEvents(painter, plot, deref row, y, ref eventColors, linked, selectedFrame)
                    }
                }
            }

            painter.popClippingRect()
        }

        .paintFlows(painter, plot)
        painter.popClippingRect()
        .paintMeasurementEdges(painter, measure)
        if fixed.height
        {
            painter.fillRect({box.x, fixed.bottom(), box.width, 1}, colors.strongLine)
        }

        if not .thumbnail
        {
            for pinned in [false, true]
            {
                let thumb = .scrollbar(pinned)
                if thumb.height
                {
                    let active = .drag == .Scrollbar and .dragPinned == pinned
                    painter.fillRoundRect(thumb, size.corner_Chip, size.corner_Chip, active ? colors.softText : colors.strongLine)
                }
            }
        }

        painter.drawRoundRect(box, size.corner_Control, size.corner_Control, colors.line)
    }

    private mtd eventPaintColors()->EventPaintColors
    {
        let colors = .themeColors()
        var result: EventPaintColors
        for color in NameColorCount
        {
            result.tints[color]      = Color.lerp(colors.ground, colors.series[color], 0.46)
            result.hoverTints[color] = Color.lerp(colors.ground, colors.series[color], 0.62)
            result.inks[color]       = colors.text
            result.hoverInks[color]  = colors.text
            result.inks[color].ensureContrast(result.tints[color], 4.5)
            result.hoverInks[color].ensureContrast(result.hoverTints[color], 4.5)
        }

        return result
    }

    private mtd paintPriority(row: DisplayRow, location: Location)->u64
    {
        if location.track != row.track or
           not .document.contains(location) or
           .document.event(location).row != row.row
        {
            return Swag.U64.Max
        }

        let events = ref .document.tracks[row.track].rows[row.row].events
        return Slice.findSorted(events.toSlice(), location.event)
    }

    private mtd paintEventLabel(painter: *Painter, box: Math.Rectangle, name: string, durationUs: f64, ink: Color)
    {
        let size  = .themeMetrics()
        let scale = .deviceScale()
        let inset = TraceSpacing
        let x     = box.x + inset
        let y     = box.y + (box.height - .monoFont.height) * 0.5
        var room  = box.width - 2 * inset

        if durationUs > 0
        {
            let duration = timeText(durationUs)
            let width    = Painter.measureStringSnapped(duration, .monoFont, deviceScale: scale)
            if width <= room
            {
                room -= width + inset
                let durationX = room >= 3 * size.keycap_Padding ? box.right() - inset - width : x
                painter.drawString(durationX, y, duration, .monoFont, ink)
            }
        }

        if room >= 3 * size.keycap_Padding
        {
            let label = Painter.elideString(name, .monoFont, room, scale)
            painter.drawString(x, y, label, .monoFont, ink)
        }
    }

    private mtd paintEvents(painter: *Painter, plot: Math.Rectangle, row: DisplayRow, y: f32, paletteColors: *const EventPaintColors, linked: Location, selectedFrame: s64)
    {
        let colors   = .themeColors()
        let size     = .themeMetrics()
        let track    = ref .document.tracks[row.track]
        let indexes  = ref track.rows[row.row].events
        let end      = .start + .span
        let pixel    = .span / plot.width
        let inset    = TraceSpacing
        let band     = .eventBand(row, y)
        let radius   = size.corner_Chip
        let priority = [.paintPriority(row, .selection), .paintPriority(row, .hovered), .paintPriority(row, linked)]

        var at = track.firstEndingAt(row.row, .start)
        while at < indexes.count
        {
            let index = indexes[at]
            let event = ref track.events[index]
            if event.start > end
            {
                break
            }

            if event.end < .start
            {
                at += 1
                continue
            }

            let selected = row.track == .selection.track and index == .selection.event
            let hover    = row.track == .hovered.track and index == .hovered.event
            let palette  = .document.nameColors[event.name]
            let left     = Math.max(plot.x, .xAt(plot, event.start))
            let right    = Math.min(plot.right(), .xAt(plot, event.end))
            if track.role == .Opening and
               event.start == event.end and
               event.flowNode >= .document.flows.nodes.count
            {
                let center = .markerCenter(row, y, at)
                let marker = selected ? colors.arc : hover ? paletteColors.hoverTints[palette] : colors.series[palette]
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

            if event.flowNode < .document.flows.nodes.count and event.start == event.end
            {
                let dot    = 2 * inset
                let color  = selected or hover ? colors.arc : colors.series[palette]
                let center = band.top + band.height * 0.5
                painter.fillRoundRect({left - 2, center - inset, 4, dot}, radius, radius, color)
                at += 1
                continue
            }

            let width = Math.max(Math.isFinite(event.value) or selected or hover ? 3 : 1, right - left)
            let color = selected ? colors.arc : hover ? paletteColors.hoverTints[palette] : paletteColors.tints[palette]
            let box   = Math.Rectangle{left, band.top, Math.max(1, width - (width >= 3 ? 1 : 0)), band.height}
            if box.width >= 2 * radius
            {
                painter.fillRoundRect(box, radius, radius, color)
            }
            else
            {
                painter.fillRect(box, color)
            }

            let related = (row.track == linked.track and index == linked.event) or
                          (selectedFrame >= 0 and
                           track.role == .Queue and
                           event.gpuWork and
                           event.frame == selectedFrame)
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

            if box.width > 5 * size.keycap_Padding
            {
                let ink = selected ? colors.onArc : hover ? paletteColors.hoverInks[palette] : paletteColors.inks[palette]
                .paintEventLabel(painter, box, .document.names[event.name], event.end - event.start, ink)
            }

            at += 1
            if width <= 1 and
               not track.isFrame and
               at < indexes.count and
               track.events[indexes[at]].end < event.end + pixel
            {
                var next = track.firstEndingAt(row.row, event.end + pixel, first: at)
                for position in priority where position >= at
                {
                    next = Math.min(next, position)
                }

                at = next
            }
        }
    }
}

private impl IWnd for Timeline
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .arrangeMeasureAction()
        .clearHover()
        .scrollRows(.rowOffset)
        .scrollRows(.pinnedOffset, pinned: true)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .ThemeChanged
        {
            .refreshFonts()
            .layoutTracks()
        }

        if evt.kind == .ThemeChanged or evt.kind == .LanguageChanged
        {
            .arrangeMeasureAction()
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

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer == .pickTimer
        {
            .stopTimer(ref .pickTimer)
            sendSelection(me, .pendingPick, false)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let position = .surfaceToLocal(evt.surfacePos)
        switch evt.kind
        {
        case .Pressed where evt.button == .Left:
            evt.accepted = .startDrag(position, evt.modifiers)

        case .DoubleClick where evt.button == .Left:
            evt.accepted = .zoomEvent(position)

        case .Released where evt.button == .Left and .drag != .None:
            .releaseDrag(position)

        case .Released where evt.button == .Right:
            evt.accepted = .openTrackMenu(position, evt.surfacePos)

        case .Move:
            .movePointer(position, evt.surfacePos)

        case .Wheel:
            evt.accepted = .wheel(position, evt.delta, evt.modifiers)

        case .Leave:
            .clearHover()
            .invalidate()

        default:
            evt.accepted = false
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.key == .Space and evt.modifiers == .None and evt.kind != .Character
        {
            .clearHover()
            .invalidate()
            if evt.kind == .Released and .drag == .Pan
            {
                .releaseDrag(.dragPoint)
            }

            return
        }

        if evt.kind == .Pressed and evt.modifiers == .Control and (evt.key == .Up or evt.key == .Down)
        {
            .sendCommandEvent(evt.key == .Up ? TraceCommands.PreviousTrack : TraceCommands.NextTrack)
            return
        }

        if evt.kind == .Pressed and evt.modifiers == .Shift and (evt.key == .Left or evt.key == .Right)
        {
            .sendCommandEvent(evt.key == .Left ? TraceCommands.PreviousSlice : TraceCommands.NextSlice)
            return
        }

        if evt.kind != .Pressed or evt.modifiers != .None
        {
            evt.accepted = false
            return
        }

        switch evt.key
        {
        case .Left:
            .setRange(.start - .span * 0.15, .span)

        case .Right:
            .setRange(.start + .span * 0.15, .span)

        case .Up:
            .scrollRows(.rowOffset - 6 * .themeMetrics().inspector_RowGap)

        case .Down:
            .scrollRows(.rowOffset + 6 * .themeMetrics().inspector_RowGap)

        case .Oem2, .Divide:
            .sendCommandEvent(ViewerCommands.Find)

        case .Home:
            .sendCommandEvent(TraceCommands.Fit)

        case .Add, .OemPlus:
            .sendCommandEvent(TraceCommands.ZoomIn)

        case .Subtract, .OemMinus:
            .sendCommandEvent(TraceCommands.ZoomOut)

        case .F:
            .sendCommandEvent(TraceCommands.Frame)

        case .Escape where .drag == .Measure:
            .drag = .None
            .releaseMouse()
            .arrangeMeasureAction()
            .invalidate()

        case .Escape where .measurement.hasDuration():
            .sendCommandEvent(TraceCommands.ClearMeasurement)

        case .Escape where .selection.track != NoIndex:
            .sendCommandEvent(TraceCommands.Clear)

        default:
            evt.accepted = false
        }
    }
}

private func tipExcerpt(text: string, limit: u64)->String
{
    var end = Math.min(text.count, limit)
    while end < text.count and end > 0 and (text[end] & 0xC0) == 0x80
    {
        end -= 1
    }

    var excerpt = safeMediaText(text[until end])
    if end < text.count
    {
        excerpt += "…"
    }

    return excerpt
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
