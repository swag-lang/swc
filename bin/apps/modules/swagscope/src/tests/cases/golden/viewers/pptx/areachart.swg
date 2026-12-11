#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel, Viewers

// Standard cached area series show the signed trends and keep their direct colors.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("pptx/area-chart.pptx"), false, "sample.pptx.area-chart")
}
