#global #[Swag.StrictSafety]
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

// A zoom of 150 percent scales a chart's margins, tick lengths and legend swatches with its fonts, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/chart-combos.xlsx"), true, 1300, 900)
    window.sendCommandEvent(Xlsx.WorkbookCommands.Zoom, ["percent: 150"])
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.xlsx.chartzoom.paper")
}

// Columns on a secondary value axis cluster on their own, and the area group the viewer cannot draw is named in its chart, in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("xlsx/chart-groups.xlsx"), false, "viewer.xlsx.chartgroups.encre", 1100, 900)
}
