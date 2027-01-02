using Core, Core.Math

// GPU and CPU times of the frames of one part of a motion measure.
struct MotionTimings
{
    // Times of one pass or job, one sample per frame.
    struct Track
    {
        name:    String
        samples: Array!{f64}
    }

    gpu:    Array!{f64}     // GPU extent of each frame, in milliseconds.
    cpu:    Array!{f64}     // CPU time of the working jobs of each frame, in milliseconds.
    passes: Array!{Track}
    jobs:   Array!{Track}     // CPU jobs, a job of another one named `parent/job`.
    last:   u64     // One more than the index of the last frame added.
}

impl MotionTimings
{
    // Adds the last frame `stats` completed, once.
    mtd add(stats: *const Prism.FrameStats)
    {
        if not stats.gpuTimed or stats.frameIndex + 1 <= .last
        {
            return
        }

        .last = stats.frameIndex + 1
        .gpu.add(stats.gpuMs)
        .cpu.add(stats.jobsMs)
        for pass, index in stats.passes
        {
            // Passes of one name count as one, their sum, at the first of them.
            var first = true
            for before in index
            {
                first = first and stats.passes[before].name != pass.name
            }

            if first
            {
                addSample(ref .passes, pass.name, stats.passMs(pass.name))
            }
        }

        // Jobs of one name and parent count as one too, such as the culling batches.
        var names: Array!{String}
        var times: Array!{f64}
        for job in stats.jobs
        {
            let name  = job.parent ? Format.toString("%/%", stats.jobs[job.parent - 1].name, job.name) : String.from(job.name)
            var index = 0_u64
            while index < names.count and names[index] != name
            {
                index += 1
            }

            if index == names.count
            {
                names.add(name)
                times.add(0)
            }

            times[index] += job.cpuMs
        }

        for index in names.count
        {
            addSample(ref .jobs, names[index].toString(), times[index])
        }
    }

