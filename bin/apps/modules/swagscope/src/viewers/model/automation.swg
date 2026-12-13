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

private struct CameraPose
{
    yawDegrees:   f32
    pitchDegrees: f32
    distance:     f32
    x, y, z:      f32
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

    mtd setCameraCommand(arguments: [..] const string) fail
    {
        var input: CameraPose
        let parsed = try CommandLine.parse(ref input, arguments)
        if not parsed.isSet.x or not parsed.isSet.y or not parsed.isSet.z or
           not parsed.isSet.distance or not parsed.isSet.yawDegrees or not parsed.isSet.pitchDegrees
        {
            fail BadParameterError{"A camera pose needs x, y, z, distance, yaw-degrees and pitch-degrees"}
        }

        if not Math.isFinite(input.yawDegrees) or
           not Math.isFinite(input.pitchDegrees) or
           Math.abs(input.pitchDegrees) > Prism.OrbitCamera.MaxPitch or
           not Math.isFinite(input.distance) or
           input.distance <= 0
        {
            fail BadParameterError{"Camera pose needs finite angles, a pitch within 89 degrees, and a positive distance"}
        }

        var camera = .camera
        camera.target   = {input.x, input.y, input.z}
        camera.distance = input.distance
        camera.yaw      = Math.Angle.fromDegrees(input.yawDegrees).normalizedSigned()
        camera.pitch    = Math.Angle.fromDegrees(input.pitchDegrees)
        try .applyCommandCamera(camera)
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
        .orbitPivot = camera.target
        .stopNavigation()
        .invalidateCamera()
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
