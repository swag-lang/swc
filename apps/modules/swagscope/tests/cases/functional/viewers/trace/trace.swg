#global private

using Core, Gui, Gui.Testing, Core.Errors, Viewers.Trace

#test
{
    let source   = scopeTestFixturePath("trace/render.json")
    let registry = createViewerPluginRegistry()
    let choices  = registry.choices(source)
    Swag.require(choices.count and choices[0].key == ViewerKey)
    Swag.require(choices[0].source == .Content)

    let trace = expect loadDocument(source)
    Swag.require(trace.count == 5 and trace.duration == 19_900)
    Swag.require(trace.tracks.count == 3)
    Swag.require(trace.tracks[0].role == .Frame and trace.tracks[1].role == .Queue)
    let frame = unwrap trace.timing(42)
    Swag.require(trace.eventName(frame.location) == "Frame 42")
    Swag.require(frame.gpuStartUs == 16_100 and frame.gpuEndUs == 19_800)
    let args = expect trace.eventArguments({1, 0})
    Swag.require(args.count == 3 and args[1].name == "asset" and args[1].value == "café \"tile\"")
    Swag.require(args[2].name == "layers" and args[2].value == "[1,2]")

    for ref track in trace.tracks where track.label == "Prism Device"
    {
        Swag.require(track.events.count == 2 and track.rows.count == 2)
        Swag.require(track.events[1].parent == 0)
        Swag.require(track.selfTime(0) == 8500)
        Swag.require(track.firstEndingAt(1, 2001) == 0)
        Swag.require(track.firstEndingAt(1, 4501) == 1)
    }
}

