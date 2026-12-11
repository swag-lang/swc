#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// The LibreOffice-authored FODG arrow set remains inside the fitted canvas in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("fodg/arrows.fodg"), false, 1040, 720)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "sample.odg.libreoffice-arrows.papier")
}
