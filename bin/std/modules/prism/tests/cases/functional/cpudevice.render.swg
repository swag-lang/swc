#global private

using Core, Core.Math

// Builds a scene of one square facing +Z, two units wide, drawn with `material`.
func square(material: Prism.Material)->Prism.Scene
{
    var result:    #returntype
    var primitive: Prism.Primitive
    let corners:   [4] Vector3 = [{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}]
    primitive.positions.add(corners)
    for 4
    {
        primitive.normals.add({0, 0, 1})
    }

    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    primitive.indices.add(indices)
    primitive.material = 0

    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(material)
    result.nodes.add(Prism.Node{mesh: 0})
    result.roots.add(0)
    return result
}

// Returns the cheapest settings: one sample, no screen-space effect, no sky, no global illumination.
func cheapSettings()->Prism.RenderSettings
{
    var result: Prism.RenderSettings
    result.samples                       = 1
    result.toneMapper                    = .Clamp
    result.exposure                      = {0.5}
    result.solarSky.enabled              = false
    result.screenSpace.enabled           = false
    result.globalIllumination.enabled    = false
    result.contactShadows.enabled        = false
    result.volumetricFog.enabled         = false
    result.autoExposure.enabled          = false
    result.bloom.intensity               = 0
    result.gpuOcclusion                  = false
    result.gpuShadowCulling              = false
    return result
}

func printStats(gpu: IDevice)
{
    if gpu is CpuDevice as cpu
    {
        let stats = cpu.stats()
        Console.println(Format.toString("compiled % found % draws % dispatches % passes % load % ms parse % ms", stats.shaderCompiles, stats.shadersFound, stats.draws, stats.dispatches, stats.passes, stats.loadMicros / 1000, stats.parseMicros / 1000))
    }
}

// Renders `scene` from the front on black at a small size, twice, and reports the time of each frame.
func renderSquare(gpu: Prism.IDevice, scene: *const Prism.Scene, size: u32, frames: *Array!{Pixel.Image}) fail
{
    var clock: Time.Stopwatch
    clock.start()
    var renderer = try Prism.Renderer.create(gpu, {brdfTableSize: 64, brdfTableSamples: 128})
    Console.println(Format.toString("create % ms", clock.elapsedMicroseconds() / 1000))
    renderer.settings = cheapSettings()
    try renderer.upload(scene)
    Console.println(Format.toString("upload % ms", clock.elapsedMicroseconds() / 1000))
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    discard camera.fitScene(scene)

    let target = try gpu.createTarget({width: size, height: size})
    defer gpu.destroyTarget(target)
    printStats(gpu)
    if gpu is CpuDevice as cpu
    {
        let stats = cpu.stats()
        Console.println(Format.toString("compiled % found % draws % dispatches % passes % load % ms parse % ms", stats.shaderCompiles, stats.shadersFound, stats.draws, stats.dispatches, stats.passes, stats.loadMicros / 1000, stats.parseMicros / 1000))
    }

    Console.println(Format.toString("setup % ms", clock.elapsedMicroseconds() / 1000))
    for frame in 3
    {
        var frameClock: Time.Stopwatch
        frameClock.start()
        try renderer.render(ref world, camera, target, frame == 1 ? Vector4{0.5, 0, 0, 1} : Vector4{0, 0, 0, 1})
        frames.add(try gpu.readTarget(target))
        Console.println(Format.toString("frame % % ms", frame, frameClock.elapsedMicroseconds() / 1000))
        printStats(gpu)
    }
}

// The renderer draws an unlit square through the CPU device, the same bytes every frame.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    var scene = square(Prism.Material{unlit: true})
    var frames: Array!{Pixel.Image}
    expect renderSquare(gpu, ref scene, 32, ref frames)
    let center = frames[0].pixelColor(16, 16)
    Swag.require(center.r == 188 and center.g == 188 and center.b == 188)
    Swag.require(frames[0].pixels.count == frames[2].pixels.count)
    Swag.require(Memory.compare(frames[0].pixels.storage(), frames[2].pixels.storage(), frames[0].pixels.count) == 0)
    Swag.require(Memory.compare(frames[0].pixels.storage(), frames[1].pixels.storage(), frames[0].pixels.count) != 0)
}

// A glTF cube renders through the CPU device at 96 by 96 pixels, twice, with the same bytes.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    var frames: Array!{Pixel.Image}
    expect renderSquare(gpu, ref scene, 96, ref frames)
    Swag.require(Memory.compare(frames[0].pixels.storage(), frames[2].pixels.storage(), frames[0].pixels.count) == 0)
    var hash = 0_u64
    for byte in frames[0].pixels
    {
        hash = (hash ^ byte) * 1099511628211
    }

    Console.println(Format.toString("cube hash %", hash))
    Pixel.Testing.assertImageGolden(ref frames[0], "scratch/cpu.cube")
    let center = frames[0].pixelColor(48, 48)
    Console.println(Format.toString("center % % % %", center.r, center.g, center.b, center.a))
}
