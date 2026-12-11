#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel, Viewers

// Cached pie proportions rasterize with their slice order and theme fixed to Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("pptx/pie-chart.pptx"), false, "sample.pptx.pie-chart")
}
