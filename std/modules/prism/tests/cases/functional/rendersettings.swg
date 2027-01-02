#global #[Swag.StrictSafety]
#global private

using Core.Math

// The quality presets preserve both indirect-lighting paths even when reducing their budgets.
#test
{
    var settings: RenderSettings
    for quality in [RenderQuality.UltraHigh, .Low, .Medium, .High]
    {
        settings.setQuality(quality)
        Swag.require(settings.globalIllumination.enabled and settings.globalIllumination.rayBudget > 0)
        Swag.require(settings.screenSpace.enabled and settings.screenSpace.diffuse.enabled)
        Swag.require(settings.screenSpace.diffuse.finalGather == (quality == .Low ? FinalGatherMode.Off : .Adaptive))
        Swag.require(settings.screenSpace.diffuse.probeSpacing == (quality == .UltraHigh ? 16_u32 : 32))
        Swag.require(settings.screenSpace.occlusion.enabled == (quality != .Low))
        Swag.require(settings.bloom.intensity == 0.025 and settings.autoExposure.enabled)
        Swag.require(settings.toneMapper == .PbrNeutral and settings.autoExposure.localStrength == 0.125)
        Swag.require(not settings.contactShadows.enabled)
        Swag.require(settings.volumetricFog.enabled)
    }
}

// The quality presets use indirect illumination for emissive surfaces and trace opaque
// reflections in the two top levels. Every level enables dynamic resolution.
#test
{
    for quality in [RenderQuality.Low, .Medium, .High, .UltraHigh]
    {
        var settings: RenderSettings
        settings.setQuality(quality)
        let advanced = quality == .High or quality == .UltraHigh
        Swag.require(settings.volumetricFog.enabled and settings.volumetricFog.density == 0, "fog is enabled, and the world supplies the medium")
        Swag.require(not settings.emissiveLights)
        Swag.require(settings.gpuLightClusters and settings.gpuCulling)
        Swag.require(settings.tracedReflections.enabled == advanced)
        Swag.require(not settings.tracedReflections.frontLayer)
        Swag.require(settings.screenSpace.reflections.enabled == (quality != .Low))
        Swag.require(settings.screenSpace.reflections.iterations == (advanced ? 50 : 16))
        if advanced
        {
            let ultra = quality == .UltraHigh
            Swag.require(settings.tracedReflections.maxRoughness == 0.4)
            Swag.require(settings.tracedReflections.roughnessFade == 0.1)
            Swag.require(settings.tracedReflections.samples == (ultra ? 5 : 3))
            Swag.require(settings.tracedReflections.minWeight == (ultra ? 0 : 1))
            Swag.require(settings.screenSpace.reflections.thickness == 0.005)
        }

        Swag.require((settings.tracedReflections.resolution == .Full) == (quality == .UltraHigh))
        Swag.require(settings.screenSpace.antiAliasing.enabled == (quality != .Low))
        Swag.require(settings.resolution.isAdaptive(), "every level leaves room to adapt to the frame time")
        Swag.require(not settings.shadows.traced.enabled, "no level traces the sun shadow")
        Swag.require(settings.visibilityBuffer == (quality != .Low) and settings.softwareRaster == advanced)
        Swag.require(settings.samples == 1, "no level multisamples a scene that the temporal passes smooth")
        Swag.require(not settings.meshShaders and settings.shadowMeshShaders == advanced)
        Swag.require((settings.levelOfDetail.meshError == 1) == advanced and (settings.levelOfDetail.shadowError == 1) == advanced)
        Swag.require((settings.textures.maxAnisotropy == 16) == advanced and (settings.textures.mipBias == 0) == (quality != .Low))
    }
}

// The reference level shows the direct light of the scene and the camera alone: nothing keeps a
// history, nothing reads the clock, nothing takes a path the CPU does not.
#test
{
    var settings: RenderSettings
    settings.setQuality(.Reference)
    requireReferenceSettings(settings)
    Swag.require(settings.shadows.enabled and not settings.contactShadows.enabled, "the reference level keeps shadow maps")
}

