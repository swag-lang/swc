#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel, Viewers

// Word paragraphs and the omitted-image notice in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/sample.docx"), true, "sample.docx.page")
}

// Word headings and styled runs in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/formatted.docx"), false, "sample.docx.formatted")
}

// An authored Word page break in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/pagebreak.docx"), true, "sample.docx.pagebreak")
}

// A Word document with an embedded photo in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/image.docx"), true, "sample.docx.image")
}

// Authored Word typography stays readable on paper beside a dark, filterable heading list.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("docx/styles.docx"), false, 1040, 720)
    let view   = assume cast(*Docx.Panel, window.currentView)
    Swag.require(view.outline!.headings.count == 3)
    window.sendCommandEvent(ViewerCommands.Outline)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "sample.docx.styles.encre")
}

// Real Word-produced defaults, theme-tinted type and a page separator are visible in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/poi-sample.docx"), true, "sample.docx.producer.paper", 960, 660)
}

// The published report's title page retains its deliberately spaced lines and bottom rule.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/internet-governance.docx"), true, "sample.docx.internet-governance.paper", 960, 760)
}
