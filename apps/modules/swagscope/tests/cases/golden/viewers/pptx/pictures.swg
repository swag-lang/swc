#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel, Viewers

// Crops, including negative crops that pad the frame, and lines around pictures.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/pictures-layout.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(0)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.pictures.crops.encre")
}

// Rotated and flipped pictures, painted as turned bitmaps.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/pictures-layout.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(1)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.pictures.rotation.paper")
}

// Vector pictures use their SVG alternative, plain and rotated.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/pictures-layout.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(4)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.pictures.svg.encre")
}