// It holds whatever the level, and the other settings, were before it.
#test
{
    for previous in [RenderQuality.Low, .Medium, .High, .UltraHigh, .Reference]
    {
        var settings: RenderSettings
        settings.shadows.traced.enabled      = true
        settings.visibilityBuffer            = true
        settings.softwareRaster              = true
        settings.meshShaders                 = true
        settings.shadowMeshShaders           = true
        settings.screenSpace.diffuse.enabled = true
        settings.setQuality(previous)
        settings.setQuality(.Reference)
        requireReferenceSettings(settings)
        Swag.require(settings.resolution.minScale == 1 and settings.resolution.maxScale == 1)

        var fresh: RenderSettings
        fresh.setQuality(.Reference)
        Swag.require(settings.samples == fresh.samples)
        Swag.require(settings.resolution.maxPixels == fresh.resolution.maxPixels)
        Swag.require(settings.shadows.localViews == fresh.shadows.localViews and settings.shadows.atlasSize == fresh.shadows.atlasSize)
        Swag.require(settings.screenSpace.reflections.iterations == fresh.screenSpace.reflections.iterations)
        Swag.require(settings.globalIllumination.rayBudget == fresh.globalIllumination.rayBudget)
        Swag.require(settings.volumetricFog.slices == fresh.volumetricFog.slices)
    }
}

// The frame rate and the choice to adapt to it belong to the caller: no level changes them.
#test
{
    var settings: RenderSettings
    Swag.require(settings.targetFps == 30 and Core.Math.isEqualEpsilon(settings.targetMs(), 33.3333, 1e-3))
    Swag.require(settings.resolution.dynamic and not settings.resolution.isAdaptive(), "the size is fixed until a level gives it room")

    settings.targetFps          = 60
    settings.resolution.dynamic = false
    for quality in [RenderQuality.Low, .Medium, .High, .UltraHigh, .Reference]
    {
        settings.setQuality(quality)
        Swag.require(settings.targetFps == 60 and not settings.resolution.dynamic)
        Swag.require(not settings.resolution.isAdaptive())
    }

    settings.targetFps = 0
    Swag.require(settings.targetMs() == 0, "no target has no frame time")
}

// Reference leaves the exposure and the background to the caller, as every level does, and the
// lighting choices of the scene: the sky, the headlight, the tone mapper.
#test
{
    var settings: RenderSettings
    settings.exposure.scale = 3
    settings.headlight      = 2
    settings.solarSky.hour  = 9
    settings.toneMapper     = .Agx
    settings.background     = .Environment
    settings.setQuality(.Reference)
    Swag.require(settings.exposure.scale == 3 and settings.headlight == 2 and settings.solarSky.hour == 9)
    Swag.require(settings.toneMapper == .Agx and settings.background == .Environment)
}

// The fog costs a frame only where there is a medium to integrate: a density above zero, or a fog
// volume of the world.
#test
{
    var fog: VolumetricFogSettings
    Swag.require(not fog.hasMedium(0) and not fog.hasMedium(3), "a disabled fog has no medium")
    fog.enabled = true
    Swag.require(not fog.hasMedium(0), "an enabled fog with no density and no volume has none")
    Swag.require(fog.hasMedium(1))
    fog.density = 0.02
    Swag.require(fog.hasMedium(0) and fog.hasMedium(2))
    fog.enabled = false
    Swag.require(not fog.hasMedium(2))
}

