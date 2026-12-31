#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel, Viewers

// Every type of head at three sizes and on thin and thick lines, elbows, curves and slopes, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/paint/arrows-patterns.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(0)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.linepaint.arrows.paper")
}

// Pattern fills in four outlines over a pattern background, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/paint/arrows-patterns.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(1)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.linepaint.patterns.encre")
}

// A tiled picture of the theme covers the slide, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/paint/arrows-patterns.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(3)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.linepaint.themetiles.paper")
}
