#global namespace Viewers.Model

using Core, Core.Errors

private struct DiagnosticRequest
{
    view: String
}

private struct RenderModeRequest
{
    mode: String
}

private struct AnimationRequest
{
    playing: bool
}

impl ModelView
{
    // Registers the commands of the view on `catalog`: those of its Prism view, once it has one,
    // then the two that read and change its settings and the two of Prism that read and change
    // its renderer options, which the view has before its Prism view is ready.
    mtd registerViewCommands(catalog: *Commands.Catalog, label: string) fail
    {
        if .view
        {
            .commandProvider.cameraReady = .paintedFrames != 0
            .commandPlayers.clear()
            if .player.clip != Prism.NoAnimation
            {
                .commandPlayers.add(.player)
            }

            try .commandProvider.register(catalog, .commandTarget, label)
        }

        let strings = texts()
        try Commands.addSettings(catalog, .commandTarget, label, "scope.model.settings", ref .settings, me, strings.cmd_ShowSettings, strings.cmd_ChangeSettings)
        try .prism.registerCommands(catalog, .commandTarget, label)
        let reset = Commands.Binding{spec: {name: ModelCommands.Reset, title: strings.cmd_ResetModelOptions,
                                            description: "Restore the default model and renderer options."},
                                     invoke: func|view = me|(_, _, _) fail { view.resetOptions() }}
        try catalog.join(.commandTarget, label, [reset, skyCommand(me, ModelCommands.LoadSky),
                                                 skyCommand(me, ModelCommands.ResetSky), skyCommand(me, ModelCommands.ForgetSkies)])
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

    mtd setRenderModeCommand(arguments: [..] const string) fail
    {
        var input: RenderModeRequest
        discard try CommandLine.parse(ref input, arguments)
        for choice in RenderModes where input.mode == choice.name
        {
            try .setRenderMode(choice)
            return
        }

        fail BadParameterError{"Unknown render mode"}
    }

    mtd setDiagnosticCommand(arguments: [..] const string) fail
    {
        var input: DiagnosticRequest
        discard try CommandLine.parse(ref input, arguments)
        let diagnostic = diagnosticNamed(input.view)
        if not diagnostic
        {
            fail BadParameterError{"Unknown model diagnostic"}
        }

        try .showDiagnostic(deref diagnostic)
    }
}