// Every transition has the same budgets as a fresh preset, including the values
// the temporal upscaler and diagnostic views use when native effects are off.
#test
{
    let presets        = [RenderQuality.Low, .Medium, .High, .UltraHigh]
    let widths         = [960_u32, 1280, 1920, 2560]
    let floors         = [0.5_f32, 0.6, 0.5, 0.6]
    let fogTiles       = [16_u32, 16, 16, 8]
    let fogSlices      = [32_u32, 48, 64, 128]
    let fogLights      = [0_u32, 4, 8, 16]
    let reflectionTaps = [1_u32, 1, 3, 5]
    let previousLevels = [RenderQuality.Low, .Medium, .High, .UltraHigh, .Reference]
    for previous in previousLevels
    {
        for quality, index in presets
        {
            var settings: RenderSettings
            settings.setQuality(previous)
            settings.setQuality(quality)
            let screen  = settings.screenSpace
            let samples = 1_u32 << cast(u32, index)
            Swag.require(settings.resolution.isAdaptive(), "every level leaves room to adapt, whatever the level before")
            Swag.require(Core.Math.isEqualEpsilon(settings.resolution.minScale, floors[index], 1e-5) and settings.resolution.maxScale == 1,
                         Core.Format.toString("preset % has scale bounds % to %", quality, settings.resolution.minScale, settings.resolution.maxScale))
            Swag.require(settings.resolution.maxPixels == widths[index] * widths[index] / 16 * 9)
            Swag.require(settings.samples == 1 and screen.diffuse.samples == samples)
            let gi = settings.globalIllumination
            Swag.require(gi.raysPerProbe == (index >= 2 ? 128 : 64))
            Swag.require(gi.rayBudget == gi.raysPerProbe * 256 * samples)
            Swag.require(screen.antiAliasing.clipGamma == (quality == .UltraHigh ? 0.8_f32 : 1))
            Swag.require(screen.reflections.samples == reflectionTaps[index])
            Swag.require((screen.reflections.resolution == .Full) == (quality == .UltraHigh))
            Swag.require((screen.occlusion.resolution == .Full) == (quality == .UltraHigh))
            Swag.require((screen.diffuse.resolution == .Full) == (index >= 2))
            Swag.require((settings.contactShadows.resolution == .Full) == (quality == .UltraHigh))
            Swag.require(settings.shadows.enabled == (quality != .Low))
            Swag.require(settings.shadows.softShadows, "a shadow of a sized light is sharp")
            Swag.require(settings.volumetricFog.enabled)
            Swag.require(settings.volumetricFog.tileSize == fogTiles[index])
            Swag.require(settings.volumetricFog.slices == fogSlices[index])
            Swag.require(settings.volumetricFog.localLights == fogLights[index])
            Swag.require(settings.volumetricFog.localShadows == (quality != .Low))
            Swag.require((settings.volumetricFog.noiseStrength > 0) == (quality != .Low))
            Swag.require(settings.visibilityBuffer == (quality != .Low) and settings.softwareRaster == (index >= 2))
            Swag.require(not settings.meshShaders and settings.shadowMeshShaders == (index >= 2))
        }
    }
}

// Leaving `High` for `Low` gives back the forward path, and coming back restores
// the single-sampled visibility path, whatever a caller changed in between.
#test
{
    var settings: RenderSettings
    settings.setQuality(.High)
    settings.setQuality(.Low)
    Swag.require(settings.samples == 1)
    Swag.require(not settings.visibilityBuffer and
                 not settings.softwareRaster and
                 not settings.meshShaders and
                 not settings.shadowMeshShaders)

    settings.samples = 4
    settings.visibilityBuffer = true
    settings.setQuality(.High)
    Swag.require(settings.samples == 1)
    Swag.require(settings.visibilityBuffer and settings.softwareRaster and settings.shadowMeshShaders)

    settings.shadowMeshShaders = false
    settings.setQuality(.UltraHigh)
    Swag.require(settings.samples == 1 and settings.shadowMeshShaders)
}

// Returns the number of live passes named `name` in a frame of `scene` drawn by `renderer`.
func framePasses(renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, name: string)->u32
{
    expect renderer.render(world, camera, target, {0, 0, 0, 1})
    return livePasses(renderer, name)
}

