#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

private const FrameQuantiles = [0.50_f64, 0.95_f64, 1.0_f64]

struct FrameAnalysisOptions
{
    #[CommandLine.ArgParams(help: "Time a frame may take, in milliseconds.")]
    budgetMs: f64 = 1000.0 / 60.0

    #[CommandLine.ArgParams(help: "List only the frames that take longer.")]
    overBudget: bool
}

struct FrameTimingReading
{
    frameIndex:    s64 = -1
    location:      Location
    startUs, periodUs, durationUs: f64
    submissionEnd: bool
    measuredGpu:   bool
    gpuStartUs, gpuEndUs, gpuExtentUs, gpuBusyUs: f64
    clock:         FrameClock
}

private func frameTimingReading(frame: *const FrameTiming)->FrameTimingReading
{
    return {frameIndex: frame.frameIndex, location: frame.location, startUs: frame.startUs,
            periodUs: frame.periodUs, durationUs: frame.durationUs, submissionEnd: frame.submissionEnd,
            measuredGpu: frame.gpuCount != 0,
            gpuStartUs: frame.gpuStartUs, gpuEndUs: frame.gpuEndUs, gpuExtentUs: frame.gpuEndUs - frame.gpuStartUs,
            gpuBusyUs: frame.gpuBusyUs, clock: frame.clock}
}

struct FrameAnalysisReport
{
    budgetUs:           f64
    overBudgetOnly:     bool
    periodCount, overBudgetCount: u32
    median, p95, worst: FrameTimingReading
    frames:             Array!{FrameTimingReading}
}

private struct FramePeriodChart
{
    using wnd: Wnd
    late pane: *FrameAnalysisPane
}

#[Swag.ReflectPublic]
struct FrameAnalysisPane
{
    using wnd: Wnd

    late
    {
        timeline:           *Timeline
        chart:              *FramePeriodChart
        list:               *ListCtrl
        budget:             *EditBox
        budgetLabel, limit: *Label
        overBudget:         *CheckButton
        close:              *IconButton
    }

    readings: Array!{*PushButton}
    options:  FrameAnalysisOptions
}

impl FrameAnalysisPane
{
    func create(parent: *Wnd, timeline: *Timeline)->*FrameAnalysisPane
    {
        let size = parent.themeMetrics()
        let pane = Wnd.create!{FrameAnalysisPane}(parent, "scope.trace.frameAnalysis", {0, 0, 0, 12 * size.list_LineHeight})
        pane.timeline = timeline
        configureTimingPane(pane)
        let header = Wnd.create!{Wnd}(pane, "scope.trace.frameAnalysis.controls", {0, 0, 0, size.control_InspectorHeight})
        header.dockStyle = .Top
        with pane.close = Viewer.createReadingButton(header, .WndClose)
        {
            .dockStyle  = .Right
            .sigPressed += func|pane|(_) { pane.sendCommandEvent(TraceCommands.ToggleFrameAnalysis) }
        }

        let words = texts()
        with pane.overBudget = CheckButton.create(header, words.ui_OverBudget)
        {
            .dockStyle  = .Left
            .margin.z   = TraceSpacing
            .sigChanged += func|pane|(_)
            {
                pane.sendCommandEvent(TraceCommands.SetFrameBudget, [pane.overBudget.isChecked() ? "--over-budget=true" : "--over-budget=false"])
            }
        }

        with pane.budgetLabel = Label.create(header, words.ui_BudgetUnit, {0, 0, 0, size.control_InspectorHeight})
        {
            .dockStyle = .Left
            .margin.z  = TraceSpacing
        }

        with pane.budget = EditBox.create(header, "", {0, 0, size.inspector_LabelWidth * 0.7, 0}, "scope.trace.frameAnalysis.budget")
        {
            .dockStyle   = .Left
            .margin.z    = TraceSpacing
            .hookOnEvent = func|pane|(_, evt)
            {
                switch evt
                {
                case KeyEvent as key where key.kind == .Pressed and key.key == .Return:
                    pane.applyBudget()
                    key.accepted = true
                    return true
                }

                return false
            }
        }

        with pane.limit = Label.create(header, "", flags: .Ellipsis)
        {
            .dockStyle = .Center
            .setTextAlignment(.Left, .OpticalCenter)
        }

        let summary = Wnd.create!{Wnd}(pane, "scope.trace.frameAnalysis.quantiles", {0, 0, 0, size.control_InspectorHeight})
        summary.dockStyle = .Top
        for index in FrameQuantiles.count
        {
            with let button = PushButton.create(summary, "", form: .Flat)
            {
                .dockStyle  = .Left
                .margin.z   = TraceSpacing
                .sigPressed += func|pane, index|(_)
                {
                    if let frame = pane.timeline.document.frameStats.quantile(FrameQuantiles[index])
                    {
                        sendSelection(pane, frame.location, true)
                    }
                }
            }

            pane.readings.add(button)
        }

        with pane.chart = Wnd.create!{FramePeriodChart}(pane, "scope.trace.frameAnalysis.chart", {0, 0, 0, 2.5 * size.list_LineHeight})
        {
            .pane      = pane
            .dockStyle = .Top
            .margin.w  = TraceSpacing
        }

        with pane.list = ListCtrl.createMultiColumns(pane, {}, "scope.trace.frameAnalysis.rows")
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .updateFlags(.HotTrack | .Ellipsis | .StretchFirstColumn)
            .setSelectionMode(.Single)
            .setFirstColumnIconMargin(false)
            .header.form = .Transparent
            .addColumn("", 136)
            .addColumn("", 104, align: .Right)
            .addColumn("", 95, align: .Right)
            .addColumn("", 91, align: .Right)
            .addColumn("", 96, align: .Right)
            .header.updateFlags(remove: .Clickable | .Separators)
            .header.setSortIndicator(2, .Descending)
            .onFillVirtualLine = func(list, line, index)
            {
                if line
                {
                    list.ancestorByType!{FrameAnalysisPane}()!.fillRow(line, index)
                }
            }

            .sigLeftDoubleClicked += func|pane|(_, _)
            {
                pane.openRow()
            }

            .sigKeyPressed += func|pane|(_, evt)
            {
                if evt.key == .Return
                {
                    pane.openRow()
                    evt.accepted = true
                }
            }
        }

