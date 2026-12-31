#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A smooth surface with a tangent-space normal map keeps its lighting when
// the detailed instance is replaced by a ratio-one proxy.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var scene = texturedSquares(1, {})
    scene.materials[0] = {metallic: 0, roughness: 0.75}
    let texel: [4] u8 = [162, 206, 219, 255]
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, texel))
    scene.materials[0].setTexture(.Normal, {texture: 0})
    let source = ref scene.meshes[0].primitives[0]
    source.normals[0] = Vector3{0.8, 0, 0.6}
    source.normals[3] = source.normals[0]
    source.tangents.add([{0.6, 0, -0.8, 1}, {1, 0, 0, 1}, {1, 0, 0, 1}, {0.6, 0, -0.8, 1}])

    var model = Matrix4x4.createScale({3, 1, 1})
    model.m[1, 0]            = 0.25
    scene.nodes[0].hasMatrix = true
    scene.nodes[0].matrix    = model
    let placements: [1] StreamCellPlacement = [{0, model}]
    let proxy = expect scene.buildHlod(placements, ratio: 1, cook: {enabled: false})
    scene.meshes.add(proxy)

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings.headlight            = 2
    renderer.settings.environmentIntensity = 0
    renderer.settings.solarSky.enabled     = false
    renderer.settings.toneMapper           = .Clamp
    expect renderer.upload(ref scene)

    let target = expect gpu.createTarget({width: 96, height: 48})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    var world: RenderWorld
    world.extract(ref scene)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let detailed = expect Prism.readTarget(gpu, target)

    scene.nodes[0].hasMatrix = false
    scene.nodes[0].mesh      = 1
    var bakedWorld: RenderWorld
    bakedWorld.extract(ref scene)
    expect renderer.render(ref bakedWorld, camera, target, {0, 0, 0, 1})
    let baked = expect Prism.readTarget(gpu, target)

    for x in 34 until 62
    {
        let expected = detailed.pixelColor(x, 24)
        let actual   = baked.pixelColor(x, 24)
        Swag.require(expected.r > 20 and expected.r < 245)
        Swag.check(Math.abs(cast(s32, actual.r) - expected.r) <= 2 and
                   Math.abs(cast(s32, actual.g) - expected.g) <= 2 and
                   Math.abs(cast(s32, actual.b) - expected.b) <= 2,
                   "the HLOD changed normal-mapped lighting")
    }
}