// `High` keeps its settings on a device without the features of the visibility path, and each
// frame takes the path its device can draw: the visibility buffer and its software raster, the
// visibility buffer alone without 64-bit atomics, the forward pass without the triangle index of
// a fragment. The same renderer comes back to the visibility path once the device can draw it,
// and a multisampled frame draws through the forward pass.
#test
{
    var device: RecordingDevice
    device.featureSet.primitiveIds         = true
    device.featureSet.fragmentInt64Atomics = true
    device.featureSet.maxColorImages       = 3     // Keep visibility in its own pass while exercising the raster choices.
    let gpu: IDevice = ref device
    var renderer     = expect Renderer.create(gpu, {quality: .High, cook: {enabled: false}})
    var scene        = gridScene(3, 3)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    discard camera.fitScene(ref scene)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    Swag.require(framePasses(ref renderer, ref world, camera, target, "visibility") == 1)
    Swag.require(livePasses(ref renderer, "visibility raster") == 1)

    device.featureSet.fragmentInt64Atomics = false
    Swag.require(framePasses(ref renderer, ref world, camera, target, "visibility") == 1)
    Swag.require(livePasses(ref renderer, "visibility raster") == 0, "a device without 64-bit atomics rasterizes in software")

    device.featureSet.primitiveIds = false
    Swag.require(framePasses(ref renderer, ref world, camera, target, "visibility") == 0, "a device without triangle indices uses forward rendering")
    Swag.require(livePasses(ref renderer, "visibility raster") == 0 and livePasses(ref renderer, "forward") == 1)
    Swag.require(renderer.settings.visibilityBuffer and
                 renderer.settings.softwareRaster and
                 renderer.settings.shadowMeshShaders)

    device.featureSet.primitiveIds         = true
    device.featureSet.fragmentInt64Atomics = true
    Swag.require(framePasses(ref renderer, ref world, camera, target, "visibility") == 1)
    Swag.require(livePasses(ref renderer, "visibility raster") == 1)

    renderer.settings.samples = 4
    Swag.require(framePasses(ref renderer, ref world, camera, target, "visibility") == 0, "a multisampled frame uses forward rendering")
    Swag.require(livePasses(ref renderer, "visibility raster") == 0 and livePasses(ref renderer, "forward") == 1)
}

// A frame at native size uses only the preset's native AA. Below native
// resolution a single temporal reconstruction replaces it at every tier.
#test
{
    for quality in [RenderQuality.Low, .Medium, .High, .UltraHigh]
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu, {quality: .Reference})
        var world: RenderWorld
        renderer.settings.setQuality(quality)
        renderer.settings.resolution.dynamic = false
        renderScreenSpace(ref device, ref renderer, 2, 64, 48, ref world)
        Swag.require(livePasses(ref renderer, "anti-aliasing") == (quality == .Low ? 0 : 1))
        Swag.require(livePasses(ref renderer, "temporal upscale") == 0)
        Swag.require(livePasses(ref renderer, "diffuse trace") == (quality == .Low ? 1 : 0))
        Swag.require(livePasses(ref renderer, "adaptive final gather") == (quality == .Low ? 0 : 1))
        Swag.require(livePasses(ref renderer, "reflection trace") == (quality == .Medium ? 1 : 0))
        Swag.require(livePasses(ref renderer, "ambient occlusion") == (quality == .Low ? 0 : 1))
        Swag.require(livePasses(ref renderer, "volumetric fog") == 0)
        Swag.require(livePasses(ref renderer, "volumetric fog composite") == 0)

        renderer.settings.resolution.maxScale = 0.5
        renderScreenSpace(ref device, ref renderer, 2, 64, 48, ref world)
        Swag.require(livePasses(ref renderer, "anti-aliasing") == 0)
        Swag.require(livePasses(ref renderer, "temporal upscale") == 1)
        Swag.require(livePasses(ref renderer, "sharpen") == 1)
    }
}

// A level's fog is enabled yet absent from the frame until the world holds a medium: a density in
// the settings, or a fog volume.
#test
{
    for quality in [RenderQuality.Low, .Medium, .High, .UltraHigh]
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu, {quality: quality})
        var world: RenderWorld
        Swag.require(renderer.settings.volumetricFog.enabled)
        renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)
        Swag.require(livePasses(ref renderer, "volumetric fog column depth") == 0, "no medium, no fog")
        Swag.require(livePasses(ref renderer, "volumetric fog composite") == 0)

        renderer.settings.volumetricFog.density = 0.02
        renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)
        Swag.require(livePasses(ref renderer, "volumetric fog column depth") == 1, "a density is a medium")
        Swag.require(livePasses(ref renderer, "volumetric fog composite") == 1)
    }
}

// A fog volume of the world is a medium too, and the same enabled settings draw it.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Medium})
    let scene           = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(livePasses(ref renderer, "volumetric fog column depth") == 0)

    discard world.addFogVolume(FogVolume{density: 0.2}, Matrix4x4.createIdentity())
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(livePasses(ref renderer, "volumetric fog column depth") == 1)
}

