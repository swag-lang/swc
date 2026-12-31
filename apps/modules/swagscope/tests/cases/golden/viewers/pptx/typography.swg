#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel, Viewers

// Placeholders take their bullets, indents and sizes from nine levels of the master, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/text/typography.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(0)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.typography.levels.encre")
}

// Letters and Roman numerals number nested lists, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/text/typography.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(1)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.typography.numbering.paper")
}

// Raised, capital, spaced, highlighted, linked and tabbed runs, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/text/typography.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(2)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.typography.runs.encre")
}

// Line spacing, scaled text and turned text, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/text/typography.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(3)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.typography.lines.paper")
}
