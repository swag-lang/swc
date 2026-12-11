#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// LibreOffice-authored freeform polygons preserve concave filled silhouettes.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("fodg/polygons.fodg"), false, 1040, 720)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "sample.odg.libreoffice-freepolygons.papier")
}
