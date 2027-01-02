#global public

using Core, Core.Errors

// Reports the host's scheduling of a camera change accepted by [[Prism.ViewCommands]].
struct CameraChange
{
    public
    {
        revision:     u64     // Optional host camera revision. Zero means the host supplies no revisions.
        frameRequest: u64     // Serial returned by [[Prism.View.request]], or zero if the host submits later.
    }
}

// Owns the frame, CPU job, and GPU pass measurements returned by [[Prism.ViewCommands.Timings]].
//
// The zero value means that the view has yet to measure a frame. Match `frameRequest` with
// [[Prism.ViewStatus.completedFrame]] to check whether the measurements have caught up.
struct FrameTimings
{
    public
    {
        // Time a measured render graph pass took on the GPU.
        struct Pass
        {
            public
            {
                name:     String     // Name of the render graph pass.
                gpuMs:    f64        // Duration in milliseconds.
                pipeline: PipelineStatistics     // Pipeline counters of the measured pass.
            }
        }

        // Time a measured job took on the CPU.
        struct Job
        {
            public
            {
                name:  String     // Name of the job.
                cpuMs: f64        // Duration in milliseconds.
            }
        }

        submissionSerial: u64     // [[Prism.ViewSubmission]] serial. Zero for standalone frames.
        frameRequest:     u64     // The measured view request, or zero when unspecified.
        simulationTick:   SimulationTick     // Tick of the measured view inputs, when supplied.
        originRevision:   u64     // Coordinate origin of the measured world, or zero when unspecified.

        frameIndex: u64              // Profiler frame index, as in [[Prism.FrameStats.frameIndex]].
        frameMs:    f64              // Time between frame submissions, in milliseconds.
        cpuMs:      f64              // Time from the first CPU job to the end of the last, in milliseconds.
        gpuMs:      f64              // Time across the GPU passes, in milliseconds.
        gpuTimed:   bool             // Whether the GPU supplied measurements.
        gpuStartNs: u64              // First GPU pass on the CPU's monotonic clock, or zero without calibration.
        gpuClockDeviationNs: u64     // Maximum deviation of the clock sample, or zero without calibration.
        measured:   bool             // Whether the profiler supplied a frame.
        passes:     Array!{Pass}     // GPU pass times in rendering order.
        jobs:       Array!{Job}      // CPU job times in start order.
    }
}

// The memory of a view's device and the budgets its frames exceed, from [[Prism.ViewCommands.Memory]].
struct ViewMemoryReport
{
    public
    {
        memory:   RendererMemory          // The device memory and the streaming budgets, as [[Prism.View.memoryReport]] reads them.
        warnings: Array!{ViewWarning}     // The budgets exceeded, as [[Prism.View.warnings]] lists them.
    }
}

// Describes the host camera in world units and degrees.
struct ViewCameraState
{
    public
    {
        target:             Math.Vector3     // Point the camera looks at.
        position:           Math.Vector3     // Camera position in world space.
        distance:           f32              // Distance to the orbit target.
        yawDegrees:         f32              // Rotation around world Y.
        pitchDegrees:       f32              // Elevation above the horizon.
        verticalFovDegrees: f32              // Vertical field of view of the perspective view.
        halfHeight:         f32              // Half the height an orthographic view shows, in world units, 0 in perspective.
    }
}

// Arguments of [[Prism.ViewCommands.SetColorLut]].
struct ColorLutArguments
{
    public path: String     // A `.cube` file in the unit sRGB domain, or an empty path to clear the look.
}

// Selects the rendered views cleaned by [[Prism.ViewCommands.CleanRender]].
struct CleanRenderArguments
{
    view:  u32       // One-based rendered view number. Omit to use `views:` or clean all rendered views.
    views: String    // Comma-separated one-based rendered view numbers.
    all:   bool      // Cleans every rendered view in the target.
}