        pane.translate()
        return pane
    }

    mtd arrange(available: f32)
    {
        let height = Math.min(available * 0.56, 14 * .themeMetrics().list_LineHeight)
        .resize(.position.width, height, computeLayout: false)
    }

    private mtd applyBudget()
    {
        let arg  = Format.toString("--budget-ms=%", .budget.text())
        let view = unwrap .ancestorByType!{Panel}()
        var failure: Swag.Error
        catch view.runCommand(TraceCommands.SetFrameBudget, [arg.toString()]) into failure
        if not failure.isEmpty()
        {
            .limit.setText(texts().err_FrameBudget)
        }
    }

    mtd translate()
    {
        let words = texts()
        .close.toolTip  = words.cmd_ToggleFrameAnalysis
        .budget.setToolTip(words.ui_FrameBudget)
        .budget.addToolTipHint(Input.formatKeyShortcut(.None, .Return), words.hint_Apply)
        .budgetLabel.setText(words.ui_BudgetUnit)
        .overBudget.name.set(words.ui_OverBudget)
        .overBudget.invalidateLayout()
        .chart.toolTip = words.ui_FrameChartHelp
        for title, index in [words.ui_FrameNumber, words.ui_FrameStart, words.ui_FramePeriodColumn, words.ui_FrameDurationColumn, words.ui_GpuBusy]
        {
            .list.header.itemForColumn(cast(u32, index)).name = title
        }

        .list.header.invalidate()
        .refresh()
    }

    mtd refresh()
    {
        let stats = ref .timeline.document.frameStats
        let words = texts()
        let count = stats.overBudget(.options.budgetMs * 1000)
        .budget.setText(Format.toString("%{g7}", .options.budgetMs), notify: false)
        .overBudget.setState(.options.overBudget ? .Checked : .Unchecked)
        .limit.setText(Format.toString(words.ui_BudgetCount, count, stats.periodCount))
        for label, index in [words.ui_MedianPeriod, words.ui_P95Period, words.ui_WorstPeriod]
        {
            let frame = stats.quantile(FrameQuantiles[index])
            let value = frame ? timeText(frame.periodUs) : String.from(words.ui_TimingUnavailable)
            .readings[index].setText(Format.toString(label, value))
            .readings[index].enable(frame != null)
        }

        .list.setVirtualCount(.options.overBudget ? count : cast(u32, stats.ranked.count))
        .chart.show(stats.periodCount != 0)
        .overBudget.enable(stats.periodCount != 0)
        .chart.invalidate()
    }

    mtd report()->FrameAnalysisReport
    {
        let stats  = ref .timeline.document.frameStats
        let budget = .options.budgetMs * 1000
        let count  = stats.overBudget(budget)
        var result = FrameAnalysisReport{budgetUs: budget, overBudgetOnly: .options.overBudget,
                                         periodCount: stats.periodCount, overBudgetCount: count}
        if let frame = stats.quantile(0.50)
        {
            result.median = frameTimingReading(frame)
        }

        if let frame = stats.quantile(0.95)
        {
            result.p95 = frameTimingReading(frame)
        }

        if let frame = stats.quantile(1.0)
        {
            result.worst = frameTimingReading(frame)
        }

        let limit = .options.overBudget ? count : stats.ranked.count
        for index in limit
        {
            result.frames.add(frameTimingReading(ref stats.samples[stats.ranked[index]]))
        }

        return result
    }

    private mtd fillRow(line: *ListLine, index: u32)
    {
        let stats   = ref .timeline.document.frameStats
        let frame   = ref stats.samples[stats.ranked[index]]
        let unknown = texts().ui_TimingUnavailable
        line.setItem(0, .timeline.document.eventName(frame.location))
        let types = [timeText(frame.startUs),
                     frame.periodUs > 0 ? timeText(frame.periodUs) : String.from(unknown),
                     frame.durationUs > 0 ? timeText(frame.durationUs) : String.from(unknown),
                     frame.gpuCount != 0 ? timeText(frame.gpuBusyUs) : String.from(unknown)]
        for ref value, column in types
        {
            with let item = line.setItem(cast(u32, column) + 1, value.toString())
            {
                .mono      = true
                .horzAlign = .Right
            }
        }
    }

    private mtd openRow()
    {
        let index = .list.focusIndex
        if index < .list.lineCount()
        {
            let stats = ref .timeline.document.frameStats
            sendSelection(me, stats.samples[stats.ranked[index]].location, true)
        }
    }
}

