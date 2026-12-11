#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// LibreOffice-authored flowchart nodes preserve their silhouettes in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("fodg/flowchart.fodg"), false, 1040, 720)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "sample.odg.libreoffice-flowchart.papier")
}
