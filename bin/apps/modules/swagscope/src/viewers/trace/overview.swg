#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

private enum OverviewDrag
{
    None
    Move
    Start
    End
}

#[Swag.ReflectPublic]
struct Overview
{
    using wnd: Wnd

    late
    {
        timeline: *Timeline
        labelFont, monoFont: *Font
    }

    frameButton: maybe *IconButton
    drag:        OverviewDrag
    anchor:      f64
}

impl Overview
{
    func create(parent: *Wnd, timeline: *Timeline)->*Overview
    {
        let size        = parent.themeMetrics()
        let height      = size.toast_Height + size.inspector_Padding + size.action_Gap
        with let result = Wnd.create!{Overview}(parent, "scope.trace.overview", {0, 0, 0, height})
        {
            .timeline  = timeline
            .dockStyle = .Top
            .refreshFonts()
        }

        if timeline.document.frameStats.samples.count
        {
            with let button = Viewer.createReadingButton(result, .Histogram, .Toggle)
            {
                .dockStyle  = .None
                .toolTip    = texts().cmd_ToggleFrameAnalysis
                .sigPressed += func|result|(_) { result.sendCommandEvent(TraceCommands.ToggleFrameAnalysis) }
            }

            result.frameButton = button
            result.arrangeFrameButton()
        }

        return result
    }

    private mtd arrangeFrameButton()
    {
        if let button = .frameButton
        {
            let size     = .themeMetrics()
            let graph    = .graph()
            let width    = size.control_InspectorHeight
            let height   = Math.min(width, button.maxSize.y)
            let labelEnd = graph.x + Math.ceil(Painter.measureString(texts().ui_Overview, .labelFont).width)
            let x        = Math.min(labelEnd + size.action_Gap, Math.max(graph.x, graph.right() - width))
            button.setPosition(x, Math.round((graph.y - height) * 0.5), width, height)
            button.toolTip = texts().cmd_ToggleFrameAnalysis
        }
    }

    private mtd refreshFonts()
    {
        let size = .themeMetrics()
        .labelFont = .theme().createDefaultFont(size.wnd_TitleFontSize)
        .monoFont  = .theme().createDefaultFontFs(size.keycap_FontSize)
    }

    mtd graph()->Math.Rectangle
    {
        let box   = .clientRect()
        let size  = .themeMetrics()
        let inset = size.inspector_LabelGap
        let top   = box.y + .labelFont.height + inset + size.action_Gap
        return {box.x + inset, top, Math.max(0, box.width - 2 * inset), Math.max(0, box.bottom() - top - inset - size.inspector_RowGap)}
    }

    private mtd const xAt(box: Math.Rectangle, time: f64)->f32
    {
        return box.x + box.width * cast(f32, time / .timeline.document.duration)
    }

    private mtd const timeAt(box: Math.Rectangle, x: f32)->f64
    {
        return .timeline.document.duration * cast(f64, Math.clamp((x - box.x) / box.width, 0, 1))
    }

    private mtd startDrag(point: Math.Point)->bool
    {
        let box = .graph()
        if not box.contains(point) or box.width <= 0 or not .timeline.document.count
        {
            return false
        }

        let time  = .timeAt(box, point.x)
        let total = .timeline.document.duration
        let start = .timeline.start
        let span  = .timeline.span
        let left  = .xAt(box, start)
        let right = .xAt(box, start + span)
        let grip  = Math.min(.themeMetrics().action_Gap, (right - left) * 0.25)
        .drag = .Move
        if span < total and Math.abs(point.x - left) <= grip
        {
            .drag   = .Start
            .anchor = start + span
        }
        else if span < total and Math.abs(point.x - right) <= grip
        {
            .drag   = .End
            .anchor = start
        }
        else
        {
            if span == total
            {
                .timeline.setRange(time - span / 6, span / 3)
            }
            else if time < start or time > start + span
            {
                .timeline.setRange(time - span / 2, span)
            }

            .anchor = time - .timeline.start
        }

        .captureMouse()
        return true
    }

    private mtd moveDrag(point: Math.Point)
    {
        let box = .graph()
        if box.width <= 0
        {
            return
        }

        let time    = .timeAt(box, point.x)
        let minimum = .timeline.minimumSpan()
        switch .drag
        {
        case .Start:
            let left = Math.min(time, .anchor - minimum)
            .timeline.setRange(left, .anchor - left)

        case .End:
            .timeline.setRange(.anchor, Math.max(minimum, time - .anchor))

        case .Move:
            .timeline.setRange(time - .anchor, .timeline.span)

        case .None:
            break
        }
    }

