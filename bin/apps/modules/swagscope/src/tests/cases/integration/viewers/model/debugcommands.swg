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

// The grid and frame rate are visible on first open. Each lens command controls one drawing,
// and the debug display switch hides them together while preserving individual choices.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let saved = Viewers.Model.g_ViewerSettings
    defer Viewers.Model.g_ViewerSettings = saved
    Viewers.Model.g_ViewerSettings = {}

    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("glb/scene.glb"), true, width: ViewerWindow.MinWidth)
    expect host.app.setLanguage("fr")
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    let view   = assume cast(*Viewers.Model.ModelView, window.currentView)
    Swag.require(view.views.bounds.id != 0 and view.views.counts.boxes >= 2)
    Swag.require(view.views.counts.wires != 0)
    Swag.require(view.gridSettings().visible and view.views.display.frameRate)

    let strings = Viewers.Model.texts()
    Swag.require(strings.ui_DebugDisplay == "Affichage de débogage")
    Swag.require(Viewers.Model.frameRateText({frameMs: 16}) == "62.5 i/s | CPU -- ms | GPU -- ms")
    discard host.render(window)
    Swag.require(not view.stale)
    Swag.require(not runModelLensRow(ref host, view, strings.cmd_ShowBounds))
    Swag.require(Viewers.Model.g_ViewerSettings.boundsVisible and view.stale)
    Swag.require(runModelLensRow(ref host, view, strings.cmd_HideBounds))
    Swag.require(not Viewers.Model.g_ViewerSettings.boundsVisible)

    discard runModelLensRow(ref host, view, strings.cmd_ShowNormals)
    discard runModelLensRow(ref host, view, strings.cmd_ShowWireframe)
    Swag.require(Viewers.Model.g_ViewerSettings.normalsVisible and Viewers.Model.g_ViewerSettings.wireframeVisible)

    discard runModelLensRow(ref host, view, strings.cmd_ShowModeLabel)
    discard runModelLensRow(ref host, view, strings.cmd_ShowDebugLog)
    Swag.require(view.views.display.modes and view.views.display.logs)
    Swag.require(view.modeLabel() == strings.mode_Wireframe)
    Swag.require(runModelLensRow(ref host, view, strings.cmd_HideDebugDisplay))
    Swag.require(not view.gridSettings().visible and not view.views.display.frameRate and not view.views.display.modes and not view.views.display.logs)
    Swag.require(not runModelLensRow(ref host, view, strings.cmd_ShowDebugDisplay))
    Swag.require(view.gridSettings().visible and view.views.display.frameRate and view.views.display.modes and view.views.display.logs)
    discard runModelLensRow(ref host, view, strings.cmd_HideModeLabel)
    discard runModelLensRow(ref host, view, strings.cmd_HideDebugLog)

    discard runModelLensRow(ref host, view, strings.cmd_ShowEnvironmentBackground)
    Swag.require(Viewers.Model.g_ViewerSettings.environmentBackground)
    discard runModelLensRow(ref host, view, strings.cmd_IncreaseExposure)
    Swag.require(Viewers.Model.g_ViewerSettings.exposureStops == 0.5)

    var page: OptionSheet.Page
    view.describeOptions(ref page)
    let rows = page.rows.toSlice()
    Swag.require(rows.count >= 5 and rows[0].kind == .Toggle)
    Swag.require(rows[0].label.text == strings.ui_DebugDisplay and rows[0].checked)
    for row in rows[1 to]
    {
        Swag.require(row.kind == .Link)
    }

    Swag.require(rows[1].label.text == strings.ui_Light and
                 rows[1].value.text == Viewers.Model.exposureText(Viewers.Model.g_ViewerSettings.exposureStops))
    Swag.require(rows[2].label.text == strings.ui_Grid)
    Swag.require(rows[3].label.text == strings.ui_Overlays and rows[3].value.text == Format.toString(strings.ui_SwitchesOn, 2))
    Swag.require(rows[4].label.text == strings.ui_Performance and
                 rows[4].value.text == Format.toString(strings.ui_QualitySummary, strings.ui_QualityHigh, strings.ui_FrameRate))

    var light: OptionSheet.Page
    rows[1].buildLink(ref light)
    let lightRows = light.rows.toSlice()
    Swag.require(lightRows.count == 3 and
                 lightRows[0].kind == .Toggle and
                 lightRows[0].checked and
                 lightRows[1].kind == .Stepper and
                 lightRows[2].kind == .Stepper)

    var grid: OptionSheet.Page
    rows[2].buildLink(ref grid)
    let gridRows = grid.rows.toSlice()
    Swag.require(gridRows.count == 3 and
                 gridRows[0].label.text == strings.ui_Grid and
                 gridRows[1].kind == .Stepper and
                 gridRows[2].kind == .Stepper)

    var overlays: OptionSheet.Page
    rows[3].buildLink(ref overlays)
    let overlayRows = overlays.rows.toSlice()
    Swag.require(overlayRows.count == 5 and
                 overlayRows[0].label.text == strings.ui_Bounds and
                 not overlayRows[0].checked and
                 overlayRows[1].label.text == strings.ui_Normals and
                 overlayRows[1].checked and
                 overlayRows[2].label.text == strings.ui_Wireframe and
                 overlayRows[2].checked and
                 overlayRows[3].label.text == strings.ui_ModeLabel and
                 overlayRows[4].label.text == strings.ui_DebugLog)

    var performance: OptionSheet.Page
    rows[4].buildLink(ref performance)
    let performanceRows = performance.rows.toSlice()
    Swag.require(performanceRows.count == 6 and performanceRows[0].label.text == strings.ui_RenderQuality)
    Swag.require(performanceRows[3].kind == .Choice and performanceRows[3].label.text == strings.ui_QualityHigh and performanceRows[3].checked)
    Swag.require(performanceRows[5].kind == .Toggle and performanceRows[5].label.text == strings.ui_FrameRate and performanceRows[5].checked)

    discard runModelLensRow(ref host, view, strings.cmd_HideFrameRate)
    Swag.require(not Viewers.Model.g_ViewerSettings.frameRateVisible and not view.views.display.frameRate)
}
