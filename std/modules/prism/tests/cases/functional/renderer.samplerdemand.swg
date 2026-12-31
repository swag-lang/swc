#global #[Swag.StrictSafety]
#global private

using Core

// A minified draw using a base-only sampler promotes its shared image when budget permits.
// Switching to a mipmapped variant releases that demand after the base level is evicted.
#test
{
    const TailBytes  = 87_380_u64
    const LevelBytes = 262_144_u64
    let file = writeLevelsFile()
    defer catch File.delete(file.toString())

    var scene = texturedSquare({})
    addImageFile(ref scene, file)
    scene.samplers.add({mipmapFilter: .None})
    scene.textures.add({image: 0, sampler: 1})
    scene.materials[0].setTexture(.BaseColor, {texture: 1})
    scene.materials[0].setTexture(.Emissive, {texture: 0})
    var mipmapped: Material
    mipmapped.setTexture(.BaseColor, {texture: 0})
    scene.materials.add(mipmapped)
    scene.variants.add("mipmapped")
    scene.meshes[0].primitives[0].variants.add({0, 1})

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.setImageMemoryBudget(TailBytes)
    expect renderer.upload(ref scene)
    renderer.setImageStreamingActive(0, true)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))

    let image = streamed(ref renderer, 0)
    let drawable = func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1
    drawViewUntil(ref renderer, ref world, camera, target, TailBytes, drawable)
    Swag.require(image.resident == 1 and image.target == 1)

    let fullBudget = TailBytes + LevelBytes
    renderer.setImageMemoryBudget(fullBudget)
    drawViewUntil(ref renderer, ref world, camera, target, fullBudget, drawable)
    Swag.require(image.resident == 0 and image.target == 0, "the base-only sampler still reads the tail")

    expect renderer.setVariant(ref scene, 0)
    renderer.setImageMemoryBudget(TailBytes)
    drawViewUntil(ref renderer, ref world, camera, target, TailBytes, drawable)
    Swag.require(image.resident == 1 and image.target == 1)

    renderer.setImageMemoryBudget(fullBudget)
    drawViewUntil(ref renderer, ref world, camera, target, fullBudget, drawable)
    Swag.require(image.resident == 1 and image.target == 1, "the mipmapped variant still requests the base level")
}
