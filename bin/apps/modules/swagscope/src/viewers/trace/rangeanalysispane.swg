#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

func configureTimingPane(pane: *Wnd)
{
    let size = pane.themeMetrics()
    pane.dockStyle       = .Bottom
    pane.margin.y        = 2 * size.action_Gap
    pane.padding         = {size.inspector_LabelGap, 2 * size.action_Gap, size.inspector_LabelGap, 2 * size.action_Gap}
    pane.backgroundStyle = .Transparent
}

func paintTimingPane(pane: *Wnd, painter: *Painter)
{
    let box    = pane.clientRect()
    let colors = pane.themeColors()
    let radius = pane.themeMetrics().corner_Control
    painter.fillRoundRect(box, radius, radius, colors.surface)
    painter.drawRoundRect(box, radius, radius, colors.line)
}

#[Swag.ReflectPublic]
struct RangeAnalysisPane
{
    using wnd: Wnd

    late
    {
        timeline: *Timeline
        summary:  *Label
        list:     *ListCtrl
        close:    *IconButton
    }

    order:  RangeSort
    report: RangeAnalysisReport
    active: RangeAnalysisRequest
    task:   Swag.Task!{RangeAnalysisReport}
    queued: bool
}

impl RangeAnalysisPane
{
    func create(parent: *Wnd, timeline: *Timeline)->*RangeAnalysisPane
    {
        let size = parent.themeMetrics()
        let pane = Wnd.create!{RangeAnalysisPane}(parent, "scope.trace.analysis", {0, 0, 0, 6 * size.list_LineHeight})
        pane.timeline = timeline
        configureTimingPane(pane)
        let header = Wnd.create!{Wnd}(pane, "scope.trace.analysis.header", {0, 0, 0, size.control_InspectorHeight})
        header.dockStyle = .Top
        with pane.close = Viewer.createReadingButton(header, .WndClose)
        {
            .dockStyle  = .Right
            .sigPressed += func|pane|(_) { pane.sendCommandEvent(TraceCommands.CloseAnalysis) }
        }

        with pane.summary = Label.create(header, "", flags: .Ellipsis)
        {
            .dockStyle = .Center
            .margin.x  = size.list_Padding
            .setTextAlignment(.Left, .OpticalCenter)
        }

        with pane.list = ListCtrl.createMultiColumns(pane, {}, "scope.trace.analysis.rows")
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .updateFlags(.HotTrack | .Ellipsis | .StretchFirstColumn)
            .setSelectionMode(.Single)
            .setFirstColumnIconMargin(false)
            .header.form = .Transparent
            .addColumn("", 175)
            .addColumn("", 136)
            .addColumn("", 92, align: .Right)
            .addColumn("", 106, align: .Right)
            .addColumn("", 106, align: .Right)
            .onFillVirtualLine = func(list, line, index)
            {
                if line
                {
                    list.ancestorByType!{RangeAnalysisPane}()!.fillRow(line, index)
                }
            }

            .header.sigColumnClicked += func|pane|(_, column)
            {
                let key        = RangeColumns[column]
                let descending = pane.order.column == key ? not pane.order.descending : key >= .Occurrences
                let arg        = Format.toString("--column=%", column)
                pane.sendCommandEvent(TraceCommands.SortAnalysis, [arg.toString(), descending ? "--descending=true" : "--descending=false"])
            }

            .sigLeftDoubleClicked += func|pane|(_, _)
            {
                pane.reveal()
            }

            .sigKeyPressed += func|pane|(_, evt)
            {
                if evt.key == .Return
                {
                    pane.reveal()
                    evt.accepted = true
                }
            }
        }