// Equidistant volumes use their world slot to break ties before the fixed upload budget cuts
// them off, so a change of platform or sort implementation selects the same volumes.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Medium})
    let scene           = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)

    for i in 33
    {
        discard world.addFogVolume(FogVolume{density: cast(f32, i + 1)}, Matrix4x4.createIdentity())
    }

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(((renderer.screenSpace.fogFrame.inject.slices >> 16) & 255) == MaxFogVolumes)
    for i in MaxFogVolumes
    {
        Swag.require(renderer.screenSpace.fogVolumeTexels[i * FogVolumeTexels + 3].x == cast(f32, i + 1))
    }
}

// Volumes beside the camera reach no cell of the fog: they leave the upload budget to a farther one
// in view.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Medium})
    renderer.settings.volumetricFog.maxDistance = 100
    let scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)

    let eye     = camera.position()
    let forward = (camera.target - eye).normalized()
    let side    = forward.cross({0, 1, 0}).normalized()
    for i in MaxFogVolumes
    {
        discard world.addFogVolume(FogVolume{density: 1}, Matrix4x4.createTranslation(eye + side * (i % 2 ? 20 : -20)))
    }

    discard world.addFogVolume(FogVolume{density: 7}, Matrix4x4.createTranslation(eye + forward * 40))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.screenSpace.fogVolumeTexels.count == FogVolumeTexels)
    Swag.require(renderer.screenSpace.fogVolumeTexels[3].x == 7)
}

// Matches the sorted reference when thousands of candidates compete for a 32-volume upload.
#[Swag.TestTag("stress")]
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Medium})
    renderer.settings.volumetricFog.maxDistance = 300
    let scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)
    let eye     = camera.position()
    let forward = (camera.target - eye).normalized()
    let side    = forward.cross({0, 1, 0}).normalized()
    var handles: Core.Array!{FogVolumeHandle}
    const Count = 4096_u32
    const Moved = 3_u32
    for index in Count
    {
        let rank = (index * 97) % 257 + 4
        let position = eye + forward * rank + side * (index & 3 ? 0 : 1000)
        handles.add(world.addFogVolume({density: cast(f32, index + 1)}, Matrix4x4.createTranslation(position)))
    }

    var removed = Swag.U32.Max
    for changed in [false, true]
    {
        if changed
        {
            world.removeFogVolume(handles[removed])
            world.setFogVolumeTransform(handles[Moved], Matrix4x4.createTranslation(eye + forward * 2))
        }

        var expected: Core.Array!{u64}
        for index in Count where index & 3 and index != removed
        {
            let rank = changed and index == Moved ? 2 : (index * 97) % 257 + 4
            expected.add(cast(u64, rank) << 32 | index)
        }

        expected.sort()
        removed = cast(u32, expected[0] & Swag.U32.Max)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let actual = renderer.screenSpace.fogVolumeTexels.toSlice()
        Swag.require(((renderer.screenSpace.fogFrame.inject.slices >> 16) & 255) == MaxFogVolumes)
        for index in MaxFogVolumes
        {
            let slot = cast(u32, expected[index] & Swag.U32.Max)
            Swag.require(actual[index * FogVolumeTexels + 3].x == cast(f32, slot + 1))
        }
    }
}

// A fog that ends before the near plane keeps a range past it: a volume without depth would sample
// its slices at undefined coordinates.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Medium})
    renderer.settings.volumetricFog.density     = 0.02
    renderer.settings.volumetricFog.maxDistance = 10
    let scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)

    let far = OrbitCamera{distance: 50, sceneRadius: 1}
    expect renderer.render(ref world, far, target, {0, 0, 0, 1})
    let nearPlane = far.depthRange().nearPlane
    Swag.require(nearPlane > 10 and renderer.screenSpace.fogFrame.far > nearPlane)

    expect renderer.render(ref world, OrbitCamera{distance: 5, sceneRadius: 1}, target, {0, 0, 0, 1})
    Swag.require(renderer.screenSpace.fogFrame.far == 10)
}

