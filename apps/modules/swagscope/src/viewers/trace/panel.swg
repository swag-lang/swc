#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    load:                Viewer.BackgroundLoad!{Document}
    services:            Viewer.HostServices
    commandTarget:       String
    timeline:            maybe *Timeline
    inspector:           maybe *Inspector
    searchNames:         Array!{u8}
    navigation:          maybe *Navigation
    late zoomLabel:      *IconButton
    late navigationHint: *HintLabel
    overview:            maybe *Overview
    body:                maybe *Wnd
    trackFinder:         maybe *Wnd
    trackFilterBox:      maybe *EditBox
    fileVersion:         File.Version
    analysis:            maybe *RangeAnalysisPane
    occurrences:         maybe *OccurrencePane
    frameAnalysis:       maybe *FrameAnalysisPane
    occurrenceFilters:   OccurrenceFilters
    searchMeasurement:   TraceInterval
}

impl Panel
{
    func create(host: Viewer.Host)->*Panel
    {
        with let result = Wnd.create!{Panel}(host.contentParent(), "scope.trace")
        {
            .services        = host.services()
            .backgroundStyle = .View
            .commandTarget   = Guid128.random().toString()
            let inset = .themeMetrics().floating_Inset
            .padding = {inset, 0, inset, .themeMetrics().inspector_RowGap}
        }

        result.navigation = Navigation.create(result, host.fileName())
        with result.navigationHint = HintLabel.create(result, id: "scope.trace.navigationHint")
        {
            .dockStyle = .Bottom
            .hide()
        }

        result.refreshNavigationHint()

        // The information group follows the footer layout used by other Scope viewers.
        const TraceZoomWidth = 72.0
        let info = host.createInfoGroup(TraceZoomWidth + result.themeMetrics().action_Gap)
        with result.zoomLabel = Viewer.createZoomButton(info, "scope.trace.zoom", texts().cmd_ZoomMenu, TraceZoomWidth)
        {
            .preferredSize.x = TraceZoomWidth
            .enable(false)
            .sigPressed += func|result|(_) { result.sendCommandEvent(TraceCommands.ZoomMenu) }
        }

        with result.body = Wnd.create!{Wnd}(result, "scope.trace.body")
        {
            .dockStyle   = .Center
            .hookOnEvent = func|result|(_, evt)
            {
                if evt is ResizeEvent
                {
                    if let body = result.body
                    {
                        let height = body.clientRect().height
                        result.analysis?.arrange(height)
                        result.frameAnalysis?.arrange(height)
                    }
                }

                return false
            }
        }

        result.fileVersion = catch File.version(host.fileName()) orelse File.Version{}
        result.load.start(host.fileName(), ref loadDocument, result)
        return result
    }

    mtd retire()->bool
    {
        let analyzed = not .analysis or .analysis.retire()
        return .load.retire() and analyzed
    }

    mtd openAnalysis()
    {
        let body     = unwrap .body
        let timeline = unwrap .timeline
        .hideFrameAnalysis()
        if let pane = .occurrences where pane.isLocallyVisible()
        {
            .hideOccurrences()
        }

        if not .analysis
        {
            let pane = RangeAnalysisPane.create(body, timeline)
            .analysis = pane
            timeline.sigAnalysisInput += func|pane|(_) { pane.refresh() }
        }

        let pane = .analysis
        pane.show(true)
        pane.arrange(body.clientRect().height)
        pane.refresh()
        body.applyLayout()
        pane.list.setFocus()
    }

    private mtd arrangeBottomViews()
    {
        if not .occurrences
        {
            return
        }

        let navigationHeight = .navigation!.position.height
        let overviewHeight   = .overview and .overview.isLocallyVisible() ? .overview.position.height : 0
        let hintHeight       = .navigationHint.isLocallyVisible() ? .navigationHint.position.height : 0
        let height           = Math.max(0, .clientRect().height - navigationHeight - overviewHeight - hintHeight)
        .occurrences?.arrange(height)
    }

    mtd toggleFrameAnalysis()
    {
        if let pane = .frameAnalysis where pane.isLocallyVisible()
        {
            .hideFrameAnalysis()
            .applyLayout()
            .timeline!.setFocus()
            return
        }

        if let pane = .occurrences where pane.isLocallyVisible()
        {
            .hideOccurrences()
        }

        if let pane = .analysis where pane.isLocallyVisible()
        {
            .closeAnalysis()
        }

        let body = unwrap .body
        if not .frameAnalysis
        {
            .frameAnalysis = FrameAnalysisPane.create(body, unwrap .timeline)
        }

        .frameAnalysis.show(true)
        .overview!.frameButton!.setChecked(true)
        .frameAnalysis.arrange(body.clientRect().height)
        body.applyLayout()
    }

    private mtd hideFrameAnalysis()
    {
        if let pane = .frameAnalysis where pane.isLocallyVisible()
        {
            pane.hide()
            .overview!.frameButton!.setChecked(false)
        }
    }

