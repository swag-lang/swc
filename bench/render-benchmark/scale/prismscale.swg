#global private

using Core, Core.Math, Prism

// Tiles of the same size, with a configurable number of triangles per tile.
func terrain(side, rows: u32)->Scene
{
    const Columns = 250_u32
    var tile: Primitive
    tile.material = 0
    for z in rows + 1
    {
        for x in Columns + 1
        {
            tile.positions.add({cast(f32, x) / Columns, 0, cast(f32, z) / rows})
            tile.normals.add({0, 1, 0})
        }
    }

    for z in rows
    {
        for x in Columns
        {
            let first = cast(u32, z * (Columns + 1) + x)
            let below = first + Columns + 1
            tile.indices.add([first, below, first + 1, first + 1, below, below + 1])
        }
    }

    var mesh: Mesh
    mesh.primitives.add(#move tile)
    var scene: Scene
    scene.meshes.add(#move mesh)
    scene.materials.add(Material{baseColor: {0.6, 0.6, 0.6, 1}, metallic: 0, roughness: 1})
    for z in side
    {
        for x in side
        {
            let size = 100.0 / side
            scene.nodes.add(Node{mesh: 0, translation: {x * size, 0, z * size}, scale: {size, 1, size}})
            scene.roots.add(cast(u32, scene.nodes.count - 1))
        }
    }

    return scene
}

func addLights(world: *RenderWorld, count: u32)
{
    for index in count
    {
        // Fill the same area for each count, with three heights and three ranges.
        let x      = cast(f32, index % 100) + 0.5
        let z      = (cast(f32, index / 100) + 0.5) * 10000 / count
        let height = 0.5 + (index % 3) * 0.35
        let light  = Light{kind: .Point, intensity: 10, range: 2 + cast(f32, index % 3)}
        discard world.addLight(light, Matrix4x4.createTranslation({x, height, z}))
    }
}

func printTiming(name: string, value: TimingStats)
{
    Console.printf("% median_ms=%{f4} p95_ms=%{f4} samples=%\n", name, value.median, value.p95, value.samples)
}

// Each rendered frame includes an animation step and GPU skinning for every visible instance.
func measure(scene: *const Scene, frames, characters, lights: u32) fail
{
    let gpu: IDevice = try Prism.openVulkanDevice({})
    defer closeDevice(gpu)
    let target = try gpu.createTarget({width: 1280, height: 720})
    defer gpu.destroyTarget(target)
    var renderer = try Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled  = false
    renderer.settings.shadows.enabled      = false
    renderer.settings.environmentIntensity = 0
    renderer.settings.headlight            = lights == 0 ? 1 : 0
    try renderer.upload(scene)

    var world: RenderWorld
    world.extract(scene)
    var rig:       AnimationRig
    var instances: Array!{*AnimationInstance}
    defer
    {
        for instance in instances
        {
            Memory.delete(instance)
        }
    }

    var camera: OrbitCamera
    if characters
    {
        rig = AnimationRig.create(scene)
        for index in characters
        {
            let instance = Memory.new!{AnimationInstance}()
            deref instance = AnimationInstance.create(ref rig)
            let x = cast(f32, index % 32) * 180
            let z = cast(f32, index / 32) * 180
            instance.root = Matrix4x4.createTranslation({x, 0, z})
            let clip = cast(u32, index % rig.clipCount())
            instance.players.add(AnimationPlayer{clip: clip, time: cast(f32, index) * 0.013})
            if index
            {
                instance.attach(ref world)
            }
            else
            {
                instance.bind(ref world)
                instance.evaluate(ref world)
            }

            instances.add(instance)
        }

        camera.pitch = Angle.fromDegrees(52)
    }
    else
    {
        addLights(ref world, lights)
        camera.pitch = Angle.fromDegrees(82)
    }

    camera.fit(world.bounds())
    var animator: Animator
    let profiler = renderer.profiler()
    for frame in frames
    {
        if characters
        {
            let posing = profiler.beginJob("animate characters")
            try animator.evaluate(instances.toSlice(), ref world, 1 / 60.0)
            profiler.endJob(posing)
        }

        camera.yaw = Angle.fromDegrees(5 * Math.sin(cast(f32, frame) * 0.1))
        try renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let reading = profiler.beginWait("readback")
        discard try Prism.readTarget(gpu, target)
        profiler.endJob(reading)
    }

    let status = renderer.meshStreamingStats()
    let stats  = renderer.frameStats()
    Console.printf("device %\n", gpu.features().identity)
    Console.printf("instances=% lights=% drawn_triangles=%\n", world.instanceCount(), world.lightCount(), status.drawnTriangles)
    printTiming("frame", stats.recentFrame)
    printTiming("GPU", stats.recentGpu)
    for pass in stats.passes
    {
        printTiming(pass.name, pass.recent)
    }

    for job in stats.jobs where job.parent == 0 or job.name == "light grid"
    {
        printTiming(job.name, job.recent)
    }
}

#main
{
    let args = Env.arguments()[1 to]
    Swag.require(args.count >= 2)
    let frames = expect StrConv.toU32(args[1])
    switch args[0]
    {
    case "terrain":
        Swag.require(args.count == 4)
        let side = expect StrConv.toU32(args[2])
        let rows = expect StrConv.toU32(args[3])
        Swag.require(side > 0 and rows > 0)
        let scene = terrain(side, rows)
        expect measure(scene, frames, 0, 0)

    case "lights":
        Swag.require(args.count == 3)
        let lights = expect StrConv.toU32(args[2])
        Swag.require(lights >= 100 and lights <= 10000 and lights % 100 == 0)
        let scene = terrain(1, 1)
        expect measure(scene, frames, 0, lights)

    case "characters":
        Swag.require(args.count == 4)
        let count = expect StrConv.toU32(args[2])
        let scene = expect Scene.load(args[3])
        Swag.require(count > 0 and not scene.animations.isEmpty())
        expect measure(scene, frames, count, 0)

    default:
        Swag.require(false)
    }
}
