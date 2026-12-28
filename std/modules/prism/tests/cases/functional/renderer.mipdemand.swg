#global private

using Core, Core.Math

// Rotation preserves the footprint axes. The major axis is limited by the device only when
// the authored sampler requests anisotropic filtering.
#test
{
    let file = writeLevelsFile()
    defer catch File.delete(file.toString())
    var scene = texturedSquare({})
    addImageFile(ref scene, file)
    scene.samplers.add({minFilter: .Nearest, mipmapFilter: .Nearest})
    scene.textures.add({image: 0, sampler: 1})
    scene.variants.add(["stretched", "rotated", "isotropic"])

    let primitive = ref scene.meshes[0].primitives[0]
    for variant in 3_u32
    {
        var material = scene.materials[0]
        let rotation = Angle.fromDegrees(variant == 1 ? 90 : 0)
        let mapping = TextureTransform{scale: {16, 1.0 / 16}, rotation}
        material.setTexture(.BaseColor, {texture: variant == 2 ? 1 : 0, transform: mapping})
        scene.materials.add(material)
        primitive.variants.add({variant, variant + 1})
    }

    for cap in [1_f32, 4, 8, 16]
    {
        var device: RecordingDevice
        device.featureSet.maxSamplerAnisotropy = cap
        let gpu: IDevice = ref device
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        let target = expect gpu.createTarget({width: 512, height: 512})
        defer gpu.destroyTarget(target)
        var camera: OrbitCamera
        camera.fit(squareBounds(0))

        var demand = [0_f32, 0, 0, 0]
        for variant, index in [NoVariant, 0, 1, 2]
        {
            expect renderer.setVariant(ref scene, variant)
            expect renderer.render(ref world, camera, target, {})
            demand[index] = streamed(ref renderer, 0).demand
        }

        Swag.require(demand[0] > 0)
        Swag.require(Math.abs(demand[0] - demand[1] - Math.log2(16 / cap)) < 1e-4)
        Swag.require(Math.abs(demand[1] - demand[2]) < 1e-4)
        Swag.require(Math.abs(demand[0] - demand[3] - 4) < 1e-4)
    }

    let skewed = TextureTransform{skew: 2}
    let root = Math.sqrt(2_f32)
    Swag.require(Math.abs(skewed.mipScale(1) - (root + 1)) < 1e-4)
    Swag.require(Math.abs(skewed.mipScale(16) - (root - 1)) < 1e-4)
}
