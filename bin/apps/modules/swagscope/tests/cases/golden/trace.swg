#global private

using Core, Gui, Gui.Testing, Viewers.Trace

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/bistro-orbit.json"), false, width: 1370, height: 810)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)
    var image = host.render(window)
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
    host.settleAnimations(window, 4)
    var image = host.render(window)
    Pixel.Testing.assertImageGolden(ref image, "trace.selection.papier")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("trace/bistro-orbit.json"), false, width: 1370, height: 810)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)
    expect host.app.setLanguage("fr")
    defer expect host.app.setLanguage(ReferenceLanguage)

    frameGoldenTrace(window)
    host.settleAnimations(window, 4)
    var image = host.render(window)
    Pixel.Testing.assertImageGolden(ref image, "trace.selection.encre")
}

func frameGoldenTrace(window: *ViewerWindow)
{
    let view = assume cast(*Panel, window.currentView)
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