        pane.retranslate()
        return pane
    }

    mtd arrange(available: f32)
    {
        let height = Math.min(available * 0.42, 12 * .themeMetrics().list_LineHeight)
        .resize(.position.width, height, computeLayout: false)
    }

    private mtd retranslate()
    {
        let words = texts()
        .close.toolTip = words.cmd_CloseAnalysis
        for title, index in [words.ui_AnalysisEvent, words.ui_AnalysisTrack, words.ui_AnalysisCount, words.ui_AnalysisInclusive, words.ui_AnalysisSelf]
        {
            .list.header.itemForColumn(cast(u32, index)).name = title
        }

        .list.header.invalidate()
        .updateSummary()
    }

    private mtd fillRow(line: *ListLine, index: u32)
    {
        if index < .report.rows.count
        {
            let row   = ref .report.rows[index]
            let track = ref .timeline.document.tracks[row.first.track]
            line.setItem(0, row.name)
            line.setItem(1, track.label)
            let values = [Format.toString("%", row.occurrences), timeText(row.inclusiveUs), timeText(row.selfUs)]
            for ref value, column in values
            {
                with let item = line.setItem(cast(u32, column) + 2, value.toString())
                {
                    .horzAlign = .Right
                    .mono      = true
                }
            }
        }
    }

    private mtd reveal()
    {
        if .list.focusIndex < .report.rows.count
        {
            sendSelection(me, .report.rows[.list.focusIndex].first, true)
        }
    }

    private mtd updateSummary()
    {
        let words = texts()
        if not .report.interval.hasDuration()
        {
            .summary.setText(words.ui_AnalysisNeedsRange)
            .summary.toolTip = ""
            return
        }

        let trackScope = .report.allVisible ? words.ui_AnalysisVisibleTracks : words.ui_AnalysisSelectedTracks
        let elapsed    = timeText(.report.interval.endUs - .report.interval.startUs)
        let totals     = .report.failed ? String.from(words.ui_AnalysisFailed) :
                         .report.ready ? Format.toString(words.ui_AnalysisTotals, timeText(.report.inclusiveUs), timeText(.report.selfUs), .report.occurrences) :
                         String.from(words.ui_AnalysisPending)
        let summary = Format.toString(words.ui_AnalysisSummary, elapsed, totals, trackScope, .report.tracks.count)
        var tooltip = summary
        for ref track in .report.tracks
        {
            let detail = .timeline.document.tracks[track.track].displayDetail()
            let label  = track.group.isEmpty() or track.group == track.label ? track.label : Format.toString("% / %", track.group, track.label)
            tooltip += Format.toString("\n%", label)
            if not detail.isEmpty()
            {
                tooltip += Format.toString(" · %", detail)
            }
        }

        .summary.setText(summary)
        .summary.toolTip = tooltip
    }

    mtd retire()->bool
    {
        .queued = false
        if .task.isPending()
        {
            .task.cancel()
            return false
        }

        return true
    }

    mtd dismiss()
    {
        discard .retire()
        .report = {}
        .list.setVirtualCount(0)
        .show(false)
    }

    mtd refresh()
    {
        if not .isLocallyVisible()
        {
            return
        }

        .report = {interval: .timeline.measurement, allVisible: true}
        for ref display in .timeline.tracks where display.shown and display.selected
        {
            .report.allVisible = false
            break
        }

        for ref track, index in .timeline.document.tracks
        {
            let display = ref .timeline.tracks[index]
            if display.shown and (.report.allVisible or display.selected)
            {
                .report.tracks.add({cast(u32, index), track.label, track.group, track.id})
            }
        }

        .list.setVirtualCount(0)
        .list.header.setSortIndicator(cast(u32, .order.column), .order.descending ? .Descending : .Ascending)
        .updateSummary()
        .queued = .report.interval.hasDuration()
        .task.cancel()
        .advance()
    }

    private mtd advance()
    {
        if .task.isPending()
        {
            return
        }

        if .task.isDone()
        {
            let cancelled = .task.isCancelled()
            var failure: Swag.Error
            var result    = catch .task.take() into failure orelse {}
            if not cancelled and not .queued and .isLocallyVisible()
            {
                .report.failed = not failure.isEmpty()
                if not .report.failed
                {
                    .report = #move result
                    .list.setVirtualCount(cast(u32, .report.rows.count))
                }

                .updateSummary()
            }
        }

        if not .queued
        {
            return
        }

        .queued = false
        .active = {interval: .report.interval, allVisible: .report.allVisible, sort: .order}
        for ref track in .report.tracks
        {
            .active.tracks.add(track.track)
        }

        let document = ref .timeline.document
        let request  = ref .active
        .task.submit(func|document, request|()->RangeAnalysisReport fail => try analyzeRange(document, request),
                     .taskNotifier(ref .task),
                     priority: .Background)
    }
}

private impl IWnd for RangeAnalysisPane
{
    mtd impl onPaint(evt: *PaintEvent) => paintTimingPane(me, evt.paintContext.painter)

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .task.cancel()
        .task.wait()
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        evt.accepted = evt.task == ref .task
        if evt.accepted and evt.submission == .task.currentSubmission()
        {
            .advance()
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .retranslate()
        }

        evt.accepted = false
    }
}
