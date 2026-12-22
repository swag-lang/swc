#global private

using Core, Gui, Viewers.Model

func waitForModel(app: *Application, workspace: *ViewerWorkspace)->*ModelView
{
    let deadline = Time.monotonicMilliseconds() + 30_000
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
        Swag.require(failure.count == 0, failure)
        if Time.monotonicMilliseconds() >= deadline
        {
            Swag.require(false, viewerLoadTimeout(document))
        }

        Threading.Thread.sleep(2_ms)
    }
}

// Models open with factory renderer settings after loading a legacy profile or restarting Scope.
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
        let view   = waitForModel(ref app, workspace)
        let upload = view.view!.uploadedSettings()
        Swag.check(upload.valid and
                   upload.settings.globalIllumination.probeSpacing == 0 and
                   view.prism.toneMapper == Prism.HighQualitySettings.toneMapper,
                   "the first frame needs the factory renderer settings")

        expect view.runViewCommand("prism.view.render.set", ["--render.globalIllumination.probeSpacing=2"])
        view.sendCommandEvent(ModelCommands.Reset)
        Swag.require(view.prism.globalIllumination.probeSpacing == 0 and view.prism.toneMapper == Prism.HighQualitySettings.toneMapper)
        Swag.require(workspace.activeDocument().runCommand(ViewerCommands.Reload))
        let reloaded = waitForModel(ref app, workspace)
        Swag.check(reloaded.prism.globalIllumination.probeSpacing == 0 and reloaded.prism.toneMapper == Prism.HighQualitySettings.toneMapper,
                   "the reloaded model needs the factory renderer settings")
        g_RendererDefaults.globalIllumination.probeSpacing = 2
        g_RendererDefaults.toneMapper = .Clamp
        expect app.saveState()
    }

    g_RendererDefaults.options = defaults
    var app: Application
    let workspace = nativeWorkspace(ref app, state)
    workspace.surface!.show()
    defer workspace.surface!.destroy()
    let restored = waitForModel(ref app, workspace)
    let upload   = restored.view!.uploadedSettings()
    Swag.check(restored.prism.toneMapper == Prism.HighQualitySettings.toneMapper and
               upload.valid and
               upload.settings.globalIllumination.probeSpacing == 0,
               "the restarted application needs the factory renderer settings")
}
