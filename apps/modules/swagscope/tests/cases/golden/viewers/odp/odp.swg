#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// A fitted Impress canvas keeps authored type and rectangles beside the outline in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odp/sample.odp"), false, 1040, 720)
    window.sendCommandEvent(ViewerCommands.Outline)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odp.canvas.encre")
}

// Impress's embedded photo keeps its aspect and its position in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odp/sample.odp"), true, 960, 660)
    let panel  = assume cast(*Pptx.Panel, window.currentView)
    panel.turn(1)
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odp.photo.paper")
}

// French presentation controls and slide text fit the minimum window in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odp/poi-sample.odp"), true, 560, 400)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    let panel = assume cast(*Pptx.Panel, window.currentView)
    panel.turn(1)
    panel.setTextMode(true)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odp.text.fr.paper")
}

// Square and rectangular gradients keep their concentric steps, border and center in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odp/drawing-paint.odp"), false, 1100, 700)
    let panel  = assume cast(*Pptx.Panel, window.currentView)
    panel.showSlide(0)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odp.gradients.stepped.encre")
}

// Hatch fills on shapes and the hatch page background draw their lines in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odp/drawing-paint.odp"), true, 1100, 700)
    let panel  = assume cast(*Pptx.Panel, window.currentView)
    panel.showSlide(1)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odp.hatch.paper")
}

// Dashed, dotted and dash-dot lines, arrow and square markers, and translucent fill and stroke keep
// their authored treatment in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odp/drawing-paint.odp"), true, 1100, 700)
    let panel  = assume cast(*Pptx.Panel, window.currentView)
    panel.showSlide(3)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odp.lines.paper")
}

// Rectangles, custom shapes and ellipses anchor their text at the top, middle and bottom as authored,
// in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odp/text-anchor.odp"), false, 1100, 700)
    let panel  = assume cast(*Pptx.Panel, window.currentView)
    panel.showSlide(0)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odp.anchor.shapes.encre")
}

// Presentation placeholders keep their centered and top anchors, and an unset anchor stays at the top,
// in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odp/text-anchor.odp"), true, 1100, 700)
    let panel  = assume cast(*Pptx.Panel, window.currentView)
    panel.showSlide(1)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odp.anchor.placeholders.paper")
}
