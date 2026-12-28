#global private

using Core, Core.Math, Core.Errors

// A budget below the smallest allowed BRDF bake still gives a drawable first frame.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var activity: ViewActivityLog
    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 8, brdfTableSamples: 4,
                                               cook: {directory: directory.toString(), cookMemoryBudget: 64 * 1024}})
    renderer.baker.activity = ref activity
    renderer.settings.solarSky.enabled = false
    renderer.settings.headlight = 0
    var scene = texturedSquare({})
    scene.materials[0] = {}
    var world: RenderWorld
    world.extract(ref scene)
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{distance: 4, halfHeight: 1.55, sceneRadius: 2}

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.meshStreamingStats().drawnTriangles == 2)
    Swag.require(renderer.frameEnvironment == renderer.fallbackEnvironment)
    Swag.require(renderer.fallbackEnvironment!.irradiance.isValid())
    Swag.require(renderer.baker.pendingBrdf.size == 8)
    let image = expect Prism.readTarget(gpu, target)
    let center = image.pixelColor(16, 16)
    Swag.require(center.r > 0 and center.g > 0 and center.b > 0)
    Swag.require(activity.cooks[cast(u32, ViewCook.Environment)].failed > 0)
    Swag.require(renderer.cookStats().published == 0)

    // The renderer of a persisted capture must fail before producing approximate lighting.
    requireError(try Renderer.create(gpu, {mode: .Thumbnail, brdfTableSize: 8, brdfTableSamples: 4,
                                           cook: {cookMemoryBudget: 64 * 1024}}), Cook.MemoryBudgetError)
}

// A competing cook delays normal lighting. Recovery replaces the approximations, and a
// refused update to the solar sky keeps the light of the sky that is already usable.
#test
{
    const MiB = 1024 * 1024_u64
    var competing = Cook.reserveProcessCookMemory(MiB, MiB)
    Swag.require(competing.hasValue())
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 8, brdfTableSamples: 4,
                                               cook: {cookMemoryBudget: 32 * MiB}})
    renderer.settings.solarSky.enabled = false
    var world: RenderWorld
    expect renderer.prepareFrameEnvironment(ref world)
    let fallback = unwrap renderer.frameEnvironment
    Swag.require(fallback == renderer.fallbackEnvironment)
    Swag.require(device.texture(renderer.baker.brdfTable.id).width == 1)

    competing = {}
    let scene = Scene{}
    expect renderer.upload(ref scene)
    expect renderer.prepareFrameEnvironment(ref world)
    let studio = unwrap renderer.environment
    Swag.require(renderer.frameEnvironment == studio and studio != fallback)
    Swag.require(device.texture(renderer.baker.brdfTable.id).width == 8)

    competing = Cook.reserveProcessCookMemory(MiB, MiB)
    Swag.require(competing.hasValue())
    renderer.settings.solarSky.enabled = true
    expect renderer.prepareFrameEnvironment(ref world)
    Swag.require(renderer.frameEnvironment == studio and not renderer.solarEnvironment)
    competing = {}
    renderer.solarRetryAt = 0
    expect renderer.prepareFrameEnvironment(ref world)
    let sky = unwrap renderer.solarEnvironment
    let previousHour = renderer.solarHour
    Swag.require(renderer.frameEnvironment == sky)

    competing = Cook.reserveProcessCookMemory(MiB, MiB)
    Swag.require(competing.hasValue())
    renderer.settings.solarSky.hour = previousHour == 15 ? 9 : 15
    expect renderer.prepareFrameEnvironment(ref world)
    Swag.require(renderer.frameEnvironment == sky and renderer.solarHour == previousHour)

    competing = {}
    renderer.solarRetryAt = 0
    expect renderer.prepareFrameEnvironment(ref world)
    Swag.require(renderer.solarHour != previousHour and renderer.frameEnvironment == renderer.solarEnvironment)
}
