#global private

using Core, Gui, Viewers

// The event list stands beside its text, with its groups, times and severities.
#[Swag.TestTag("golden")]
#test
{
    const Source = """2024-05-01 10:00:00,120 INFO Service ready on port 8080
                      2024-05-01 10:00:04,871 DEBUG Cache warmed with 412 entries
                      2024-05-01 10:01:12,004 WARN Slow answer from the storage node, 2.4 s
                      2024-05-01 10:02:30,519 ERROR Could not store the report
                      java.io.IOException: disk quota exceeded
                          at Storage.write(Storage.java:88)
                      2024-05-01 10:02:31,000 INFO Retrying in 5 s
                      2024-05-01 10:02:36,042 FATAL Storage node lost
                      2024-05-01 10:02:36,043 Shutting down"""
    let fileName = goldenTempFile("scope-log.log")
    defer discardIsolatedScopeFixture(fileName)
    expect File.writeAllText(fileName, Source)
    var host: Testing.HeadlessHost
    defer host.shutdown()
    let window = openFramedViewerWindow(ref host, fileName, light: false)
    let view   = assume cast(*PlainText.Panel, window.currentView)
    completeTextReads(ref host, view)
    window.sendCommandEvent("scope.text.log.show")
    completeViewerBackgroundLoad(ref host, ref view.logNavigation.load)
    discard host.render(window)
    let events = unwrap view.logNavigation.events
    if events.load.isPending()
    {
        completeViewerBackgroundLoad(ref host, ref events.load)
    }

    window.sendCommandEvent("scope.text.log.nextError")
    completeTextReads(ref host, view)
    photographViewer(ref host, window, "viewer.text.logevents")
}