    private mtd paintActivity(painter: *Painter, box: Math.Rectangle)
    {
        let colors = .themeColors()
        let ground = colors.ground
        let muted  = Color.lerp(ground, colors.softText, 0.21)
        let active = Color.lerp(ground, colors.arc, 0.26)
        painter.fillRect(box, ground)
        let step   = box.width / OverviewBins
        let bottom = box.bottom()
        let left   = .xAt(box, .timeline.start)
        let right  = Math.max(left + 1, .xAt(box, .timeline.start + .timeline.span))
        let zoomed = .timeline.span < .timeline.document.duration
        painter.pushClippingRect(box)
        defer painter.popClippingRect()

        var run:    Math.Rectangle
        var inView: bool
        for activity, index in .timeline.document.overview where activity > 0
        {
            let first = Math.floor(box.x + step * cast(f32, index))
            let next  = Math.floor(box.x + step * cast(f32, index + 1))
            if first == next
            {
                continue
            }

            let height = activity * box.height
            let focus  = zoomed and first >= left and first < right

            // Adjacent bins with the same height and ink form one bar.
            if run.width and run.right() == first and run.height == height and inView == focus
            {
                run.width = next - run.x
            }
            else
            {
                if run.width
                {
                    painter.fillRect(run, inView ? active : muted)
                }

                run    = {first, bottom - height, next - first, height}
                inView = focus
            }
        }

        if run.width
        {
            painter.fillRect(run, inView ? active : muted)
        }
    }

    private mtd paintRange(painter: *Painter, box: Math.Rectangle)
    {
        let colors = .themeColors()
        let size   = .themeMetrics()
        let left   = .xAt(box, .timeline.start)
        let right  = Math.min(box.right(), Math.max(left + 2, .xAt(box, .timeline.start + .timeline.span)))
        let radius = size.corner_Chip
        let range  = Math.Rectangle{left, box.y, right - left, box.height}
        if .timeline.span < .timeline.document.duration
        {
            painter.fillRoundRect(range, radius, radius, colors.arc.withAlphaF32(0.10))
            painter.drawRoundRect(range, radius, radius, colors.arc)
            if range.width > 4 * size.action_Gap
            {
                let grip = 2 * size.action_Gap
                painter.fillRect({left + size.action_Gap, box.center().y - grip * 0.5, 1, grip}, colors.arc)
                painter.fillRect({right - size.action_Gap, box.center().y - grip * 0.5, 1, grip}, colors.arc)
            }
        }

        let selected = .timeline.selection
        if .timeline.document.contains(selected)
        {
            let marker = .xAt(box, .timeline.document.event(selected).start)
            painter.fillRect({marker, box.y + size.action_Gap, 1, box.height - 2 * size.action_Gap}, colors.arc)
        }
    }
}

private impl IWnd for Overview
{
    mtd impl onResizeEvent(_: *ResizeEvent) => .arrangeFrameButton()

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .ThemeChanged
        {
            .refreshFonts()
        }

        .arrangeFrameButton()
        .invalidate()
        evt.accepted = false
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let box = .graph()
        if not .timeline.document.count or box.width <= 0 or box.height <= 0
        {
            return
        }

        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let size    = .themeMetrics()
        var rect    = .clientRect()
        rect.height -= size.inspector_RowGap
        let radius = size.corner_Control
        painter.fillRoundRect(rect, radius, radius, colors.surface)
        painter.drawRoundRect(rect, radius, radius, colors.line)
        let range      = Format.toString("% – %", timeText(.timeline.start), timeText(.timeline.start + .timeline.span))
        let gap        = size.action_Gap
        let center     = (rect.y + box.y) * 0.5
        let labelText  = texts().ui_Overview
        let labelEnd   = .frameButton ? .frameButton.position.x - gap : box.right()
        let label      = Painter.elideString(labelText, .labelFont, Math.max(0, labelEnd - box.x))
        let rangeStart = (.frameButton ? .frameButton.position.right() : box.x + Painter.measureString(label, .labelFont).width) + gap
        painter.drawString(box.x, Math.round(center - .labelFont.height * 0.5), label, .labelFont, colors.softText)
        if rangeStart < box.right()
        {
            let time  = Painter.elideStringMiddle(range, .monoFont, box.right() - rangeStart)
            let width = Painter.measureString(time, .monoFont).width
            painter.drawString(box.right() - width, Math.round(center - .monoFont.height * 0.5), time, .monoFont, colors.softText)
        }

        .paintActivity(painter, box)
        .paintRange(painter, box)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let point = .surfaceToLocal(evt.surfacePos)
        switch evt.kind
        {
        case .Pressed where evt.button == .Left:
            evt.accepted = .startDrag(point)

        case .Move where .drag != .None:
            .moveDrag(point)

        case .Released where .drag != .None:
            .drag = .None
            .releaseMouse()

        default:
            evt.accepted = false
        }
    }
}