    mtd toggleOccurrences()
    {
        if let pane = .occurrences where pane.isLocallyVisible()
        {
            .hideOccurrences()
            .timeline!.setFocus()
            return
        }

        if let pane = .analysis where pane.isLocallyVisible()
        {
            .closeAnalysis()
        }

        .hideFrameAnalysis()
        if not .occurrences
        {
            .occurrences = OccurrencePane.create(me, me)
        }

        let pane = .occurrences
        pane.show(true)
        .navigation!.occurrences.setChecked(true)
        .arrangeBottomViews()
        pane.updateScope()
        .applyLayout()
        .services.searchChanged(me)
    }

    private mtd hideOccurrences()
    {
        .occurrences!.clearRows()
        .occurrences.show(false)
        .navigation!.occurrences.setChecked(false)
        .applyLayout()
    }

    private mtd searchInputsChanged(timeline: *Timeline)
    {
        .occurrences?.list.invalidate()
        let measure = timeline.measurement
        let changed = measure.startUs != .searchMeasurement.startUs or measure.endUs != .searchMeasurement.endUs
        .searchMeasurement = measure
        if .occurrenceFilters.selectedTracks or (.occurrenceFilters.measuredRange and changed)
        {
            .services.searchChanged(me)
        }
    }

    mtd closeAnalysis()
    {
        .analysis!.dismiss()
        .body!.applyLayout()
        .timeline!.setFocus()
    }

    private mtd reportDetails(timeline: *Timeline)
    {
        let duration = timeText(timeline.document.duration)
        let tracks   = timeline.document.tracks.count
        let events   = timeline.document.count
        let frames   = timeline.document.frameStats.samples.count
        let summary  = frames ? Format.toString(texts().ui_TotalFrames, duration, tracks, frames, events) :
                       Format.toString(texts().ui_Total, duration, tracks, events)
        .services.showDetails(me, summary)
    }

    private mtd refreshNavigationHint()
    {
        let size = .themeMetrics()
        with .navigationHint
        {
            .resize(.position.width, size.hintLine_Height, computeLayout: false)
            .clearHints()
            .addHint(Input.formatKeyShortcut(.None, .Space), texts().hint_Hold)
            .addHint("", texts().hint_Zoom)
            .addHint("", texts().hint_Pan)
        }
    }

    private mtd refreshZoom(timeline: *Timeline)
    {
        .zoomLabel.enable(timeline.document.count != 0)
        if timeline.document.count
        {
            let percent = timeline.document.duration / timeline.span * 100
            let label   = percent < 10_000 ? Format.toString("% %", cast(u32, Math.round(percent)), "%") :
                          Format.toString("%{g3}×", percent / 100)
            if .zoomLabel.text() != label
            {
                .zoomLabel.setText(label)
            }
        }
    }

    mtd showZoomMenu()
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        let timeline = unwrap .timeline
        let menu     = MenuCtrl.createPopup(me, owner: me)
        let size     = themeRowIconSize(.themeMetrics())
        for id in [TraceCommands.Fit, TraceCommands.ZoomIn, TraceCommands.ZoomOut]
        {
            let info     = commandInfo(id)
            let disabled = id == TraceCommands.ZoomIn ? timeline.span <= timeline.minimumSpan() :
                           id == TraceCommands.ZoomOut and timeline.span >= timeline.document.duration
            menu.addItem(info.title, id, .theme().icon(info.glyph, size), disabled: disabled, checked: id == TraceCommands.Fit and timeline.span == timeline.document.duration)
        }

