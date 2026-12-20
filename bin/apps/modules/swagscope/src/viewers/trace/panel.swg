#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    load:          Viewer.BackgroundLoad!{Document}
    services:      Viewer.HostServices
    commandTarget: String
    timeline:      maybe *Timeline
    inspector:     maybe *Inspector
    searchNames:   Array!{u8}
    navigation:    maybe *Navigation
    overview:      maybe *Overview
    body:          maybe *Wnd
    analysis:      maybe *RangeAnalysisPane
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
            let inset        = .themeMetrics().floating_Inset
            .padding         = {inset, 0, inset, .themeMetrics().inspector_RowGap}
        }

        result.navigation = Navigation.create(result, host.fileName())
        with result.body = Wnd.create!{Wnd}(result, "scope.trace.body")
        {
            .dockStyle = .Center
        }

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
        let body = unwrap .body
        let timeline = unwrap .timeline
        if not .analysis
        {
            let pane = RangeAnalysisPane.create(body, timeline)
            .analysis = pane
            timeline.sigAnalysisInput += func|pane|(_) { pane.refresh() }
            body.hookOnEvent = func|body, pane|(_, evt)
            {
                if evt is ResizeEvent
                {
                    pane.arrange(body.clientRect().height)
                }

                return false
            }
        }

        let pane = .analysis
        pane.show(true)
        pane.arrange(body.clientRect().height)
        pane.refresh()
        body.applyLayout()
        pane.list.setFocus()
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
        let frames   = timeline.document.frames.count
        let summary  = frames ? Format.toString(texts().ui_TotalFrames, duration, tracks, frames, events) :
                               Format.toString(texts().ui_Total, duration, tracks, events)
        .services.showDetails(me, summary)
    }

    private mtd sizeInspector()
    {
        if let inspector = .inspector
        {
            let width = .clientRect().width - .padding.x - .padding.z
            let target = Math.min(.themeMetrics().inspector_Width, Math.max(1, width * 0.42))
            inspector.resize(target, inspector.position.height, computeLayout: false)
        }
    }

    mtd refreshSelection()
    {
        let timeline  = unwrap .timeline
        let inspector = unwrap .inspector
        let visible = timeline.document.contains(timeline.selection)
        if inspector.isLocallyVisible() != visible
        {
            inspector.show(visible)
            .body!.applyLayout()
        }

        .overview?.invalidate()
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
            let track = ref document.tracks[trackIndex]
            if eventIndex >= track.events.count
            {
                trackIndex += 1
                eventIndex = 0
                processed  += 1
                continue
            }

            let event  = ref track.events[eventIndex]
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

            if deref cached == 2
            {
                matches.add({major: trackIndex, minor: eventIndex, length: document.names[event.name].length})
            }

            eventIndex += 1
            processed  += 1
        }

        deref progress = (((cast(u64, trackIndex) << 32) | cast(u64, eventIndex)) << 1) | 1
        return trackIndex >= document.tracks.count or matches.count >= MatchLimit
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
        let body   = unwrap .body
        let timeline = Timeline.create(body, #move document)
        .timeline  = timeline
        .inspector = Inspector.create(body, timeline)
        .sizeInspector()
        .overview  = Overview.create(me, timeline)
        .overview.show(timeline.document.count != 0)
        timeline.sigSelection += func|view = me|(_) { view.refreshSelection() }
        timeline.sigViewport += func|view = me, timeline|(_)
        {
            view.navigation!.refresh(timeline)
            view.overview!.invalidate()
        }

        .navigation!.refresh(timeline)
        .applyLayout()
        .reportDetails(timeline)
        .services.loadingChanged(me)
    }

    mtd impl onResizeEvent(_: *ResizeEvent) => .sizeInspector()

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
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
