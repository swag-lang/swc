#global private

using Core, Core.Math

// At one pixel per base texel, UV2 reads the same mip as UV0. UV1 and the reciprocal
// stretches read mip four with an isotropic sampler, while the finer level stays in storage.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let file = writeLevelsFile()
    defer catch File.delete(file.toString())
    var scene = textureDemandSquare({magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .Nearest})
    addImageFile(ref scene, file)
    scene.variants.add(["Reciprocal stretch", "Rotated stretch"])
    let primitive = ref scene.meshes[0].primitives[0]
    for angle, index in [0_f32, 90]
    {
        var material = scene.materials[0]
        material.setTexture(.BaseColor, {texture: 0, transform: {rotation: Angle.fromDegrees(angle), scale: {16, 1.0 / 16}}})
        scene.materials.add(material)
        primitive.variants.add({cast(u32, index + 3), cast(u32, index + 4)})
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.exposure = {1}
    expect renderer.upload(ref scene)
    renderer.setImageStreamingActive(0, true)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: LevelsFileSide, height: LevelsFileSide})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{distance: 3, sceneRadius: 2, halfHeight: 1}
    let drawable = func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1

    for pair in [(3_u32, 4_u32), (4_u32, 4_u32), (0_u32, 4_u32), (1_u32, 0_u32), (NoVariant, 0_u32)]
    {
        let (variant, level) = pair
        expect renderer.setVariant(ref scene, variant)
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, drawable)
        let image = streamed(ref renderer, 0)
        let base = level == 0 ? 0_u32 : 1_u32
        Swag.require(image.target == base and image.resident == base)

        let frame = expect Prism.readTarget(gpu, target)
        let pixel = frame.pixelColor(128, 128)
        let color = levelColor(level)
        Swag.require(Math.abs(cast(s32, pixel.r) - color[0]) <= 2 and
                     Math.abs(cast(s32, pixel.g) - color[1]) <= 2 and
                     Math.abs(cast(s32, pixel.b) - color[2]) <= 2,
                     Format.toString("sampled RGB (%, %, %) for the expected mip %", pixel.r, pixel.g, pixel.b, level))
    }
}
