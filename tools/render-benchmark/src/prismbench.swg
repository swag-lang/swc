using Core, Core.Math

// Camera, lighting and clear color of a measure, given as options after the positional arguments.
//
// Without `-target`, the camera frames the bounds of the scene and turns by `-yaw` and `-pitch`
// from the front view. With it, `-target x y z`, `-distance` and `-radius` place the camera
// exactly, so that another renderer can be given the same view. The lighting options give Prism
// the settings of the reference renderer: an environment panorama with its intensity and
// rotation, the exposure and tone mapper, no headlight, and the pose of the first animation frame.
struct Options
{
    target:               Array!{f32}                        // Point the camera looks at, x y z.
    distance:             f32                                // Distance from the target, with `-target`.
    radius:               f32 = 1                            // Radius of the scene around the target, which places the depth range.
    yaw:                  f32 = -30                          // Degrees around the world Y axis.
    pitch:                f32 = 15                           // Degrees above the horizon.
    fov:                  f32 = 45                           // Vertical field of view, in degrees.
    background:           Array!{f32}                        // Clear color r g b a, display values.
    environment:          String                             // Equirectangular radiance panorama that lights the scene; empty for Prism's studio.
    environmentIntensity: f32 = 1                            // Scale of the environment's radiance.
    environmentRotation:  f32                                // Degrees the environment turns counter-clockwise about +Y, seen from above.
    exposure:             f32 = 1                            // Factor applied to scene radiance before tone mapping.
    toneMapper:           Prism.ToneMapper = .PbrNeutral     // Curve from exposed radiance to the display range.
    headlight:            f32                                // Irradiance of the camera-following light; zero for none.
    shadows:              bool = true                        // Whether punctual lights cast shadows.
    animation:            Pose = .Rest                       // Pose the scene is drawn in.
    matte:                String                             // Where to save one more frame, cleared to opaque white, after the measured ones.
}

// Pose of a measured scene.
enum Pose
{
    Rest           // The nodes as the file places them, without animation.
    FirstFrame     // The clips the glTF Sample Viewer selects, at time zero.
}

// Places the camera that `options` describe in front of `scene`.
func placeCamera(scene: Prism.Scene, options: Options)->Prism.OrbitCamera fail
{
    var camera: Prism.OrbitCamera
    camera.verticalFov = Angle.fromDegrees(options.fov)
    if options.target.isEmpty()
    {
        camera.fit(scene.bounds())
    }
    else
    {
        if options.target.count != 3 or options.distance <= 0 or options.radius <= 0
        {
            fail Errors.BadParameterError{"-target needs x y z, and -distance and -radius must be positive"}
        }

        camera.target      = {options.target[0], options.target[1], options.target[2]}
        camera.distance    = options.distance
        camera.sceneRadius = options.radius
    }

    camera.orbit(Angle.fromDegrees(options.yaw), Angle.fromDegrees(options.pitch))
    return camera
}

// Returns the render settings that `options` describe.
func renderSettings(options: Options)->Prism.RenderSettings
{
    var result: Prism.RenderSettings
    result.exposure             = {options.exposure}
    result.toneMapper           = options.toneMapper
    result.environmentIntensity = options.environmentIntensity
    result.environmentRotation  = Angle.fromDegrees(options.environmentRotation)
    result.headlight            = options.headlight
    result.shadows.enabled      = options.shadows
    return result
}

// Returns whether clips `a` and `b` drive a common property of a common node.
func overlap(a, b: Prism.Animation)->bool
{
    for x in a.channels
    {
        for y in b.channels
        {
            if x.node == y.node and x.path == y.path
            {
                return true
            }
        }
    }

    return false
}

// Returns the players that pose `scene` as the glTF Sample Viewer does at time zero: every clip
// that drives no property a clip before it drives.
func firstFramePlayers(scene: Prism.Scene)->Array!{Prism.AnimationPlayer}
{
    var result: Array!{Prism.AnimationPlayer}
    for clip, index in scene.animations
    {
        var disjoint = true
        for player in result
        {
            if overlap(scene.animations[player.clip], clip)
            {
                disjoint = false
                break
            }
        }

        if disjoint
        {
            result.add(Prism.AnimationPlayer{clip: cast(u32, index), paused: true})
        }
    }

    return result
}

