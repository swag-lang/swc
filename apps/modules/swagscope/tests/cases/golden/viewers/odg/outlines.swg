#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// Custom shapes, connectors, curves and circle sections keep their outlines, on Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odg/outlines/shapes.fodg"), true, 960, 760)
    var image  = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odg.outlines.paper")
}
