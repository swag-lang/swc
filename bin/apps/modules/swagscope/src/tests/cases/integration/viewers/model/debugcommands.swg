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
// and the debug display switch affects inspection without hiding the grid or frame rate.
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
    Swag.require(view.gridSettings().visible and Viewers.Model.g_ViewerSettings.shows(.FrameRate))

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
    Swag.require(view.gridSettings().visible and Viewers.Model.g_ViewerSettings.shows(.FrameRate) and not view.views.display.modes and not view.views.display.logs)
    Swag.require(not runModelLensRow(ref host, view, strings.cmd_ShowDebugDisplay))
    Swag.require(view.gridSettings().visible and Viewers.Model.g_ViewerSettings.shows(.FrameRate) and view.views.display.modes and view.views.display.logs)
    discard runModelLensRow(ref host, view, strings.cmd_HideModeLabel)
    discard runModelLensRow(ref host, view, strings.cmd_HideDebugLog)

    discard runModelLensRow(ref host, view, strings.cmd_ShowEnvironmentBackground)
    Swag.require(Viewers.Model.g_ViewerSettings.environmentBackground)
    discard runModelLensRow(ref host, view, strings.cmd_IncreaseExposure)
    Swag.require(Viewers.Model.g_ViewerSettings.exposureStops == 0.5)

    var page: OptionSheet.Page
    view.describeOptions(ref page)
    let rows = page.rows.toSlice()
    Swag.require(rows.count == 5)
    for row in rows
    {
        Swag.require(row.kind == .Link)
    }

    Swag.require(rows[0].label.text == strings.ui_RenderMode and rows[0].value.text == strings.ui_NaturalLighting)
    Swag.require(rows[1].label.text == strings.ui_Light and
                 rows[1].value.text == Viewers.Model.exposureText(Viewers.Model.g_ViewerSettings.exposureStops))
    Swag.require(rows[2].label.text == strings.ui_Display and rows[2].value.text == strings.ui_FrameRate)
    Swag.require(rows[3].label.text == strings.ui_Performance and
                 rows[3].value.text == strings.ui_QualityHigh)
    Swag.require(rows[4].label.text == strings.ui_Debug and rows[4].value.text == Format.toString(strings.ui_SwitchesOn, 2))

    var mode: OptionSheet.Page
    rows[0].buildLink(ref mode)
    Swag.require(mode.rows.count == 10 and mode.rows[0].checked)
    Swag.require(mode.rows[1].label.text == strings.ui_NeutralLighting and not mode.rows[1].checked)
    Swag.require(mode.rows[1].shortcut.text == Input.formatKeyShortcut(.None, .D0))
    Swag.require(mode.rows[2].label.text == strings.ui_AmbientOcclusion)
    for row in mode.rows.toSlice()[2 until mode.rows.count]
    {
        Swag.require(row.shortcut.isEmpty(), row.label.text)
    }

    Swag.require(mode.rows[2].disabled == not view.canShowRenderView(.AmbientOcclusion))

    var light: OptionSheet.Page
    rows[1].buildLink(ref light)
    let lightRows = light.rows.toSlice()
    Swag.require(lightRows.count == 4 and
                 lightRows[0].kind == .Stepper and lightRows[0].label.text == "Heure solaire" and
                 lightRows[0].value.text == strings.ui_SceneLighting and
                 lightRows[1].kind == .Toggle and lightRows[1].checked and
                 lightRows[2].kind == .Stepper and lightRows[3].kind == .Stepper)

    var display: OptionSheet.Page
    rows[2].buildLink(ref display)
    Swag.require(display.rows.count == 2 and display.rows[0].kind == .Toggle)
    Swag.require(display.rows[0].label.text == strings.ui_FrameRate and display.rows[0].checked)
    Swag.require(display.rows[0].shortcut.text == Input.formatKeyShortcut(.None, .F))
    Swag.require(display.rows[1].label.text == strings.ui_Grid)
    var grid: OptionSheet.Page
    display.rows[1].buildLink(ref grid)
    let gridRows = grid.rows.toSlice()
    Swag.require(gridRows.count == 3 and
                 gridRows[0].label.text == strings.ui_Grid and
                 gridRows[1].kind == .Stepper and
                 gridRows[2].kind == .Stepper)

    var debug: OptionSheet.Page
    rows[4].buildLink(ref debug)
    let debugRows = debug.rows.toSlice()
    Swag.require(debugRows.count == 7 and
                 debugRows[0].label.text == strings.ui_DebugDisplay and debugRows[0].checked and
                 debugRows[1].kind == .Link and debugRows[1].label.text == strings.ui_RenderDiagnostics and
                 debugRows[2].label.text == strings.ui_Bounds and not debugRows[2].checked and
                 debugRows[3].label.text == strings.ui_Normals and debugRows[3].checked and
                 debugRows[4].label.text == strings.ui_Wireframe and debugRows[4].checked and
                 debugRows[5].label.text == strings.ui_ModeLabel and debugRows[6].label.text == strings.ui_DebugLog)

    var performance: OptionSheet.Page
    rows[3].buildLink(ref performance)
    let performanceRows = performance.rows.toSlice()
    Swag.require(performanceRows.count == 6 and performanceRows[0].label.text == strings.ui_RenderEngine)
    Swag.require(performanceRows[1].label.text == strings.ui_RenderQuality)
    Swag.require(performanceRows[4].kind == .Choice and performanceRows[4].label.text == strings.ui_QualityHigh and performanceRows[4].checked)
    var engines: OptionSheet.Page
    performanceRows[0].buildLink(ref engines)
    Swag.require(engines.rows.count == 2 and engines.rows[0].checked and engines.rows[1].label.text == strings.ui_PathTraced)
    Swag.require(engines.rows[1].disabled == not view.canPathTrace())

    discard runModelLensRow(ref host, view, strings.cmd_HideFrameRate)
    Swag.require(not Viewers.Model.g_ViewerSettings.frameRateVisible)

    let stateFile = Testing.tempFilePath("scope-model-options-", ".scc")
    host.app.setStatePath(stateFile)
    defer
    {
        host.app.setStatePath("")
        discard catch File.delete(stateFile)
    }

    let sheet = view.createOptionsSheet()
    var driven: bool
    host.app.sigFrame += func|sheet, view, host = ref host, window, driven = ref driven|(_)
    {
        if deref driven
        {
            return
        }

        deref driven = true
        let labels = Viewers.Model.texts()
        Swag.require(sheet.activateRow(labels.ui_Light))
        Swag.require(sheet.activateRow(labels.ui_SolarTime, 1) and sheet.page.rows[0].value.text == "12:00")
        Swag.require(sheet.activateRow(labels.ui_SolarTime, 1) and sheet.page.rows[0].value.text == "12:30")
        let daylight = Viewers.Model.renderSettings(false, .Raster, .None)
        Swag.require(daylight.solarSky.enabled and daylight.solarSky.hour == 12.5 and daylight.background == .Environment)
        Swag.require(sheet.activateRow(labels.ui_SolarTime, -10) and sheet.page.rows[0].value.text == "7:30")
        Swag.require(sheet.activateRow(labels.ui_SolarTime, -10) and sheet.page.rows[0].value.text == "6:00")
        Swag.require(not sheet.page.rows[0].canDecrease)
        Swag.require(sheet.activateRow(labels.cmd_RestoreSceneLighting) and sheet.page.rows[0].value.text == labels.ui_SceneLighting)
        sheet.back()
        Swag.require(sheet.activateRow(labels.ui_Display))
        discard host.render(window)
        for index in 6
        {
            Swag.require(sheet.activateRow(labels.ui_FrameRate))
            Swag.require(Viewers.Model.g_ViewerSettings.frameRateVisible == (index % 2 == 0))
            discard host.render(window)
        }

        Swag.require(sheet.activateRow(labels.ui_FrameRate) and Viewers.Model.g_ViewerSettings.frameRateVisible)
        sheet.back()
        Swag.require(sheet.activateRow(labels.ui_RenderMode))
        sheet.afterChoice = .Stay
        host.keyPress(.D0, .Shift)
        Swag.require(view.showsNeutralLighting() and sheet.page.rows[1].checked)
        host.keyPress(.NumPad1)
        Swag.require(not view.showsNeutralLighting() and sheet.page.rows[0].checked)
        Swag.require(sheet.activateRow(labels.ui_NeutralLighting) and view.showsNeutralLighting())
        Swag.require(sheet.page.rows[1].checked and not sheet.page.rows[0].checked)
        if view.canShowRenderView(.AmbientOcclusion)
        {
            Swag.require(sheet.activateRow(labels.ui_AmbientOcclusion) and view.renderView() == .AmbientOcclusion)
            Swag.require(not view.showsNeutralLighting())
        }

        sheet.afterChoice = .Back
        sheet.back()
        Swag.require(sheet.activateRow(labels.ui_Performance))
        Swag.require(sheet.activateRow(labels.ui_RenderEngine))
        if view.canPathTrace()
        {
            Swag.require(sheet.activateRow(labels.ui_PathTraced) and view.renderMode() == .PathTraced)
            var home: OptionSheet.Page
            view.describeOptions(ref home)
            Swag.require(not home.rows[2].disabled and home.rows[4].disabled)
        }
        sheet.close()
    }

    sheet.doModal(view.optionsButton, autoDestroy: true)
    host.app.sigFrame.clear()
    Swag.require(driven and File.exists(stateFile))

    discard runModelLensRow(ref host, view, strings.cmd_EnableSolarSky)
    discard runModelLensRow(ref host, view, strings.cmd_LaterSolarTime)
    Swag.require(Viewers.Model.g_ViewerSettings.solarMinute == 750)
    discard runModelLensRow(ref host, view, strings.cmd_RestoreSceneLighting)
    Swag.require(Viewers.Model.g_ViewerSettings.solarMinute == 0 and Viewers.Model.g_ViewerSettings.environmentBackground)

    if view.canPathTrace()
    {
        let prismView = unwrap view.view
        for 500
        {
            if prismView.frameStats().passMs("path trace") > 0
            {
                break
            }

            Threading.Thread.sleep(10_ms)
            host.runFrames(1)
        }

        let stats = prismView.frameStats()
        Swag.require(not stats.gpuTimed or stats.passMs("path trace") > 0)
        Swag.require(prismView.frameFailure().isEmpty())
        discard runModelLensRow(ref host, view, strings.cmd_UseRaster)
        Swag.require(view.renderMode() == .Raster)
    }
}

