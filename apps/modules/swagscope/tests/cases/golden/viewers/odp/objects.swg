#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// A table keeps its spans, fills and borders on its slide, on Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odp/objects/objects.odp"), true, 960, 660)
    let panel  = assume cast(*Pptx.Panel, window.currentView)
    panel.turn(1)
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odp.objects.table.paper")
}

// A column chart and a line chart stand side by side on their slide, on Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odp/objects/objects.odp"), false, 960, 660)
    let panel  = assume cast(*Pptx.Panel, window.currentView)
    panel.turn(1)
    host.finishAnimations()
    panel.turn(1)
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odp.objects.charts.encre")
}

// Numbers, letters, margins and spaces follow the master page and the paragraphs, on Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odp/objects/outline.odp"), false, 960, 660)
    let panel  = assume cast(*Pptx.Panel, window.currentView)
    panel.turn(1)
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odp.objects.outline.encre")
}
