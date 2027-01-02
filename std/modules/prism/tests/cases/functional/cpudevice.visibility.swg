#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

// Renders `scene` on a CPU device forward, then through the visibility buffer, whose fragment shaders write the
// number of their triangle, and returns the largest difference of a channel. The passes that prove which path drew
// the frame are checked.
func visibilityDifference(scene: *Prism.Scene, softwareRaster: bool)->s32
{
    const Size = 48
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    var renderer = expect Prism.Renderer.create(gpu, {brdfTableSize: 32, brdfTableSamples: 16})
    renderer.settings = cpuRenderSettings()
    expect renderer.upload(scene)
    // Both paths must sample the same mask, including its asynchronously cooked mips.
    while not renderer.isStreamingSettled()
    {
        discard expect renderer.serviceStreaming()
    }
    var world: Prism.RenderWorld
    world.extract(scene)
    var camera: Prism.OrbitCamera
    camera.yaw   = Angle.fromDegrees(25)
    camera.pitch = Angle.fromDegrees(-20)
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)

    var images: [2] Pixel.Image
    for visibility in 2
    {
        renderer.settings.visibilityBuffer = visibility != 0
        renderer.settings.softwareRaster   = softwareRaster
        expect renderer.render(ref world, camera, target, {0, 0, 0.5, 1})
        images[visibility] = expect Prism.readTarget(gpu, target)
        Swag.require(livePasses(ref renderer, "visibility") == visibility)
        Swag.require(livePasses(ref renderer, "visibility raster") == (visibility and softwareRaster ? 1 : 0))
    }

    var largest = 0
    var covered = 0
    let clear   = images[0].pixelColor(0, 0)
    for y in Size
    {
        for x in Size
        {
            let a = images[0].pixelColor(x, y)
            let b = images[1].pixelColor(x, y)
            covered += a.argb != clear.argb ? 1 : 0
            largest = Math.max(largest,
                               Math.abs(cast(s32, a.r) - b.r),
                               Math.max(Math.abs(cast(s32, a.g) - b.g), Math.abs(cast(s32, a.b) - b.b)))
        }
    }

    Swag.require(covered > 200)
    return largest
}

// The resolve finds the triangle of each pixel by the number its fragment read, so its frame is the forward one.
#test
{
    var cube = expect Prism.Scene.load(testFixturePath("cube.glb"))
    Swag.require(visibilityDifference(ref cube, false) <= 1)
}

// An alpha mask tests in the visibility pass itself.
#test
{
    var mask = expect Prism.Scene.load(testFixturePath("transparency-mask.glb"))
    Swag.require(visibilityDifference(ref mask, false) <= 1)
}

// The merge of the triangles rasterized in compute with those of the hardware.
#test
{
    var cube = expect Prism.Scene.load(testFixturePath("cube.glb"))
    Swag.require(visibilityDifference(ref cube, true) <= 1)
}
