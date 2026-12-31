#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// Ordered workbook cells and the reading column in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("xlsx/sample.xlsx"), false, "viewer.xlsx.sheets")
}

// Uncached formulas stay visible in a Papier workbook.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("xlsx/formulas.xlsx"), true, "viewer.xlsx.formulas")
}

// Currency, percentages and dates are shown as authored values in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("xlsx/formats.xlsx"), true, "viewer.xlsx.formats.paper")
}

// The date sheet is independently reachable beside the sheet list in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/formats.xlsx"), false)
    let view   = assume cast(*Xlsx.Panel, window.currentView)
    view.showSheet(1)
    window.sendCommandEvent(ViewerCommands.Outline)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.xlsx.dates.encre")
}

// Hidden sheet names and navigation fit a small French reading window in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/navigation.xlsx"), true, 560, 400)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    let view = assume cast(*Xlsx.Panel, window.currentView)
    view.setShowHidden(true)
    view.showSheet(1)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.xlsx.hidden.fr.paper")
}

// Authored widths, row heights and merged reading notes form one worksheet in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("xlsx/geometry.xlsx"), false, "viewer.xlsx.geometry.encre", 1040, 720)
}

// A freely licensed budget template retains its producer's cell geometry in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("xlsx/monthly-budget.xlsx"), true, "viewer.xlsx.budget.paper", 1120, 720)
}

// Revealed hidden ranges and a selected total remain legible on a fractional-scale display.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 440, dpiScale: 1.5)
    shipFrame(ref host)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(scopeTestFixturePath("xlsx/styles.xlsx"))
    completeQueuedViewerFile(ref host, window)
    let panel = assume cast(*Xlsx.Panel, window.currentView)
    panel.setHiddenRanges(true)
    panel.grid!.selectAddress({11, 3})
    window.applyLayout()
    host.finishAnimations()
    var image    = host.renderSettled(window)
    let grid     = panel.grid
    let selected = grid.cellRect(grid.selected, grid.selected)
    Swag.require(selected.bottom() <= grid.clientRect().height + 1, Format.toString("selected bottom %; viewport %; origin %; scroll span %", selected.bottom(), grid.clientRect().height, grid.originY, grid.scroll.scrollSize.y))
    let point = grid.localToSurface(Math.Point{selected.horzCenter(), selected.y})
    let pixel = image.pixelColor(cast(s32, Math.round(point.x * grid.deviceScale())), cast(s32, Math.round(point.y * grid.deviceScale())))
    let arc   = grid.themeColors().arc
    Swag.require(Math.abs(cast(s32, pixel.r) - arc.r) + Math.abs(cast(s32, pixel.g) - arc.g) + Math.abs(cast(s32, pixel.b) - arc.b) < 20,
                 Format.toString("selection at %,% missing; cell bottom %; viewport height %; grid y %; origin %; scroll span %", point.x, point.y, selected.bottom(), grid.clientRect().height, grid.surfaceRect().y, grid.originY, grid.scroll.scrollSize.y))
    assertScopeImageGolden(ref image, "viewer.xlsx.revealed.hidpi.paper")
}

// Authored green headings, filled headers, a wrapped note and total rules retain their workbook colors.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/styles.xlsx"), false, 1040, 720)
    window.sendCommandEvent(ViewerCommands.Outline)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.xlsx.styles.encre")
}

// Data bars, a color scale, an icon set and cell-is rules over saved values, with a note, links and a defined name, in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("xlsx/rules-gallery.xlsx"), true, "viewer.xlsx.rules.paper")
}

// Line, column and win-loss sparklines with their marker roles, and a built-in medium table style, in Paper.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("xlsx/sparklines-tables.xlsx"), true, "viewer.xlsx.sparklines.paper", 1000, 380)
}

// A saved `state="split"` pane keeps four panes on their own origins, with the cursor in the active one, in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("xlsx/split-panes.xlsx"), false, "viewer.xlsx.splitpanes.encre", 900, 560)
}

// Metafiles of both kinds on a worksheet in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("metafile/metafiles.xlsx"), false, "viewer.xlsx.metafiles.encre", 860, 460)
}