#test
{
    const Trace = #raw """

        [
        {"ph":"M","name":"thread_name","pid":1,"tid":10,"args":{"name":"Worker"}},
        {"ph":"M","name":"thread_name","pid":1,"tid":2,"args":{"name":"Worker"}},
        {"ph":"M","name":"thread_name","pid":1,"tid":3,"args":{"name":"Unused"}},
        {"ph":"X","name":"Idle","cat":"wait","pid":1,"tid":2,"ts":0,"dur":25},
        {"ph":"X","name":"Idle","cat":"wait","pid":1,"tid":10,"ts":0,"dur":25}
        ]

        """
    let trace = expect loadChrome(Trace)
    Swag.require(trace.count == 2 and trace.tracks.count == 2)
    Swag.require(trace.tracks[0].id == "2" and trace.tracks[1].id == "10")
    Swag.require(trace.tracks[0].events[0].wait)
    for level in trace.overview
    {
        Swag.require(level == 0)
    }
}

#test
{
    let path = Testing.tempFilePath("scope-ordinary-json-", ".json")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, "{\"traceEvents\":[{\"name\":\"Controller\"}],\"frames\":14}")
    let registry = createViewerPluginRegistry()
    let choices  = registry.choices(path)
    Swag.require(choices.count and choices[0].key != ViewerKey)

    let bare = "[{\"pid\":\"renderer\",\"tid\":\"main\",\"ts\":5,\"ph\":\"X\",\"name\":\"paint\",\"dur\":0.5}]"
    expect File.writeAllBytes(path, bare)
    let modified = registry.choices(path)
    Swag.require(modified.count and modified[0].key == ViewerKey)
    let trace = expect loadDocument(path)
    Swag.require(trace.count == 1 and trace.duration == 0.5)
}

#test
{
    let path = Testing.tempFilePath("scope-trace-preamble-", ".json")
    defer discard catch File.delete(path)
    var source = String.from("{\"metadata\":\"")
    for _ in Viewer.ProbeHeadSize * 2
    {
        source += 'a'_u8
    }

    source += "\",\"traceEvents\":[{\"ph\":\"X\",\"pid\":1,\"tid\":2,\"ts\":0,\"dur\":16,\"name\":\"Task\"}]}"
    expect File.writeAllBytes(path, source.toSlice())
    let registry = createViewerPluginRegistry()
    let choices  = registry.choices(path)
    Swag.require(choices.count and choices[0].key == ViewerKey)
}

#test
{
    let path = Testing.tempFilePath("scope-trace-", ".json.gz")
    defer discard catch File.delete(path)
    let source = expect File.readAllBytes(scopeTestFixturePath("trace/render.json"))
    var gzip: Compress.Gzip
    var json: Array!{u8}
    json.add(source.toSlice()[until source.count - 2])
    var blank: [24 * 1024] u8
    for ref byte in blank
    {
        deref byte = ' '_u8
    }

    json.add(blank)
    json.add(source.toSlice()[source.count - 2 to])
    var encoded = expect gzip.compress(json.toSlice(), .NoCompression)
    expect File.writeAllBytes(path, encoded.toSlice())

    let registry = createViewerPluginRegistry()
    let choices  = registry.choices(path)
    Swag.require(choices.count and choices[0].key == ViewerKey and choices[0].source == .Content)
    let trace = expect loadDocument(path)
    Swag.require(trace.count == 5)

    encoded[encoded.count - 8] ^= 1
    expect File.writeAllBytes(path, encoded.toSlice())
    var failure: Swag.Error
    discard catch loadDocument(path) into failure
    Swag.require(failure.value() is Core.Errors.InvalidFormatError)
}

#test
{
    const Table = """

        "lane","hex(group_name)","hex(track_name)","start_ns","end_ns","hex(event_name)","sample"
        "s1","54485245414453","5549",1000000,2000000,"44726177",""
        "p0","435055","4350552030",1000500,1001500,"417070",""
        "c2","435055","436C6F636B",1800000,1800000,"436C6F636B","800.0"

        """
    let trace = expect parsePerfettoCsv(Table)
    Swag.require(trace.count == 3 and trace.duration == 1000)
    for ref track in trace.tracks where track.label == "Clock"
    {
        Swag.require(track.events[0].value == 800.0)
    }
}

// The native decoder is exercised when the external Trace Processor is configured for this run.
#test
{
    if configuredTraceProcessor().isEmpty()
    {
        return
    }

    let path     = scopeTestFixturePath("trace/track-events.perfetto-trace")
    let registry = createViewerPluginRegistry()
    let choices  = registry.choices(path)
    Swag.require(choices.count and choices[0].key == ViewerKey)
    let trace = expect loadDocument(path)
    Swag.require(trace.count == 2 and trace.tracks.count == 1)
    Swag.require(trace.tracks[0].label == "UI thread" and trace.duration == 8200)
    Swag.require(trace.eventName({0, 1}) == "Paint – title")
}

// A Prism capture whose oldest measures were replaced says so on a track of its own, in words.
#test
{
    const Trace = """
        {"traceEvents":[
        {"ph":"M","name":"process_name","pid":3,"tid":0,"args":{"name":"Frames"}},
        {"ph":"M","name":"thread_name","pid":3,"tid":5,"args":{"name":"Capture"}},
        {"ph":"X","name":"Incomplete: older measures replaced","cat":"capture","pid":3,"tid":5,"ts":0,"dur":2500000,"args":{"replaced_frame_timings":12,"replaced_streaming_spans":3456}}
        ]}

        """
    let path = Testing.tempFilePath("scope-trace-incomplete-", ".json")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, Trace)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view      = assume cast(*Panel, window.currentView)
    let timeline  = unwrap view.timeline
    let inspector = unwrap view.inspector
    let track     = fixtureTrack(timeline, "Capture")
    window.sendCommandEvent(TraceCommands.Select, [Format.toString("track: %", track), "event: 0"])
    Swag.require(inspector.isLocallyVisible() and inspector.title == "Incomplete: older measures replaced")
    var frames, spans: bool
    for ref row in inspector.rows
    {
        frames = frames or (row.label == "Frame timings replaced" and row.value == "12")
        spans  = spans or (row.label == "Streaming events replaced" and row.value == "3456")
    }

    Swag.require(frames and spans)
}

#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/render.json"), false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view      = assume cast(*Panel, window.currentView)
    let timeline  = unwrap view.timeline
    let inspector = unwrap view.inspector
    Swag.require(timeline.document.count == 5)
    Swag.require(not inspector.isLocallyVisible())
    Swag.require(window.sendComputeCommandStateEvent(TraceCommands.Fit).accepted)
    let hint = view.navigationHint
    Swag.require(hint.isVisible() and hint.surfaceRect().y >= timeline.surfaceRect().bottom())
    Swag.require(hint.hints.count == 3 and hint.hints[0].key == "Space")

    let overview      = unwrap view.overview
    let overviewWidth = overview.clientRect().width
    let whole         = timeline.span
    let minibounds    = overview.graph()
    let minimap       = overview.localToSurface(minibounds.center())
    host.click(minimap)
    Swag.require(timeline.span < whole)
    let beforeResize = timeline.span
    let edge         = overview.localToSurface(Math.Point{minibounds.x + minibounds.width * cast(f32, (timeline.start + timeline.span) / whole), minibounds.vertCenter()})
    host.drag(edge, edge + {30, 0})
    Swag.require(timeline.span > beforeResize)
    window.sendCommandEvent(TraceCommands.Fit)

    let plot    = timeline.plot()
    let anchor  = 0.63_f32
    let pointer = timeline.localToSurface(Math.Point{plot.x + plot.width * anchor, plot.vertCenter()})
    host.mouseWheel(pointer, 1)
    Swag.require(timeline.span == whole)
    host.drag(pointer, pointer - {48, 0})
    Swag.require(timeline.start == 0)

    host.setKeyState(.Space, true)
    host.mouseWheel(pointer, 1)
    Swag.require(Math.abs(timeline.span - whole * 0.8) < 0.01 and timeline.start > 0)
    Swag.require(Math.abs(timeline.start + timeline.span * cast(f64, anchor) - whole * cast(f64, anchor)) < 0.01)
    host.mouseWheel(pointer, -1)
    Swag.require(Math.abs(timeline.span - whole) < 0.01 and timeline.start < 0.01)
    host.mouseWheel(pointer, 2)
    Swag.require(Math.abs(timeline.span - whole * 0.64) < 0.01 and timeline.start > 0)
    Swag.require(Math.abs(timeline.start + timeline.span * cast(f64, anchor) - whole * cast(f64, anchor)) < 0.01)
    let beforeDrag = timeline.start
    host.drag(pointer, pointer - {48, 0})
    Swag.require(timeline.start > beforeDrag)
    host.setKeyState(.Space, false)
    window.sendCommandEvent(TraceCommands.Fit)
    Swag.require(timeline.span == whole)

    expect view.runCommand(TraceCommands.Range, ["startUs: 500", "endUs: 4500"])
    Swag.require(timeline.start == 500 and timeline.span == 4000)
    window.sendCommandEvent(TraceCommands.Range, ["startUs: 4500", "endUs: 500"])
    Swag.require(timeline.start == 500 and timeline.span == 4000)

    window.sendCommandEvent(TraceCommands.Select, ["track: 2", "event: 1"])
    Swag.require(inspector.isLocallyVisible() and overview.clientRect().width == overviewWidth)
    Swag.require(timeline.document.eventName(timeline.selection) == "Prepare shadows")
    window.sendCommandEvent(TraceCommands.Select, ["track: 400", "event: 1"])
    Swag.require(timeline.document.eventName(timeline.selection) == "Prepare shadows")
    window.sendCommandEvent(TraceCommands.Clear)
    Swag.require(not inspector.isLocallyVisible())

    let navigation = unwrap view.navigation
    Swag.require(window.searchGroup.isVisible() and not window.searchBar.isLocallyVisible())
    let search      = window.searchGroup.surfaceRect()
    let occurrences = navigation.occurrences.surfaceRect()
    Swag.require(navigation.surfaceRect().contains(search.center()))
    Swag.require(search.right() <= occurrences.x and Math.abs(search.vertCenter() - occurrences.vertCenter()) <= 1)
    let zoom = view.zoomLabel.surfaceRect()
    Swag.require(zoom.y >= timeline.surfaceRect().bottom() and zoom.x > window.surfaceRect().horzCenter())
    host.clickPopupMenuItemWhenShown(TraceCommands.Fit)
    host.click(zoom.center())
    Swag.require(host.autoHandled and timeline.span == whole)
    host.keyPress(.F, .Control)
    Swag.require(window.focusedWindow() == window.searchBox)
    window.searchBox.setText("Shadow pass")
    drainViewerSearch(ref host, window)

    Swag.require(window.searchMatches.count == 1)
    Swag.require(timeline.document.eventName(timeline.selection) == "Shadow pass")
    Swag.require(inspector.scroll.scrollSize.y > 0)
    var showsAsset = false
    for ref row in inspector.rows where row.value == "café \"tile\""
    {
        showsAsset = true
    }

    Swag.require(showsAsset)
    host.keyPress(.Escape)
    Swag.require(window.searchGroup.isVisible() and not window.searchBar.isLocallyVisible())

    window.queueFile(scopeTestFixturePath("txt/sample.txt"), remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Viewers.PlainText.Panel)
    Swag.require(window.searchGroup.parent == window.searchBar and not window.searchGroup.isVisible())
    host.keyPress(.F, .Control)
    Swag.require(window.searchBar.isLocallyVisible() and window.focusedWindow() == window.searchBox)
}

#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/render.json"), false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    Swag.require(timeline.visibleTracks == 3)
    let initialRows = timeline.rows.count
    let frame       = trackPoint(timeline, 0)
    let queue       = trackPoint(timeline, 1)
    let cpu         = trackPoint(timeline, 2)
    host.click(frame)
    host.click(cpu, modifiers: .Shift)
    Swag.require(timeline.tracks[0].selected and timeline.tracks[1].selected and timeline.tracks[2].selected)
    host.click(queue, modifiers: .Control)
    Swag.require(timeline.tracks[0].selected and not timeline.tracks[1].selected and timeline.tracks[2].selected)

    host.clickPopupMenuItemWhenShown(TraceCommands.ExpandTracks)
    host.click(cpu, .Right)
    Swag.require(host.autoHandled, host.autoFailure)
    Swag.require(timeline.rows.count == initialRows + 1 and timeline.tracks[2].expanded)
    let header     = timeline.rows[timeline.tracks[2].firstRow]
    let nested     = timeline.rows[timeline.tracks[2].firstRow + 1]
    let parentBand = timeline.eventBand(header, header.top)
    let childBand  = timeline.eventBand(nested, nested.top)
    Swag.require(childBand.top - parentBand.top - parentBand.height == timeline.eventGap())
    Swag.require(childBand.height == parentBand.height)

    let disclosure = timeline.trackDisclosure(2, timeline.plot().y + header.top, header.height)
    host.click(timeline.localToSurface(Math.Point{disclosure.x + disclosure.width * 0.5,
                                                  timeline.plot().y + nested.top + nested.height * 0.5}))
    Swag.require(timeline.tracks[2].expanded)
    host.click(timeline.localToSurface(disclosure.center()))
    Swag.require(not timeline.tracks[2].expanded)
    host.click(timeline.localToSurface(disclosure.center()))
    Swag.require(timeline.tracks[2].expanded)

    expect view.runCommand(TraceCommands.CollapseAllTracks, [])
    Swag.require(timeline.rows.count == initialRows and not timeline.tracks[2].expanded)
    host.click(frame, modifiers: .Control)
    host.clickPopupMenuItemWhenShown(TraceCommands.HideTracks)
    host.click(cpu, .Right)
    Swag.require(host.autoHandled, host.autoFailure)
    Swag.require(timeline.visibleTracks == 1 and timeline.tracks[0].hidden and timeline.tracks[2].hidden)

    // Revealing a nested search result restores its track and exposes its row.
    expect view.runCommand(TraceCommands.Select, ["track: 2", "event: 1"])
    Swag.require(timeline.visibleTracks == 2 and timeline.tracks[2].expanded)
    host.clickPopupMenuItemWhenShown(TraceCommands.ShowTracks)
    host.click(timeline.localToSurface(Math.Point{10, 10}), .Right)
    Swag.require(host.autoHandled, host.autoFailure)
    Swag.require(timeline.visibleTracks == 3)
}

#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/render.json"), false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view      = assume cast(*Panel, window.currentView)
    let timeline  = unwrap view.timeline
    let inspector = unwrap view.inspector
    let plot      = timeline.plot()
    let row       = ref timeline.rows[timeline.tracks[1].firstRow]
    let queueY    = plot.y + row.top + row.height * 0.5
    let event     = timeline.localToSurface(Math.Point{plot.x + plot.width * 0.90, queueY})

    host.moveMouse(event)
    Swag.require(timeline.hovered.track == 1 and timeline.hovered.event == 0)
    let tip = timeline.eventTip(timeline.hovered)
    Swag.require(Utf8.contains(tip, "Shadow pass") and Utf8.contains(tip, "layers"))

    host.click(event)
    Swag.require(not inspector.isLocallyVisible())
    host.doubleClick(event)
    Swag.require(inspector.isLocallyVisible() and not timeline.pickTimer)
    Swag.require(timeline.start == 16_100 and timeline.span == 3700)
    Swag.require(timeline.document.eventName(timeline.selection) == "Shadow pass")

    expect view.runCommand(TraceCommands.Clear, [])
    expect view.runCommand(TraceCommands.Fit, [])
    host.click(event)
    host.fireTimer(unwrap timeline.pickTimer)
    Swag.require(inspector.isLocallyVisible() and timeline.span == timeline.document.duration)
}

#test
{
    const Overlapping = #raw """

        [
        {"ph":"X","name":"Frame","cat":"frame","pid":1,"tid":1,"ts":0,"dur":10,"args":{"frame_index":1}},
        {"ph":"X","name":"Frame","cat":"frame","pid":1,"tid":1,"ts":4,"dur":2,"args":{"frame_index":2}},
        {"ph":"X","name":"Frame","cat":"wait","pid":2,"tid":1,"ts":5,"dur":3}
        ]

        """
    let trace  = expect loadChrome(Overlapping)
    let frames = ref trace.tracks[0]
    Swag.require(frames.rows.count == 1 and frames.rows[0].events.count == 2)
    Swag.require(frames.firstEndingAt(0, 7) == 0 and frames.firstEndingAt(0, 11) == 2)
    Swag.require(frames.events[1].parent == 0 and frames.selfTime(0) == 8)
    Swag.require(frames.events[0].name == frames.events[1].name)
    Swag.require(frames.events[0].name == trace.tracks[1].events[0].name)
}

#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/render.json"), false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    let whole    = timeline.span
    let plot     = timeline.plot()
    let rulerY   = plot.y * 0.5
    let left     = timeline.localToSurface(Math.Point{plot.x + plot.width * 0.25, rulerY})
    let right    = timeline.localToSurface(Math.Point{plot.x + plot.width * 0.75, rulerY})
    host.mouseDown(right)
    host.moveMouse(left)
    Swag.require(not timeline.measurement.hasDuration())
    host.mouseUp(left)

    let first = timeline.measurement
    Swag.require(Math.abs(first.startUs - whole * 0.25) < 0.01)
    Swag.require(Math.abs(first.endUs - whole * 0.75) < 0.01)
    Swag.require(timeline.start == 0 and timeline.span == whole)
    Swag.require(not timeline.document.contains(timeline.selection))

    var catalog: Commands.Catalog
    expect view.registerCommands(ref catalog, "Trace")
    let entries        = catalog.entries(view.commandTarget)
    var exposesMeasure = false
    for ref entry in entries where entry.spec.name == TraceCommands.Measure
    {
        exposesMeasure = entry.spec.argumentRequired and not entry.spec.argumentHelp.isEmpty()
    }

    Swag.require(exposesMeasure)
    var report: TraceViewState
    expect catalog.run(view.commandTarget,
                       TraceCommands.Inspect,
                       receive: func|result = ref report|(value) fail
                       {
                           deref result = try cast(TraceViewState, value)
                       })
    Swag.require(report.measurement.startUs == first.startUs and report.measurement.endUs == first.endUs)

    expect view.runCommand(TraceCommands.Range, ["startUs: 1000", "endUs: 5000"])
    Swag.require(timeline.measurement.startUs == first.startUs)
    let beyond = timeline.localToSurface(Math.Point{plot.x - 20, plot.y + 10})
    host.drag(right, beyond)
    Swag.require(timeline.measurement.startUs == 1000)
    Swag.require(Math.abs(timeline.measurement.endUs - 4000) < 0.01)
    host.keyPress(.Escape)
    Swag.require(not timeline.measurement.hasDuration() and timeline.start == 1000 and timeline.span == 4000)

    expect catalog.run(view.commandTarget, TraceCommands.Measure, ["startUs: 2500", "endUs: 4500"])
    var invalid: Swag.Error
    discard catch catalog.run(view.commandTarget, TraceCommands.Measure, ["startUs: 4500", "endUs: 2500"]) into invalid
    Swag.require(invalid.value() is Core.Errors.BadParameterError)

    host.mouseDown(left)
    host.moveMouse(right)
    host.keyPress(.Escape)
    host.mouseUp(right)
    Swag.require(timeline.measurement.endUs - timeline.measurement.startUs == 2000)
    host.click(left)
    Swag.require(not timeline.measurement.hasDuration())
}

func trackPoint(timeline: *Timeline, track: u32)->Math.Point
{
    let row  = ref timeline.rows[timeline.tracks[track].firstRow]
    let plot = timeline.plot()
    let x    = timeline.clientRect().x + (plot.x - timeline.clientRect().x) * 0.7
    let y    = timeline.rowTop(plot, timeline.tracks[track].firstRow) + row.height * 0.5
    return timeline.localToSurface(Math.Point{x, y})
}

#test
{
    var timing = Prism.FrameStats{frameIndex: 7, startNs: 1_000_000, submitNs: 2_500_000,
                                  gpuStart: {monotonicNs: 2_800_000, maxDeviationNs: 50}}
    timing.passes.add(Prism.PassTiming{name: "Lighting", startMs: 0.1, gpuMs: 0.5})
    var capture: Prism.FrameTrace
    capture.add(ref timing)
    let json = capture.toJson()

    Swag.require(isTraceJson(json.toSlice()))
    let trace = expect loadChrome(json.toSlice())
    Swag.require(trace.count == 2 and trace.duration == 2400)
    let parsedFrame = unwrap trace.timing(7)
    Swag.require(trace.eventName(parsedFrame.location) == "frame 7")
    Swag.require(parsedFrame.durationUs == 1500 and
                 parsedFrame.submissionEnd and
                 parsedFrame.periodUs == 0 and
                 parsedFrame.gpuBusyUs == 500)
    Swag.require(parsedFrame.clock.kind == .Calibrated and parsedFrame.clock.deviationNs == 50)
}

#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/analysis/range.json"), false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    var catalog: Commands.Catalog
    expect view.registerCommands(ref catalog, "Trace")
    expect catalog.run(view.commandTarget, TraceCommands.Measure, ["startUs: 4", "endUs: 16"])
    let analyze = unwrap timeline.analyzeButton
    let gap     = TraceSpacing
    Swag.require(analyze.isLocallyVisible() and analyze.position.bottom() + gap == timeline.plot().y)
    host.click(analyze.surfaceRect().center())
    let pane = unwrap view.analysis
    Swag.require(pane.position.y > timeline.position.bottom() and pane.padding.x > 0)
    Swag.require(pane.isLocallyVisible())
    finishAnalysis(ref host, pane)

    let report = readAnalysis(view)
    Swag.require(report.ready and report.allVisible and report.tracks.count == 2)
    Swag.require(report.interval.endUs - report.interval.startUs == 12)
    Swag.require(report.occurrences == 6 and report.inclusiveUs == 40 and report.selfUs == 28)
    Swag.require(report.rows.count == 5 and pane.list.lineCount() == 5)
    let commands = expect window.lens.listMcpCommands(#raw """{"query":"scope.trace.getRangeAnalysis"}""")
    Swag.require(Utf8.contains(commands, view.commandTarget.toString()))
    let response = expect window.lens.runMcpCommand(#raw """{"name":"scope.trace.getRangeAnalysis"}""")
    let decoded  = expect Mcp.decode!{RangeAnalysisReport}(response, ["ready", "rows", "tracks"])
    defer Memory.delete(decoded)
    Swag.require(decoded.ready and decoded.rows.count == 5 and decoded.tracks.count == 2 and decoded.selfUs == 28)
    Swag.require(report.rows[0].name == "Upload" and report.rows[0].selfUs == 10)
    for ref row in report.rows
    {
        switch row.name.toString()
        {
        case "Frame work": Swag.require(row.inclusiveUs == 12 and row.selfUs == 1)
        case "Decode" where row.first.track == 0: Swag.require(row.occurrences == 2 and row.inclusiveUs == 7 and row.selfUs == 7)
        case "Marker":     Swag.require(row.occurrences == 1 and row.inclusiveUs == 0 and row.selfUs == 0)
        }
    }

    var invalidSort: Swag.Error
    catch view.runCommand(TraceCommands.SortAnalysis, ["column: 5"]) into invalidSort
    Swag.require(invalidSort.value() is Core.Errors.BadParameterError and pane.report.ready)
    expect view.runCommand(TraceCommands.SortAnalysis, ["column: 2", "descending: true"])
    finishAnalysis(ref host, pane)
    Swag.require(pane.report.rows[0].name == "Decode" and pane.report.rows[0].occurrences == 2)
    pane.list.selectLine(0)
    pane.list.setFocusedIndex(0)
    pane.list.listView.setFocus()
    host.keyPress(.Return)
    Swag.require(timeline.document.contains(timeline.selection))
    Swag.require(timeline.document.eventName(timeline.selection) == "Decode")
    Swag.require(timeline.document.event(timeline.selection).start == 2)

    // Change the scope twice before delivering a task notification.
    host.click(trackPoint(timeline, 0))
    host.click(trackPoint(timeline, 1))

    // The worker may already have answered, but never with the rows of an earlier scope.
    let pending = not pane.report.ready and pane.list.lineCount() == 0
    Swag.require(pending or (pane.report.tracks.count == 1 and pane.report.tracks[0].label == "Worker"))
    finishAnalysis(ref host, pane)
    let worker = readAnalysis(view)
    Swag.require(worker.ready and not worker.allVisible and worker.tracks.count == 1)
    Swag.require(worker.tracks[0].label == "Worker" and worker.occurrences == 1 and worker.selfUs == 10)
    expect view.runCommand(TraceCommands.HideTracks, [])
    finishAnalysis(ref host, pane)
    let main = readAnalysis(view)
    Swag.require(main.ready and main.allVisible and main.tracks.count == 1 and main.tracks[0].label == "Main")
    Swag.require(main.occurrences == 5 and main.inclusiveUs == 30 and main.selfUs == 18)

    expect view.runCommand(TraceCommands.Clear, [])
    expect view.runCommand(TraceCommands.Fit, [])
    let full   = timeline.plot()
    let y      = full.y - gap * 0.5
    let start  = timeline.localToSurface(Math.Point{full.x + full.width * 0.2, y})
    let finish = timeline.localToSurface(Math.Point{full.x + full.width * 0.8, y})
    host.drag(start, start + {full.width * 0.05, 0})
    Swag.require(Math.abs(timeline.measurement.startUs - 5) < 0.001 and timeline.measurement.endUs == 16)
    host.drag(finish, finish + {full.width * 0.10, 0})
    Swag.require(Math.abs(timeline.measurement.endUs - 18) < 0.001)
    finishAnalysis(ref host, pane)
    let adjusted = readAnalysis(view)
    Swag.require(adjusted.ready and adjusted.occurrences == 5)
    Swag.require(Math.abs(adjusted.interval.startUs - 5) < 0.001 and Math.abs(adjusted.interval.endUs - 18) < 0.001)

    // A compact measure still exposes its grips just below the action button.
    expect view.runCommand(TraceCommands.Measure, ["startUs: 10", "endUs: 11"])
    let narrowEnd = timeline.localToSurface(Math.Point{full.x + full.width * 0.55, y})
    let button    = analyze.surfaceRect()
    Swag.require(narrowEnd.x >= button.x and narrowEnd.x < button.right() and narrowEnd.y >= button.bottom())
    host.drag(narrowEnd, narrowEnd + {full.width * 0.10, 0})
    Swag.require(timeline.measurement.startUs == 10 and Math.abs(timeline.measurement.endUs - 13) < 0.001)
    Swag.require(analyze.isLocallyVisible())

    expect view.runCommand(TraceCommands.ClearMeasurement, [])
    Swag.require(not pane.report.ready and pane.list.lineCount() == 0)
    expect view.runCommand(TraceCommands.CloseAnalysis, [])
    Swag.require(not pane.isLocallyVisible())
}

func finishAnalysis(host: *Testing.HeadlessHost, pane: *RangeAnalysisPane)
{
    completeLoading(host, "the range report", func|pane|()->bool => not pane.report.ready)

    Swag.require(pane.report.ready)
}

func readAnalysis(view: *Panel)->RangeAnalysisReport
{
    var catalog: Commands.Catalog
    var report:  RangeAnalysisReport
    expect view.registerCommands(ref catalog, "Trace")
    expect catalog.run(view.commandTarget,
                       TraceCommands.InspectAnalysis,
                       receive: func|result = ref report|(value) fail
                       {
                           deref result = try cast(RangeAnalysisReport, value)
                       })
    return report
}

#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/analysis/range.json"), false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    host.click(view.navigation!.occurrences.surfaceRect().center())
    let pane = unwrap view.occurrences
    Swag.require(pane.isLocallyVisible())
    window.searchBox.setText("Decode")
    drainViewerSearch(ref host, window)

    Swag.require(pane.state.complete and pane.state.rows.count == 4)
    Swag.require(pane.state.rows[0].durationUs == 11)
    expect view.runCommand(TraceCommands.Measure, ["startUs: 4", "endUs: 16"])
    timeline.selectTrack(0, .None)
    pane.selectedTracks.toggle()
    pane.measuredRange.toggle()
    Swag.require(pane.state.rows.count == 2 and pane.state.rows[0].startUs == 2)

    pane.filtersEdit.setText("minDurationUs: 2 argumentKey: asset argumentValue: oak")
    pane.filtersEdit.setFocus()
    host.keyPress(.Return)
    Swag.require(pane.state.rows.count == 1 and pane.state.rows[0].durationUs == 8)
    let result = expect window.lens.runMcpCommand(#raw """{"name":"scope.trace.getOccurrences"}""")
    let state  = expect Mcp.decode!{OccurrenceState}(result, ["query", "rows", "filters"])
    defer Memory.delete(state)
    Swag.require(state.query == "Decode" and state.rows.count == 1 and state.filters.argumentKey == "asset")

    expect view.runCommand(TraceCommands.Range, ["startUs: 10", "endUs: 18"])
    pane.list.setFocusedIndex(0)
    pane.list.listView.setFocus()
    host.keyPress(.Return)
    Swag.require(timeline.document.contains(timeline.selection))
    Swag.require(timeline.document.event(timeline.selection).start == 2 and
                 timeline.span == 8 and
                 timeline.start < 10)
    expect view.runCommand(TraceCommands.NextSlice, [])
    Swag.require(timeline.document.event(timeline.selection).start == 4 and timeline.span == 8)
    expect view.runCommand(TraceCommands.PreviousSlice, [])
    host.keyPress(.Return, .Control)
    Swag.require(timeline.document.event(timeline.selection).start == 2 and timeline.span > 8)

    // Hiding the scoped track removes its matches. A search over all tracks can reveal them.
    expect view.runCommand(TraceCommands.HideTracks, [])
    Swag.require(pane.state.rows.isEmpty())
    expect view.runCommand(TraceCommands.OccurrenceFilters, ["selectedTracks: false"])
    Swag.require(pane.state.rows.count == 1 and pane.state.rows[0].hidden)
    pane.list.setFocusedIndex(0)
    host.keyPress(.Return)
    Swag.require(not timeline.tracks[0].hidden)
    expect view.runCommand(TraceCommands.ClearMeasurement, [])
    Swag.require(pane.state.rows.isEmpty())
}

#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/bistro-orbit.json"), false, width: 900, height: 480)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    let frames   = fixtureTrack(timeline, "Frames")
    let compute  = fixtureTrack(timeline, "Compute")
    let copy     = fixtureTrack(timeline, "Copy")
    let device   = fixtureTrack(timeline, "Prism Device")
    let jobs     = fixtureTrack(timeline, "Scene jobs")
    let cpu      = timeline.tracks[device].group
    timeline.selectTrack(copy, .None)
    expect view.runCommand(TraceCommands.HideTracks, [])
    timeline.selectTrack(frames, .None)
    timeline.selectTrack(compute, .Control)
    timeline.selectTrack(device, .Control)
    expect view.runCommand(TraceCommands.PinTracks, [])
    Swag.require(timeline.pinnedRowCount == 3 and timeline.tracks[frames].firstRow == 0)
    let pinnedTop = timeline.rowTop(timeline.plot(), timeline.tracks[device].firstRow)
    timeline.scrollRows(10_000)
    Swag.require(timeline.rowOffset > 0 and timeline.rowTop(timeline.plot(), timeline.tracks[device].firstRow) == pinnedTop)
    let pinnedRow = ref timeline.rows[timeline.tracks[device].firstRow]
    Swag.require(timeline.visibleRowAt(timeline.plot(), pinnedTop + pinnedRow.height * 0.5) == timeline.tracks[device].firstRow)

    window.resize(980, 620)
    host.pump()
    timeline.scrollRows(0)
    for ref row, index in timeline.rows where row.row == NoIndex and timeline.tracks[row.track].group == cpu
    {
        let local = Math.Point{26, timeline.rowTop(timeline.plot(), index) + row.height * 0.5}
        host.click(timeline.localToSurface(local))
        break
    }

    Swag.require(timeline.groups[cpu].collapsed and
                 not timeline.tracks[jobs].shown and
                 timeline.tracks[device].shown)
    let plot = timeline.plot()
    host.click(timeline.localToSurface(Math.Point{plot.x - 12, 12}))
    let finder = unwrap view.trackFilterBox
    Swag.require(finder.isVisible())
    finder.setText("gPu QuEuEs")
    Swag.require(timeline.visibleTracks == 2 and
                 timeline.tracks[compute].shown and
                 not timeline.tracks[copy].shown)
    host.keyPress(.Return)
    Swag.require(timeline.trackAnchor == compute and timeline.hasFocus())
    host.keyPress(.Down, .Control)
    Swag.require(timeline.trackAnchor == fixtureTrack(timeline, "Graphics"))

    finder.setText("")
    Swag.require(timeline.trackFilter.isEmpty() and
                 timeline.tracks[frames].shown and
                 timeline.tracks[copy].hidden)
    Swag.require(timeline.groups[cpu].collapsed and not timeline.tracks[jobs].shown)
    finder.setText("GPU")
    let response = expect window.lens.runMcpCommand(#raw """{"name":"scope.trace.getTrackLayout"}""")
    let layout   = expect Mcp.decode!{TrackLayoutReport}(response, ["filter", "tracks", "groups"])
    defer Memory.delete(layout)
    Swag.require(layout.filter == "GPU" and layout.tracks[frames].pinned and layout.groups[cpu].collapsed)

    window.reloadCurrentFile()
    completeQueuedViewerFile(ref host, window)
    host.pump()
    let reloaded = assume cast(*Panel, window.currentView)
    let restored = unwrap reloaded.timeline
    Swag.require(restored.trackFilter == "GPU" and
                 restored.tracks[frames].pinned and
                 restored.tracks[copy].hidden)
    Swag.require(restored.groups[cpu].collapsed and restored.tracks[compute].firstRow == 0)
    expect reloaded.runCommand(TraceCommands.FilterTracks, ["query: "])
    Swag.require(restored.tracks[frames].shown and
                 restored.tracks[device].shown and
                 not restored.tracks[jobs].shown)
}

func fixtureTrack(timeline: *Timeline, label: string)->u32
{
    for ref track, index in timeline.document.tracks where track.label == label
    {
        return cast(u32, index)
    }

    Swag.require(false, label)
    return NoIndex
}

#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/analysis/frames.json"), false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    let stats    = ref timeline.document.frameStats
    Swag.require(stats.samples.count == 6 and stats.periodCount == 4)
    let slow = unwrap timeline.document.timing(11)
    Swag.require(slow.periodUs == 30_000 and slow.durationUs == 9_000 and slow.submissionEnd)
    Swag.require(slow.gpuCount == 3 and slow.gpuEndUs - slow.gpuStartUs == 10_000 and slow.gpuBusyUs == 8_000)
    Swag.require(slow.waitCount == 1 and slow.clock.kind == .Calibrated and slow.clock.deviationNs == 450)
    Swag.require(timeline.document.timing(10)!.gpuCount == 0)
    Swag.require(timeline.document.timing(12)!.clock.kind == .Estimated)
    Swag.require(timeline.document.timing(15)!.clock.kind == .Unknown)
    Swag.require(timeline.document.timing(13)!.periodUs == 0 and timeline.document.timing(16)!.periodUs == 0)

    let overview = unwrap view.overview
    host.click(overview.frameButton!.surfaceRect().center())
    let pane = unwrap view.frameAnalysis
    Swag.require(pane.isLocallyVisible() and pane.list.lineCount() == 6)
    Swag.require(overview.frameButton.isChecked)
    let response = expect window.lens.runMcpCommand(#raw """{"name":"scope.trace.getFrameAnalysis"}""")
    let report   = expect Mcp.decode!{FrameAnalysisReport}(response, ["median", "p95", "worst", "frames"])
    defer Memory.delete(report)
    Swag.require(report.overBudgetCount == 1 and report.periodCount == 4)
    Swag.require(report.median.periodUs == 12_000 and
                 report.p95.frameIndex == 11 and
                 report.worst.frameIndex == 11)
    Swag.require(report.frames[0].frameIndex == 11 and
                 report.frames[0].gpuExtentUs == 10_000 and
                 report.frames[5].periodUs == 0)

    let chart = pane.chart.graph()
    let x     = chart.x + chart.width * cast(f32, slow.startUs / timeline.document.duration)
    host.click(pane.chart.localToSurface(Math.Point{x, chart.vertCenter()}))
    Swag.require(timeline.document.contains(timeline.selection) and timeline.document.event(timeline.selection).frame == 11)
    Swag.require(timeline.start <= 10_000 and timeline.start + timeline.span >= 29_000)
    let inspector = unwrap view.inspector
    var waits, passes: u32
    for ref row in inspector.rows where timeline.document.contains(row.target)
    {
        let event = timeline.document.event(row.target)
        if event.wait
        {
            waits += 1
        }
        else if timeline.document.tracks[row.target.track].role == .Queue
        {
            passes += 1
        }
    }

    Swag.require(waits == 2 and passes == 3)

    pane.budget.setText("12")
    pane.budget.setFocus()
    host.keyPress(.Return)
    pane.overBudget.toggle()
    Swag.require(pane.options.budgetMs == 12 and pane.options.overBudget and pane.list.lineCount() == 2)
    var invalid: Swag.Error
    catch view.runCommand(TraceCommands.SetFrameBudget, ["budgetMs: 0"]) into invalid
    Swag.require(invalid.value() is Core.Errors.BadParameterError and pane.options.budgetMs == 12)
    expect view.runCommand(TraceCommands.Clear, [])
    pane.list.setFocusedIndex(0)
    pane.list.listView.setFocus()
    host.keyPress(.Return)
    Swag.require(timeline.document.contains(timeline.selection) and timeline.document.event(timeline.selection).frame == 11)
}

#test
{
    const Capture = #raw """

        [
        {"ph":"i","pid":7,"tid":3,"ts":0,"s":"t","cat":"ui, frame","name":"Present A"},
        {"ph":"X","pid":7,"tid":3,"ts":7000,"dur":200,"cat":"ui","name":"Input"},
        {"ph":"X","pid":7,"tid":3,"ts":6000,"dur":4000,"cat":"frame","name":"Frame B"},
        {"ph":"X","pid":7,"tid":3,"ts":19000,"dur":1000,"cat":"frame","name":"Frame C"},
        {"ph":"X","pid":8,"tid":5,"ts":3000,"dur":3000,"cat":"frame","name":"Worker frame A","args":{"frame_index":1}},
        {"ph":"X","pid":9,"tid":5,"ts":3000,"dur":2000,"cat":"frame","name":"Other frame A","args":{"frame_index":1}},
        {"ph":"X","pid":8,"tid":5,"ts":16000,"dur":1000,"cat":"frame","name":"Worker frame B","args":{"frame_index":2}},
        {"ph":"X","pid":10,"tid":8,"ts":6000,"dur":400,"cat":"gpu","name":"Unassigned draw","args":{"frame_index":1}}
        ]

        """
    let path = Testing.tempFilePath("scope-standalone-trace-", ".json")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, Capture)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    let stats    = ref timeline.document.frameStats
    Swag.require(stats.samples.count == 6 and stats.periodCount == 3)
    Swag.require(not timeline.document.timing(1))
    var found = false
    for ref sample in stats.samples where timeline.document.eventName(sample.location) == "Frame B"
    {
        found = true
        Swag.require(sample.frameIndex == -1 and sample.durationUs == 4000 and sample.periodUs == 13_000)
        Swag.require(not sample.submissionEnd and sample.gpuCount == 0)
        let lane = ref timeline.document.tracks[sample.location.track]
        Swag.require(lane.hasFrames and not lane.isFrame and lane.events[sample.location.event + 1].row > 0)
    }

    Swag.require(found)
    expect view.runCommand(TraceCommands.ToggleFrameAnalysis, [])
    let result = expect window.lens.runMcpCommand(#raw """{"name":"scope.trace.getFrameAnalysis"}""")
    let report = expect Mcp.decode!{FrameAnalysisReport}(result, ["frames", "periodCount"])
    defer Memory.delete(report)
    Swag.require(report.frames.count == 6 and report.periodCount == 3)
    for ref row in report.frames
    {
        Swag.require(not row.submissionEnd and not row.measuredGpu)
    }
}

#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/counters/telemetry.json"), false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view       = assume cast(*Panel, window.currentView)
    let timeline   = unwrap view.timeline
    let speedIndex = fixtureTrack(timeline, "Airflow · speed")
    let loadIndex  = fixtureTrack(timeline, "Airflow · load")
    let stepIndex  = fixtureTrack(timeline, "Queue depth")
    let speed      = ref timeline.document.tracks[speedIndex]
    let load       = ref timeline.document.tracks[loadIndex]
    Swag.require(speed.role == .Counter and load.role == .Counter)
    Swag.require(speed.counter.unit == "m/s" and
                 load.counter.unit == "%" and
                 speed.counter.interpolation == .Linear)
    Swag.require(speed.events.count == 7 and
                 load.events.count == 7 and
                 timeline.document.tracks[stepIndex].counter.interpolation == .Step)
    Swag.require(not Math.isFinite(speed.events[4].value) and speed.events[5].value == -2)

    let response = expect window.lens.runMcpCommand(#raw """{"name":"scope.trace.listCounterSeries"}""")
    let list     = expect Mcp.decode!{CounterSeriesList}(response, ["series"])
    defer Memory.delete(list)
    Swag.require(list.series.count == 3)
    expect view.runCommand(TraceCommands.Measure, ["startUs: 9000", "endUs: 39000"])
    let call    = Format.toString(#raw """{"name":"scope.trace.getCounterRange","arguments":{"track":"%"}}""", speedIndex)
    let encoded = expect window.lens.runMcpCommand(call)
    let range   = expect Mcp.decode!{CounterRangeReport}(encoded, ["series", "samples", "minimum", "maximum"])
    defer Memory.delete(range)
    Swag.require(range.series.track == speedIndex and
                 range.samples == 4 and
                 range.minimum == -2 and
                 range.maximum == 4)
    Swag.require(range.interval.startUs == 9000 and range.interval.endUs == 39000)

    let emptyCall  = Format.toString(#raw """{"name":"scope.trace.getCounterRange","arguments":{"track":"%","startUs":21000,"endUs":38000}}""", speedIndex)
    let empty      = expect window.lens.runMcpCommand(emptyCall)
    let emptyRange = expect Mcp.decode!{CounterRangeReport}(empty, ["samples", "interval"])
    defer Memory.delete(emptyRange)
    Swag.require(emptyRange.samples == 0 and
                 emptyRange.interval.startUs == 21000 and
                 emptyRange.interval.endUs == 38000)

    let plot  = timeline.plot()
    let row   = speedIndex < timeline.tracks.count ? timeline.tracks[speedIndex].firstRow : NoIndex
    let point = Math.Point{plot.x + plot.width * (15000.0 / 57000.0), timeline.rowTop(plot, row) + 10}
    let hit   = timeline.localToSurface(point)
    host.moveMouse(hit)
    Swag.require(timeline.hovered.track == speedIndex and timeline.document.event(timeline.hovered).value == 4)
    let tip = timeline.eventTip(timeline.hovered)
    Swag.require(Utf8.contains(tip, "4 m/s") and Utf8.contains(tip, "15000 µs"))
    let gap = timeline.counterHit(speedIndex, 22000, 50)
    Swag.require(not timeline.document.contains(gap))

    let sliceIndex   = fixtureTrack(timeline, "Acquisition")
    let normalHeight = timeline.rows[timeline.tracks[sliceIndex].firstRow].height
    let tallHeight   = timeline.rows[row].height
    Swag.require(tallHeight > normalHeight and timeline.tracks[speedIndex].expanded)
    let top        = timeline.rowTop(plot, row)
    let disclosure = timeline.trackDisclosure(speedIndex, top, tallHeight)
    let chevron    = timeline.localToSurface(Math.Point{disclosure.horzCenter(), disclosure.vertCenter()})
    host.click(chevron)
    Swag.require(not timeline.tracks[speedIndex].expanded and timeline.rows[timeline.tracks[speedIndex].firstRow].height == normalHeight)
    expect view.runCommand(TraceCommands.ExpandTracks, [])
    Swag.require(timeline.tracks[speedIndex].expanded and timeline.rows[timeline.tracks[speedIndex].firstRow].height == tallHeight)
}

#test
{
    var track: Track
    track.events.resize(8194)
    for ref event, index in track.events
    {
        event.start = cast(f64, index)
        event.end   = event.start
        event.value = 2
    }

    track.events[64].value   = Swag.F64.NaN
    track.events[128].value  = -100
    track.events[8191].value = 990
    expect track.indexCounter()
    let envelope = track.counterBounds(track.counterIndex(64), track.counterIndex(8191, after: true))
    Swag.require(envelope.minimum == -100 and envelope.maximum == 990 and envelope.count == 8127)
    Swag.require(track.counterBounds(64, 65).count == 0)
    Swag.require(track.counterBounds(127, 129).minimum == -100 and track.counterBounds(127, 129).count == 2)
}

#test
{
    if configuredTraceProcessor().isEmpty()
    {
        return
    }

    let document = expect loadDocument(scopeTestFixturePath("trace/counters/sensor.perfetto-trace"))
    Swag.require(document.tracks.count == 1 and document.count == 4)
    Swag.require(document.overview[0] == 1 and document.overview[1] == 0)
    let series = ref document.tracks[0]
    Swag.require(series.role == .Counter and series.label == "Temperature" and series.counter.unit == "deg C")
    let bounds = series.counterBounds(0, series.events.count)
    Swag.require(bounds.count == 4 and bounds.minimum == -3.5 and bounds.maximum == 4)
}

func fixtureFlowEvent(document: *const Document, track, name: string, time: f64 = -1)->Location
{
    for ref lane, trackIndex in document.tracks where lane.label == track
    {
        for ref event, index in lane.events where document.names[event.name] == name and (time < 0 or event.start == time)
        {
            return {cast(u32, trackIndex), cast(u32, index)}
        }
    }

    return {}
}

#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("json/trace-dispatch.json"), false, width: 1240, height: 760)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    let document = ref timeline.document
    let step     = fixtureFlowEvent(document, "Worker", "Batch")
    Swag.require(document.contains(step))
    sendSelection(view, step, true, frame: false)

    let commands = expect window.lens.listMcpCommands(#raw """{"query":"scope.trace.followDependency"}""")
    Swag.require(Utf8.contains(commands, "link") and Utf8.contains(commands, view.commandTarget.toString()))
    let json   = expect window.lens.runMcpCommand(#raw """{"name":"scope.trace.getDependencies"}""")
    let report = expect Mcp.decode!{FlowReport}(json, ["incoming", "outgoing", "selection"])
    defer Memory.delete(report)
    Swag.require(report.incoming.count == 1 and report.outgoing.count == 1)
    Swag.require(report.incoming[0].track == "Dispatch" and report.outgoing[0].track == "Index")
    Swag.require(document.event(report.incoming[0].location).start == 11000)

    let destination = report.outgoing[0].location
    let group       = timeline.tracks[destination.track].group
    let groupArg    = Format.toString("group: %", group)
    expect view.runCommand(TraceCommands.SetGroupCollapsed, [groupArg.toString(), "collapsed: true"])
    Swag.require(not timeline.tracks[destination.track].shown)
    let inspector = unwrap view.inspector
    var clicked   = false
    for ref row, index in inspector.rows where row.flow == report.outgoing[0].link
    {
        let y = (cast(f32, index) + 0.5) * inspector.themeMetrics().control_InspectorHeight
        host.click(inspector.readings.localToSurface(Math.Point{40, y}))
        clicked = true
        break
    }

    Swag.require(clicked and timeline.tracks[destination.track].shown and timeline.groups[group].collapsed)
    Swag.require(timeline.selection.track == destination.track and timeline.selection.event == destination.event)
    let back = Format.toString(#raw """{"name":"scope.trace.followDependency","arguments":{"link":"%"}}""", report.outgoing[0].link)
    discard expect window.lens.runMcpCommand(back)
    Swag.require(timeline.selection.track == step.track and timeline.selection.event == step.event)

    let localOne = document.inspectFlows(fixtureFlowEvent(document, "Dispatch", "Local batch"))
    let localTwo = document.inspectFlows(fixtureFlowEvent(document, "Index", "Local batch"))
    Swag.require(localOne.outgoing.count == 1 and localOne.outgoing[0].track == "Worker")
    Swag.require(localTwo.outgoing.count == 1 and localTwo.outgoing[0].track == "Writer")
    let dangling  = document.inspectFlows(fixtureFlowEvent(document, "Dispatch", "Batch", 16000))
    let preceding = document.inspectFlows(fixtureFlowEvent(document, "Writer", "Previous capture"))
    Swag.require(dangling.outgoing.count == 1 and not dangling.outgoing[0].available)
    Swag.require(preceding.incoming.count == 1 and not preceding.incoming[0].available)
    let binding = document.inspectFlows(fixtureFlowEvent(document, "Writer", "Commit record"))
    Swag.require(binding.outgoing.count == 1 and binding.outgoing[0].name == "Mark durable")
    let unrelated = Format.toString("link: %", binding.outgoing[0].link)
    var invalid: Swag.Error
    discard catch view.runCommand(TraceCommands.FollowFlow, [unrelated.toString()]) into invalid
    Swag.require(invalid.value() is BadParameterError and
                 timeline.selection.track == step.track and
                 timeline.selection.event == step.event)
}

#test
{
    if configuredTraceProcessor().isEmpty()
    {
        return
    }

    let document = expect loadDocument(scopeTestFixturePath("perfetto-trace/trace-forward.perfetto-trace"))
    Swag.require(document.count == 3 and document.flows.links.count == 3)
    let step = fixtureFlowEvent(ref document, "Writer", "Publish batch")
    Swag.require(document.contains(step))
    let report = document.inspectFlows(step)
    Swag.require(report.incoming.count == 1 and report.outgoing.count == 1)
    Swag.require(report.incoming[0].available and report.incoming[0].name == "Collect samples")
    Swag.require(report.outgoing[0].available and report.outgoing[0].name == "Update index")
    let source = document.inspectFlows(report.incoming[0].location)
    let target = document.inspectFlows(report.outgoing[0].location)
    Swag.require(source.outgoing.count == 2 and target.incoming.count == 2)
}

#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/counters/telemetry.json"), false, width: 1100, height: 660)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    expect view.runCommand(TraceCommands.Measure, ["startUs: 9000", "endUs: 45000"])
    let ink = timeline.themeColors().arc
    for height in [660.0_f32, 365.0_f32]
    {
        window.resize(1100, height)
        let image      = host.render(window)
        let plot       = timeline.plot()
        let last       = ref timeline.rows[timeline.rows.count - 1]
        let lastBottom = timeline.rowTop(plot, timeline.rows.count - 1) + last.height
        Swag.require(height == 660 ? lastBottom < plot.bottom() : lastBottom > plot.bottom())

        let bottom = Math.min(lastBottom, plot.bottom() - 1)
        let sample = timeline.localToSurface(Math.Point{plot.horzCenter(), bottom - 1})
        let x      = cast(s32, sample.x)
        let y      = cast(s32, sample.y)
        Swag.require(image.pixelColor(x, y) == ink, "the selection's lower edge must be visible")
        Swag.require(image.pixelColor(x, y + 1) != ink, "the selection must stop at the tracks or panel edge")
    }
}
