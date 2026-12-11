#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Draw shows native vector geometry and text with the fitted outline in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("fodg/shapes.fodg"), false, 1040, 720)
    window.sendCommandEvent(ViewerCommands.Outline)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.shapes.fodg.canvas.encre")
}