private impl IWnd for FrameAnalysisPane
{
    mtd impl onPaint(evt: *PaintEvent) => paintTimingPane(me, evt.paintContext.painter)
}

impl FramePeriodChart
{
    mtd graph()->Math.Rectangle
    {
        let box   = .clientRect()
        let size  = .themeMetrics()
        let inset = TraceSpacing
        let band  = cast(f32, size.keycap_FontSize) + 2 * inset
        return {box.x + inset, box.y + inset, Math.max(0, box.width - 2 * inset), Math.max(0, box.height - inset - band)}
    }
}

private impl IWnd for FramePeriodChart
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let box      = .clientRect()
        let graph    = .graph()
        let timeline = .pane.timeline
        let stats    = ref timeline.document.frameStats
        let worst    = stats.quantile(1.0)
        if graph.isEmpty() or not worst
        {
            return
        }

        let budget  = .pane.options.budgetMs * 1000
        let highest = Math.max(budget, worst.periodUs)
        let step    = graph.width / OverviewBins
        let colors  = .themeColors()
        let size    = .themeMetrics()
        let font    = .theme().createDefaultFontFs(size.keycap_FontSize)
        let painter = evt.paintContext.painter
        painter.fillRoundRect(box, size.corner_Chip, size.corner_Chip, colors.surface)
        let baseline = graph.bottom() - 1
        let budgetY  = baseline - cast(f32, budget / highest) * (graph.height - 2)
        painter.fillRect({graph.x, budgetY, graph.width, 1}, colors.strongLine)
        painter.fillRect({graph.x, baseline, graph.width, 1}, colors.line)
        let selected = timeline.selection
        var active: Location
        if timeline.document.contains(selected)
        {
            let event = timeline.document.event(selected)
            if let timing = event.isFrame ? timeline.document.timingAt(selected) : timeline.document.timing(event.frame)
            {
                active = timing.location
            }
        }

        for bin, index in stats.peaks where bin
        {
            let sample   = ref stats.samples[bin - 1]
            let exceeded = sample.periodUs > budget
            if .pane.options.overBudget and not exceeded
            {
                continue
            }

            let height   = Math.max(1, cast(f32, sample.periodUs / highest) * (graph.height - 2))
            let isActive = active.track == sample.location.track and active.event == sample.location.event
            let ink      = isActive ? colors.signature : exceeded ? colors.caution : colors.arc
            let x        = graph.x + step * cast(f32, index)
            painter.fillRect({x, baseline - height, Math.min(graph.right() - x, Math.max(2, step)), height}, ink)
        }

        let end = timeText(timeline.document.duration)
        painter.drawString(graph.x, graph.bottom() + 1, "0", font, colors.softText)
        painter.drawString(graph.right() - Painter.measureString(end, font).width, graph.bottom() + 1, end, font, colors.softText)
        let limit = timeText(budget)
        let width = Painter.measureString(limit, font).width
        let top   = Math.max(graph.y, budgetY - font.height)
        let left  = graph.right() - width
        painter.fillRect({left - 2, top, width + 2, font.height}, colors.surface)
        painter.drawString(left, top, limit, font, colors.softText)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        evt.accepted = false
        let box   = .graph()
        let point = .surfaceToLocal(evt.surfacePos)
        if not box.contains(point) or box.width <= 0
        {
            return
        }

        let stats    = ref .pane.timeline.document.frameStats
        let bin      = Math.min(OverviewBins - 1, cast(u32, (point.x - box.x) / box.width * OverviewBins))
        let radius   = cast(u32, Math.ceil(3 * OverviewBins / box.width))
        let first    = bin - Math.min(bin, radius)
        let last     = Math.min(OverviewBins - 1, bin + radius)
        var best: u32
        var distance = radius + 1
        for index in first to last
        {
            let peak  = stats.peaks[index]
            let delta = Math.max(index, bin) - Math.min(index, bin)
            if peak and
               delta < distance and
               (not .pane.options.overBudget or stats.samples[peak - 1].periodUs > .pane.options.budgetMs * 1000)
            {
                best     = peak
                distance = delta
            }
        }

        if evt.kind == .Released and evt.button == .Left and best
        {
            sendSelection(me, stats.samples[best - 1].location, true)
            evt.accepted = true
        }
        else if evt.kind == .Move
        {
            if best
            {
                let frame = ref stats.samples[best - 1]
                .toolTip = Format.toString("% · %", .pane.timeline.document.eventName(frame.location), timeText(frame.periodUs))
            }
            else
            {
                .toolTip = texts().ui_FrameChartHelp
            }
        }
    }
}
