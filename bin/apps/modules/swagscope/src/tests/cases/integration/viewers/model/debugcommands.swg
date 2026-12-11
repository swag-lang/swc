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
// drawing, then reads as the command that hides it, and asks for a new frame. The options group
// the light, then the inspection drawings, the grid steppers beside the grid.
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
    Swag.require(rows.count >= 13)
    Swag.require(rows[0].kind == .Heading and rows[0].label.text == strings.ui_Light)
    Swag.require(rows[1].kind == .Toggle and
                 rows[1].checked and
                 rows[2].kind == .Stepper and
                 rows[3].kind == .Stepper)
    Swag.require(rows[4].kind == .Heading and rows[4].label.text == strings.ui_Inspection)
    Swag.require(rows[5].label.text == strings.ui_Grid and rows[6].kind == .Stepper and rows[7].kind == .Stepper)
    Swag.require(rows[8].label.text == strings.ui_Bounds and
                 rows[9].label.text == strings.ui_Normals and
                 rows[9].checked)
    Swag.require(rows[10].label.text == strings.ui_Wireframe and
                 rows[11].label.text == strings.ui_Statistics and
                 not rows[11].checked)
    Swag.require(rows[12].label.text == strings.ui_FrameRate and not rows[12].checked)

    // The frame rate joins the statistics in the text of the view.
    discard runModelLensRow(ref host, view, strings.cmd_ShowFrameRate)
    Swag.require(Viewers.Model.g_ViewerSettings.frameRateVisible and view.views.statistics.showsFrameRate())
}
