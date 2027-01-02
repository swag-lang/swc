#global internal

using Core.Math, Core

// Returns whether the tests run their shaders with the checks of the CPU device, which cost several times the
// shaders. The environment variable PRISM_CPU_UNCHECKED turns them off: `tool.py batches` sets it in every
// functional pass but one, as what a check reports comes from the shader and its inputs, not from the host.
func testShaderChecks()->bool => Env.variable("PRISM_CPU_UNCHECKED").count == 0

// Opens a CPU device for a functional test. The shader cache is private to the run, unless the
// environment variable PRISM_CPU_TEST_CACHE names a directory, which keeps the cooked shaders from
// one run to the next while developing. The variable PRISM_CPU_SERIAL keeps the device on the
// calling thread, to compare a run with the threaded one, and the shader checks follow
// [[testShaderChecks]]. The device has ray queries with `rayQuery` and mesh
// pipelines with `meshShaders`. A test of what the checks report passes `requireChecks`, which keeps
// them whatever the pass asks.
func openCpuTestDevice(rayQuery: bool = false, meshShaders: bool = false, checkShaders: bool = true, requireChecks: bool = false)->*CpuDevice fail
{
    var cache = Env.variable("PRISM_CPU_TEST_CACHE")
    if cache.isEmpty()
    {
        cache = String.from(testShaderDirectory())
    }

    let result = try Prism.openCpuDevice({heapSize: 4 * 1024 * 1024 * 1024, cacheDirectory: cache.toString(), checkShaders: requireChecks or (checkShaders and testShaderChecks()), rayQuery: rayQuery, meshShaders: meshShaders})
    result.useThreadPool(Env.variable("PRISM_CPU_SERIAL").count == 0)
    return result
}

// Opens the CPU device that draws a golden. Its shaders run without their checks, which the tests of
// `cpu.shaderchecks.swg` turn on: a golden states what is drawn, and the checks cost several times the
// drawing. The rest is as in [[openCpuTestDevice]].
func openCpuGoldenDevice(rayQuery: bool = false)->*CpuDevice fail
{
    return try openCpuTestDevice(rayQuery: rayQuery, checkShaders: false)
}

// Returns whether a call failed with `error`.
func failed(error: Swag.Error)->bool => error.value() != null

func closeCpuTestDevice(device: *CpuDevice)
{
    CpuDevice.close(device)
}

func printStats(gpu: IDevice)
{
    if gpu is CpuDevice as cpu
    {
        let stats = cpu.stats()
        Console.println(Format.toString("compiled % found % draws % dispatches % passes % load % ms parse % ms", stats.shaderCompiles, stats.shadersFound, stats.draws, stats.dispatches, stats.passes, stats.loadMicros / 1000, stats.parseMicros / 1000))
    }
}

// Renders `scene` from the front on black on `gpu`, three frames of which the second has a red
// background, and prints the time of each. The first and the third are the same image.
func renderScene(gpu: Prism.IDevice, scene: *const Prism.Scene, size: u32, frames: *Array!{Pixel.Image}, settings: maybe *const Prism.RenderSettings = null, frameCount: u32 = 3) fail
{
    var clock: Time.Stopwatch
    clock.start()
    var renderer = try Prism.Renderer.create(gpu, {brdfTableSize: 64, brdfTableSamples: 128})
    Console.println(Format.toString("create % ms", clock.elapsedMicroseconds() / 1000))
    renderer.settings = settings ? deref settings : cpuRenderSettings()
    try renderer.upload(scene)
    settleUploadedImages(ref renderer)
    Console.println(Format.toString("upload % ms", clock.elapsedMicroseconds() / 1000))
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    discard camera.fitScene(scene)

    let target = try gpu.createTarget({width: size, height: size})
    defer gpu.destroyTarget(target)
    printStats(gpu)
    Console.println(Format.toString("setup % ms", clock.elapsedMicroseconds() / 1000))
    for frame in frameCount
    {
        var frameClock: Time.Stopwatch
        frameClock.start()
        try renderer.render(ref world, camera, target, frame == 1 ? Vector4{0.5, 0, 0, 1} : Vector4{0, 0, 0, 1})
        frames.add(try Prism.readTarget(gpu, target))
        Console.println(Format.toString("frame % % ms", frame, frameClock.elapsedMicroseconds() / 1000))
        printStats(gpu)
    }
}

// Returns once the images that an upload left to the workers are published, and nothing else that the
// streaming started is on its way. Until then they are drawn with a neutral texel.
func settleUploadedImages(renderer: *Prism.Renderer)
{
    Threading.waitUntil("the uploaded images are published", func|renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.isStreamingSettled()
    })
}

// Returns the cheapest settings: one sample, no screen-space effect, no sky, no global illumination.
func cpuRenderSettings()->Prism.RenderSettings
{
    var result: Prism.RenderSettings
    result.samples                    = 1
    result.toneMapper                 = .Clamp
    result.exposure                   = {0.5}
    result.solarSky.enabled           = false
    result.screenSpace.enabled        = false
    result.globalIllumination.enabled = false
    result.contactShadows.enabled     = false
    result.volumetricFog.enabled      = false
    result.autoExposure.enabled       = false
    result.bloom.intensity            = 0
    result.gpuOcclusion               = false
    result.gpuShadowCulling           = false
    return result
}
