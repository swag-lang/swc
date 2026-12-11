using Core, Core.Math

// Camera and clear color of a measure, given as options after the positional arguments.
//
// Without `-target`, the camera frames the bounds of the scene and turns by `-yaw` and `-pitch`
// from the front view. With it, `-target x y z`, `-distance` and `-radius` place the camera
// exactly, so that another renderer can be given the same view.
struct Options
{
    target:     Array!{f32}         // Point the camera looks at, x y z.
    distance:   f32                 // Distance from the target, with `-target`.
    radius:     f32 = 1             // Radius of the scene around the target, which places the depth range.
    yaw:        f32 = -30           // Degrees around the world Y axis.
    pitch:      f32 = 15            // Degrees above the horizon.
    fov:        f32 = 45            // Vertical field of view, in degrees.
    background: Array!{f32}         // Clear color r g b a, display values.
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

// Measures one scene: import, first frame, then steady frames, and saves the last frame.
//
// Prints one line: `ok` followed by `key=value` pairs, or `error <stage> <message>`.
func measureScene(path, output: string, width, height, frames: u32, options: Options, stage: *string) fail
{
    var watch: Time.Stopwatch

    deref stage = "import"
    watch.start()
    var scene = try Prism.Scene.load(path)
    let imported = watch.elapsedMicroseconds()

    let triangles = scene.triangleCount()
    let nodes     = scene.nodes.count
    let meshes    = scene.meshes.count
    let materials = scene.materials.count
    let images    = scene.images.count

    deref stage = "camera"
    let camera = try placeCamera(scene, options)

    deref stage = "device"
    watch.restart()
    let view = try Prism.View.open()
    defer Prism.View.close(view)
    view.setScene(#move scene)
    let opened = watch.elapsedMicroseconds()

    // The first frame uploads the scene: geometry, textures and their mipmaps.
    deref stage = "first frame"
    var background = Vector4{0.05, 0.05, 0.06, 1}
    if options.background.count == 4
    {
        background = {options.background[0], options.background[1], options.background[2], options.background[3]}
    }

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

    Console.println("ok import_us=", imported, " device_us=", opened, " first_frame_us=", first,
                    " frame_median_us=", median, " frame_best_us=", best,
                    " triangles=", triangles, " nodes=", nodes, " meshes=", meshes,
                    " materials=", materials, " images=", images)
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