// A renderer starts at `High`; a renderer made for comparing frames, and a thumbnail one, start at
// `Reference`.
#test
{
    var device:   RecordingDevice
    let gpu:      IDevice = ref device
    var standard = expect Renderer.create(gpu)
    var expected: RenderSettings
    expected.setQuality(.High)
    Swag.require(standard.settings.globalIllumination.enabled == expected.globalIllumination.enabled)
    Swag.require(standard.settings.tracedReflections.enabled and standard.settings.volumetricFog.enabled)
    Swag.require(standard.settings.samples == expected.samples and standard.settings.bloom.intensity == expected.bloom.intensity)

    var reference = expect Renderer.create(gpu, {quality: .Reference})
    requireReferenceSettings(reference.settings)

    var thumbnail = expect Renderer.create(gpu, {mode: .Thumbnail})
    requireReferenceSettings(thumbnail.settings)
    Swag.require(thumbnail.settings.samples == 1 and thumbnail.settings.headlight == 1)
}

// Stops the test where `settings` keep a history, read the clock or take a GPU-only path, which
// a reference frame does not.
func requireReferenceSettings(settings: RenderSettings)
{
    Swag.require(not settings.screenSpace.enabled and not settings.screenSpace.diffuse.enabled)
    Swag.require(settings.screenSpace.diffuse.finalGather == .Off)
    Swag.require(not settings.screenSpace.antiAliasing.enabled)
    Swag.require(not settings.globalIllumination.enabled)
    Swag.require(not settings.tracedReflections.enabled and not settings.shadows.traced.enabled)
    Swag.require(not settings.autoExposure.enabled and settings.bloom.intensity == 0)
    Swag.require(not settings.resolution.isAdaptive() and settings.resolution.sharpness == 0)
    Swag.require(not settings.volumetricFog.enabled and not settings.emissiveLights)
    Swag.require(not settings.gpuLightClusters and not settings.gpuCulling)
    Swag.require(not settings.visibilityBuffer and
                 not settings.softwareRaster and
                 not settings.meshShaders and
                 not settings.shadowMeshShaders)
}

// The fog grid reserves the full volume and column textures, including optional resources.
#test
{
    const MiB = 1024_u64 * 1024
    var settings = VolumetricFogSettings{tileSize: 8, slices: 128}
    for scale in [1_u32, 2]
    {
        let layout = FogGridLayout.fit(3840 * scale, 2160 * scale, settings, 0)
        Swag.require(layout.tile == 11 * scale and layout.slices == 128)
        Swag.require(layout.columns == 350 and layout.rows == 197)
        let bytes = cast(u64, layout.columns) * layout.rows * (128 * 28 + 8)
        Swag.require(bytes <= 256 * MiB)
        Swag.require(bytes * 10 < 480_u64 * 270 * (128 * 28 + 8) * 7)
    }

    let hd = FogGridLayout.fit(1920, 1080, settings, 0)
    Swag.require(hd.tile == 8 and hd.columns == 240 and hd.rows == 135)
    settings.tileSize = 16
    settings.slices   = 64
    let high = FogGridLayout.fit(3840, 2160, settings, 0)
    Swag.require(high.tile == 16 and high.slices == 64)

    settings.gridMemoryBudget = 1
    let column = FogGridLayout.fit(3840, 2160, settings, 0)
    Swag.require(column.columns == 1 and column.rows == 1 and column.slices == 64)
}

// A scale change must leave headroom before restoring a tile that just exceeded the budget.
#test
{
    let settings = VolumetricFogSettings{tileSize: 8, slices: 16, gridMemoryBudget: 256 * (16 * 28 + 4)}
    let enlarged = FogGridLayout.fit(129, 128, settings, 8)
    Swag.require(enlarged.tile == 9)
    let nearLimit = FogGridLayout.fit(128, 128, settings, enlarged.tile)
    Swag.require(nearLimit.tile == 9)
    let room = FogGridLayout.fit(120, 120, settings, nearLimit.tile)
    Swag.require(room.tile == 8)
    Swag.require(FogGridLayout.fit(128, 128, settings, room.tile).tile == 8)
}
