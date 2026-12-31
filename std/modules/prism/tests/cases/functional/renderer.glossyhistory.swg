#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A light edit discards the old glossy radiance for one frame.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.reflections.enabled = false
    renderer.settings.screenSpace.antiAliasing.enabled = true
    renderer.settings.tracedReflections = {enabled: true, resolution: .Half}
    renderer.settings.environmentIntensity = 1

    var scene: Scene
    scene.materials.add(Material{metallic: 0, roughness: 0.27, transmission: 1})
    addSquare(ref scene, 1, 0, 0, Angle.fromDegrees(35).radians)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 96, height: 72})
    defer gpu.destroyTarget(target)
    let camera = frontCamera()

    const History = "glass reflection history"
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(accessOf(ref renderer, History, History, .Sampled) != null)

    renderer.settings.environmentIntensity = 0.35
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(accessOf(ref renderer, History, History, .StorageWrite) != null)
    Swag.require(accessOf(ref renderer, History, History, .Sampled) == null)
    Swag.require(accessOf(ref renderer, History, "glass reflection placements", .Sampled) == null)

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(accessOf(ref renderer, History, History, .Sampled) != null)
}
