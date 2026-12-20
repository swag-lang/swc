#global private

using Core, Gui, Gui.Testing, Viewers.Trace

#test
{
    let source = scopeTestFixturePath("trace/render.json")
    let registry = createViewerPluginRegistry()
    let choices = registry.choices(source)
    Swag.require(choices.count and choices[0].key == ViewerKey)
    Swag.require(choices[0].source == .Content)

    let trace = expect loadDocument(source)
    Swag.require(trace.count == 5 and trace.duration == 19_900)
    Swag.require(trace.tracks.count == 3)
    Swag.require(trace.tracks[0].role == .Frame and trace.tracks[1].role == .Queue)
    let frame = unwrap trace.frames.tryFind(42)
    Swag.require(trace.eventName(frame.value) == "Frame 42")
    let gpu = unwrap trace.gpuBounds.tryFind(42)
    Swag.require(gpu.value.start == 16_100 and gpu.value.end == 19_800)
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
    let choices = registry.choices(path)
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
    for Viewer.ProbeHeadSize * 2
    {
        source += 'a'_u8
    }

    source += "\",\"traceEvents\":[{\"ph\":\"X\",\"pid\":1,\"tid\":2,\"ts\":0,\"dur\":16,\"name\":\"Task\"}]}"
    expect File.writeAllBytes(path, source.toSlice())
    let registry = createViewerPluginRegistry()
    let choices = registry.choices(path)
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
    let choices = registry.choices(path)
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
    if Env.variable(PerfettoExecutableVariable).isEmpty()
    {
        return
    }

    let path = scopeTestFixturePath("trace/track-events.perfetto-trace")
    let registry = createViewerPluginRegistry()
    let choices = registry.choices(path)
    Swag.require(choices.count and choices[0].key == ViewerKey)
    let trace = expect loadDocument(path)
    Swag.require(trace.count == 2 and trace.tracks.count == 1)
    Swag.require(trace.tracks[0].label == "UI thread" and trace.duration == 8200)
    Swag.require(trace.eventName({0, 1}) == "Paint – title")
}

#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/render.json"), false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    let inspector = unwrap view.inspector
    Swag.require(timeline.document.count == 5)
    Swag.require(not inspector.isLocallyVisible())
    Swag.require(window.sendComputeCommandStateEvent(TraceCommands.Fit).accepted)

    let overview = unwrap view.overview
    let overviewWidth = overview.clientRect().width
    let whole = timeline.span
    let minibounds = overview.graph()
    let minimap = overview.localToSurface(minibounds.center())
    host.click(minimap)
    Swag.require(timeline.span < whole)
    let beforeResize = timeline.span
    let edge = overview.localToSurface(Math.Point{minibounds.x + minibounds.width * cast(f32, (timeline.start + timeline.span) / whole), minibounds.vertCenter()})
    host.drag(edge, edge + {30, 0})
    Swag.require(timeline.span > beforeResize)
    window.sendCommandEvent(TraceCommands.Fit)

    let pointer = timeline.surfaceRect().center()
    host.mouseWheel(pointer, 120)
    Swag.require(timeline.span < whole and timeline.start > 0)
    let beforeDrag = timeline.start
    host.drag(pointer, pointer - {48, 0})
    Swag.require(timeline.start > beforeDrag)
    window.sendCommandEvent(TraceCommands.Fit)
    Swag.require(timeline.span == whole)

    expect view.runCommand(TraceCommands.Range, ["--start-us=500", "--end-us=4500"])
    Swag.require(timeline.start == 500 and timeline.span == 4000)
    window.sendCommandEvent(TraceCommands.Range, ["--start-us=4500", "--end-us=500"])
    Swag.require(timeline.start == 500 and timeline.span == 4000)

    window.sendCommandEvent(TraceCommands.Select, ["--track=2", "--event=1"])
    Swag.require(inspector.isLocallyVisible() and overview.clientRect().width == overviewWidth)
    Swag.require(timeline.document.eventName(timeline.selection) == "Prepare shadows")
    window.sendCommandEvent(TraceCommands.Select, ["--track=400", "--event=1"])
    Swag.require(timeline.document.eventName(timeline.selection) == "Prepare shadows")
    window.sendCommandEvent(TraceCommands.Clear)
    Swag.require(not inspector.isLocallyVisible())

    let navigation = unwrap view.navigation
    host.click(navigation.find.surfaceRect().center())
    Swag.require(window.searchBar.isLocallyVisible())
    window.searchBox.setText("Shadow pass")
    for 8 where window.searchTimer
    {
        host.fireTimer(unwrap window.searchTimer)
    }

    Swag.require(window.searchMatches.count == 1)
    Swag.require(timeline.document.eventName(timeline.selection) == "Shadow pass")
    Swag.require(inspector.scroll.scrollSize.y > 0)
    var showsAsset = false
    for ref row in inspector.rows where row.value == "café \"tile\""
    {
        showsAsset = true
    }

    Swag.require(showsAsset)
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
    let frame = unwrap trace.frames.tryFind(7)
    Swag.require(trace.eventName(frame.value) == "frame 7")
}
