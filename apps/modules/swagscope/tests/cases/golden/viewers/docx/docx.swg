#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel, Viewers

// Word paragraphs and the omitted-image notice in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/sample.docx"), true, "viewer.docx.page")
}

// Word headings and styled runs in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/formatted.docx"), false, "viewer.docx.formatted")
}

// An authored Word page break in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/pagebreak.docx"), true, "viewer.docx.pagebreak")
}

// A Word document with an embedded photo in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/image.docx"), true, "viewer.docx.image")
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
    assertScopeImageGolden(ref image, "viewer.docx.styles.encre")
}

// Real Word-produced defaults, theme-tinted type and a page separator are visible in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/poi-sample.docx"), true, "viewer.docx.producer.paper", 960, 660)
}

// The published report's title page retains its deliberately spaced lines and bottom rule.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/internet-governance.docx"), true, "viewer.docx.internet-governance.paper", 960, 760)
}

// Table-style regions for the header and footer rows, the first and last columns and the corners show on paper.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/table-style-regions.docx"), true, "viewer.docx.table-regions.paper", 960, 760)
}

// A shared cell edge shows the wider of its two borders once, over the table's inside edge, in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/table-shared-borders.docx"), false, "viewer.docx.table-borders.encre", 960, 760)
}

// Fixed, autofit, percentage and indented table widths end on the page edge or the authored width in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/table-widths.docx"), true, "viewer.docx.table-widths.paper", 960, 760)
}

// Double, dashed and dotted borders, a cell border on the table's outer edge and a vertical merge show on paper.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/table-border-precedence.docx"), true, "viewer.docx.table-border-precedence.paper", 960, 900)
}

// The left edge of vertically merged cells in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/table-merge-edges.docx"), false, "viewer.docx.table-merge-edges.encre", 960, 760)
}

// Anchored rectangles carry their text boxes: a translucent one behind the title and an outlined one in front of the text.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/anchored-text-box.docx"), false, "viewer.docx.anchored-text-box.encre", 960, 700)
}

// Explicit left tab stops line up the values of labelled lines, across one and two stops, in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/tab-stops.docx"), true, "viewer.docx.tab-stops.paper", 960, 560)
}

// A right-to-left table runs its columns from the right edge, with their fills, spans and borders, in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/bidi-table.docx"), false, "viewer.docx.bidi-table.encre", 960, 600)
}

// Saved field results stay readable, a cross-reference is a link, a field without a result is named and a content
// control that shows its placeholder is gray, in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/fields.docx"), true, "viewer.docx.fields.paper", 960, 560)
}

// Dot, hyphen and underscore leaders, a bar stop and the ruler of a heading, a list item, the header, the footer and a
// note, in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/tab-leaders.docx"), false, "viewer.docx.tab-leaders.encre", 960, 640)
}

// Tracked changes are drawn as markup in the colour of their author, with the change list after the text, in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/tracked-changes.docx"), true, "viewer.docx.tracked-changes.paper", 960, 900)
}

// Raised text, capitals, an underlined tab, symbols, a shared paragraph box and close contextual lines in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/layout/runs-and-paragraphs.docx"), true, "viewer.docx.runs-and-paragraphs.paper", 960, 620)
}

// Text runs around pictures at its sides and past one behind it, with a cropped and a turned picture in the line, in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/layout/floating-pictures.docx"), false, "viewer.docx.floating-pictures.encre", 960, 900)
}

// A text box beside its paragraph, shapes in a line and a line with an arrow head in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/layout/shapes.docx"), true, "viewer.docx.shapes.paper", 960, 560)
}

// Commented text is tinted, darker where two comments meet, in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("docx/layout/comments.docx"), false, "viewer.docx.comments.encre", 960, 420)
}

// A 32-bit metafile picture and the 16-bit preview of an embedded object in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("metafile/metafiles.docx"), true, "viewer.docx.metafiles.paper", 760, 760)
}
