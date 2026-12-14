#global namespace Viewers.Model

using Core, Core.Errors

private struct DiagnosticRequest
{
    view: String
}

private struct AnimationRequest
{
    playing: bool
}

impl ModelView
{
    // Registers the commands of the view on `catalog`: those of its Prism view, once it has one,
    // then the two that read and change its settings.
    mtd registerViewCommands(catalog: *Commands.Catalog, label: string) fail
    {
        if .view
        {
            .commandProvider.cameraReady = .paintedFrames != 0
            try .commandProvider.register(catalog, .commandTarget, label)
        }

        let strings = texts()
        try Commands.addSettings(catalog, .commandTarget, label, "scope.model.settings", ref .settings, me, strings.cmd_ShowSettings, strings.cmd_ChangeSettings)
    }

    mtd submitCommandCamera()->Prism.CameraChange
    {
        .cameraChangedByCommand()
        .requestFrame()
        return {revision: .cameraRevision, frameRequest: .requestedCamera == .cameraRevision ? .requestedFrame : 0}
    }

    mtd runViewCommand(name: string, arguments: [..] const string = [], receive: maybe Commands.Receive = null) fail
    {
        var catalog: Commands.Catalog
        try .registerViewCommands(ref catalog, "")
        try catalog.run(.commandTarget, name, arguments, receive)
    }

    private mtd cameraChangedByCommand()
    {
        .orbitPivot = .camera.target
        .stopNavigation()
        .invalidateCamera()
    }

    mtd showFrameTimings() fail
    {
        try .runViewCommand(Prism.ViewCommands.Timings.name,
                            receive: func|owner = me|(value) fail
                            {
                                if value is Prism.FrameTimings as stats
                                {
                                    if not owner.timingNotice
                                    {
                                        owner.timingNotice = Toast.create(owner, "scope.model.frameTimings")
                                    }

                                    let strings = texts()
                                    if not stats.measured
                                    {
                                        owner.timingNotice.show(strings.cmd_FrameTimings, strings.ui_FrameTimingWaiting)
                                    }
                                    else
                                    {
                                        let detail = stats.gpuTimed ? Format.toString(strings.ui_FrameTimingGpu, stats.cpuMs, stats.gpuMs) :
                            Format.toString(strings.ui_FrameTimingCpu, stats.cpuMs)
                                        owner.timingNotice.show(strings.cmd_FrameTimings, detail)
                                    }
                                }
                            })
    }

    mtd setAnimationCommand(arguments: [..] const string) fail
    {
        var input: AnimationRequest
        let parsed = try CommandLine.parse(ref input, arguments)
        if not parsed.isSet.playing
        {
            fail BadParameterError{"Animation control needs --playing"}
        }

        .setAnimationPlaying(input.playing)
    }

    mtd setDiagnosticCommand(arguments: [..] const string) fail
    {
        var input: DiagnosticRequest
        discard try CommandLine.parse(ref input, arguments)
        const Screens: [?] {name: string, view: Prism.ScreenSpaceDebugView} = [
            {"diffuse", .IndirectDiffuse}, {"ao", .AmbientOcclusion}, {"reflections", .Reflections}, {"motion", .MotionVectors}]
        const Probes: [?] {name: string, view: Prism.ProbeDebugView} = [
            {"probes", .Probes}, {"probe-state", .ProbeState}, {"probe-light", .IrradianceAtlas}, {"probe-depth", .VisibilityAtlas}, {"bvh", .InstanceBvh}]

        var screen:   Prism.ScreenSpaceDebugView
        var probe:    Prism.ProbeDebugView
        var lighting: string = ""
        if input.view == "direct" or input.view == "unshadowed"
        {
            lighting = input.view == "direct" ? "direct" : "unshadowed"
        }
        else if input.view != "normal"
        {
            for entry in Screens where entry.name == input.view
            {
                screen = entry.view
            }

            for entry in Probes where entry.name == input.view
            {
                probe = entry.view
            }

            if screen == .None and probe == .None
            {
                fail BadParameterError{"Unknown model diagnostic"}
            }
        }

        if not .canShowRenderView(screen)
        {
            fail SystemError{"The current graphics device does not offer that diagnostic"}
        }

        .automationLighting = lighting
        .setRenderView(screen)
        .setRenderDebugView(probe)
        .cameraRevision += 1
    }
}
