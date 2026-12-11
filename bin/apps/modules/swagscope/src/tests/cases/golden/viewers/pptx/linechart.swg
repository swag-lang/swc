#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel, Viewers

// Cached line series rasterize with their trend, category order, and theme fixed to Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("pptx/line-chart.pptx"), false, "sample.pptx.line-chart")
}
