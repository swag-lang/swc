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

// The options keep to what a reader changes, and every drawing has its own switch.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let memory = Viewers.Model.g_ModelMemory
    defer Viewers.Model.g_ModelMemory = memory
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("glb/scene.glb"), true, width: ViewerWindow.MinWidth)
    expect host.app.setLanguage("fr")
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    let view = assume cast(*Viewers.Model.ModelView, window.currentView)
    Swag.require(view.views.bounds.id != 0 and view.views.counts.boxes >= 2)
    Swag.require(view.views.counts.wires != 0)
    Swag.require(not view.gridSettings().visible)

    let strings = Viewers.Model.texts()
    Swag.require(strings.ui_Inspect == "Inspection")
    discard host.render(window)
    let middle = window.readingLine.surfaceRect().vertCenter()
    for button in view.info.children
    {
        Swag.require(button.surfaceRect().width > 0 and Math.abs(button.surfaceRect().vertCenter() - middle) <= 0.5)
    }

    Threading.waitUntil("the model view to present its current settings", func|host = ref host, view|()->bool
    {
        host.runFrames(1)
        return not view.stale
    })

    Swag.require(not view.stale)
    Swag.require(not runModelLensRow(ref host, view, strings.cmd_ShowBounds))
    Swag.require(view.settings.boundsVisible and view.stale)
    Swag.require(runModelLensRow(ref host, view, strings.cmd_HideBounds))
    Swag.require(not view.settings.boundsVisible)

    discard runModelLensRow(ref host, view, strings.cmd_ShowNormals)
    discard runModelLensRow(ref host, view, strings.cmd_ShowWireframe)
    Swag.require(view.settings.normalsVisible and view.settings.wireframeVisible)

    Swag.require(not runModelLensRow(ref host, view, strings.cmd_ShowGrid))
    Swag.require(view.gridSettings().visible and view.settings.gridVisible)

    discard runModelLensRow(ref host, view, strings.cmd_EnableSolarSky)
    discard runModelLensRow(ref host, view, strings.cmd_EnableTextureSky)
    Swag.require(view.settings.environmentBackground and not view.settings.solarSky)
    discard runModelLensRow(ref host, view, strings.cmd_IncreaseExposure)
    Swag.require(view.settings.exposureStops == 0.5)

    var page: OptionSheet.Page
    view.describeOptions(ref page)
    let rows = page.rows.toSlice()
    Swag.require(rows.count == 7)
    Swag.require(rows[0].kind == .Link and
                 rows[0].label.text == strings.ui_Light and
                 rows[0].value.text == Format.toString("% · %", strings.ui_NaturalLighting, strings.ui_BuiltInSky))
    Swag.require(rows[1].kind == .Link and
                 rows[1].label.text == strings.ui_Inspect and
                 rows[1].value.text == strings.ui_Normals)
    Swag.require(rows[2].kind == .Toggle and rows[2].label.text == strings.ui_Grid and rows[2].checked)
    Swag.require(rows[3].kind == .Toggle and rows[3].label.text == strings.ui_Wireframe and rows[3].checked)
    Swag.require(rows[4].kind == .Link and
                 rows[4].label.text == strings.ui_RenderQuality and
                 rows[4].value.text == strings.ui_QualityHigh)
    Swag.require(rows[5].kind == .Action and
                 rows[5].label.text == strings.ui_RendererOptions and
                 rows[5].closesSheet)
    Swag.require(rows[6].kind == .Action and
                 rows[6].label.text == strings.cmd_ResetModelOptions and
                 rows[6].closesSheet)

    var inspect: OptionSheet.Page
    rows[1].buildLink(ref inspect)
    let inspectRows = inspect.rows.toSlice()
    Swag.require(inspectRows.count == 6 and
                 inspectRows[0].kind == .Choice and
                 inspectRows[0].label.text == strings.ui_Shaded and
                 inspectRows[0].checked and
                 inspectRows[1].label.text == strings.ui_ShadingNormals and
                 inspectRows[2].label.text == strings.ui_Roughness and
                 inspectRows[3].label.text == strings.ui_AmbientOcclusion and
                 inspectRows[3].disabled == not view.canShowRenderView(.AmbientOcclusion) and
                 inspectRows[4].kind == .Toggle and
                 inspectRows[4].label.text == strings.ui_Bounds and
                 not inspectRows[4].checked and
                 inspectRows[5].label.text == strings.ui_Normals and
                 inspectRows[5].checked)

    var light: OptionSheet.Page
    rows[0].buildLink(ref light)
    let lightRows = light.rows.toSlice()
    Swag.require(lightRows.count == 9 and
                 lightRows[0].kind == .Choice and
                 lightRows[0].checked and
                 lightRows[0].label.text == strings.ui_NaturalLighting and
                 lightRows[1].kind == .Choice and
                 not lightRows[1].checked and
                 lightRows[1].label.text == strings.ui_NeutralLighting and
                 lightRows[2].label.text == strings.ui_Sky and
                 lightRows[3].label.text == strings.ui_Off and
                 not lightRows[3].checked and
                 lightRows[4].label.text == strings.ui_ProceduralSky and
                 not lightRows[4].checked and
                 lightRows[5].label.text == strings.ui_TextureSky and
                 lightRows[5].checked and
                 lightRows[6].kind == .Link and
                 lightRows[6].label.text == strings.ui_Panorama and
                 lightRows[7].kind == .Stepper and
                 lightRows[7].label.text == strings.ui_EnvironmentRotation and
                 lightRows[8].kind == .Stepper and
                 lightRows[8].label.text == strings.ui_Exposure)

    var quality: OptionSheet.Page
    rows[4].buildLink(ref quality)
    let qualityRows = quality.rows.toSlice()
    Swag.require(quality.isChoiceList() and qualityRows.count == 4)
    Swag.require(qualityRows[2].label.text == strings.ui_QualityHigh and qualityRows[2].checked)

    let stateFile = Testing.tempFilePath("scope-model-options-", ".scc")
    host.app.setStatePath(stateFile)
    defer
    {
        host.app.setStatePath("")
        discard catch File.delete(stateFile)
    }

    let sheet = view.createOptionsSheet()
    var driven: bool
    host.app.sigFrame += func|sheet, view, host = ref host, driven = ref driven|(_)
    {
        if deref driven
        {
            return
        }

        deref driven = true
        let labels = Viewers.Model.texts()
        Swag.require(sheet.activateRow(labels.ui_Light))
        Swag.require(sheet.activateRow(labels.ui_ProceduralSky) and sheet.page.rows[4].checked)
        Swag.require(sheet.page.rows[6].value.text == "12:00")
        Swag.require(sheet.activateRow(labels.ui_SolarTime, 1) and sheet.page.rows[6].value.text == "12:30")
        let daylight = Viewers.Model.renderSettings(view.prism.render, ref view.settings, false, .None)
        Swag.require(daylight.solarSky.enabled and
                     daylight.solarSky.hour == 12.5 and
                     daylight.background == .Environment)
        for _ in 10
        {
            Swag.require(sheet.activateRow(labels.ui_SolarTime, -1))
        }

        Swag.require(sheet.page.rows[6].value.text == "7:30")
        for _ in 3
        {
            Swag.require(sheet.activateRow(labels.ui_SolarTime, -1))
        }

        Swag.require(sheet.page.rows[6].value.text == "6:00")
        Swag.require(not sheet.page.rows[6].canDecrease)
        Swag.require(sheet.activateRow(labels.ui_TextureSky) and sheet.page.rows[5].checked)
        host.keyPress(.D0, .Shift)
        Swag.require(view.showsNeutralLighting() and
                     sheet.page.rows[1].checked and
                     sheet.page.rows.count == 8)
        host.keyPress(.NumPad1)
        Swag.require(not view.showsNeutralLighting() and sheet.page.rows[0].checked)
        Swag.require(sheet.activateRow(labels.ui_NeutralLighting) and view.showsNeutralLighting())
        sheet.back()
        Swag.require(sheet.activateRow(labels.ui_Inspect))
        Swag.require(sheet.page.rows[0].checked)
        if view.canShowRenderView(.AmbientOcclusion)
        {
            Swag.require(sheet.activateRow(labels.ui_AmbientOcclusion) and view.renderView() == .AmbientOcclusion)
            Swag.require(not view.showsNeutralLighting())
        }

        sheet.back()
        Swag.require(sheet.activateRow(labels.ui_Light))
        Swag.require(sheet.activateRow(labels.ui_NaturalLighting))
        sheet.back()
        Swag.require(sheet.activateRow(labels.ui_RenderQuality))
        Swag.require(sheet.activateRow(labels.ui_QualityMedium) and view.prism.quality == .Medium)
        sheet.close()
    }

    sheet.doModal(view.optionsButton, autoDestroy: true)
    host.app.sigFrame.clear()
    Swag.require(driven and not File.exists(stateFile))

    discard runModelLensRow(ref host, view, strings.cmd_EnableSolarSky)
    discard runModelLensRow(ref host, view, strings.cmd_LaterSolarTime)
    Swag.require(view.settings.solarSky and view.settings.solarMinute == 390)
    discard runModelLensRow(ref host, view, strings.cmd_EnableTextureSky)
    Swag.require(not view.settings.solarSky and
                 view.settings.solarMinute == 390 and
                 view.settings.environmentBackground)

    let defaults = Viewers.Model.g_RendererDefaults.options
    defer Viewers.Model.g_RendererDefaults.options = defaults
    Viewers.Model.g_RendererDefaults.globalIllumination.probeSpacing = 1
    Viewers.Model.g_ModelMemory.settings.exposureStops = 2
    Viewers.Model.g_ModelMemory.sky = "remembered-sky.hdr"

    view.prism.globalIllumination.probeSpacing = 2
    view.prism.toneMapper = .Clamp
    view.prism.autoExposure.localStrength      = 0.3
    view.rotateAroundPivot(Math.Angle.fromDegrees(25), Math.Angle.fromDegrees(8))
    view.player.paused = true
    let position   = view.camera.position()
    let resetSheet = view.createOptionsSheet()
    var resetDriven: bool
    host.app.sigFrame += func|resetSheet, resetDriven = ref resetDriven|(_)
    {
        if deref resetDriven
        {
            return
        }

        deref resetDriven = true
        Swag.require(resetSheet.activateRow(Viewers.Model.texts().cmd_ResetModelOptions))
        Swag.require(resetSheet.isClosed())
    }

    resetSheet.doModal(view.optionsButton, autoDestroy: true)
    host.app.sigFrame.clear()
    Swag.require(resetDriven)
    let notice = unwrap view.resetNotice
    Swag.check(notice.isLocallyVisible() and
               notice.tone == .Done and
               notice.message == "Réglages de la vue réinitialisés.")

    Swag.check(view.prism.quality == .High and
               view.prism.globalIllumination.probeSpacing == 0 and
               view.prism.toneMapper == Prism.HighQualitySettings.toneMapper and
               view.prism.autoExposure.localStrength == Prism.HighQualitySettings.autoExposure.localStrength)
    Swag.check(view.camera.position() == position and view.player.paused)
    let initial = Viewers.Model.ViewerSettings{}
    Swag.check(not view.settings.solarSky and
               view.settings.solarMinute == initial.solarMinute and
               view.settings.exposureStops == 0 and
               view.settings.environmentBackground)
    Swag.check(not view.settings.gridVisible and
               not view.settings.normalsVisible and
               not view.settings.wireframeVisible)
    Swag.check(Viewers.Model.g_RendererDefaults.globalIllumination.probeSpacing == 1 and
               Viewers.Model.g_ModelMemory.settings.exposureStops == 2 and
               Viewers.Model.g_ModelMemory.sky == "remembered-sky.hdr")

    view.settings.exposureStops = 1
    notice.hide()
    discard runModelLensRow(ref host, view, strings.cmd_ResetModelOptions)
    Swag.check(view.settings.exposureStops == 0 and view.resetNotice == notice and notice.isLocallyVisible())
}

