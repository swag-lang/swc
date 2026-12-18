#global private

using Core, Gui, Viewers.Model

func waitForModel(app: *Application, workspace: *ViewerWorkspace, stage: string)->*ModelView
{
    // A cold device can prepare native pipelines before the first frame is painted.
    let deadline = Time.monotonicMilliseconds() + 60_000
    while true
    {
        app.runFrame()
        let document = workspace.activeDocument()
        if document.currentView is ModelView as view where document.pendingFile.isEmpty() and
                                                           not document.readingState.restoring and
                                                           not view.isLoading() and
                                                           view.paintedFrames != 0
        {
            return view
        }

        let failure = workspace.surface!.renderFailure.toString()
        if failure.count or Time.monotonicMilliseconds() >= deadline
        {
            Swag.require(false, Format.toString("%: %", stage, failure.count ? failure : "first model frame timed out"))
        }

        Threading.Thread.sleep(2_ms)
    }
}

// Models open, reload and reopen after a restart with factory render settings when an old profile is present.
#[Swag.TestTag("integration.application.journey")]
#test
{
    let state = Testing.tempFilePath("scope-prism-reset-session-", ".scc")
    defer discard catch File.delete(state)
    let path     = expect Path.absolute(scopeTestFixturePath("glb/cube.glb"))
    let defaults = g_RendererDefaults.options
    defer g_RendererDefaults.options = defaults
    var oldProfile = defaults
    oldProfile.globalIllumination.probeSpacing = 1
    oldProfile.toneMapper = .Clamp
    let legacy = saveLegacyRendererState(oldProfile)

    scope
    {
        var app: Application
        let workspace = nativeWorkspace(ref app, state)
        workspace.surface!.show()
        defer workspace.surface!.destroy()
        loadViewerState(workspace.primary, cast([..] const u8, legacy.toString()))
        workspace.openScene([path], .Single)
        let view   = waitForModel(ref app, workspace, "opening with the legacy profile")
        let upload = view.view!.uploadedSettings()
        Swag.check(upload.valid and
                   upload.settings.globalIllumination.probeSpacing == 0 and
                   view.prism.toneMapper == .Aces,
                   "the first frame must use the factory render settings")

        expect view.runViewCommand("prism.view.render.set", ["--render.globalIllumination.probeSpacing=2"])
        Swag.require(view.prism.globalIllumination.probeSpacing == 2)
        view.sendCommandEvent(ModelCommands.Reset)
        Swag.require(view.prism.globalIllumination.probeSpacing == 0 and view.prism.toneMapper == .Aces)
        Swag.require(workspace.activeDocument().runCommand(ViewerCommands.Reload))
        let reloaded = waitForModel(ref app, workspace, "reloading the model")
        Swag.check(reloaded.prism.globalIllumination.probeSpacing == 0 and reloaded.prism.toneMapper == .Aces,
                   "reloading the model must use the factory render settings")
        g_RendererDefaults.globalIllumination.probeSpacing = 2
        g_RendererDefaults.toneMapper = .Clamp
        expect app.saveState()
    }

    g_RendererDefaults.options = defaults
    var app: Application
    let workspace = nativeWorkspace(ref app, state)
    workspace.surface!.show()
    defer workspace.surface!.destroy()
    let restored = waitForModel(ref app, workspace, "reopening the saved scene")
    let upload   = restored.view!.uploadedSettings()
    Swag.check(restored.prism.toneMapper == .Aces and
               upload.valid and
               upload.settings.globalIllumination.probeSpacing == 0,
               "restarting Scope must upload the model with the factory render settings")
}