    // Adds `time` to the track of `tracks` named `name`, created at its first sample.
    private func addSample(tracks: *Array!{Track}, name: string, time: f64)
    {
        for ref track in tracks where track.name == name
        {
            track.samples.add(time)
            return
        }

        var track = Track{name: name}
        track.samples.add(time)
        tracks.add(#move track)
    }

    // Returns the lowest, median and 95th percentile time of the frames, of each pass and of each job, as JSON.
    mtd toJson()->String
    {
        func summary(samples: *Array!{f64})->String
        {
            samples.sort()
            let count = samples.count
            return count == 0 ? String.from("null") : Format.toString("{\"min\":%{f4},\"median\":%{f4},\"p95\":%{f4},\"samples\":%}",
                                                                      samples[0],
                                                                      samples[count / 2],
                                                                      samples[(count - 1) * 95 / 100],
                                                                      count)
        }

        var result = Format.toString("{\"gpu\":%,\"cpu\":%,\"passes\":{", summary(ref .gpu), summary(ref .cpu))
        for ref track, index in .passes
        {
            result += Format.toString("%\"%\":%", index ? "," : "", track.name, summary(ref track.samples))
        }

        result += "},\"jobs\":{"
        for ref track, index in .jobs
        {
            result += Format.toString("%\"%\":%", index ? "," : "", track.name, summary(ref track.samples))
        }

        result += "}}"
        return result
    }
}

// Measures the stability of the image and the cost of the frames with a still camera, along a
// path, and after the camera stops.
//
// Every frame has its own pose, so two builds render the same path whatever their speed. The
// images are saved beside `output`, whose stem names them:
// - `<stem>.still.<i>.png`: consecutive frames after `frames` still ones;
// - `<stem>.move.<k>.png`: frames of the path, in pairs of consecutive poses;
// - `<stem>.stop.<n>.png`: the frame drawn `n` frames after the last pose was first drawn;
// - `<stem>.settled.<k>.png`: the pose of `move.<k>` drawn again until it settles, its reference.
//
// Prints a line `motion` with the timings of each part, then the `ok` line of the measure.
func measureMotion(path, output: string, width, height, frames: u32, options: Options, stage: *string) fail
{
    if options.motion == .Clip and (options.motionFps == 0 or options.motionFrames == 0)
    {
        fail Errors.BadParameterError{"-motion-fps and -motion-frames must be positive for a clip"}
    }

    const StillImages   = 12_u32
    const SettledFrames = 64_u32
    const Pairs         = 4_u32
    const Background    = Vector4{0.05, 0.05, 0.06, 1}
    let stops: [?] u32 = [0, 1, 2, 4, 8, 16, 32, 80]

    deref stage = "import"
    let streamed = options.load == .Streamed or options.deferMeshes
    var scene    = try Prism.Scene.load(path, {deferMeshBuffers: options.deferMeshes, deferImageFiles: streamed})
    var start    = try placeCamera(scene, options)
    let summary  = Prism.SceneSummary.of(scene)
    var pose     = summary.cameras.createPose()

    deref stage = "device"
    let view = try Prism.View.open(shaderFallbacks: false)
    defer Prism.View.close(view)
    view.setHud({visible: false})
    var settings = renderSettings(options)

    // The adaptation of the exposure follows the clock: it would tie the image to the speed of the build.
    settings.autoExposure.adaptationSpeed = 0
    view.setRenderSettings(settings)
    if not options.environment.isEmpty()
    {
        view.setEnvironment(try Pixel.Image.load(options.environment.toString()))
    }

    view.setScene(#move scene)

    // Returns the camera of frame `index` of the path, and poses the scene there.
    let place = func|view, pose = ref pose, summary = ref summary, options = ref options, start = ref start|(index: u32)->Prism.OrbitCamera
    {
        var camera = deref start
        if options.clip >= 0
        {
            let seconds = options.clipTime + (options.motion == .Clip ? cast(f32, index) / cast(f32, options.motionFps) : 0)
            let player  = Prism.AnimationPlayer{clip: cast(u32, options.clip), time: seconds, paused: true}
            view.setAnimation([player])
            pose.players.clear()
            pose.players.add(player)
            pose.evaluateNodes()
            if options.cameraIndex >= 0
            {
                camera = summary.cameras.frame(cast(u32, options.cameraIndex), pose)
            }
        }

        if options.motion == .Turn
        {
            // The orbit turns about the target: move the target so that the eye stays in place.
            let eye = camera.position()
            camera.orbit(Angle.fromDegrees(options.motionYaw * index), Angle.fromDegrees(0))
            camera.target += eye - camera.position()
        }
        else if options.motion == .Travel
        {
            camera.target += camera.axes().right * (options.motionTravel * camera.distance * index)
        }

        return camera
    }

    let stem = String.from(output[0 until output.count - (Path.extension(output) orelse "").count])
    var timings: MotionTimings
    var stats:   Prism.FrameStats
    let save = func|stem = ref stem|(image: *const Pixel.Image, name: string, index: u32) fail
    {
        try image.save(Format.toString("%.%.%.png", deref stem, name, index))
    }

    // The first frames load the scene; the still ones follow once nothing cooks or streams.
    deref stage = "load"
    var watch: Time.Stopwatch
    watch.start()
    var image = try view.render(place(0), width, height, Background)
    let first = watch.elapsedMicroseconds()
    var quiet = 0_u32
    var loadFrames = 1_u32
    // The first frame can spend this long compiling shaders before residency has a chance to settle.
    while quiet < 8 and watch.elapsedMicroseconds() - first < 400_000_000
    {
        image = try view.render(place(0), width, height, Background)
        loadFrames += 1
        let cooks  = view.cookStats()
        let memory = view.memoryReport()
        let busy   = cooks.textures.cooking + cooks.textures.queued + cooks.meshes.cooking + cooks.meshes.queued + cooks.pipelines.cooking + cooks.pipelines.queued
        let ready  = busy == 0 and
                     memory.imageMissing == 0 and
                     memory.meshMissing == 0 and
                     memory.imageSettled >= memory.imageVisible
        quiet = ready ? quiet + 1 : 0
    }

    let loaded = watch.elapsedMicroseconds()

    deref stage = "still"
    for _ in frames
    {
        image = try view.render(place(0), width, height, Background)
        stats = view.frameStats()
        timings.add(ref stats)
    }

    if not options.motionSequence
    {
        for index in StillImages
        {
            image = try view.render(place(0), width, height, Background)
            try save(ref image, "still", index)
        }
    }

    let still = timings.toJson()

    // The first frames of the path start from settled histories: the saved ones come after them.
    deref stage = "motion"
    timings     = {last: timings.last}
    var saved: Array!{u32}
    for index in options.motionFrames
    {
        image = try view.render(place(index), width, height, Background)
        stats = view.frameStats()
        timings.add(ref stats)
        let step = Math.max(1, options.motionFrames / Pairs)
        if options.motionSequence
        {
            try save(ref image, "frame", index)
        }
        else if index % step + 2 >= step
        {
            try save(ref image, "move", index)
            saved.add(index)
        }
    }

    let moving = timings.toJson()
    if options.motionSequence
    {
        Console.println("motion {\"still\":", still, ",\"moving\":", moving, "}")
        Console.println("ok first_frame_us=", first, " loaded_us=", loaded, " quiet=", quiet,
                        " load_frames=", loadFrames)
        return
    }

    deref stage = "stop"
    let final = options.motionFrames - 1
    for frame in 1 to 80
    {
        image = try view.render(place(final), width, height, Background)
        for stop in stops where stop == frame
        {
            try save(ref image, "stop", stop)
        }
    }

    deref stage = "settled"
    for index in saved
    {
        for _ in SettledFrames
        {
            image = try view.render(place(index), width, height, Background)
        }

        try save(ref image, "settled", index)
    }

    Console.println("motion {\"still\":", still, ",\"moving\":", moving, "}")
    Console.println("ok first_frame_us=", first, " loaded_us=", loaded, " quiet=", quiet,
                    " load_frames=", loadFrames)
}
