#global #[Swag.StrictSafety]
#global private

using Core, Pixel, Gui, Viewers

// The histogram docks beside the picture with its channels, and one channel shows alone.
#[Swag.TestTag("golden")]
#test
{
    defer Picture.g_Inspection = {}
    let file = isolatedScopeFixture("png/sample.png")
    defer discardIsolatedScopeFixture(file)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false, 960, 600)
    defer host.shutdown()
    let view = assume cast(*Picture.Panel, window.currentView)
    view.sendCommandEvent(Picture.PictureCommands.Histogram)
    view.sendCommandEvent(Picture.PictureCommands.Clipping)
    view.analysis.task.wait()
    host.pump()
    window.applyLayout()
    host.paint(window)
    Swag.drainWork()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.image.histogram.encre")
}
