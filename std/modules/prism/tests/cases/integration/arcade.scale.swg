#global private

using Gpu.Vulkan

// Reads the number of pixels with more than two frames of filtered emissive light.
func accumulatedEmissivePixels(gpu: IDevice, history: *const EmissiveHistory)->u64
{
    let pixels   = cast(u64, history.size[0]) * history.size[1]
    let bytes    = pixels * EmissiveLighting.PastBytes
    let source   = history.filtered.buffer
    let readback = expect gpu.createBuffer({size: bytes, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)

    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(source, .AnyRead, .CopySource))
    commands.copyBuffer(source, 0, readback, 0, bytes)
    commands.barrier(Barrier.ofBuffer(source, .CopySource, .AnyRead))
    let ticket = expect submitList(gpu, ref commands)
    expect gpu.wait(ticket)
    expect gpu.invalidateBuffer(readback, 0, bytes)
    let mapped      = expect gpu.mapBuffer(readback)
    let words       = cast([*] const u32, mapped.buffer)
    var accumulated = 0_u64
    for pixel in pixels
    {
        // The second word holds radiance B and the sample count as two half floats.
        if (words[pixel * 2 + 1] >> 16) > 0x4000
        {
            accumulated += 1
        }
    }

    return accumulated
}

// Arcade Glow's back wall overflowed the software winding test at 1308 x 770.
// Switching scale in either direction must also keep the emissive sample count.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    if not Upscaler.supports(gpu.features()) or not gpu.features().fragmentInt64Atomics
    {
        reportSkippedCase()
        return
    }

    let scene = expect Scene.load(testFixturePath("arcade-glow.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    renderer.settings.emissiveLights       = true     // Exercise the filtered emissive history explicitly.
    renderer.settings.resolution.dynamic   = false
    renderer.settings.resolution.minScale  = 0.7
    renderer.settings.resolution.maxPixels = 0
    renderer.settings.autoExposure.enabled = false
    renderer.settings.background           = .Color
    Swag.require(renderer.softwareRasterFor(ref renderer.settings))
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 1869, height: 1100})
    defer gpu.destroyTarget(target)

    const Background = Core.Math.Vector4{1, 0, 1, 1}
    renderer.setRenderScale(0.85)
    for _ in 8
    {
        expect renderer.render(ref world, camera, target, Background)
    }

    for scale in [0.70_f32, 0.85, 0.70]
    {
        let last             = renderer.emissiveLighting.current
        let previousSurfaces = renderer.emissiveLighting.history[last].surfaces.buffer
        let previousSize     = renderer.emissiveLighting.history[last].size
        let previousFrame    = renderer.emissiveLighting.frame
        renderer.setRenderScale(scale)
        expect renderer.render(ref world, camera, target, Background)
        let lighting = ref renderer.emissiveLighting
        let current  = ref lighting.history[lighting.current]
        Swag.require(current.size != previousSize and lighting.history[last].surfaces.buffer == previousSurfaces)
        if scale == 0.70
        {
            Swag.require(current.size == [1308, 770])
        }

        Swag.require(lighting.frame == previousFrame + 1)
        Swag.check(accumulatedEmissivePixels(gpu, current) > cast(u64, current.size[0]) * current.size[1] / 4,
                   "changing render scale restarted the filtered emissive light")

        let image = expect Prism.readTarget(gpu, target)
        var holes = 0
        for y in 10
        {
            for x in 24
            {
                let color = image.pixelColor(710 + cast(s32, x) * 20, 260 + cast(s32, y) * 20)
                if color.r > 240 and color.g < 8 and color.b > 240
                {
                    holes += 1
                }
            }
        }

        Swag.check(holes == 0, "the background shows through the back wall")
    }

    renderer.settings.neutralLighting = true
    expect renderer.render(ref world, camera, target, Background)
    Swag.require(renderer.emissiveLighting.frame == 0)
    renderer.settings.neutralLighting = false
    expect renderer.render(ref world, camera, target, Background)
    Swag.require(renderer.emissiveLighting.frame == 1)
}
