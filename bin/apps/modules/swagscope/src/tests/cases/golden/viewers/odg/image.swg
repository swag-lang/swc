#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// The LibreOffice Draw export keeps its bounded raster fallback visible in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odg/sample.odg"), false, 1040, 720)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "sample.odg.canvas.papier")
}