// Exposes camera, picking, and render diagnostics for a view owned by a host.
//
// The host owns the camera and controls when to submit and present frames. Register these commands
// on that same thread. The bindings borrow the provider, camera, view, and callback captures
// until the target is removed.
struct ViewCommands
{
    public
    {
        late view:            *View            // View that provides render diagnostics.
        late camera:          *OrbitCamera     // Host camera to read and update.
        late cameraChanged:   func||()->CameraChange     // Called after updating the camera to request or schedule a frame.
        cameraReady:          bool = true      // Whether the camera is usable when the target is registered.
        samplePresentedFrame: maybe func||(x: u32, y: u32, expectedFrame: u64)->ViewPick     // Picks from the host's presented frame. Defaults to [[Prism.View.pickFrame]].

        // The settings of the view, when the host edits them through [[Prism.ViewOptions]]. When set,
        // [[Prism.ViewCommands.register]] adds `prism.view.render.get` and `prism.view.render.set`, which read
        // and change every rendering setting of the view; see [[Prism.ViewOptions.registerCommands]].
        options: maybe *ViewOptions

        // What the host shows, when it lets commands read and drive it: the summary of its scene,
        // which the scene and camera-fit commands read, and its animation players, which the host
        // advances and the animation commands change. See [[Prism.ViewCommands.registerScene]].
        summary: maybe *const SceneSummary
        players: maybe *Array!{AnimationPlayer}

        // Called with the players a command would set, before it sets them, so that the host can
        // take them over or refuse them by failing. Without it any list of players is accepted.
        acceptPlayers: maybe func||(players: [..] const AnimationPlayer) fail

        // Called after the view took another material variant, to request or schedule a frame. The
        // variant commands need it and `summary`.
        variantChanged: maybe func||()->CameraChange

        // Called when [[Prism.ViewCommands.CleanRender]] cleaned every rendered view, so that a host
        // with rendering settings of its own puts them back too.
        cleaned: maybe func||()

    }
}

impl ViewCommands
{
    // Sets the orbit camera's target, distance, yaw, and pitch and returns a [[Prism.CameraChange]].
    const Camera = Commands.Spec{
        name: "prism.view.camera.set",
        title: "Set Camera",
        description: "Restore an absolute 3D camera pose.",
        argumentHelp: "Pass yawDegrees:, pitchDegrees:, distance:, x:, y: and z:. Pitch is within 89 degrees, distance is positive, and x, y and z are the world-space target.",
        argumentType: CameraPose,
        argumentRequired: true}

    // Restores high quality settings and hides overlays and the renderer HUD on selected renders.
    const CleanRender = Commands.Spec{
        name: "prism.view.render.clean",
        title: "Clean Render",
        description: "Restore high quality settings and remove overlays and HUD text from selected rendered views.",
        argumentHelp: "Omit arguments to clean all rendered views, pass view: with one one-based number, views: with comma-separated one-based numbers, or all: true.",
        argumentType: CleanRenderArguments}

    // Reads the current camera as a [[Prism.ViewCameraState]].
    const ReadCamera = Commands.Spec{
        name: "prism.view.camera.get",
        title: "Read Camera",
        description: "Read the current camera pose in world units and degrees."}

    // Moves the current camera and returns a [[Prism.CameraChange]].
    const MoveCamera = Commands.Spec{
        name: "prism.view.camera.move",
        title: "Move Camera",
        description: "Orbit, translate, or dolly the current 3D camera.",
        argumentHelp: "Pass one or more of yawDegrees:, pitchDegrees:, right:, up:, forward: and dollyFactor:. Translation uses world units in camera axes after orbiting.",
        argumentType: CameraMove,
        argumentRequired: true}

    // Samples a rendered pixel as a [[Prism.ViewPick]].
    const Pick = Commands.Spec{
        name: "prism.view.pick",
        title: "Pick Surface",
        description: "Read the rendered instance, world position and device depth at an output pixel.",
        argumentHelp: "Pass x: and y: as pixel coordinates from the top left. Use frame: to require a specific request serial.",
        argumentType: PickArguments,
        argumentRequired: true}

