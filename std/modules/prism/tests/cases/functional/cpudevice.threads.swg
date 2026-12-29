#global private

using Core, Core.Math, Gpu.Vulkan

// Renders the glTF cube with the screen-space effects, the bloom and the automatic exposure on, which
// run compute passes beside the draws, once with the device on the calling thread and once with
// its draws and dispatches shared between threads: every frame has the same bytes. The exposure adapts
// at once, as its speed follows the time between frames.
#test
{
    var scene    = expect Prism.Scene.load(testFixturePath("cube.glb"))
    var settings = cpuRenderSettings()
    settings.screenSpace.enabled          = true
    settings.autoExposure.enabled         = true
    settings.autoExposure.adaptationSpeed = 0
    settings.bloom.intensity              = 0.5

    // Exposure adapts with the time between frames: apply each change at once, so the frames depend
    // on the scene alone and not on how fast each device draws.
    settings.autoExposure.adaptationSpeed = 0

    var single: Array!{Pixel.Image}
    var shared: Array!{Pixel.Image}
    for mode in 2
    {
        let device = expect Prism.openCpuDevice({checkShaders: testShaderChecks()})
        defer CpuDevice.close(device)
        Swag.require(device.usesThreadPool(), "a device shares its work between threads unless it is told not to")
        device.useThreadPool(mode == 1)
        let gpu: IDevice = device
        expect renderScene(gpu, ref scene, 96, mode == 1 ? ref shared : ref single, ref settings, 2)
    }

    Swag.require(single.count == shared.count)
    for frame in single.count
    {
        Swag.require(single[frame].pixels.count == shared[frame].pixels.count)
        Swag.require(Memory.compare(single[frame].pixels.storage(), shared[frame].pixels.storage(), single[frame].pixels.count) == 0, "the frames differ when the device shares its work between threads")
    }
}
