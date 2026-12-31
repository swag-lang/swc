#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// Placed, cropped and framed pictures, picture and pattern fills, dashed strokes, line heads and labels with paragraphs
// of their own read as Calc draws them, in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("xlsx/drawings/pictures-and-strokes.xlsx"), true, "viewer.xlsx.drawingpaint.paper", 1140, 580)
}
