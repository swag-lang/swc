#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// The lit mode leaves the settings as they are, whatever the quality level.
#test
{
    for quality in [RenderQuality.Low, .Medium, .High, .UltraHigh]
    {
        var settings: RenderSettings
        settings.setQuality(quality)
        let shown = settings.inMode(.Lit)
        Swag.require(shown.mode == .Lit)
        Swag.require(shown.shadows.enabled == settings.shadows.enabled)
        Swag.require(shown.screenSpace.debugView == settings.screenSpace.debugView)
        Swag.require(shown.resolution.maxPixels == settings.resolution.maxPixels)
    }
}

// The neutral mode changes nothing else, and leaves the settings it
// was called on as they were.
#test
{
    var settings: RenderSettings
    settings.setQuality(.UltraHigh)
    let shown = settings.inMode(.Neutral)
    Swag.require(shown.mode == .Neutral and settings.mode == .Lit)
    Swag.require(shown.shadows.enabled == settings.shadows.enabled)
    Swag.require(shown.resolution.maxPixels == settings.resolution.maxPixels)
}

// The direct light modes keep the lights, their shadows and the exposure, and turn off every other light.
// The textured one keeps the fog and the glow of the lights.
#test
{
    var settings: RenderSettings
    settings.setQuality(.High)
    settings.bloom.intensity = 1
    let textured = settings.inMode(.DirectLight)
    Swag.require(textured.mode == .DirectLight and not textured.globalIllumination.enabled and not textured.screenSpace.occlusion.enabled)
    Swag.require(textured.environmentIntensity == 0 and textured.bloom.intensity == 1 and textured.shadows.enabled == settings.shadows.enabled)
    Swag.require(textured.volumetricFog.enabled == settings.volumetricFog.enabled)

    let shown = settings.inMode(.DirectLightUntextured)
    Swag.require(shown.mode == .DirectLightUntextured and settings.mode == .Lit)
    Swag.require(shown.shadows.enabled == settings.shadows.enabled and shown.autoExposure.enabled == settings.autoExposure.enabled)
    Swag.require(not shown.globalIllumination.enabled and not shown.tracedReflections.enabled and not shown.volumetricFog.enabled)
    Swag.require(not shown.screenSpace.diffuse.enabled and not shown.screenSpace.reflections.enabled and not shown.screenSpace.occlusion.enabled)
    Swag.require(shown.environmentIntensity == 0 and shown.bloom.intensity == 0)
}

// The ambient occlusion mode keeps the occlusion alone: no other term of the lighting stays on,
// but the render size and the upscaling of the quality level hold.
#test
{
    for quality in [RenderQuality.Low, .Medium, .High, .UltraHigh]
    {
        var settings: RenderSettings
        settings.setQuality(quality)
        let shown = settings.inMode(.AmbientOcclusion)
        Swag.require(shown.screenSpace.enabled and shown.screenSpace.occlusion.enabled)
        Swag.require(shown.screenSpace.debugView == .AmbientOcclusion)
        Swag.require(shown.mode == .AmbientOcclusion)
        Swag.require(not shown.shadows.enabled and not shown.globalIllumination.enabled)
        Swag.require(not shown.contactShadows.enabled and not shown.volumetricFog.enabled)
        Swag.require(not shown.tracedReflections.enabled and not shown.solarSky.enabled)
        Swag.require(not shown.screenSpace.reflections.enabled and not shown.screenSpace.diffuse.enabled)
        Swag.require(not shown.autoExposure.enabled and shown.bloom.intensity == 0)
        Swag.require(shown.resolution.maxPixels == settings.resolution.maxPixels)
        Swag.require(shown.resolution.upscaling == settings.resolution.upscaling)
        Swag.require(shown.exposure.scale == settings.exposure.scale)
    }
}

// A mode belongs to the settings it was applied to: two views of one renderer show their own.
#test
{
    var settings: RenderSettings
    settings.setQuality(.High)
    let first  = settings.inMode(.AmbientOcclusion)
    let second = settings.inMode(.Neutral)
    Swag.require(first.screenSpace.debugView == .AmbientOcclusion and second.screenSpace.debugView == .None)
    Swag.require(second.mode == .Neutral and first.mode == .AmbientOcclusion)
    Swag.require(settings.screenSpace.debugView == .None and settings.mode == .Lit)
}

// The overlays mode hides the surfaces and every effect of their lighting, at the same size.
#test
{
    var settings: RenderSettings
    settings.setQuality(.High)
    let shown = settings.inMode(.Overlays)
    Swag.require(shown.mode == .Overlays and settings.mode == .Lit)
    Swag.require(shown.resolution.maxPixels == settings.resolution.maxPixels)
}

// Returns how many draws of meshes the last scene color pass of `device` recorded.
func meshDraws(device: *RecordingDevice)->u32
{
    var count = 0_u32
    let pass  = device.lastPassInto(.Rgba16Float)
    for command in pass.commands where command.kind == .DrawIndexed or command.kind == .DrawIndexedIndirect
    {
        count += 1
    }

    return count
}

// Hidden surfaces draw no mesh, culled on the CPU or on the GPU, and come back with the lit mode.
#test
{
    for culling in [false, true]
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
        renderer.settings.gpuCulling = culling
        let target = expect gpu.createTarget({width: 16, height: 16})
        defer gpu.destroyTarget(target)

        var scene = screenCube()
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        var camera: OrbitCamera
        camera.fit(scene.bounds())

        let lit = renderer.settings
        expect renderer.render(ref world, camera, target, {})
        Swag.require(meshDraws(ref device) != 0)

        renderer.settings = lit.inMode(.Overlays)
        expect renderer.render(ref world, camera, target, {})
        Swag.require(meshDraws(ref device) == 0)

        renderer.settings = lit
        expect renderer.render(ref world, camera, target, {})
        Swag.require(meshDraws(ref device) != 0)
    }
}
