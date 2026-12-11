using Core, Core.Math

// Measures one scene: import, first frame, then steady frames, and saves the last frame.
//
// Arguments: scene path, output PNG path, width, height, steady frame count. Prints one line:
// `ok` followed by `key=value` pairs, or `error <stage> <message>`.
func measureScene(path, output: string, width, height, frames: u32, stage: *string) fail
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
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    camera.orbit(Angle.fromDegrees(-30), Angle.fromDegrees(15))

    deref stage = "device"
    watch.restart()
    let view = try Prism.View.open()
    defer Prism.View.close(view)
    view.setScene(#move scene)
    let opened = watch.elapsedMicroseconds()

    // The first frame uploads the scene: geometry, textures and their mipmaps.
    deref stage = "first frame"
    let background = Vector4{0.05, 0.05, 0.06, 1}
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

#main
{
    let args = Env.arguments()
    Swag.require(args.count == 6)
    let width  = expect StrConv.toU32(args[3])
    let height = expect StrConv.toU32(args[4])
    let frames = expect StrConv.toU32(args[5])

    var stage = "import"
    var outcome: Swag.Error
    catch { try measureScene(args[1], args[2], width, height, frames, ref stage) } into outcome
    if not outcome.isEmpty()
    {
        Console.println("error ", stage, " ", Errors.message(outcome.value()))
    }
}
