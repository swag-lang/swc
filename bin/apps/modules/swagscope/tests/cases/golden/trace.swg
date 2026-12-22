#global private

using Core, Gui, Gui.Testing, Viewers.Trace

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/bistro-orbit.json"), false, width: 1370, height: 810)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)
    var image = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "trace.overview.encre")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/bistro-orbit.json"), true, width: 1370, height: 810)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)
    expect host.app.setLanguage("fr")
    defer expect host.app.setLanguage(ReferenceLanguage)

    frameGoldenTrace(window)
    let view = assume cast(*Panel, window.currentView)
    expect view.runCommand(TraceCommands.Measure, ["--start-us=101000", "--end-us=112800"])
    let timeline = unwrap view.timeline
    timeline.selectTrack(0, .None)
    timeline.selectTrack(timeline.selection.track, .Control)
    expect view.runCommand(TraceCommands.PinTracks, [])
    timeline.selectTrack(timeline.selection.track, .None)
    expect view.runCommand(TraceCommands.Analyze, [])
    Swag.drainWork()
    host.pump()
    Swag.require(view.analysis!.report.ready)
    var image = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "trace.selection.papier")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/bistro-orbit.json"), false, width: 690, height: 720)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    timeline.selectTrack(1, .None)
    timeline.selectTrack(3, .Shift)
    expect view.runCommand(TraceCommands.HideTracks, [])
    expect view.runCommand(TraceCommands.ExpandAllTracks, [])
    timeline.selectTrack(4, .None)
    timeline.selectTrack(5, .Shift)
    timeline.setRange(77_000, 32_000)

    let plot  = timeline.plot()
    let left  = timeline.localToSurface(Math.Point{plot.x + plot.width * 0.25, plot.y * 0.5})
    let right = timeline.localToSurface(Math.Point{plot.x + plot.width * 0.64, plot.y * 0.5})
    host.drag(left, right)
    expect view.runCommand(TraceCommands.ToggleOccurrences, [])
    window.searchBox.setText("commands")
    for 8 where window.searchTimer
    {
        host.fireTimer(unwrap window.searchTimer)
    }

    let pane = unwrap view.occurrences
    pane.selectedTracks.toggle()
    pane.measuredRange.toggle()
    Swag.require(pane.state.complete and pane.state.rows.count > 0)

    var image = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "trace.expanded.encre")
}

func frameGoldenTrace(window: *ViewerWindow)
{
    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    var focus: Location
    for ref track, trackIndex in timeline.document.tracks where track.label == "Prism Device"
    {
        for ref event, index in track.events where event.frame == 125 and timeline.document.names[event.name] == "Record commands"
        {
            focus = {cast(u32, trackIndex), cast(u32, index)}
        }
    }

    Swag.require(timeline.document.contains(focus))
    sendSelection(view, focus, true)
    timeline.setRange(timeline.document.event(focus).start - 13_000, 44_000)
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/analysis/frames.json"), true, width: 1220, height: 810)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)
    expect host.app.setLanguage("fr")
    defer expect host.app.setLanguage(ReferenceLanguage)

    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    expect view.runCommand(TraceCommands.ToggleFrameAnalysis, [])
    expect view.runCommand(TraceCommands.SetFrameBudget, ["--budget-ms=13"])
    let sample = unwrap timeline.document.timing(11)
    sendSelection(view, sample.location, true)
    var image = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "trace.frame-analysis.papier")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/counters/telemetry.json"), false, width: 1220, height: 720)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view = assume cast(*Panel, window.currentView)
    expect view.runCommand(TraceCommands.Measure, ["--start-us=9000", "--end-us=45000"])
    var image = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "trace.counters.encre")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("json/trace-dispatch.json"), true, width: 1240, height: 720)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)

    let view     = assume cast(*Panel, window.currentView)
    let timeline = unwrap view.timeline
    var selected: Location
    for ref track, trackIndex in timeline.document.tracks where track.label == "Worker"
    {
        for ref event, eventIndex in track.events where timeline.document.names[event.name] == "Batch"
        {
            selected = {cast(u32, trackIndex), cast(u32, eventIndex)}
        }
    }

    Swag.require(timeline.document.contains(selected))
    sendSelection(view, selected, true, frame: false)
    var image = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "trace.dependencies.papier")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("json/trace-dispatch.json"), true, width: 850, height: 490)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)
    expect host.app.setLanguage("fr")
    defer expect host.app.setLanguage(ReferenceLanguage)

    let view = assume cast(*Panel, window.currentView)
    expect view.runCommand(TraceCommands.Range, ["--start-us=18000", "--end-us=52000"])
    var captured = false
    host.app.sigFrame += func|host = ref host, window, view, captured = ref captured|(_)
    {
        if let menu = host.capturedPopupMenu() where not deref captured
        {
            deref captured = true
            Swag.require(menu.position.y < view.zoomLabel.surfaceRect().y)
            var image = host.render(window)
            Pixel.Testing.assertImageGolden(ref image, "trace.zoom-menu.papier")
            Swag.require(host.dismissPopupMenu())
        }
    }

    host.click(view.zoomLabel.surfaceRect().center())
    Swag.require(captured)
}