// Loading a sky through the model's command replaces the background. A failed replacement
// keeps the current panorama, and the same command target can restore the built-in sky.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    using Viewers.Model

    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("glb/scene.glb"), false)
    defer host.shutdown()
    let view = assume cast(*ModelView, window.currentView)
    let sky  = expect Path.absolute(Path.combine(testSourceRoot(), "..", "datas", "overcast-sky.hdr"))
    let bad  = Testing.tempFilePath("scope-bad-sky-", ".hdr")
    defer discard catch File.delete(bad)
    expect File.writeAllBytes(bad, [0x00_u8])

    expect view.runViewCommand(ModelCommands.LoadSky, ["file:", sky])
    Threading.waitUntil("the chosen sky to load", func|host = ref host, view|()->bool
    {
        host.runFrames(1)
        return not view.skyLoad.started
    })

    Swag.require(view.skyPath == sky and view.settings.environmentBackground and not view.settings.solarSky)
    expect view.runViewCommand(ModelCommands.LoadSky, ["file:", bad])
    Threading.waitUntil("the broken sky to be refused", func|host = ref host, view|()->bool
    {
        host.runFrames(1)
        return not view.skyLoad.started
    })

    Swag.require(view.skyNotice and view.skyPath == sky)
    expect view.runViewCommand(ModelCommands.ResetSky)
    Swag.require(view.skyPath.isEmpty())
}

