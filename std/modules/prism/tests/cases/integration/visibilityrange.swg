#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

func decodedSize(renderer: *const Renderer)->u64
{
    for resource in renderer.graph.resources where resource.name == "visibility decoded"
    {
        return resource.bufferDesc.size
    }

    return 0
}

// Compare a visibility resolve with a binding limit that excludes its 16-byte pixel records.
#[Swag.TestTag("integration.renderer.vulkan.visibilityrange")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().primitiveIds
    {
        reportSkippedCase()
        return
    }

    var renderer = studioRenderer(gpu)
    renderer.settings.samples = 1
    renderer.settings.visibilityBuffer = true
    renderer.settings.gpuCulling = false
    var scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    const Width  = 257_u32
    const Height = 257_u32
    const Limit  = 1024_u64 * 1024
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    let clear = Vector4{0.02, 0.02, 0.03, 1}
    expect renderer.render(ref world, camera, target, clear)
    let wide = expect Prism.readTarget(gpu, target)
    Swag.require(decodedSize(ref renderer) == cast(u64, Width) * Height * 16)
    Swag.require(wide.pixelColor(Width / 2, Height / 2).argb != wide.pixelColor(0, 0).argb)

    let previousLimit = gpu.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, Math.min(previousLimit, Limit))
    defer Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)
    expect renderer.render(ref world, camera, target, clear)
    let compact = expect Prism.readTarget(gpu, target)
    Swag.require(decodedSize(ref renderer) == cast(u64, Width) * Height * 12,
                 "the visibility resolve did not fit below the descriptor ceiling")
    Swag.require(Slice.equals(wide.pixels.toSlice(), compact.pixels.toSlice()))

    let tooWide = expect gpu.createTarget({width: 384, height: Height})
    defer gpu.destroyTarget(tooWide)
    expect renderer.render(ref world, camera, tooWide, clear)
    Swag.require(decodedSize(ref renderer) == 0)

    expect renderer.render(ref world, camera, target, clear)
    let recovered = expect Prism.readTarget(gpu, target)
    Swag.require(decodedSize(ref renderer) == cast(u64, Width) * Height * 12)
    Swag.require(Slice.equals(wide.pixels.toSlice(), recovered.pixels.toSlice()))
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
