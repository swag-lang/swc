#global namespace Viewers.Model

using Core, Core.Errors

private struct CameraMove
{
    yawDegrees:   f32
    pitchDegrees: f32
    right:        f32
    up:           f32
    forward:      f32
    dollyFactor:  f32 = 1
}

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
    mtd moveCameraCommand(arguments: [..] const string) fail
    {
        var input: CameraMove
        discard try CommandLine.parse(ref input, arguments)
        if not Math.isFinite(input.yawDegrees) or
           not Math.isFinite(input.pitchDegrees) or
           not Math.isFinite(input.right) or
           not Math.isFinite(input.up) or
           not Math.isFinite(input.forward) or
           not Math.isFinite(input.dollyFactor) or
           input.dollyFactor <= 0
        {
            fail BadParameterError{"Camera movement needs finite values and a positive dolly factor"}
        }

        var camera = .camera
        camera.orbit(Math.Angle.fromDegrees(input.yawDegrees), Math.Angle.fromDegrees(input.pitchDegrees))
        let axes = cameraAxes(ref camera)
        camera.target += axes.right * input.right + axes.up * input.up - axes.back * input.forward
        if input.dollyFactor != 1
        {
            camera.dolly(input.dollyFactor)
        }

        try .applyCommandCamera(camera)
    }

    mtd registerViewCommands(catalog: *Commands.Catalog, label: string) fail
    {
        if .view and .paintedFrames
        {
            try .commandProvider.register(catalog, .commandTarget, label)
        }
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
        try .runViewCommand(Prism.ViewCommands.Timings.name, receive: func|owner = me|(value) fail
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

    private mtd applyCommandCamera(camera: Prism.OrbitCamera) fail
    {
        let position = camera.position()
        if not Math.isFinite(position.x) or
           not Math.isFinite(position.y) or
           not Math.isFinite(position.z) or
           (position - camera.target).isZero()
        {
            fail BadParameterError{"Camera position needs to remain finite and distinct from its target"}
        }

        .camera = camera
        .cameraChangedByCommand()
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
