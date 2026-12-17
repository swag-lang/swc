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

        Swag.require(workspace.surface!.renderFailure.isEmpty() and Time.monotonicMilliseconds() < deadline)
        Threading.Thread.sleep(2_ms)
    }
}

// An old Scope profile must open and reload a model with automatic probe spacing.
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
                   view.prism.toneMapper == .Clamp,
                   "the legacy profile opened the model with fixed probe spacing")

        expect view.runViewCommand("prism.view.render.set", ["--render.globalIllumination.probeSpacing=2"])
        view.sendCommandEvent(ModelCommands.Reset)
        Swag.require(view.prism.globalIllumination.probeSpacing == 0 and view.prism.toneMapper == .Aces)
        Swag.require(workspace.activeDocument().runCommand(ViewerCommands.Reload))
        let reloaded = waitForModel(ref app, workspace)
        Swag.check(reloaded.prism.globalIllumination.probeSpacing == 0 and reloaded.prism.toneMapper == .Clamp,
                   "reloading the model did not use the migrated profile")
        expect app.saveState()
    }

    var app: Application
    let workspace = nativeWorkspace(ref app, state)
    workspace.surface!.show()
    defer workspace.surface!.destroy()
    let restored = waitForModel(ref app, workspace)
    let upload   = restored.view!.uploadedSettings()
    Swag.check(restored.prism.toneMapper == .Clamp and
               upload.valid and
               upload.settings.globalIllumination.probeSpacing == 0,
               "restarting Scope did not upload the model with the migrated profile")
}
