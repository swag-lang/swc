#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Styled rich text in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("rtf/sample.rtf"), false, "sample.rtf.page")
}

// An embedded photograph keeps its place between paragraphs in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("rtf/pictures.rtf"), true, "sample.rtf.picture.paper")
}

// Authored RTF typography and colored passages remain readable on paper inside Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("rtf/styles.rtf"), false, "sample.rtf.styles.encre", 960, 720)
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
    assertScopeImageGolden(ref image, "sample.rtf.styles.fr.paper")
}