// Returns the cost of the recent frames of `stats` as one line of JSON: the frame, CPU, GPU and
// critical path times, then each GPU pass and each CPU job by name, as their median and 95th
// percentile in milliseconds, and the totals of the last frame measured.
//
// A job that belongs to another is named `parent/job`. Passes or jobs of one name in a frame,
// such as the shadow views or the culling batches, count as one, their sum.
func profileJson(stats: Prism.FrameStats)->String
{
    func timing(recent: Prism.TimingStats)->String => Format.toString("{\"median\":%{f4},\"p95\":%{f4}}", recent.median, recent.p95)

    var result = Format.toString("{\"gpu_timed\":%,\"frame\":%,\"cpu\":%,\"gpu\":%,\"critical_path\":%,",
                                 stats.gpuTimed ? "true" : "false", timing(stats.recentFrame), timing(stats.recentCpu),
                                 timing(stats.recentGpu), timing(stats.recentCriticalPath))
    result += Format.toString("\"last\":{\"frame_ms\":%{f4},\"cpu_ms\":%{f4},\"jobs_ms\":%{f4},\"wait_ms\":%{f4},\"gpu_ms\":%{f4},\"passes_ms\":%{f4}},",
                              stats.frameMs, stats.cpuMs, stats.jobsMs, stats.waitMs, stats.gpuMs, stats.passesMs)

    var names: Array!{String}
    result += "\"passes\":{"
    for pass in stats.passes where not names.contains(String.from(pass.name))
    {
        result += Format.toString("%\"%\":%", names.isEmpty() ? "" : ",", pass.name, timing(pass.recent))
        names.add(String.from(pass.name))
    }

    names.clear()
    result += "},\"jobs\":{"
    for job in stats.jobs
    {
        let name = job.parent ? Format.toString("%/%", stats.jobs[job.parent - 1].name, job.name) : String.from(job.name)
        if not names.contains(name)
        {
            result += Format.toString("%\"%\":%", names.isEmpty() ? "" : ",", name, timing(job.recent))
            names.add(name)
        }
    }

    result += "}}"
    return result
}

// Measures one scene: import, environment bake, first frame, then steady frames, and saves the
// last frame.
//
// Prints a line `profile` followed by [[profileJson]], then one line: `ok` followed by
// `key=value` pairs, or `error <stage> <message>`.
func measureScene(path, output: string, width, height, frames: u32, options: Options, stage: *string) fail
{
    var watch: Time.Stopwatch

    deref stage = "import"
    watch.start()
    var scene = try Prism.Scene.load(path)
    let imported = watch.elapsedMicroseconds()

    let triangles  = scene.triangleCount()
    let nodes      = scene.nodes.count
    let meshes     = scene.meshes.count
    let materials  = scene.materials.count
    let images     = scene.images.count
    let lights     = scene.lights.count
    let animations = scene.animations.count

    deref stage = "camera"
    let camera = try placeCamera(scene, options)

    deref stage = "device"
    watch.restart()
    let view = try Prism.View.open()
    defer Prism.View.close(view)
    view.setRenderSettings(renderSettings(options))
    let opened = watch.elapsedMicroseconds()

    var background = Vector4{0.05, 0.05, 0.06, 1}
    if options.background.count == 4
    {
        background = {options.background[0], options.background[1], options.background[2], options.background[3]}
    }

    // The environment is baked by a frame of its own, before the scene is given, so that its
    // cost is not counted in the first frame of the scene.
    var baked = 0_u64
    if not options.environment.isEmpty()
    {
        deref stage = "environment"
        watch.restart()
        var panorama = try Pixel.Image.load(options.environment.toString())
        view.setEnvironment(#move panorama)
        discard try view.render(camera, 1, 1, background)
        baked = watch.elapsedMicroseconds()
    }

    var posed = 0_u64
    if options.animation == .FirstFrame
    {
        let players = firstFramePlayers(scene)
        posed = players.count
        view.setAnimation(players.toSlice())
    }

    view.setScene(#move scene)

    // The first frame uploads the scene: geometry, textures and their mipmaps.
    deref stage = "first frame"
    watch.restart()
    var image = try view.render(camera, width, height, background)
    let first = watch.elapsedMicroseconds()

    deref stage = "frames"
    var samples: Array!{u64}
    for frames
    {
        watch.restart()
        image = try view.render(camera, width, height, background)
        samples.add(watch.elapsedMicroseconds())
    }

    samples.sort()
    let median = samples.isEmpty() ? 0 : samples[samples.count / 2]
    let best   = samples.isEmpty() ? 0 : samples[0]

    deref stage = "save"
    try image.save(output)

    // The profile covers the measured frames, before the matte adds one.
    Console.println("profile ", profileJson(view.frameStats()))

    // A frame over white beside a frame over black gives the coverage of every pixel, as the
    // background shows through it: transmissive surfaces show the background they refract.
    if not options.matte.isEmpty()
    {
        deref stage = "matte"
        var matte = try view.render(camera, width, height, {1, 1, 1, 1})
        try matte.save(options.matte.toString())
    }

    Console.println("ok import_us=", imported, " device_us=", opened, " environment_us=", baked,
                    " first_frame_us=", first, " frame_median_us=", median, " frame_best_us=", best,
                    " triangles=", triangles, " nodes=", nodes, " meshes=", meshes,
                    " materials=", materials, " images=", images, " lights=", lights,
                    " animations=", animations, " posed_clips=", posed)
}

// Arguments: scene path, output image path, width, height, steady frame count, then the
// options of [[Options]].
#main
{
    var options: Options
    let parsed = expect CommandLine.parse(ref options, Env.arguments()[1 to], {capturePositionals: true})
    let args   = parsed.positionals
    Swag.require(args.count == 5)
    let width  = expect StrConv.toU32(args[2])
    let height = expect StrConv.toU32(args[3])
    let frames = expect StrConv.toU32(args[4])

    var stage = "import"
    var outcome: Swag.Error
    catch { try measureScene(args[0], args[1], width, height, frames, options, ref stage) } into outcome
    if not outcome.isEmpty()
    {
        Console.println("error ", stage, " ", Errors.message(outcome.value()))
    }
}
