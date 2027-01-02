#global namespace Viewers.Model

using Core, Core.Errors, Gui

struct CaptureImageRequest
{
    file: String
    width, height: u32
}

struct CaptureFramesRequest
{
    directory: String
    prefix: String
    width, height, frames: u32
}

struct DiagnosticRequest
{
    view: String
}

struct ViewLayoutRequest
{
    layout: String
}

struct RenderModeRequest
{
    mode: String
}

struct AnimationRequest
{
    #[CommandLine.ArgParams(help: "Play the animation, or pause it.")]
    playing: bool
}

struct SceneCameraRequest
{
    #[CommandLine.ArgParams(help: "Number of the camera, from 1, or 0 to move freely.")]
    camera: u32
}

private struct ImportNoticeReport
{
    notices: Array!{String}     // Extensions, features and files of the source that the scene lacks.
}

private struct SceneCameraChoice
{
    camera:       u32
    name:         String
    orthographic: bool
    clips:        Array!{u32}
}

private struct SceneCameraReport
{
    selected: u32     // One-based camera number, or zero for free navigation.
    cameras:  Array!{SceneCameraChoice}
}

impl ModelView
{
    // Registers this viewer's commands on `catalog`, with Prism owning the rendered-view commands
    // once its view is ready.
    mtd registerViewCommands(catalog: *Commands.Catalog, label: string) fail
        where ends .commandPlayers
        where ends catalog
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
        try Commands.addSettings(catalog, .commandTarget, label, "prism.view.settings", ref .settings, me, strings.cmd_ShowSettings, strings.cmd_ChangeSettings)
        if not .view
        {
            try .prism.registerCommands(catalog, .commandTarget, label)
        }
        try catalog.join(.commandTarget, label, [.selectCameraBinding(), .readCamerasBinding(), .noticesBinding(), .replayAnimationBinding(), .profileReportBinding(), .openProfileTimelineBinding(), .profileTimelineBinding(), skyCommand(me, ModelCommands.LoadSky),
                                                 skyCommand(me, ModelCommands.ResetSky), skyCommand(me, ModelCommands.ForgetSkies)])
        try catalog.join(.commandTarget, label, [.captureImageBinding(), .captureFramesBinding()])
        if not .unrealReport.file.isEmpty()
        {
            try catalog.join(.commandTarget, label, [.unrealReportBinding()])
        }
    }

    private mtd unrealReportBinding()->Commands.Binding
    {
        return {spec: {name: ModelCommands.UnrealReport, title: texts().cmd_UnrealReport,
                       description: "List unavailable Unreal assets, replaced geometry, and approximated materials for the open preview."},
                invoke: func|view = me|(_, arguments, receive) fail
                {
                    if arguments.count
                    {
                        fail BadParameterError{"Reading the Unreal import report takes no arguments."}
                    }

                    if receive
                    {
                        view.unrealReport.cookFailures = view.view!.cookFailures()
                        try receive(view.unrealReport)
                    }
                }}
    }

    private mtd noticesBinding()->Commands.Binding
    {
        return {spec: {name: ModelCommands.Notices, title: texts().cmd_ImportNotices,
                       description: "List what the importer says the open scene lacks or replaces."},
                invoke: func|view = me|(_, arguments, receive) fail
                {
                    if arguments.count
                    {
                        fail BadParameterError{"Reading the import notices takes no arguments"}
                    }

                    if receive
                    {
                        var report: ImportNoticeReport
                        report.notices.add(view.notices.toSlice())
                        try receive(report)
                    }
                }}
    }

    private mtd readCamerasBinding()->Commands.Binding
    {
        return {spec: {name: ModelCommands.ReadCameras, title: texts().cmd_ReadCameras,
                       description: "List the model's cameras, their projection, their animation clips, and the current selection."},
                disabled: .paintedFrames == 0,
                invoke: func|view = me|(_, arguments, receive) fail
                {
                    if arguments.count
                    {
                        fail BadParameterError{"Reading the model's cameras takes no arguments"}
                    }

                    if receive
                    {
                        var report = SceneCameraReport{selected: view.selectedCamera}
                        for item, index in view.summary.cameras.items
                        {
                            let camera = cast(u32, index + 1)
                            var choice = SceneCameraChoice{camera: camera, name: view.cameraLabel(camera), orthographic: item.rest.isOrthographic()}
                            for clip in item.clips
                            {
                                choice.clips.add(clip + 1)
                            }

                            report.cameras.add(#move choice)
                        }

                        try receive(report)
                    }
                }}
    }

    mtd selectCameraBinding()->Commands.Binding
    {
        return {spec: {name: ModelCommands.SelectCamera, title: texts().cmd_SelectCamera,
                       description: "Use an authored camera and play its animation when it has one.",
                       argumentHelp: "Use camera: with a one-based camera number, or 0 for free navigation.",
                       argumentRequired: true, argumentType: SceneCameraRequest},
                disabled: .paintedFrames == 0 or .summary.cameras.items.isEmpty(),
                invoke: func|view = me|(_, arguments, receive) fail
                {
                    var input: SceneCameraRequest
                    let parsed = try Commands.parse(ref input, arguments)
                    if not parsed.isSet(ref input.camera) or input.camera > view.summary.cameras.items.count
                    {
                        fail BadParameterError{"The camera number must be from 0 to the number of cameras"}
                    }

                    view.selectCamera(input.camera)
                    view.requestFrame()
                    if receive
                    {
                        let revision = view.cameraRevision
                        try receive(Prism.CameraChange{revision, view.requestedCamera == revision ? view.requestedFrame : 0})
                    }
                }}
    }

    mtd replayAnimationBinding()->Commands.Binding
    {
        return {spec: {name: ModelCommands.ReplayAnimation, title: texts().cmd_ReplayAnimation,
                       description: "Play the selected clip again from its beginning."},
                disabled: .paintedFrames == 0 or .player.clip == Prism.NoAnimation,
                invoke: func|view = me|(_, arguments, _) fail
                {
                    if arguments.count
                    {
                        fail BadParameterError{"Replaying an animation takes no arguments"}
                    }

                    view.replayAnimation()
                }}
    }

    private mtd captureImageBinding()->Commands.Binding
    {
        return {spec: {name: "prism.view.capture.image", title: "Capture Prism Image",
                       description: "Render the current model view to a lossless PNG at the requested pixel size.",
                       argumentHelp: "Use file: with the PNG path and width: and height: in pixels.",
                       argumentRequired: true, argumentType: CaptureImageRequest},
                disabled: not .view or not .paintedFrames or .captureActive(),
                invoke: func|view = me|(_, arguments, _) fail
                {
                    var input: CaptureImageRequest
                    let parsed = try Commands.parse(ref input, arguments)
                    if not parsed.isSet(ref input.file) or input.file.isEmpty() or
                       not parsed.isSet(ref input.width) or not parsed.isSet(ref input.height) or
                       not input.width or not input.height
                    {
                        fail BadParameterError{"Image capture needs a file path and positive pixel dimensions"}
                    }

                    view.beginImageCapture(input.file, input.width, input.height)
                }}
    }

    private mtd captureFramesBinding()->Commands.Binding
    {
        return {spec: {name: "prism.view.capture.frames", title: "Capture Prism Frames",
                       description: "Write a numbered lossless PNG sequence from consecutive model frames.",
                       argumentHelp: "Use directory: and prefix: for output names, width: and height: in pixels, and frames: for the number of images.",
                       argumentRequired: true, argumentType: CaptureFramesRequest},
                disabled: not .view or not .paintedFrames or .captureActive(),
                invoke: func|view = me|(_, arguments, _) fail
                {
                    var input: CaptureFramesRequest
                    let parsed = try Commands.parse(ref input, arguments)
                    if not parsed.isSet(ref input.directory) or not parsed.isSet(ref input.prefix) or input.prefix.isEmpty() or
                       not parsed.isSet(ref input.width) or not parsed.isSet(ref input.height) or
                       not parsed.isSet(ref input.frames) or not input.width or not input.height or not input.frames
                    {
                        fail BadParameterError{"Frame capture needs a directory, prefix, positive pixel dimensions, and a positive frame count"}
                    }

                    view.beginFrameCapture(input.directory, input.prefix, input.width, input.height, input.frames)
                }}
    }

    mtd submitCommandCamera()->Prism.CameraChange
    {
        .cameraChangedByCommand()
        return .submitFrame()
    }

    // Asks for a frame that shows a change made by a command, from the same camera.
    mtd submitCommandFrame()->Prism.CameraChange
    {
        .cameraRevision += 1
        .stale = true
        return .submitFrame()
    }

    private mtd submitFrame()->Prism.CameraChange
    {
        .requestFrame()
        return {revision: .cameraRevision, frameRequest: .requestedCamera == .cameraRevision ? .requestedFrame : 0}
    }

    mtd runViewCommand(name: string, arguments: [..] const string = [], receive: maybe Commands.Receive = null) fail
        where ends .commandPlayers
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
        where ends .commandPlayers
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
        where ends .cameraPose.players
        where ends any Prism.View
    {
        var input: AnimationRequest
        let parsed = try Commands.parse(ref input, arguments)
        if not parsed.isSet(ref input.playing)
        {
            fail BadParameterError{"Animation control needs playing"}
        }

        .setAnimationPlaying(input.playing)
    }

    mtd setViewLayoutCommand(arguments: [..] const string) fail
    {
        var input: ViewLayoutRequest
        discard try Commands.parse(ref input, arguments)
        for choice in ViewArrangements where input.layout == choice.name
        {
            .setArrangement(choice.arrangement)
            return
        }

        fail BadParameterError{"Unknown view layout"}
    }

    mtd setRenderModeCommand(arguments: [..] const string) fail
    {
        var input: RenderModeRequest
        discard try Commands.parse(ref input, arguments)
        for choice in RenderModes where input.mode == choice.name
        {
            try .setRenderMode(choice.mode)
            return
        }

        fail BadParameterError{"Unknown render mode"}
    }

    mtd setDiagnosticCommand(arguments: [..] const string) fail
    {
        var input: DiagnosticRequest
        discard try Commands.parse(ref input, arguments)
        let diagnostic = diagnosticNamed(input.view)
        if not diagnostic
        {
            fail BadParameterError{"Unknown model diagnostic"}
        }

        try .showDiagnostic(deref diagnostic)
    }
}
