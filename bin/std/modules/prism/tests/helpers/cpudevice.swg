#global internal

using Core.Math

// Opens a CPU device for a functional test. The shader cache is private to the run, unless the
// environment variable PRISM_CPU_TEST_CACHE names a directory, which keeps the cooked shaders from
// one run to the next while developing. The variable PRISM_CPU_SERIAL keeps the device on the
// calling thread, to compare a run with the threaded one, and PRISM_CPU_UNCHECKED runs the shaders
// without their checks, to measure the speed of a program. The device has ray queries with `rayQuery` and mesh
// pipelines with `meshShaders`. See `endShaderChecks` for the checks of the goldens.
func openCpuTestDevice(rayQuery: bool = false, meshShaders: bool = false)->*CpuDevice fail
{
    let cache  = Env.variable("PRISM_CPU_TEST_CACHE")
    let result = try CpuDevice.open({cacheDirectory: cache.toString(), checkShaders: true, rayQuery: rayQuery, meshShaders: meshShaders})
    result.threads      = Env.variable("PRISM_CPU_SERIAL").count == 0
    result.checkShaders = Env.variable("PRISM_CPU_UNCHECKED").count == 0
    return result
}

// Ends the checks of the shaders of `device`, those of its pipelines included. A golden test calls it
// once its first image is drawn: the checks take most of its time. The variable PRISM_CPU_CHECKED
// keeps them on every image, as a release must run the goldens.
func endShaderChecks(device: *CpuDevice)
{
    if not device.checkShaders or Env.variable("PRISM_CPU_CHECKED").count != 0
    {
        return
    }

    device.checkShaders = false
    for pipeline in device.pipelines.live()
    {
        uncheckStage(pipeline.vertexWords.toSlice(), ref pipeline.vertex, ref pipeline.vertexCopies)
        uncheckStage(pipeline.fragmentWords.toSlice(), ref pipeline.fragment, ref pipeline.fragmentCopies)
        uncheckStage(pipeline.compiledWords.toSlice(), ref pipeline.compiled, ref pipeline.compiledCopies)
    }
}

// Decodes a stage of a pipeline again, without its checks. The device makes its copies again when it needs them.
private func uncheckStage(words: [..] const u32, module: *SoftGpu.Spirv.Module, copies: *Array!{SoftGpu.Spirv.Module})
{
    if words.count != 0
    {
        deref module = expect SoftGpu.Spirv.Module.parse(words, false)
        copies.clear()
    }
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
        frames.add(try gpu.readTarget(target))
        Console.println(Format.toString("frame % % ms", frame, frameClock.elapsedMicroseconds() / 1000))
        printStats(gpu)
    }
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