// The two lighting shortcuts work from the viewport or its chrome, with either set of digits.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("glb/scene.glb"), false)
    let view   = assume cast(*Viewers.Model.ModelView, window.currentView)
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

    host.keyPress(.D0)
    Swag.require(view.showsNeutralLighting())
    Swag.require(Viewers.Model.renderSettings(view.prism.render, ref view.settings, false, view.renderView()).neutralLighting)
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
    let ao = Viewers.Model.renderSettings(view.prism.render, ref view.settings, false, view.renderView())
    Swag.require(ao.screenSpace.debugView == .AmbientOcclusion and ao.screenSpace.occlusion.enabled)

    discard host.render(window)
    let prismView = unwrap view.view
    Threading.waitUntil("a frame of the screen-space debug view to be measured", func|host = ref host, prismView|()->bool
    {
        host.runFrames(1)
        let stats = prismView.frameStats()
        return not stats.gpuTimed or stats.passMs("screen-space debug view") > 0
    })

    let stats = prismView.frameStats()
    Swag.require(not stats.gpuTimed or stats.passMs("screen-space debug view") > 0)
    Swag.require(prismView.frameFailure().isEmpty())

    // A renderer diagnostic is not an option of the sheet: the lens offers it once searched for.
    var search  = Testing.lensResults(strings.ui_Reflections)
    var entries = Viewer.LensEntries.create(ref search, "3D model", host.theme)
    view.describeLens(ref entries)
    let title = Format.toString("% · %", strings.ui_Diagnostic, strings.ui_Reflections)
    var found: bool
    for entry in search.sections[0]!.entries where entry.title == title
    {
        found = entry.id == "scope.model.configure" and
                entry.arguments.count == 1 and
                entry.arguments[0] == "diagnostic: reflections"
    }

    Swag.require(found)
    view.sendCommandEvent("scope.model.configure", ["diagnostic: reflections"])
    Swag.require(view.renderView() == .Reflections and view.diagnostic().name == "reflections")
    let reflections = Viewers.Model.renderSettings(view.prism.render, ref view.settings, false, view.renderView())
    Swag.require(reflections.screenSpace.reflections.enabled)
    host.keyPress(.D1)
    Swag.require(view.renderView() == .None)
    let natural = Viewers.Model.renderSettings(view.prism.render, ref view.settings, false, view.renderView())
    Swag.require(not natural.screenSpace.occlusion.enabled and not natural.screenSpace.reflections.enabled)
}
