#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// LibreOffice straight connectors keep their slope, direction and horizontal segment.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("fodg/connectors.fodg"), false, 1040, 720)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "sample.odg.libreoffice-connectors.papier")
}
