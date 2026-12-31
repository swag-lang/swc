#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// The timeline stacks severities, keeps its quiet periods, and reads the chosen one below its bars.
#[Swag.TestTag("golden")]
#test
{
    var source: String
    for minute in 120_u64
    {
        // A quiet stretch, then a burst of warnings that ends in errors.
        let requests = minute >= 45 and minute < 60 ? 0_u64 : 2 + minute % 7
        let warnings = minute >= 84 and minute < 96 ? (minute - 82) / 2 : 0_u64
        let errors   = minute >= 90 and minute < 96 ? minute - 88 : 0_u64
        for second in requests + warnings + errors
        {
            let words = second < requests ? "INFO Request served" : second < requests + warnings ? "WARN Slow answer" : "ERROR Request dropped"
            source += Format.toString("2024-05-01 %{02}:%{02}:%{02} %\n", 10 + minute / 60, minute % 60, second, words)
        }
    }

    let fileName = goldenTempFile("scope-timeline.log")
    defer discardIsolatedScopeFixture(fileName)
    expect File.writeAllText(fileName, source)
    var host: Testing.HeadlessHost
    defer host.shutdown()
    let window = openFramedViewerWindow(ref host, fileName, light: true)
    let view   = assume cast(*PlainText.Panel, window.currentView)
    completeTextReads(ref host, view)
    window.sendCommandEvent("scope.text.log.show")
    completeViewerBackgroundLoad(ref host, ref view.logNavigation.load)
    window.sendCommandEvent("scope.text.log.goToTime", ["time: 2024-05-01 11:30:00"])
    completeTextReads(ref host, view)
    discard host.render(window)
    let events = unwrap view.logNavigation.events
    for _ in 8 where events.load.isPending()
    {
        completeViewerBackgroundLoad(ref host, ref events.load)
    }

    photographViewer(ref host, window, "viewer.text.logtimeline")
}
