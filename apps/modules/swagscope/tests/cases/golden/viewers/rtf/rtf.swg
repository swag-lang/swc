#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// Styled rich text in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("rtf/sample.rtf"), false, "viewer.rtf.page")
}

// An embedded photograph keeps its place between paragraphs in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("rtf/pictures.rtf"), true, "viewer.rtf.picture.paper")
}

// Authored RTF typography and colored passages remain readable on paper inside Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("rtf/styles.rtf"), false, "viewer.rtf.styles.encre", 960, 720)
}

// French document facts and authored spacing fit a narrow Papier reading window.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("rtf/styles.rtf"), true, 560, 540)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.rtf.styles.fr.paper")
}

// A sheet carries its header, a table with merged cells, a boxed passage, its note and its footer.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("rtf/pages.rtf"), false, "viewer.rtf.pages.encre", 800, 760)
}

// Nested list labels hang before their text on a small sheet.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("rtf/lists.rtf"), true, "viewer.rtf.lists.paper", 640, 480)
}
