#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel, Viewers

// EPUB's chapter text and reading controls in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("epub/sample.epub"), true, "sample.epub.chapter")
}

// The book's authored hierarchy remains readable beside a chapter in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), false, 900, 600)
    let view   = assume cast(*Epub.Panel, window.currentView)
    window.sendCommandEvent(ViewerCommands.Outline)
    Swag.require(view.outline.rows.count == 4)
    Swag.require(view.outline.headings[2].title == "Landmark: Not the contents")
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "sample.epub.contents.encre")
}
