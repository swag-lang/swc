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

func chooseModelLighting(sheet: *OptionSheet.View, label: string)
{
    Swag.require(sheet.activateRow(Viewers.Model.texts().ui_LightingMode))
    Swag.require(sheet.activateRow(label))
    sheet.back()
}

// The grid starts hidden and follows Debug Display. The frame rate is independent of inspection.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("glb/scene.glb"), true, width: ViewerWindow.MinWidth)
    expect host.app.setLanguage("fr")
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    let view   = assume cast(*Viewers.Model.ModelView, window.currentView)
    Swag.require(view.views.bounds.id != 0 and view.views.counts.boxes >= 2)
    Swag.require(view.views.counts.wires != 0)
    Swag.require(not view.gridSettings().visible and view.settings.shows(.FrameRate))

    let strings = Viewers.Model.texts()
    Swag.require(strings.ui_DebugDisplay == "Affichage de débogage")
    Swag.require(Viewers.Model.frameRateText({frameMs: 16}) == "62.5 i/s | CPU -- ms | GPU -- ms")
    discard host.render(window)
    let middle = window.readingLine.surfaceRect().vertCenter()
    for button in view.info.children
    {
        Swag.require(button.surfaceRect().width > 0 and Math.abs(button.surfaceRect().vertCenter() - middle) <= 0.5)
    }

    Swag.require(not view.stale)
    Swag.require(not runModelLensRow(ref host, view, strings.cmd_ShowBounds))
    Swag.require(view.settings.boundsVisible and view.stale)
    Swag.require(runModelLensRow(ref host, view, strings.cmd_HideBounds))
    Swag.require(not view.settings.boundsVisible)

    discard runModelLensRow(ref host, view, strings.cmd_ShowNormals)
    discard runModelLensRow(ref host, view, strings.cmd_ShowWireframe)
    Swag.require(view.settings.normalsVisible and view.settings.wireframeVisible)

    discard runModelLensRow(ref host, view, strings.cmd_ShowModeLabel)
    discard runModelLensRow(ref host, view, strings.cmd_ShowDebugLog)
    discard runModelLensRow(ref host, view, strings.cmd_ShowGrid)
    Swag.require(view.views.display.modes and view.views.display.logs)
    let labels = view.debugLabels()
    Swag.require(labels.count == 3 and not labels[0].on and labels[1].text == strings.mode_Wireframe and labels[2].text == strings.ui_Normals)
    Swag.require(runModelLensRow(ref host, view, strings.cmd_HideDebugDisplay))
    Swag.require(not view.gridSettings().visible and view.settings.gridVisible and view.settings.shows(.FrameRate))
    Swag.require(not view.views.display.modes and not view.views.display.logs)
    host.keyPress(.G)
    Swag.require(not view.gridSettings().visible and view.settings.gridVisible)
    Swag.require(not runModelLensRow(ref host, view, strings.cmd_ShowDebugDisplay))
    Swag.require(view.gridSettings().visible and view.settings.shows(.FrameRate) and view.views.display.modes and view.views.display.logs)
    discard runModelLensRow(ref host, view, strings.cmd_HideModeLabel)
    discard runModelLensRow(ref host, view, strings.cmd_HideDebugLog)

    discard runModelLensRow(ref host, view, strings.cmd_RestoreSceneLighting)
    discard runModelLensRow(ref host, view, strings.cmd_ShowEnvironmentBackground)
    Swag.require(view.settings.environmentBackground)
    discard runModelLensRow(ref host, view, strings.cmd_IncreaseExposure)
    Swag.require(view.settings.exposureStops == 0.5)

    var page: OptionSheet.Page
    view.describeOptions(ref page)
    let rows = page.rows.toSlice()
    Swag.require(rows.count == 7)
    for row in rows[0 until 6]
    {
        Swag.require(row.kind == .Link)
    }

    Swag.require(rows[0].label.text == strings.ui_RenderMode and rows[0].value.text == strings.ui_Shaded)
    Swag.require(rows[1].label.text == strings.ui_Light and rows[1].value.text == strings.ui_SceneLighting)
    Swag.require(rows[2].label.text == strings.ui_Display and rows[2].value.text == strings.ui_FrameRate)
    Swag.require(rows[3].label.text == strings.ui_Performance and
                 rows[3].value.text == strings.ui_QualityHigh)
    Swag.require(rows[4].label.text == strings.ui_Debug and rows[4].value.text == Format.toString(strings.ui_SwitchesOn, 2))
    Swag.require(rows[5].label.text == strings.ui_Camera and rows[5].value.text == strings.ui_CursorOrbit)
    Swag.require(rows[6].kind == .Action and rows[6].label.text == strings.cmd_ResetModelOptions)

    var mode: OptionSheet.Page
    rows[0].buildLink(ref mode)
    Swag.require(mode.rows.count == 9 and mode.rows[0].checked)
    Swag.require(mode.rows[1].label.text == strings.ui_AmbientOcclusion)
    for row in mode.rows
    {
        Swag.require(row.shortcut.isEmpty(), row.label.text)
    }

    Swag.require(mode.rows[1].disabled == not view.canShowRenderView(.AmbientOcclusion))

    var light: OptionSheet.Page
    rows[1].buildLink(ref light)
    let lightRows = light.rows.toSlice()
    Swag.require(lightRows.count == 4 and
                 lightRows[0].kind == .Link and lightRows[0].label.text == strings.ui_LightingMode and
                 lightRows[0].value.text == strings.ui_SceneLighting and
                 lightRows[1].kind == .Stepper and lightRows[2].kind == .Toggle and lightRows[2].checked and
                 lightRows[3].kind == .Stepper)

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
    Swag.require(not view.settings.frameRateVisible)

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
        sheet.afterChoice = .Stay
        Swag.require(sheet.activateRow(labels.ui_Light))
        chooseModelLighting(sheet, labels.ui_Daylight)
        Swag.require(sheet.page.rows[1].value.text == "12:00")
        Swag.require(sheet.activateRow(labels.ui_SolarTime, 1) and sheet.page.rows[1].value.text == "12:30")
        let daylight = Viewers.Model.renderSettings(ref view.settings, false, .Raster, .None)
        Swag.require(daylight.solarSky.enabled and daylight.solarSky.hour == 12.5 and daylight.background == .Environment)
        Swag.require(sheet.activateRow(labels.ui_SolarTime, -10) and sheet.page.rows[1].value.text == "7:30")
        Swag.require(sheet.activateRow(labels.ui_SolarTime, -10) and sheet.page.rows[1].value.text == "6:00")
        Swag.require(not sheet.page.rows[1].canDecrease)
        chooseModelLighting(sheet, labels.ui_SceneLighting)
        Swag.require(sheet.page.rows[0].value.text == labels.ui_SceneLighting)
        host.keyPress(.D0, .Shift)
        Swag.require(view.showsNeutralLighting() and sheet.page.rows[0].value.text == labels.ui_NeutralLighting and sheet.page.rows.count == 1)
        host.keyPress(.NumPad1)
        Swag.require(not view.showsNeutralLighting() and sheet.page.rows[0].value.text == labels.ui_SceneLighting)
        chooseModelLighting(sheet, labels.ui_NeutralLighting)
        Swag.require(view.showsNeutralLighting())
        sheet.back()
        Swag.require(sheet.activateRow(labels.ui_Display))
        discard host.render(window)
        for index in 6
        {
            Swag.require(sheet.activateRow(labels.ui_FrameRate))
            Swag.require(view.settings.frameRateVisible == (index % 2 == 0))
            discard host.render(window)
        }

        Swag.require(sheet.activateRow(labels.ui_FrameRate) and view.settings.frameRateVisible)
        sheet.back()
        Swag.require(sheet.activateRow(labels.ui_Camera) and sheet.activateRow(labels.ui_FlyCamera))
        Swag.require(view.cameraMode == .Fly)
        sheet.back()
        Swag.require(sheet.activateRow(labels.ui_RenderMode))
        Swag.require(sheet.page.rows[0].checked)
        if view.canShowRenderView(.AmbientOcclusion)
        {
            Swag.require(sheet.activateRow(labels.ui_AmbientOcclusion) and view.renderView() == .AmbientOcclusion)
            Swag.require(not view.showsNeutralLighting())
        }

        sheet.back()
        Swag.require(sheet.activateRow(labels.ui_Light))
        chooseModelLighting(sheet, labels.ui_SceneLighting)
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
    Swag.require(driven and not File.exists(stateFile))

    discard runModelLensRow(ref host, view, strings.cmd_EnableSolarSky)
    discard runModelLensRow(ref host, view, strings.cmd_LaterSolarTime)
    Swag.require(view.settings.solarSky and view.settings.solarMinute == 390)
    discard runModelLensRow(ref host, view, strings.cmd_RestoreSceneLighting)
    Swag.require(not view.settings.solarSky and view.settings.solarMinute == 390 and view.settings.environmentBackground)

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

    view.rotateAroundPivot(Math.Angle.fromDegrees(25), Math.Angle.fromDegrees(8))
    discard runModelLensRow(ref host, view, strings.cmd_ResetModelOptions)
    Swag.require(view.cameraMode == .Orbit and view.settings.solarSky and view.settings.solarMinute == 720)
    Swag.require(view.settings.exposureStops == 0 and not view.settings.environmentBackground and view.settings.quality == .High)
    Swag.require(not view.settings.gridVisible and not view.settings.normalsVisible and view.settings.frameRateVisible)
    Swag.require((view.camera.position() - view.initialCamera.position()).length() < 1e-5)
}

