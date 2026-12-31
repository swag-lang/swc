#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A submerged bed seen from inside the water. A plate above the waterline
// covers the refracting patches without entering the view or changing bed radiance.
#test
{
    const Width  = 72_u32
    const Height = 48_u32

    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                 brdfTableSize: 16, brdfTableSamples: 16})

    var floor = primitiveOf(0)
    addQuad(ref floor, {-6, -0.95, -6}, {0, 0, 12}, {12, 0, 0})
    var plate = primitiveOf(0)
    addQuad(ref plate, {-5, 0.6, -5}, {0, 0, 10}, {10, 0, 0})
    var parts: Array!{Primitive}
    parts.add(#move floor)
    parts.add(#move plate)
    var scene: Scene
    scene.materials.add(Material{baseColor: {0.58, 0.53, 0.45, 1}, unlit: true, doubleSided: true})
    placeMesh(ref scene, #move parts)
    expect renderer.upload(ref scene)

    var world: RenderWorld
    world.extract(ref scene)
    let sun = Vector3{0.22, 0.93, 0.29}.normalized()
    discard world.addLight({kind: .Directional, intensity: 3},
                           Matrix4x4.createLookAt({}, -sun, {0, 1, 0}).inverted())

    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {0, -0.95, 0}, pitch: Angle.fromDegrees(34),
                             distance: 1.15, sceneRadius: 16}
    let absorption = Vector3{0.04, 0.04, 0.04}
    var water: [1] WaterSurface = [{halfSize: {4, 4}, absorption: absorption, scattering: {},
                                    waveHeight: 0, foam: 0, rippleStrength: 1.4}]
    var views: [1] RenderView = [{view: renderer.createView(), camera: camera, target: target,
                                  settings: cpuRenderSettings(), waterBodies: water}]
    views[0].settings.shadows = {enabled: false, atlasSize: 256, cascadeCount: 1, cascadeSize: 256, virtual: {enabled: false}}

    var contrast: [3] u64
    for condition in contrast.count
    {
        views[0].settings.shadows.enabled = condition == 1
        water[0].turbidity = condition == 2 ? 1.8 : 0
        views[0].waterTime = 0
        expect renderer.renderViews(ref world, views)
        Swag.require(livePasses(ref renderer, "water camera medium") == 1)
        let first = expect Prism.readTarget(gpu, target)
        views[0].waterTime = 1.65
        expect renderer.renderViews(ref world, views)
        let later = expect Prism.readTarget(gpu, target)

        for y in 8 until Height - 8
        {
            for x in 8 until Width - 8
            {
                let a = cast(s32, first.pixelColor(x, y).r)
                let b = cast(s32, later.pixelColor(x, y).r)
                contrast[condition] += cast(u64, Math.abs(a - b))
            }
        }
    }

    Swag.require(contrast[0] > 600)
    Swag.require(contrast[1] * 8 < contrast[0])
    Swag.require(contrast[2] * 3 < contrast[0])
}

#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    checkWaterTranslatedCaustics(device)
}