// The two lighting shortcuts work from the viewport or its chrome, with either set of digits.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let saved = Viewers.Model.g_ViewerSettings
    defer Viewers.Model.g_ViewerSettings = saved
    Viewers.Model.g_ViewerSettings = {quality: .Low}

    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("glb/scene.glb"), false)
    let view = assume cast(*Viewers.Model.ModelView, window.currentView)
    view.optionsButton.setFocus()
    host.keyPress(.D0, .Shift)
    Swag.require(view.showsNeutralLighting())
    host.keyPress(.D1, .Shift)
    Swag.require(not view.showsNeutralLighting())

    window.viewerFocusTarget()?.setFocus()
    host.keyPress(.NumPad0)
    Swag.require(view.showsNeutralLighting())
    host.keyPress(.NumPad1)
    Swag.require(not view.showsNeutralLighting())

    host.keyPress(.G)
    Swag.require(not view.gridSettings().visible)
    host.keyPress(.B)
    host.keyPress(.N)
    host.keyPress(.W)
    Swag.require(Viewers.Model.g_ViewerSettings.boundsVisible and Viewers.Model.g_ViewerSettings.normalsVisible and Viewers.Model.g_ViewerSettings.wireframeVisible)
    host.keyPress(.F)
    Swag.require(not Viewers.Model.g_ViewerSettings.frameRateVisible)
    host.keyPress(.F)
    Swag.require(Viewers.Model.g_ViewerSettings.frameRateVisible)

    host.keyPress(.D0)
    Swag.require(view.showsNeutralLighting())
    Swag.require(Viewers.Model.renderSettings(false, .Raster, view.renderView()).neutralLighting)
    host.keyPress(.D1)
    Swag.require(not view.showsNeutralLighting())

    if not view.canShowRenderView(.AmbientOcclusion)
    {
        return
    }

    for key in [Input.Key.D2, .D3, .D4, .D5, .D6, .D7, .D8, .D9]
    {
        host.keyPress(key)
        Swag.require(view.renderView() == .None)
    }

    let strings = Viewers.Model.texts()
    discard runModelLensRow(ref host, view, strings.ui_AmbientOcclusion)
    Swag.require(view.renderView() == .AmbientOcclusion)
    let ao = Viewers.Model.renderSettings(false, .Raster, view.renderView())
    Swag.require(ao.screenSpace.debugView == .AmbientOcclusion and ao.screenSpace.occlusion.enabled)

    discard host.render(window)
    let prismView = unwrap view.view
    for 500
    {
        if prismView.frameStats().passMs("screen-space debug view") > 0
        {
            break
        }

        Threading.Thread.sleep(10_ms)
        host.runFrames(1)
    }

    let stats = prismView.frameStats()
    Swag.require(not stats.gpuTimed or stats.passMs("screen-space debug view") > 0)
    Swag.require(prismView.frameFailure().isEmpty())

    discard runModelLensRow(ref host, view, strings.ui_Reflections)
    Swag.require(view.renderView() == .Reflections)
    let reflections = Viewers.Model.renderSettings(false, .Raster, view.renderView())
    Swag.require(reflections.screenSpace.reflections.enabled)
    host.keyPress(.D1)
    Swag.require(view.renderView() == .None)
    let natural = Viewers.Model.renderSettings(false, .Raster, view.renderView())
    Swag.require(not natural.screenSpace.occlusion.enabled and not natural.screenSpace.reflections.enabled)
}