    // Queues a display-referred color LUT and returns the host's frame request.
    const SetColorLut = Commands.Spec{
        name: "prism.view.colorLut.set",
        title: "Set Color LUT",
        description: "Load an SDR color look for the view's next rendered frame.",
        argumentHelp: "Pass path: with a .cube file, or an empty path to clear the look.",
        argumentType: ColorLutArguments,
        argumentRequired: true}

    // Reads the render worker's [[Prism.ViewStatus]].
    const Status = Commands.Spec{
        name: "prism.view.status",
        title: "View Status",
        description: "Read request progress, presentation notifications, regional mesh draws and the latest failure."}

    // Reads the selected Vulkan adapter and enabled capabilities as a [[Prism.ViewDeviceProfile]].
    const DeviceProfile = Commands.Spec{
        name: "prism.view.deviceProfile",
        title: "Device Profile",
        description: "Read whether the view opened its device, its adapter UUID, queue families, and enabled features and extensions."}

    // Reads the current scene's [[Prism.ViewCookStats]].
    const CookStats = Commands.Spec{
        name: "prism.view.cookStats",
        title: "Cook Statistics",
        description: "Read scene preparation counts and cook-cache activity, including local compaction and restoration."}

    // Reads an owned [[Prism.FrameTimings]] snapshot for the last measured frame.
    const Timings = Commands.Spec{
        name: "prism.view.frameStats",
        title: "Frame Timings",
        description: "Read the last measured request's frame timings, input identity and captured GPU pipeline statistics."}

    // Reads or explicitly controls the current performance capture.
    const Profile = Commands.Spec{
        name: "prism.view.profile",
        title: "Read Profile Status",
        description: "Read the capture progress and report path, or explicitly control a capture from a tool.",
        argumentHelp: "Pass start: true, stop: true or durationMs: with a number of milliseconds. Without a duration, the capture lasts until it is stopped. With no arguments, read the capture status.",
        argumentType: ProfileArguments}

    // Starts or stops one performance capture and returns a [[Prism.SnapshotStatus]].
    //
    // The close mark of the capture's HUD message uses this command's name as its key.
    const ToggleProfile = Commands.Spec{
        name: "prism.view.profile.toggle",
        title: "Toggle Profiling",
        description: "Start or stop capturing Prism CPU tasks and GPU passes.",
        argumentHelp: "Omit arguments to toggle, or pass stop: true to stop without starting a new capture.",
        argumentType: ToggleProfileArguments}

    // Reads a [[Prism.ViewMemoryReport]]: the device memory against its budget, the streaming
    // budgets, and the budgets the frames exceed.
    const Memory = Commands.Spec{
        name: "prism.view.memory",
        title: "Memory Budgets",
        description: "Read the GPU memory used against its budget, the streamed geometry and images against theirs, and the budget warnings."}

    // Reads the [[Prism.VirtualShadowStats]] of the last frame completed.
    const VirtualShadows = Commands.Spec{
        name: "prism.view.virtualShadows",
        title: "Virtual Shadow Maps",
        description: "Read the pages the virtual shadow maps of the directional lights asked for, kept cached, drew, invalidated and evicted in the last completed frame."}

    // Reads the [[Prism.ShaderReloadStatus]] of the view's device, as [[Prism.View.shaderReload]] does.
    const ShaderReload = Commands.Spec{
        name: "prism.view.shaderReload",
        title: "Shader Reload",
        description: "Read which shader files the device watches, the pipelines it reloaded, and the messages of the compiler for the last save.",
        argumentHelp: "Pass rescan: true to read the files now, for a folder whose changes the system does not report.",
        argumentType: ShaderReloadArguments}

    // Draws with the shader files of Prism as soon as they are saved, as [[Prism.View.watchShaders]] does.
    const StartShaderReload = Commands.Spec{
        name: "prism.view.shaderReload.start",
        title: "Follow Shader Files",
        description: "Draw with the shader files of Prism as soon as they are saved, without a build or a restart. A mistake is shown over the image, which keeps the former shaders.",
        argumentHelp: "Omit arguments to follow the sources that the program was built from, or pass folder: with the folder of the module, such as std/modules/prism.",
        argumentType: StartShaderReloadArguments}

