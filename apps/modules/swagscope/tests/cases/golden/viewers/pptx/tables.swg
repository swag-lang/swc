#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel, Viewers

// Merged cells: spans, continuation cells and the thin black grid of a table without a style.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/table-layout.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(0)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.tables.merges.encre")
}

// Cell borders, insets and anchors.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/table-layout.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(1)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.tables.borders.paper")
}

// A table style with first, last, band row and band column regions.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/table-layout.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(2)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.tables.regions.encre")
}
