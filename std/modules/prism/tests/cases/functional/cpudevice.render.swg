#global private

using Core, Core.Math, Gpu.Vulkan

// Builds a scene of one square facing +Z, two units wide, drawn with `material`.
func square(material: Prism.Material)->Prism.Scene
{
    var result:    #returntype
    var primitive: Prism.Primitive
    let corners:   [4] Vector3 = [{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}]
    primitive.positions.add(corners)
    for _ in 4
    {
        primitive.normals.add({0, 0, 1})
    }

    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    primitive.indices.add(indices)
    primitive.material = 0

    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(material)
    result.nodes.add(Prism.Node{mesh: 0})
    result.roots.add(0)
    return result
}

// The renderer draws an unlit square through the CPU device, the same bytes every frame.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    var scene = square(Prism.Material{unlit: true})
    var frames: Array!{Pixel.Image}
    expect renderScene(gpu, ref scene, 32, ref frames)
    let center = frames[0].pixelColor(16, 16)
    Swag.require(center.r == 188 and center.g == 188 and center.b == 188)
    Swag.require(frames[0].pixels.count == frames[2].pixels.count)
    Swag.require(Memory.compare(frames[0].pixels.storage(), frames[2].pixels.storage(), frames[0].pixels.count) == 0)
    Swag.require(Memory.compare(frames[0].pixels.storage(), frames[1].pixels.storage(), frames[0].pixels.count) != 0)
}

// A glTF cube renders through the CPU device at 96 by 96 pixels, twice, with the same bytes.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    var frames: Array!{Pixel.Image}
    expect renderScene(gpu, ref scene, 96, ref frames)
    Swag.require(Memory.compare(frames[0].pixels.storage(), frames[2].pixels.storage(), frames[0].pixels.count) == 0)
    let hash = Hash.hashBytes32(frames[0].pixels.toSlice())
    Console.println(Format.toString("cube hash %", hash))
    let center = frames[0].pixelColor(48, 48)
    Console.println(Format.toString("center % % % %", center.r, center.g, center.b, center.a))
}

// Returns the color at the center of a white square under a red decal, in neutral lighting.
func colorUnderDecal(gpu: IDevice, opacity: u8, receives: bool)->Pixel.Color
{
    var scene = square(Prism.Material{ignoresDecals: not receives})
    let texel: [4] u8 = [opacity, opacity, opacity, 255]
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, texel))
    scene.samplers.add(Prism.Sampler{})
    scene.textures.add(Prism.Texture{image: 0, sampler: 0})

    var paint = Prism.Material{alphaMode: .Blend, baseColor: {1, 0, 0, 1}}
    paint.setTexture(.Opacity, {texture: 0})
    scene.materials.add(paint)
    scene.decals.add({boxToWorld: Matrix4x4.createScale({2, 2, 2}), material: 1})

    var settings = cpuRenderSettings()
    settings.neutralLighting = true
    var frames: Array!{Pixel.Image}
    expect renderScene(gpu, ref scene, 32, ref frames, ref settings, 1)
    return frames[0].pixelColor(16, 16)
}

// Neutral lighting shows the decals of the scene, through their opacity map, on the materials that accept them.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let shown   = colorUnderDecal(gpu, 255, receives: true)
    let clear   = colorUnderDecal(gpu, 0, receives: true)
    let refused = colorUnderDecal(gpu, 255, receives: false)
    Swag.require(shown.r > shown.g + 60, "the decal is missing")
    Swag.require(clear.r == clear.g and clear.g == clear.b, "the opacity map is ignored")
    Swag.require(refused.r == clear.r and refused.g == clear.g, "the material still shows the decal")
}
