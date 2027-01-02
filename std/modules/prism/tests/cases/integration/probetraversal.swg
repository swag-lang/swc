#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// The probes trace with ray queries wherever the device has them, without any other traced
// lighting. A material can request transparent visibility even when no draw uses it: the
// probes must still trace exactly the same scene as before the upload.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu) or not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Scene
    scene.materials.add(lambertian({0.8, 0.8, 0.8}))
    var floor = primitiveOf(0)
    addQuad(ref floor, {-2, 0, -2}, {0, 0, 4}, {4, 0, 0})
    var primitives: Array!{Primitive}
    primitives.add(#move floor)
    placeMesh(ref scene, #move primitives)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.pitch       = Angle.fromDegrees(89)
    camera.distance    = 1
    camera.sceneRadius = 4
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    with ref renderer.settings
    {
        .globalIllumination.enabled      = true
        .globalIllumination.probeCounts  = [6, 6, 6]
        .globalIllumination.raysPerProbe = 64
        .screenSpace.enabled             = true
        .screenSpace.occlusion.enabled   = true
        .screenSpace.occlusion.radius    = 0.5
        .emissiveLights                  = false
        .tracedReflections.enabled       = false
    }

    let hardware = gpu.features().rayQuery and RayTracingScene.isSupported(gpu)
    let diffuse  = hardware ? ProbeTraceVariant.DiffuseHardware : .DiffuseSoftware
    expect renderer.upload(ref scene)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.globalIllumination.traceRayQuery == hardware)
    Swag.require(renderer.globalIllumination.traceVariant == diffuse)

    scene.materials.add(Material{alphaMode: .Blend, baseColor: {1, 1, 1, 0.5}})
    if TracedReflections.supports(gpu.features())
    {
        renderer.settings.tracedReflections.enabled = true
        expect renderer.upload(ref scene)
        Swag.require(renderer.probeRayQueries == gpu.features().rayQuery)
        Swag.require(renderer.rayStructures.isBuilt() == gpu.features().rayQuery)
        expect renderer.render(ref world, camera, target, {})
        Swag.require(renderer.globalIllumination.traceRayQuery == gpu.features().rayQuery)
        let variant = gpu.features().rayQuery ? ProbeTraceVariant.DiffuseHardware : .DiffuseSoftware
        Swag.require(renderer.globalIllumination.traceVariant == variant)
        renderer.settings.tracedReflections.enabled = false
    }

    expect renderer.upload(ref scene)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.rayStructures.isBuilt() == RayTracingScene.isSupported(gpu))
    Swag.require(renderer.globalIllumination.traceRayQuery == hardware, "a blended material switched the probe traversal")
    Swag.require(renderer.globalIllumination.traceVariant == diffuse)

    scene.materials[0].metallic = 1
    expect renderer.upload(ref scene)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.globalIllumination.traceVariant == (hardware ? ProbeTraceVariant.HardwareFactors : .MaterialFactors))
}

// A top level can fit the device even when the next power of two does not.
// Crossing the actual limit keeps every placement in the software hierarchy.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or
       not GlobalIllumination.isSupported(gpu) or
       not TracedReflections.supports(gpu.features())
    {
        Console.println("top-level instance limit: hardware tracing unavailable")
        return
    }

    const Limit = 67_u32
    Gpu.Diagnostics.setAccelerationInstanceLimit(device, Limit)
    var scene: Scene
    scene.materials.add(lambertian({0.8, 0.8, 0.8}))
    var floor = primitiveOf(0)
    addQuad(ref floor, {-2, 0, -2}, {0, 0, 4}, {4, 0, 0})
    var primitives: Array!{Primitive}
    primitives.add(#move floor)
    placeMesh(ref scene, #move primitives)
    var world: RenderWorld
    world.extract(ref scene)
    for index in 64
    {
        discard world.add(0, Matrix4x4.createTranslation({5 * cast(f32, index + 1), 0, 0}))
    }

    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    let camera   = OrbitCamera{distance: 2, sceneRadius: 4, pitch: Angle.fromDegrees(75)}
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    with ref renderer.settings
    {
        .globalIllumination.enabled      = true
        .globalIllumination.probeCounts  = [6, 6, 6]
        .globalIllumination.raysPerProbe = 64
        .tracedReflections.enabled       = true
        .screenSpace.enabled             = true
    }

    expect renderer.upload(ref scene)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.rayStructures.placed == 65 and renderer.rayStructures.capacity == Limit)
    Swag.require(renderer.rayScene.frame.hasTop() and renderer.globalIllumination.traceRayQuery)
    Swag.require(renderer.tracedReflections.traceKind == .MaterialFactors)
    let variants = ref renderer.tracedReflections.specializedTraces[cast(u32, ReflectionTraceKind.MaterialFactors) - 1]
    let hardware = variants.find(renderer.rayScene.traceMaterials, true)
    Swag.require(hardware.isValid() and renderer.tracedReflections.trace.pipeline == hardware)

    for index in 2
    {
        discard world.add(0, Matrix4x4.createTranslation({330 + 5 * cast(f32, index), 0, 0}))
    }

    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.rayStructures.placed == Limit and renderer.rayScene.frame.hasTop())
    let extra = world.add(0, Matrix4x4.createTranslation({340, 0, 0}))
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.rayScene.ordered.count == Limit + 1)
    Swag.require(not renderer.rayScene.frame.hasTop() and not renderer.globalIllumination.traceRayQuery)
    Swag.require(renderer.tracedReflections.traceKind == .MaterialFactors)
    let software = variants.find(renderer.rayScene.traceMaterials, false)
    Swag.require(software.isValid() and renderer.tracedReflections.trace.pipeline == software)
    Swag.require(renderer.rayStructures.placed == 0 and renderer.rayStructures.capacity == Limit)

    world.remove(extra)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.rayStructures.placed == Limit and renderer.rayScene.frame.hasTop())
    Swag.require(renderer.globalIllumination.traceRayQuery)
    Swag.require(renderer.tracedReflections.trace.pipeline == hardware)
}
