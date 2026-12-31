#global #[Swag.StrictSafety]
#global private

using Core.Math

// The batched opaque draws stay ordered beneath blended and transmissive
// surfaces. Their original instance addresses still identify picked surfaces.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    const Size = 56_u32
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene = screenCube()
    scene.nodes[0].translation = {0, 0, -1.2}
    scene.materials[0] = Material{unlit: true, baseColor: {0.5, 0.3, 0.8, 1}}
    scene.materials.add(Material{baseColor: {0.8, 0.5, 0.4, 0.4}, alphaMode: .Blend})
    scene.materials.add(Material{baseColor: {0.6, 0.85, 0.6, 1}, metallic: 0, roughness: 0, transmission: 1})
    addSquare(ref scene, 0.85, 0.24, 1)
    addSquare(ref scene, 0.55, 0.48, 2)
    expect renderer.upload(ref scene)

    var world: RenderWorld
    world.extract(ref scene)
    for index in 4096
    {
        let scale = Matrix4x4.createScale({(index & 1) ? -0.035 : 0.035, 0.035, 0.035})
        let at = Vector3{cast(f32, index % 64) * 0.036 - 1.15,
                         cast(f32, index / 64) * 0.036 - 1.15, -1}
        discard world.add(0, scale.multiplied(Matrix4x4.createTranslation(at)))
    }

    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)
    let camera = frontCamera()
    renderer.settings = RenderSettings{neutralLighting: true, toneMapper: .Clamp, samples: 1,
                                       drawsPerList: 0, balanceLists: false}
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let reference = expect readTarget(gpu, target)
    let first = expect renderer.pickPixel(ref world, camera, Size, Size, Size / 2, Size / 2)

    renderer.settings.drawsPerList = 256
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.recordedDraws.opaqueRuns.count == 3)
    let actual = expect readTarget(gpu, target)
    let second = expect renderer.pickPixel(ref world, camera, Size, Size, Size / 2, Size / 2)
    let color = actual.pixelColor(cast(s32, Size / 2), cast(s32, Size / 2))
    Swag.require(color.r or color.g or color.b)
    Swag.require(countDifferent(reference, actual) == 0)
    Swag.require(first.isValid() and first.instance == second.instance and first.depth == second.depth)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