        discard menu.doModal(.zoomLabel, autoDestroy: true)
    }

    private mtd sizeInspector()
    {
        if let inspector = .inspector
        {
            let width  = .clientRect().width - .padding.x - .padding.z
            let target = Math.min(.themeMetrics().inspector_Width, Math.max(1, width * 0.42))
            inspector.resize(target, inspector.position.height, computeLayout: false)
        }
    }

    mtd refreshSelection()
    {
        let timeline  = unwrap .timeline
        let inspector = unwrap .inspector
        let visible   = timeline.document.contains(timeline.selection)
        if inspector.isLocallyVisible() != visible
        {
            inspector.show(visible)
            .body!.applyLayout()
        }

        .overview?.invalidate()
        .frameAnalysis?.chart.invalidate()
        inspector.refresh()
    }

    mtd searchApi()->Viewer.SearchApi
    {
        return {
            describe: func(presentation)
            {
                presentation.placeholder    = texts().ui_Find
                presentation.useTextOptions = false
            },
            clear: func|view = me|()
            {
                view.occurrences?.clearRows()
            },
            collectMatches: func|view = me|(query, options, progress, matches) => view.find(query, options, progress, matches),
            revealMatch: func|view = me|(match, _) => view.reveal(match)}
    }

    private mtd find(query: string, options: Viewer.SearchOptions, progress: *u64, matches: *Array!{Viewer.SearchMatch})->bool
    {
        if not .timeline
        {
            return not .load.isPending()
        }

        let timeline = .timeline
        if not query.count
        {
            return true
        }

        var matcher  = catch Viewer.createNameMatcher(query, options) { return true }
        let document = ref timeline.document
        let filters  = ref .occurrenceFilters
        let range    = timeline.measurement
        if filters.measuredRange and not range.hasDuration()
        {
            return true
        }

        const PerPass    = 8192_u64
        const MatchLimit = ViewerWindow.SearchMatchLimit + 1

        // Collect a bounded batch per call and test a repeated event name only once.
        if not deref progress
        {
            .searchNames.clear()
            .searchNames.resize(document.names.count)
        }

        let cursor     = (deref progress) >> 1
        var trackIndex = cast(u32, cursor >> 32)
        var eventIndex = cast #wrap (u32, cursor)
        var processed: u64
        while trackIndex < document.tracks.count and processed < PerPass and matches.count < MatchLimit
        {
            let track   = ref document.tracks[trackIndex]
            let display = ref timeline.tracks[trackIndex]
            if eventIndex >= track.events.count or (filters.selectedTracks and (not display.shown or not display.selected))
            {
                trackIndex += 1
                eventIndex = 0
                processed  += 1
                continue
            }

            let event = ref track.events[eventIndex]
            if filters.measuredRange and event.start >= range.endUs
            {
                trackIndex += 1
                eventIndex = 0
                processed  += 1
                continue
            }

            let duration = event.end - event.start
            let inRange  = not filters.measuredRange or
                           event.end > range.startUs or
                           (duration == 0 and event.start == range.startUs)
            if not inRange or duration < filters.minDurationUs or duration > filters.maxDurationUs
            {
                eventIndex += 1
                processed  += 1
                continue
            }

            let cached = ref .searchNames[event.name]
            if not deref cached
            {
                deref cached = 1
                for _ in matcher.findAll(document.names[event.name])
                {
                    deref cached = 2
                    break
                }
            }

            if deref cached == 2 and .matchesOccurrenceArgument(document, {trackIndex, eventIndex}, ref processed)
            {
                matches.add({major: trackIndex, minor: eventIndex, length: document.names[event.name].length})
            }

            eventIndex += 1
            processed  += 1
        }

        deref progress = (((cast(u64, trackIndex) << 32) | cast(u64, eventIndex)) << 1) | 1
        return trackIndex >= document.tracks.count or matches.count >= MatchLimit
    }

    private mtd matchesOccurrenceArgument(document: *const Document, location: Location, work: *u64)->bool
    {
        let filters = ref .occurrenceFilters
        if filters.argumentKey.isEmpty()
        {
            return true
        }

        // Charge larger metadata records against the same budget as the name scan.
        deref work += 8 + document.event(location).argsSize / 128
        let arguments = catch document.eventArguments(location) { return false }
        for ref arg in arguments where arg.name == filters.argumentKey
        {
            if filters.argumentValue.isEmpty() or
               Utf8.contains(arg.value, filters.argumentValue.toString())
            {
                return true
            }
        }

        return false
    }

    private mtd reveal(match: Viewer.SearchMatch)->bool
    {
        if not .timeline
        {
            return false
        }

        let timeline = .timeline
        let location = Location{cast(u32, match.major), cast(u32, match.minor)}
        if not timeline.document.contains(location)
        {
            return false
        }

        timeline.select(location, reveal: true)
        return true
    }
}

private impl IWnd for Panel
{
    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        var document: Document
        let failure = .load.finishDiagnostic(ref document)
        if failure.kind != .None
        {
            .services.failed(me, ref failure)
            return
        }

        // The inspector joins the docking layout only while an event is selected.
        let body     = unwrap .body
        let timeline = Timeline.create(body, #move document)
        .timeline  = timeline
        .inspector = Inspector.create(body, timeline)
        .sizeInspector()
        .overview = Overview.create(me, timeline)
        .overview.show(timeline.document.count != 0)
        timeline.sigSelection += func|view = me|(_)
        {
            view.refreshSelection()
        }

        timeline.sigAnalysisInput += func|view = me, timeline|(_)
        {
            view.searchInputsChanged(timeline)
        }

        timeline.sigViewport += func|view = me, timeline|(_)
        {
            view.refreshZoom(timeline)
            view.overview!.invalidate()
        }

        .navigation!.refresh(timeline)
        .navigationHint.show(timeline.document.count != 0)
        .refreshZoom(timeline)
        .applyLayout()
        .reportDetails(timeline)
        .services.loadingChanged(me)
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .sizeInspector()
        .arrangeBottomViews()
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged or evt.kind == .ThemeChanged
        {
            .refreshNavigationHint()
        }

        if evt.kind == .LanguageChanged
        {
            .occurrences?.translate()
            .frameAnalysis?.translate()
            .translateTrackFinder()
            .zoomLabel.toolTip = texts().cmd_ZoomMenu
            if let timeline = .timeline
            {
                .reportDetails(timeline)
            }
        }

        evt.accepted = false
    }

    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.trace.")
        if evt.accepted
        {
            let arguments = CommandLine.argumentViews(evt.arguments.toSlice())

            // The trace owns these commands even when a request fails validation.
            catch .runCommand(evt.id, arguments.toSlice())
        }
    }
}
