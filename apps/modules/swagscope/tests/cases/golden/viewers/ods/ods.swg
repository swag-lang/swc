#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// Calc's styled budget keeps its authored geometry beside the sheet outline in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ods/sample.ods"), false, 1040, 720)
    isolateScopeFileSequence(window)
    window.sendCommandEvent(ViewerCommands.Outline)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.ods.budget.encre")
}

// A producer-converted monthly budget with cached amounts reads on Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("ods/monthly-budget.ods"), true, "viewer.ods.monthly.paper", 1100, 740)
}

// Text reading and French sheet controls fit a narrow Papier window.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ods/sample.ods"), true, 560, 400)
    isolateScopeFileSequence(window)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    let panel = assume cast(*Xlsx.Panel, window.currentView)
    panel.turn(1)
    panel.setTextMode(true)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.ods.reading.fr.paper")
}

// Clustered column charts anchored by cell keep their saved series colors and the gap at Unknown.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("ods/column-charts.ods"), true, "viewer.ods.columncharts.paper", 1300, 640)
}

// Calc's combined column and line groups, secondary value axis, stacked and percent bars read in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("ods/chart-combos.ods"), true, "viewer.ods.chartcombos.paper", 1300, 1200)
}

// A zoom of 150 percent, set by its named command, scales the budget sheet's cells and text in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ods/sample.ods"), false, 1040, 720)
    isolateScopeFileSequence(window)
    window.sendCommandEvent(Xlsx.WorkbookCommands.Zoom, ["percent: 150"])
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.ods.zoomed.encre")
}

// Calc's free split of the Free sheet keeps four panes, each on its own saved origin, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ods/frozen-panes.ods"), false, 900, 560)
    isolateScopeFileSequence(window)
    let panel = assume cast(*Xlsx.Panel, window.currentView)
    panel.showSheet(2)
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.ods.freesplit.encre")
}

// Calc's subtitle, hand-placed legend, spline lines and currency data labels read in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("ods/chart-styles.ods"), true, "viewer.ods.chartstyles.paper", 1300, 900)
}

// Calc's frozen columns beside a free horizontal bar lead both panes above and below it, in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("ods/mixed-splits.ods"), true, "viewer.ods.mixedsplit.cols.paper", 700, 560)
}

// Calc's frozen row beside a free vertical bar crosses both panes below it, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ods/mixed-splits.ods"), false, 900, 560)
    isolateScopeFileSequence(window)
    let panel = assume cast(*Xlsx.Panel, window.currentView)
    panel.showSheet(1)
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.ods.mixedsplit.rows.encre")
}

// Calc's scatter charts with symbols, lines and a spline, and the plot below the subtitle, in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("ods/scatter-charts.ods"), false, "viewer.ods.scatter.encre", 1100, 1000)
}

// Calc's text frame and arrow floating over a line chart, in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("ods/chart-callouts.ods"), true, "viewer.ods.callouts.paper", 900, 700)
}

// Calc's pie, ring and area charts turn their slices, order their rings and stack like Calc, in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("ods/drawings.ods"), false, "viewer.ods.piecharts.encre", 1000, 760)
}

// Calc's pictures, text boxes, shapes, arrow and group over the cells of the Drawings sheet, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ods/drawings.ods"), true, 900, 620)
    isolateScopeFileSequence(window)
    let panel = assume cast(*Xlsx.Panel, window.currentView)
    panel.showSheet(1)
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.ods.drawings.paper")
}
