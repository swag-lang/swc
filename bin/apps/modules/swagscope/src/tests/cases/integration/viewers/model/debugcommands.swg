#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui

// Runs the lens row of the model viewer titled `title`, and reports whether it was checked.
func runModelLensRow(host: *Testing.HeadlessHost, view: *Viewers.Model.ModelView, title: string)->bool
{
    var results = Testing.lensResults(title)
    var entries = Viewer.LensEntries.create(ref results, "3D model", host.theme)
    view.describeLens(ref entries)
    for ref entry in results.sections[0]!.entries where entry.title == title
    {
        let checked = entry.checked
        entry.run!()
        return checked
    }

    Swag.require(false, title)
    return false
}

// The scene opens with its inspection drawings written and hidden; each lens row shows its
// drawing, then reads as the command that hides it, and asks for a new frame. The first page of
// the options links to the light, the grid, the overlays and the performance drawings, each
// summarized, and each page holds its own rows.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let saved = Viewers.Model.g_ViewerSettings
    defer Viewers.Model.g_ViewerSettings = saved
    Viewers.Model.g_ViewerSettings = {}

    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("glb/scene.glb"), false)
    let view   = assume cast(*Viewers.Model.ModelView, window.currentView)
    Swag.require(view.views.bounds.id != 0 and view.views.counts.boxes >= 2)
    Swag.require(view.views.counts.wires != 0 and not view.views.statistics.showsStatistics())

    let strings = Viewers.Model.texts()
    discard host.render(window)
    Swag.require(not view.stale)
    Swag.require(not runModelLensRow(ref host, view, strings.cmd_ShowBounds))
    Swag.require(Viewers.Model.g_ViewerSettings.boundsVisible and view.stale)
    Swag.require(runModelLensRow(ref host, view, strings.cmd_HideBounds))
    Swag.require(not Viewers.Model.g_ViewerSettings.boundsVisible)

    discard runModelLensRow(ref host, view, strings.cmd_ShowNormals)
    discard runModelLensRow(ref host, view, strings.cmd_ShowWireframe)
    Swag.require(Viewers.Model.g_ViewerSettings.normalsVisible and Viewers.Model.g_ViewerSettings.wireframeVisible)

    discard runModelLensRow(ref host, view, strings.cmd_ShowStatistics)
    Swag.require(Viewers.Model.g_ViewerSettings.statisticsVisible and view.views.statistics.showsStatistics())
    discard runModelLensRow(ref host, view, strings.cmd_HideStatistics)
    Swag.require(not view.views.statistics.showsStatistics())

    discard runModelLensRow(ref host, view, strings.cmd_ShowEnvironmentBackground)
    Swag.require(Viewers.Model.g_ViewerSettings.environmentBackground)
    discard runModelLensRow(ref host, view, strings.cmd_IncreaseExposure)
    Swag.require(Viewers.Model.g_ViewerSettings.exposureStops == 0.5)

    var page: OptionSheet.Page
    view.describeOptions(ref page)
    let rows = page.rows.toSlice()
    Swag.require(rows.count >= 4)
    for row in rows
    {
        Swag.require(row.kind == .Link)
    }

    Swag.require(rows[0].label.text == strings.ui_Light and
                 rows[0].value.text == Viewers.Model.exposureText(Viewers.Model.g_ViewerSettings.exposureStops))
    Swag.require(rows[1].label.text == strings.ui_Grid)
    Swag.require(rows[2].label.text == strings.ui_Overlays and rows[2].value.text == Format.toString(strings.ui_SwitchesOn, 2))
    Swag.require(rows[3].label.text == strings.ui_Performance and rows[3].value.text == strings.ui_Off)

    var light: OptionSheet.Page
    rows[0].buildLink(ref light)
    let lightRows = light.rows.toSlice()
    Swag.require(lightRows.count == 3 and
                 lightRows[0].kind == .Toggle and
                 lightRows[0].checked and
                 lightRows[1].kind == .Stepper and
                 lightRows[2].kind == .Stepper)

    var grid: OptionSheet.Page
    rows[1].buildLink(ref grid)
    let gridRows = grid.rows.toSlice()
    Swag.require(gridRows.count == 3 and
                 gridRows[0].label.text == strings.ui_Grid and
                 gridRows[1].kind == .Stepper and
                 gridRows[2].kind == .Stepper)

    var overlays: OptionSheet.Page
    rows[2].buildLink(ref overlays)
    let overlayRows = overlays.rows.toSlice()
    Swag.require(overlayRows.count == 3 and
                 overlayRows[0].label.text == strings.ui_Bounds and
                 not overlayRows[0].checked and
                 overlayRows[1].label.text == strings.ui_Normals and
                 overlayRows[1].checked and
                 overlayRows[2].label.text == strings.ui_Wireframe and
                 overlayRows[2].checked)

    var performance: OptionSheet.Page
    rows[3].buildLink(ref performance)
    let performanceRows = performance.rows.toSlice()
    Swag.require(performanceRows.count == 2 and
                 performanceRows[0].label.text == strings.ui_Statistics and
                 not performanceRows[0].checked and
                 performanceRows[1].label.text == strings.ui_FrameRate and
                 not performanceRows[1].checked)

    // The frame rate joins the statistics in the text of the view.
    discard runModelLensRow(ref host, view, strings.cmd_ShowFrameRate)
    Swag.require(Viewers.Model.g_ViewerSettings.frameRateVisible and view.views.statistics.showsFrameRate())
}
