#global private

using Core, Gui, Viewers

// Writer typography and a table sit beside the heading outline in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odt/sample.odt"), false, 1040, 720)
    isolateScopeFileSequence(window)
    window.sendCommandEvent(ViewerCommands.Outline)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odt.reading.encre")
}

// An embedded Writer photo keeps its reading position on Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("odt/image.odt"), true, "viewer.odt.picture.paper", 960, 660)
}

// French details fit the minimum reading window while a bookmarked section is visible.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odt/sample.odt"), true, 560, 400)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    isolateScopeFileSequence(window)
    let panel = assume cast(*Odt.Panel, window.currentView)
    Swag.require(panel.view != null)
    Swag.require(panel.view.navigateToFragment("#next-visit"))
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odt.narrow.fr.paper")
}

// Balanced text sections of two and three columns, and a section with an authored column break, on Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("odt/text-sections.odt"), false, "viewer.odt.sections.encre", 1000, 560)
}

// A paragraph flows from the first column into the second past a table, on Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("odt/column-flow.odt"), false, "viewer.odt.column-flow.encre", 1000, 560)
}

// Frames offset from their anchors: a wrapped note below the top of its paragraph, a frame
// anchored to a character and one anchored to the page cover the text on Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("odt/frame-offsets.odt"), true, "viewer.odt.frame-offsets.paper", 1000, 760)
}

// A page of two columns that follows a single-column page, and the single-column page that the
// next master page gives after its saved page break, on Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("odt/next-masters.odt"), true, "viewer.odt.next-masters.paper", 1000, 800)
}

// Tracked changes, a commented range and note marks stand in the text, above the notes and comments they lead to, on Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("odt/review.odt"), true, "viewer.odt.review.paper", 800, 1100)
}

// Numbered, lettered, nested and continued lists, bullets, and headings that the outline numbers, on Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("odt/lists.odt"), false, "viewer.odt.lists.encre", 700, 900)
}

// Picture marks, wide labels and frames below their first lines, on Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odt/marks/marks.odt"), true, 700, 760)
    var image  = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odt.marks.paper")
}