    // Stops to follow the shader files, as [[Prism.View.unwatchShaders]] does.
    const StopShaderReload = Commands.Spec{
        name: "prism.view.shaderReload.stop",
        title: "Stop Following Shader Files",
        description: "Stop following the shader files. The view keeps the shaders that it has."}

    // Changes whether the view captures per-pass pipeline counters on future frames.
    const SetPipelineStatistics = Commands.Spec{
        name: "prism.view.pipelineStatistics.set",
        title: "Set Pipeline Statistics",
        description: "Enable or disable GPU pipeline statistics for subsequent frames.",
        argumentHelp: "Pass enabled: true or enabled: false.",
        argumentType: PipelineStatisticsArguments,
        argumentRequired: true}

    // Registers the view's commands under the given target identifier and label.
    //
    // Keep this provider at its original address, along with its camera, view, and callback
    // captures, until the target is removed. See [[Core.Commands.Catalog.add]] for registration errors.
    mtd const register(catalog: *Commands.Catalog, target, label: string) fail
        where ends catalog
    {
        let cameraDisabled = not .cameraReady
        let cameraReason   = cameraDisabled ? "The view's camera is unavailable" : ""
        let bindings: [?] Commands.Binding = [
            {spec: Camera, disabled: cameraDisabled, reason: cameraReason,
             invoke: func|provider = me|(_, arguments, receive) fail
             {
                 try setCommandCamera(provider.camera, arguments)
                 let change = provider.cameraChanged()
                 if receive
                 {
                     try receive(change)
                 }
             }},
            {spec: CleanRender, invoke: func|provider = me|(_, arguments, receive) fail
             {
                 var request: CleanRenderArguments
                 let parsed = try Commands.parse(ref request, arguments)
                 let hasView = parsed.isSet(ref request.view)
                 let hasViews = parsed.isSet(ref request.views)
                 let hasAll = parsed.isSet(ref request.all)
                 if cast(u32, hasView) + cast(u32, hasViews) + cast(u32, hasAll) > 1 or
                    hasView and not request.view or hasViews and request.views.isEmpty() or
                    hasAll and not request.all
                 {
                     fail BadParameterError{"Choose one positive view number, a nonempty view list, or all: true"}
                 }

                 if not hasView and not hasViews and not hasAll
                 {
                     request.all = true
                 }

                 let allSelected = try provider.view.cleanRender(request)
                 if let options = provider.options where allSelected
                 {
                     // Every rendering setting, as the view took them: a preset governs only some.
                     options.options.render = HighQualitySettings
                     options.options.select(.High)
                     options.options.hud.visible = false
                     options.apply()
                 }

                 if let cleaned = provider.cleaned where allSelected
                 {
                     cleaned()
                 }

                 let change = provider.cameraChanged()
                 if receive
                 {
                     try receive(change)
                 }
             }},
            {spec: ReadCamera, disabled: cameraDisabled, reason: cameraReason,
             invoke: func|provider = me|(name, arguments, receive) fail
             {
                 try requireNoArguments(name, arguments)
                 if receive
                 {
                     let camera = provider.camera
                     try receive(ViewCameraState{target: camera.target, position: camera.position(), distance: camera.distance,
                                                 yawDegrees: camera.yaw.toDegrees(), pitchDegrees: camera.pitch.toDegrees(),
                                                 verticalFovDegrees: camera.verticalFov.toDegrees(), halfHeight: camera.halfHeight})
                 }
             }},
            {spec: MoveCamera, disabled: cameraDisabled, reason: cameraReason,
             invoke: func|provider = me|(_, arguments, receive) fail
             {
                 try moveCommandCamera(provider.camera, arguments)
                 let change = provider.cameraChanged()
                 if receive
                 {
                     try receive(change)
                 }
             }},
            {spec: SetColorLut, disabled: cameraDisabled, reason: cameraReason,
             invoke: func|provider = me|(_, arguments, receive) fail
             {
                 var input: ColorLutArguments
                 let parsed = try Commands.parse(ref input, arguments)
                 if not parsed.isSet(ref input.path)
                 {
                     fail BadParameterError{"Color LUT needs a path"}
                 }

                 var lut: ColorLut
                 if not input.path.isEmpty()
                 {
                     lut = try ColorLut.load(input.path.toString())
                 }

                 provider.view.setColorLut(#move lut)
                 let change = provider.cameraChanged()
                 if receive
                 {
                     try receive(change)
                 }
             }},
            {spec: Pick, invoke: func|provider = me|(_, arguments, receive) fail
                {
                    var input: PickArguments
                    let parsed = try Commands.parse(ref input, arguments)
                    if not parsed.isSet(ref input.x) or
                       not parsed.isSet(ref input.y) or
                       (parsed.isSet(ref input.frame) and input.frame == 0)
                    {
                        fail BadParameterError{"Picking needs x and y and an optional positive frame serial"}
                    }

                    if receive
                    {
                        let sample = provider.samplePresentedFrame
                        let result = sample ? sample(input.x, input.y, input.frame) :
             provider.view.pickFrame(input.x, input.y, input.frame)
                        try receive(result)
                    }
                }},
            {spec: Status, invoke: func|provider = me|(name, arguments, receive) fail
                {
                    try requireNoArguments(name, arguments)
                    if receive
                    {
                        try receive(provider.view.status())
                    }
                }},
            {spec: DeviceProfile, invoke: func|provider = me|(name, arguments, receive) fail
                {
                    try requireNoArguments(name, arguments)
                    if receive
                    {
                        try receive(provider.view.deviceProfile())
                    }
                }},
            {spec: CookStats, invoke: func|provider = me|(name, arguments, receive) fail
                {
                    try requireNoArguments(name, arguments)
                    if receive
                    {
                        try receive(provider.view.cookStats())
                    }
                }},
            {spec: Memory, invoke: func|provider = me|(name, arguments, receive) fail
                {
                    try requireNoArguments(name, arguments)
                    if receive
                    {
                        try receive(ViewMemoryReport{memory: provider.view.memoryReport(), warnings: provider.view.warnings()})
                    }
                }},
            {spec: VirtualShadows, invoke: func|provider = me|(name, arguments, receive) fail
                {
                    try requireNoArguments(name, arguments)
                    if receive
                    {
                        try receive(provider.view.virtualShadowStats())
                    }
                }},
            {spec: ShaderReload, invoke: func|provider = me|(_, arguments, receive) fail
                {
                    var input: ShaderReloadArguments
                    discard try Commands.parse(ref input, arguments)
                    let status = provider.view.shaderReload(input.rescan)
                    if receive
                    {
                        try receive(status)
                    }
                }},
            {spec: StartShaderReload, invoke: func|provider = me|(_, arguments, receive) fail
                {
                    var input: StartShaderReloadArguments
                    discard try Commands.parse(ref input, arguments)
                    try provider.view.watchShaders(input.folder)
                    if receive
                    {
                        try receive(provider.view.shaderReload())
                    }
                }},
            {spec: StopShaderReload, invoke: func|provider = me|(name, arguments, _) fail
                {
                    try requireNoArguments(name, arguments)
                    provider.view.unwatchShaders()
                }},
            {spec: SetPipelineStatistics, invoke: func|provider = me|(_, arguments, receive) fail
                {
                    var input: PipelineStatisticsArguments
                    let parsed = try Commands.parse(ref input, arguments)
                    if not parsed.isSet(ref input.enabled)
                    {
                        fail BadParameterError{"pipeline statistics need enabled"}
                    }

                    provider.view.setPipelineStatistics(input.enabled)
                    if receive
                    {
                        try receive(input)
                    }
                }},
            {spec: Profile, invoke: func|provider = me|(_, arguments, receive) fail
                {
                    let result = try profileCommand(provider.view, arguments)
                    if receive
                    {
                        try receive(result)
                    }
                }},
            {spec: ToggleProfile, invoke: func|provider = me|(_, arguments, receive) fail
                {
                    let result = try toggleProfile(provider.view, arguments)
                    if receive
                    {
                        try receive(result)
                    }
                }},
            {spec: Timings, invoke: func|provider = me|(name, arguments, receive) fail
                {
                    try requireNoArguments(name, arguments)
                    if receive
                    {
                        let stats   = provider.view.frameStats()
                        var timings = FrameTimings{submissionSerial: stats.submissionSerial,
                                                   frameRequest: stats.frameRequest,
                                                   simulationTick: stats.simulationTick,
                                                   originRevision: stats.originRevision,
                                                   frameIndex: stats.frameIndex, frameMs: stats.frameMs,
                                                   cpuMs: stats.cpuMs, gpuMs: stats.gpuMs, gpuTimed: stats.gpuTimed,
                                                   gpuStartNs: stats.gpuStart.monotonicNs,
                                                   gpuClockDeviationNs: stats.gpuStart.maxDeviationNs,
                                                   measured: stats.submitNs != 0}
                        for pass in stats.passes
                        {
                            timings.passes.add({name: pass.name, gpuMs: pass.gpuMs, pipeline: pass.pipeline})
                        }

                        for job in stats.jobs
                        {
                            timings.jobs.add({name: job.name, cpuMs: job.cpuMs})
                        }

                        try receive(timings)
                    }
                }}]
        try catalog.add(target, label, bindings)
        try .registerScene(catalog, target, label)
        if let options = .options
        {
            try options.registerCommands(catalog, target, label)
        }
    }
}

// Options accepted by [[Prism.ViewCommands.ToggleProfile]].
struct ToggleProfileArguments
{
    stop: bool     // Stops an active capture, without starting one when idle.
}

private func toggleProfile(view: *View, arguments: [..] const string)->SnapshotStatus fail
{
    var input: ToggleProfileArguments
    discard try Commands.parse(ref input, arguments)
    let status = view.profileStatus()
    if input.stop or status.phase.canStop()
    {
        return view.snapshot.stop()
    }

    if status.phase == .Stopping or status.phase == .Writing
    {
        return status
    }

    return try view.snapshot.start(ref view.hud, 0)
}

// Arguments of [[Prism.ViewCommands.Profile]].
struct ProfileArguments
{
    public
    {
        start:      bool     // Starts a capture.
        stop:       bool     // Stops the active capture.
        durationMs: u32      // Starts a capture of that length, in milliseconds.
    }
}

private func profileCommand(view: *View, arguments: [..] const string)->SnapshotStatus fail
{
    if not arguments.count
    {
        return view.snapshot.read()
    }

    var input: ProfileArguments
    let parsed = try Commands.parse(ref input, arguments)
    if input.stop and not parsed.isSet(ref input.start) and not parsed.isSet(ref input.durationMs)
    {
        return view.snapshot.stop()
    }

    if not parsed.isSet(ref input.stop) and
       ((input.start and not parsed.isSet(ref input.durationMs)) or (not parsed.isSet(ref input.start) and input.durationMs))
    {
        return try view.snapshot.start(ref view.hud, input.durationMs)
    }

    fail BadParameterError{"Use one of start, stop or durationMs: with a positive value"}
}

// Arguments of [[Prism.ViewCommands.ShaderReload]].
struct ShaderReloadArguments
{
    public
    {
        rescan: bool     // Reads the watched files now, without waiting for the system to report a change.
    }
}

// Arguments of [[Prism.ViewCommands.StartShaderReload]].
struct StartShaderReloadArguments
{
    public
    {
        folder: String     // Folder of the module Prism, or empty for the one that the program was built from.
    }
}

// Arguments of [[Prism.ViewCommands.SetPipelineStatistics]].
struct PipelineStatisticsArguments
{
    public
    {
        enabled: bool     // Whether the next frames capture the counters.
    }
}

internal func requireNoArguments(name: string, arguments: [..] const string) fail
{
    if arguments.count
    {
        fail BadParameterError{Errors.mkString(Format.toString("Command [[%]] accepts no arguments", name))}
    }
}

// Arguments of [[Prism.ViewCommands.Pick]].
struct PickArguments
{
    public
    {
        x:     u32     // Column of the pixel, from the left.
        y:     u32     // Row of the pixel, from the top.
        frame: u64     // Serial of the frame the pixel must come from, or 0 for any.
    }
}

// Arguments of [[Prism.ViewCommands.MoveCamera]].
struct CameraMove
{
    public
    {
        yawDegrees:   f32         // Turn around the target, in degrees.
        pitchDegrees: f32         // Tilt around the target, in degrees.
        right:        f32         // Move along the camera's right axis, in world units.
        up:           f32         // Move along the camera's up axis, in world units.
        forward:      f32         // Move along the camera's view axis, in world units.
        dollyFactor:  f32 = 1     // Factor applied to the distance to the target.
    }
}

private func moveCommandCamera(camera: *OrbitCamera, arguments: [..] const string) fail
{
    var input: CameraMove
    let parsed = try Commands.parse(ref input, arguments)
    if not parsed.isSet(ref input.yawDegrees) and
       not parsed.isSet(ref input.pitchDegrees) and
       not parsed.isSet(ref input.right) and
       not parsed.isSet(ref input.up) and
       not parsed.isSet(ref input.forward) and
       not parsed.isSet(ref input.dollyFactor)
    {
        fail BadParameterError{"A camera move needs at least one orbit, translation or dolly argument"}
    }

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

    var pose = deref camera
    pose.orbit(Math.Angle.fromDegrees(input.yawDegrees), Math.Angle.fromDegrees(input.pitchDegrees))
    let axes = pose.axes()
    pose.target += axes.right * input.right + axes.up * input.up - axes.back * input.forward
    if input.dollyFactor != 1
    {
        pose.dolly(input.dollyFactor)
    }

    try setCameraPose(camera, pose)
}

// Arguments of [[Prism.ViewCommands.Camera]].
struct CameraPose
{
    public
    {
        yawDegrees:   f32     // Angle around the target, in degrees.
        pitchDegrees: f32     // Angle above the target, within 89 degrees.
        distance:     f32     // Positive distance to the target, in world units.
        x:            f32     // First coordinate of the target.
        y:            f32     // Second coordinate of the target.
        z:            f32     // Third coordinate of the target.
    }
}

private func setCommandCamera(camera: *OrbitCamera, arguments: [..] const string) fail
{
    var input: CameraPose
    let parsed = try Commands.parse(ref input, arguments)
    if not parsed.isSet(ref input.x) or
       not parsed.isSet(ref input.y) or
       not parsed.isSet(ref input.z) or
       not parsed.isSet(ref input.distance) or
       not parsed.isSet(ref input.yawDegrees) or
       not parsed.isSet(ref input.pitchDegrees)
    {
        fail BadParameterError{"A camera pose needs x, y, z, distance, yaw-degrees and pitch-degrees"}
    }

    if not Math.isFinite(input.yawDegrees) or
       not Math.isFinite(input.pitchDegrees) or
       Math.abs(input.pitchDegrees) > OrbitCamera.MaxPitch or
       not Math.isFinite(input.distance) or
       input.distance <= 0 or
       not Math.isFinite(input.x) or
       not Math.isFinite(input.y) or
       not Math.isFinite(input.z)
    {
        fail BadParameterError{"Camera pose needs finite values, a pitch within 89 degrees, and a positive distance"}
    }

    var pose = deref camera
    pose.target   = {input.x, input.y, input.z}
    pose.distance = input.distance
    pose.yaw      = Math.Angle.fromDegrees(input.yawDegrees).normalizedSigned()
    pose.pitch    = Math.Angle.fromDegrees(input.pitchDegrees)
    try setCameraPose(camera, pose)
}

private func setCameraPose(camera: *OrbitCamera, pose: OrbitCamera) fail
{
    let position = pose.position()
    if not Math.isFinite(position.x) or
       not Math.isFinite(position.y) or
       not Math.isFinite(position.z) or
       (position - pose.target).isZero()
    {
        fail BadParameterError{"Camera position needs to remain finite and distinct from its target"}
    }

    deref camera = pose
}
