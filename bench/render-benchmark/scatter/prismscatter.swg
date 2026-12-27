#global private

using Core, Core.Math, Prism, Pixel

struct Options
{
    instances: u32 = 1_000_000
    frames:    u32 = 0
    gpu:       bool
    cellSize:  f32 = 2
    seed:      u32 = 91
}

// A tiled receiver with varying height and density. All runs use the same scene and camera path.
func receiver(side: f32)->Array!{Scatter.Triangle}
{
    const Tiles = 48_u32

    func point(column, row: u32, side: f32)->Vector3
    {
        let x = cast(f32, column) / Tiles - 0.5
        let z = cast(f32, row) / Tiles - 0.5
        return {x * side, 0.013 * side * Math.sin(x * 18) * Math.sin(z * 11), z * side}
    }

    var result: #returntype
    result.reserve(Tiles * Tiles * 2)
    for row in Tiles
    {
        for column in Tiles
        {
            let x       = cast(u32, column)
            let z       = cast(u32, row)
            let density = 0.55 + 0.45 * Math.sin(x * 0.32) * Math.cos(z * 0.21)
            let a       = point(x, z, side)
            let b       = point(x, z + 1, side)
            let c       = point(x + 1, z, side)
            let d       = point(x + 1, z + 1, side)
            result.add([Scatter.Triangle{a, b, c, density}, {a: c, b: b, c: d, density: density}])
        }
    }

    return result
}

#[Swag.Propagate]
func draw(gpu: IDevice, scene: *const Scene, world: *const RenderWorld, output: string, side: f32, frames: u32) fail
{
    let target = gpu.createTarget({width: 640, height: 360})
    defer gpu.destroyTarget(target)
    var renderer = Renderer.create(gpu, {quality: .High})
    renderer.settings.resolution.dynamic         = false
    renderer.settings.headlight                  = 2
    renderer.settings.environmentIntensity       = 0
    renderer.settings.globalIllumination.enabled = false
    renderer.settings.tracedReflections.enabled  = false
    renderer.settings.screenSpace.enabled        = false
    renderer.settings.volumetricFog.enabled      = false
    renderer.settings.shadows.enabled            = false
    renderer.upload(scene)
    renderer.setMeshLevelError(1)

    // Start near the field and pan across it without drawing the whole world at once.
    var camera = OrbitCamera{target: {0, 0, 0}, distance: Math.min(side * 0.75, 35),
                             sceneRadius: side * 0.8, pitch: Angle.fromDegrees(27)}
    var image: Image
    var stableFrames = 0_u32
    for frame in frames
    {
        camera.yaw = Angle.fromDegrees(cast(f32, frame) * 0.8)
        renderer.render(world, camera, target, {0.05, 0.07, 0.09, 1})
        image = Prism.readTarget(gpu, target)
        if renderer.isStreamingSettled()
        {
            stableFrames += 1
        }
    }

    image.save(output)
    let stats  = renderer.frameStats()
    let meshes = renderer.meshStreamingStats()
    Console.printf("frames=% settled_frames=% cpu_p50_ms=% gpu_p50_ms=% gpu_p95_ms=% resident_clusters=% drawn_triangles=%\n",
                   frames,
                   stableFrames,
                   stats.recentCpu.median,
                   stats.recentGpu.median,
                   stats.recentGpu.p95,
                   meshes.residentRegions,
                   meshes.drawnTriangles)
    for pass in stats.passes
    {
        Console.printf("pass % p50_ms=% p95_ms=%\n", pass.name, pass.recent.median, pass.recent.p95)
    }
}

#[Swag.Propagate]
func measure(path, output: string, options: Options) fail
{
    if not options.instances or not Math.isFinite(options.cellSize) or options.cellSize <= 0
    {
        fail Errors.BadParameterError{"Scatter benchmark needs a positive count and cell size"}
    }

    var scene = Scene.load(path, {deferMeshBuffers: true})
    scene.nodes.clear()
    scene.roots.clear()
    var prototypes: Array!{Scatter.Prototype}
    var sourceTriangles = 0_u64
    for mesh, index in scene.meshes
    {
        let bounds = mesh.bounds()
        if bounds.isEmpty() or bounds.radius() <= 0
        {
            continue
        }

        let scale = options.cellSize / (bounds.radius() * 2)
        prototypes.add({mesh: cast(u32, index), minScale: scale * 0.65, maxScale: scale * 1.45, alignToNormal: true})
        for primitive in mesh.primitives
        {
            sourceTriangles += primitive.deferred.isEmpty() ? primitive.triangleCount() : primitive.deferred.indexCount / 3
        }
    }

    let side      = Math.sqrt(cast(f32, options.instances)) * options.cellSize
    let triangles = receiver(side)
    var device: maybe IDevice
    if options.gpu or options.frames
    {
        let vulkan = Prism.openVulkanDevice({})
        let opened: IDevice = vulkan
        device = opened
        Console.printf("device %\n", opened.features().identity)
    }

    defer
    {
        if let opened = device
        {
            closeDevice(opened)
        }
    }

    var watch: Time.Stopwatch
    watch.start()
    var profile: Scatter.Profile
    let count = Scatter.place(ref scene,
                              triangles.toSlice(),
                              prototypes.toSlice(),
                              {density: 4 / (options.cellSize * options.cellSize), seed: options.seed,
                               maxInstances: options.instances},
                              options.gpu ? device : null,
                              ref profile)
    let placed = watch.elapsedMicroseconds()
    var world: RenderWorld
    world.extract(ref scene)
    let extracted     = watch.elapsedMicroseconds() - placed
    var placementHash = 0_u64
    for node in scene.nodes
    {
        let values = node.instances.toSlice()
        let bytes  = Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(Transform3))
        placementHash = Hash.xxHash64(bytes, placementHash ^ cast(u64, node.mesh))
    }

    Console.printf("placements=% prototypes=% source_triangles=% place_us=% extract_us=% dispatches=% timed=% sample_ns=% placement_hash=%\n",
                   count,
                   scene.nodes.count,
                   sourceTriangles,
                   placed,
                   extracted,
                   profile.dispatches,
                   profile.timed,
                   profile.sampleNanoseconds,
                   placementHash)
    if options.frames
    {
        draw(unwrap device, ref scene, ref world, output, side, options.frames)
    }
}

#main
{
    var options: Options
    let parsed = expect CommandLine.parse(ref options, Env.arguments()[1 to], {capturePositionals: true})
    let args   = parsed.positionals
    Swag.require(args.count == 2, "Give a prototype scene path and an output image path")
    expect measure(args[0], args[1], options)
}
