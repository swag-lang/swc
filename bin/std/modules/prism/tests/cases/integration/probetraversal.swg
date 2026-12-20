#global private

using Core, Core.Math

// A material can request transparent visibility even when no draw uses it.
// The probes must still trace exactly the same scene as before the upload.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu) or not ScreenSpaceLighting.supports(gpu.features())
    {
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

    expect renderer.upload(ref scene)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(not renderer.globalIllumination.traceRayQuery)
    Swag.require(renderer.globalIllumination.traceVariant == .DiffuseSoftware)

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
    Swag.require(not renderer.globalIllumination.traceRayQuery, "a blended material switched the probe traversal")
    Swag.require(renderer.globalIllumination.traceVariant == .DiffuseSoftware)

    scene.materials[0].metallic = 1
    expect renderer.upload(ref scene)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.globalIllumination.traceVariant == .Software)
}

// The first native build is recorded on a private command buffer. The device remains usable
// while the job owns those inputs and can release them before normal hardware tracing.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or not Swag.workerCount()
    {
        return
    }

    device.warmAcceleration = true
    expect device.prepareAccelerationWarmup(null, preferFastBuild: true)
    let warmup = unwrap device.accelerationWarmup
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)

    warmup.work.wait()
    let ready = device.accelerationReady()
    Swag.require(ready)
    Swag.require(not device.accelerationWarmup)
    expect device.prepareAccelerationWarmup(null)
    Swag.require(not device.accelerationWarmup, "the native builder was primed more than once")

    expect device.prepareStreamedProxyWarmup(true, null)
    Swag.require(device.retiredProxyRecordings.count == 1)
    let proxy = device.retiredProxyRecordings[0]
    proxy.work.wait()
    Swag.require(proxy.warmOnly and proxy.error.isEmpty() and not proxy.submitted)
    Swag.require(proxy.sample.fastBuilds == 1 and proxy.sample.opaqueBuilds == 1)
    device.collectRetiredProxyRecordings(false)
    Swag.require(device.retiredProxyRecordings.isEmpty())
    expect device.prepareStreamedProxyWarmup(true, null)
    Swag.require(device.retiredProxyRecordings.isEmpty(), "the streamed builder was primed more than once")
}
