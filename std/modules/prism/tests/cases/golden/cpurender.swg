#global private

using Core, Core.Math, Prism.Vulkan

// The glTF cube, rendered by the renderer on the CPU device at 96 by 96 pixels with one sample and
// the cheapest settings, is the same on every host: the device opens no GPU. The image is exact.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuGoldenDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    var frames: Array!{Pixel.Image}
    expect renderScene(gpu, ref scene, 96, ref frames)

    // Rendering the same frame again gives the same bytes.
    Swag.require(Memory.compare(frames[0].pixels.storage(), frames[2].pixels.storage(), frames[0].pixels.count) == 0)
    Pixel.Testing.assertImageGolden(ref frames[0], "cpu/cube")
}
