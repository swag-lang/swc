#global private

using Core, Gui, Viewers

// Combined column and line groups, a secondary value axis, stacked columns and percent bars read as Calc draws them, in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("xlsx/chart-combos.xlsx"), true, "viewer.xlsx.chartcombos.paper", 1300, 1200)
}

// Smoothed line and scatter series, data labels in their saved currency format and legends at the left and the top, in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("xlsx/chart-legends.xlsx"), false, "viewer.xlsx.chartlegends.encre", 1300, 1200)
}
