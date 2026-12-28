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