// The two lighting shortcuts work from the viewport or its chrome, with either set of digits.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("glb/scene.glb"), false)
    let view = assume cast(*Viewers.Model.ModelView, window.currentView)
    view.setQuality(.Low)
    view.optionsButton.setFocus()
    host.keyPress(.D0, .Shift)
    Swag.require(view.showsNeutralLighting())
    host.keyPress(.D1, .Shift)
    Swag.require(not view.showsNeutralLighting())

    view.optionsButton.setFocus()
    host.keyPress(.G)
    Swag.require(view.gridSettings().visible and view.grid!.get().visible)
    window.viewerFocusTarget()?.setFocus()
    host.keyPress(.NumPad0)
    Swag.require(view.showsNeutralLighting())
    host.keyPress(.NumPad1)
    Swag.require(not view.showsNeutralLighting())

    host.keyPress(.G)
    Swag.require(not view.gridSettings().visible and not view.grid!.get().visible)
    host.keyPress(.G)
    Swag.require(view.gridSettings().visible and view.grid!.get().visible)
    host.keyPress(.B)
    host.keyPress(.N)
    discard runModelLensRow(ref host, view, Viewers.Model.texts().cmd_ShowWireframe)
    Swag.require(view.settings.boundsVisible and view.settings.normalsVisible and view.settings.wireframeVisible)
    host.keyPress(.F)
    Swag.require(not view.settings.frameRateVisible)
    host.keyPress(.F)
    Swag.require(view.settings.frameRateVisible)

    host.keyPress(.D0)
    Swag.require(view.showsNeutralLighting())
    Swag.require(Viewers.Model.renderSettings(ref view.settings, false, .Raster, view.renderView()).neutralLighting)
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
    let ao = Viewers.Model.renderSettings(ref view.settings, false, .Raster, view.renderView())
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
    let reflections = Viewers.Model.renderSettings(ref view.settings, false, .Raster, view.renderView())
    Swag.require(reflections.screenSpace.reflections.enabled)
    host.keyPress(.D1)
    Swag.require(view.renderView() == .None)
    let natural = Viewers.Model.renderSettings(ref view.settings, false, .Raster, view.renderView())
    Swag.require(not natural.screenSpace.occlusion.enabled and not natural.screenSpace.reflections.enabled)
}
