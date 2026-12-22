#global private

using Core, Gui, Gui.Testing, Viewers.Trace

// Many intervals must stay individually addressable while the same trace can still fit on screen.
#[Swag.TestTag("stress")]
#test
{
    const Events = 250_000_u64
    const Tracks = 8_u64
    let path = Testing.tempFilePath("scope-trace-scale-", ".json")
    defer discard catch File.delete(path)
    scope
    {
        var file = expect File.openWrite(path)
        expect file.writeAll("{\"traceEvents\":[")
        var chunk: String
        for index in Events
        {
            if index
            {
                chunk += ','_u8
            }

            chunk += Format.toString("{\"name\":\"sample\",\"ts\":%,\"dur\":8,\"ph\":\"X\",\"pid\":1,\"tid\":%}",
                                     index * 10,
                                     index % Tracks)
            if chunk.length >= 64 * 1024
            {
                expect file.writeAll(chunk.toSlice())
                chunk.clear()
            }
        }

        chunk += "]}"
        expect file.writeAll(chunk.toSlice())
    }

    let registry = createViewerPluginRegistry()
    let choices  = registry.choices(path)
    if not choices.count or choices[0].key != ViewerKey
    {
        var file  = expect File.openReadRegular(path)
        var prefix: [220] u8
        let count = expect file.read(prefix)
        Swag.require(false,
                     Format.toString("Generated trace was classified as %. Its first bytes were: %",
                                     choices.count ? choices[0].key.toString() : "",
                                     cast(string, prefix[until count])))
    }

    const ReportSample = "SWAG_SCOPE_TRACE_TIMING"
    let reportTimes = not Env.variable(ReportSample).isEmpty()
    var loadTime: Time.Stopwatch
    loadTime.start()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false, width: 1060, height: 600)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)
    let opened = loadTime.elapsedMilliseconds()

    if window.activeChoiceIndex < window.instances.count
    {
        let session = ref window.instances[window.activeChoiceIndex]
        Swag.require(session.failureReason.isEmpty(), session.failureReason)
    }

    Swag.require(window.currentView is Panel, "the generated trace must open in the timeline")
    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    Swag.require(timeline.document.count == Events and timeline.document.tracks.count == Tracks)
    Swag.require(timeline.document.tracks[0].rows[0].events.count == Events / Tracks)
    let middle = timeline.document.duration * 0.5
    timeline.setRange(middle - 25, 50)
    Swag.require(timeline.start < middle and timeline.start + timeline.span > middle)

    var renderTime: Time.Stopwatch
    renderTime.start()
    for index in 24
    {
        let span = index % 2 ? timeline.document.duration : 1000.0
        timeline.setRange(middle - span * 0.5, span)
        let image = host.render(window)
        Swag.require(image.width > 0)
    }

    if reportTimes
    {
        Console.println("Trace scale: ", Events, " events, opening plus window setup ", opened, " ms, 24 CPU repaints ", renderTime.elapsedMilliseconds(), " ms")
    }

    // A selected slice must still paint at full trace width even when it shares a pixel.
    const Selected = Location{0, 13741}
    let event = timeline.document.event(Selected)
    sendSelection(view, Selected, true, frame: false)
    let plot     = timeline.plot()
    let rowIndex = timeline.tracks[Selected.track].firstRow
    let row      = timeline.rows[rowIndex]
    let band     = timeline.eventBand(row, timeline.rowTop(plot, rowIndex))
    let point    = timeline.localToSurface(Math.Point{plot.x + plot.width * cast(f32, event.start / timeline.span), band.top + band.height * 0.5})
    let selected = host.render(window)
    let x        = cast(s32, point.x)
    let y        = cast(s32, point.y)
    let ink      = timeline.themeColors().arc
    var found    = false
    for px in x until x + 3 where selected.pixelColor(px, y) == ink
    {
        found = true
    }

    Swag.require(found, "the selected slice must retain its accent at full trace width")
    expect view.runCommand(TraceCommands.Clear, [])

    expect view.runCommand(TraceCommands.ToggleOccurrences, [])
    let pane = unwrap view.occurrences
    window.searchBox.setText("sample")
    Swag.require(not pane.state.complete and window.searchTimer)
    window.cancelSearch()
    Swag.require(pane.state.cancelled and pane.state.rows.count > 0)

    window.restartSearch()
    for 64 where window.searchTimer
    {
        host.fireTimer(window.searchTimer)
    }

    Swag.require(pane.state.complete and pane.state.capped and not pane.state.cancelled)
    Swag.require(pane.state.rows.count == ViewerWindow.SearchMatchLimit and pane.list.lineCount() == ViewerWindow.SearchMatchLimit)
}
