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
// The zero value means that the view has yet to measure a frame.
struct FrameTimings
{
    public
    {
        // Time a measured render graph pass took on the GPU.
        struct Pass
        {
            public
            {
                name:  String    // Name of the render graph pass.
                gpuMs: f64       // Duration in milliseconds.
            }
        }

        // Time a measured job took on the CPU.
        struct Job
        {
            public
            {
                name:  String    // Name of the job.
                cpuMs: f64       // Duration in milliseconds.
            }
        }

        frameIndex: u64          // Profiler frame index, as in [[Prism.FrameStats.frameIndex]].
        frameMs:    f64          // Time between frame submissions, in milliseconds.
        cpuMs:      f64          // Time from the first CPU job to the end of the last, in milliseconds.
        gpuMs:      f64          // Time across the GPU passes, in milliseconds.
        gpuTimed:   bool         // Whether the GPU supplied measurements.
        measured:   bool         // Whether the profiler supplied a frame.
        passes:     Array!{Pass} // GPU pass times in rendering order.
        jobs:       Array!{Job}  // CPU job times in start order.
    }
}

// Exposes camera and timing commands for a view owned by a host.
//
// The host owns the camera and controls when to submit and present frames. Register these commands
// on that same thread. The bindings borrow this provider, the camera, the view, and callback captures until removed.
struct ViewCommands
{
    public
    {
        late view:   *View           // View that provides timings.
        late camera: *OrbitCamera    // Host camera to update.
        late cameraChanged: func||()->CameraChange    // Called after updating the camera to request or schedule a frame.
    }
}

impl ViewCommands
{
    // Sets the orbit camera's target, distance, yaw, and pitch and returns a [[Prism.CameraChange]].
    const Camera = Commands.Spec{
        name: "prism.view.camera.set",
        title: "Set Camera",
        description: "Restore an absolute 3D camera pose.",
        argumentHelp: "Pass --yaw-degrees, --pitch-degrees, --distance, --x, --y and --z. Pitch is within 89 degrees, distance is positive, and x, y and z are the world-space target.",
        argumentRequired: true,
    }

    // Reads an owned [[Prism.FrameTimings]] snapshot for the last measured frame.
    const Timings = Commands.Spec{
        name: "prism.view.frameStats",
        title: "Frame Timings",
        description: "Read the last measured frame's CPU jobs and GPU passes in milliseconds.",
    }

    // Registers the view's commands under the given target identifier and label.
    //
    // Keep this provider at its original address, along with its camera, view, and callback
    // captures, until the target is removed. See [[Core.Commands.Catalog.add]] for registration errors.
    mtd const register(catalog: *Commands.Catalog, target, label: string) fail
    {
        let bindings: [2] Commands.Binding = [
            {spec: Camera, invoke: func|provider = me|(_, arguments, receive) fail
            {
                try setCommandCamera(provider.camera, arguments)
                let change = provider.cameraChanged()
                if receive
                {
                    try receive(change)
                }
            }},
            {spec: Timings, invoke: func|provider = me|(_, arguments, receive) fail
            {
                if arguments.count
                {
                    fail BadParameterError{"Frame timings accept no arguments"}
                }

                if receive
                {
                    let stats = provider.view.frameStats()
                    var timings = FrameTimings{frameIndex: stats.frameIndex, frameMs: stats.frameMs,
                                               cpuMs: stats.cpuMs, gpuMs: stats.gpuMs, gpuTimed: stats.gpuTimed,
                                               measured: stats.submitNs != 0}
                    for pass in stats.passes
                    {
                        timings.passes.add({name: pass.name, gpuMs: pass.gpuMs})
                    }

                    for job in stats.jobs
                    {
                        timings.jobs.add({name: job.name, cpuMs: job.cpuMs})
                    }

                    try receive(timings)
                }
            }},
        ]
        try catalog.add(target, label, bindings)
    }
}

private struct CameraPose
{
    yawDegrees:   f32
    pitchDegrees: f32
    distance:     f32
    x, y, z:      f32
}

private func setCommandCamera(camera: *OrbitCamera, arguments: [..] const string) fail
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
       Math.abs(input.pitchDegrees) > OrbitCamera.MaxPitch or
       not Math.isFinite(input.distance) or input.distance <= 0 or
       not Math.isFinite(input.x) or not Math.isFinite(input.y) or not Math.isFinite(input.z)
    {
        fail BadParameterError{"Camera pose needs finite values, a pitch within 89 degrees, and a positive distance"}
    }

    var pose      = deref camera
    pose.target   = {input.x, input.y, input.z}
    pose.distance = input.distance
    pose.yaw      = Math.Angle.fromDegrees(input.yawDegrees).normalizedSigned()
    pose.pitch    = Math.Angle.fromDegrees(input.pitchDegrees)
    let position  = pose.position()
    if not Math.isFinite(position.x) or not Math.isFinite(position.y) or not Math.isFinite(position.z) or
       (position - pose.target).isZero()
    {
        fail BadParameterError{"Camera position needs to remain finite and distinct from its target"}
    }

    deref camera = pose
}
