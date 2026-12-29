#global private

using Core, Core.Math

// Use a fresh view each time so that the fog samples the same positions inside its cells.
func fogFrame(gpu: IDevice, scene: *const Scene, localLights: u32)->Pixel.Image fail
{
    var renderer = try Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                            brdfTableSize: 8, brdfTableSamples: 4})
    var settings = lightingSettings()
    settings.headlight                         = 0
    settings.shadows.enabled                   = false
    settings.screenSpace.enabled               = true
    settings.screenSpace.occlusion.enabled     = false
    settings.screenSpace.diffuse.enabled       = false
    settings.screenSpace.reflections.enabled   = false
    settings.screenSpace.antiAliasing.enabled  = false
    settings.volumetricFog = {enabled: true, density: 0.15, heightFalloff: 0, ambient: 0,
                              noiseStrength: 0, maxDistance: 12, horizon: 0, slices: 16,
                              tileSize: 8, temporalBlend: 1, localLights: localLights}
    return try renderImage(gpu, ref renderer, scene, lightingCamera(), settings, size: 33, frames: 1)
}

// A lamp that only lights surfaces must leave the cell's one scattered-light slot free.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    let place   = Matrix4x4.createTranslation({1.2, 1.4, 0.6})
    let surface = Light{kind: .Point, intensity: 1, range: 8, scatteringScale: 0}
    let medium  = Light{kind: .Point, intensity: 15, range: 8}
    var scene = lightingScene([surface, medium], [place, place])
    let dark = expect fogFrame(gpu, ref scene, 0)
    let surfaceFirst = expect fogFrame(gpu, ref scene, 1)
    Swag.require(differ(ref dark, ref surfaceFirst), "a surface-only light consumes the fog light budget")

    scene.lights[0] = medium
    scene.lights[1] = surface
    let mediumFirst = expect fogFrame(gpu, ref scene, 1)
    Swag.require(mediumFirst.pixels.toSlice() == surfaceFirst.pixels.toSlice())
}

// A strong lamp in an overflowing cluster can take the last slot of a fog cell.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    let place = Matrix4x4.createTranslation({1.2, 1.4, 0.6})
    let fill  = Light{kind: .Point, color: {0.25, 0.62, 1}, intensity: 1, range: 8}
    let beam  = Light{kind: .Point, color: {1, 0.64, 0.31}, intensity: 20, range: 8}
    var lights: [9] Light
    var places: [9] Matrix4x4
    for i in lights.count
    {
        lights[i] = fill
        places[i] = place
    }

    lights[8] = beam
    var scene = lightingScene(lights, places)
    scene.lights[7].scatteringScale = 0
    let reference = expect fogFrame(gpu, ref scene, 8)
    scene.lights[8].scatteringScale = 0
    let muted = expect fogFrame(gpu, ref scene, 8)
    Swag.require(differ(ref reference, ref muted), "the strong light must reach the fog")

    scene.lights[7] = fill
    for index in [8, 0]
    {
        scene.lights[index]     = beam
        scene.lights[8 - index] = fill
        let actual = expect fogFrame(gpu, ref scene, 8)
        for sample, i in actual.pixels
        {
            Swag.require(Math.abs(cast(s32, sample) - cast(s32, reference.pixels[i])) <= 1,
                         "the strong fog source must survive either light order")
        }
    }

    Swag.require(device.stats().stateMismatches == 0)
}

// Fog uses every admitted directional light in the same order even when dimmer ones come first.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    let sources: [4] Light = [{kind: .Directional, intensity: 4, color: {1, 0.4, 0.4}},
                             {kind: .Directional, intensity: 3, color: {0.4, 1, 0.4}},
                             {kind: .Directional, intensity: 2, color: {0.4, 0.4, 1}},
                             {kind: .Directional, intensity: 1.5, color: {1, 1, 0.5}}]
    let bearings = [lightAt({1, 3, 0}, {}), lightAt({0, 3, 1}, {}),
                    lightAt({-1, 3, 0}, {}), lightAt({0, 3, -1}, {})]
    var four = lightingScene(sources, bearings)
    let expected = expect fogFrame(gpu, ref four, 0)

    var lights: [16] Light
    var places: [16] Matrix4x4
    for i in 12
    {
        lights[i] = {kind: .Directional, intensity: 0.25, scatteringScale: 20}
        places[i] = bearings[i % 4]
    }

    for i in 4
    {
        lights[12 + i] = sources[3 - i]
        places[12 + i] = bearings[3 - i]
    }

    var crowded = lightingScene(lights, places)
    let actual = expect fogFrame(gpu, ref crowded, 0)
    Swag.require(actual.pixels.toSlice() == expected.pixels.toSlice(),
                 "fog changes with the order or scattering of directionals outside the budget")

    four.lights[3].scatteringScale = 0
    let muted = expect fogFrame(gpu, ref four, 0)
    Swag.require(differ(ref expected, ref muted), "the fourth admitted directional does not reach fog")
}

// Splitting a small volume into equal overlapping shapes takes the binned path. Its pixels
// match a single exhaustive shape. Check the packed layout with and without particle bins.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}, brdfTableSize: 8, brdfTableSamples: 4})
    let scene = screenCube()
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)
    var settings = lightingSettings()
    settings.samples = 1
    settings.shadows.enabled = false
    settings.screenSpace.enabled = true
    settings.screenSpace.occlusion.enabled = false
    settings.screenSpace.reflections.enabled = false
    settings.screenSpace.diffuse.enabled = false
    settings.screenSpace.antiAliasing.enabled = false
    settings.screenSpace.temporal.jitter = true
    settings.volumetricFog = {enabled: true, density: 0.02, heightFalloff: 0, noiseStrength: 0, maxDistance: 12, horizon: 0,
                              slices: 48, tileSize: 4, temporalBlend: 1, inscattering: {enabled: true, color: {0.4, 0.3, 0.2}}}
    let particles: [1] ParticleVolume = [{position: {-0.5, 0, 0.9}, radius: 0.25, density: 0.3}]
    for kind in [CameraKind.Perspective, .Orthographic]
    {
        let withParticles = kind == .Perspective
        let authored = Camera{kind: kind, aspect: 1.4, nearPlane: 0.125, farPlane: 20,
                              xMagnify: 2, yMagnify: 1.6, xShift: 0.2, yShift: -0.15}
        let camera = RenderCamera{view: Matrix4x4.createLookAt({0, 0, 4}, {}, Vector3.UnitY),
                                  projection: authored.projectionMatrix(1.4)}
        var place = Matrix4x4.createScale({0.25, 0.26, 0.3})
        place.m[1, 0] = 0.07
        place.m[3, 2] = 1
        var clear, expected: Pixel.Image
        for copies in [0_u32, 1, 8]
        {
            var world: RenderWorld
            world.extract(ref scene)
            for _ in copies
            {
                discard world.addFogVolume({shape: kind == .Perspective ? FogVolumeShape.Box : .Sphere,
                                             density: 2.0_f32 / copies}, place)
            }

            let handle = renderer.createView()
            defer renderer.destroyView(handle)
            let requests: [1] RenderView = [{view: handle, explicitCamera: ref camera, target: target,
                                            settings: settings, particleVolumes: particles[until (withParticles ? 1 : 0)],
                                            background: {0.3, 0.3, 0.3, 1}}]
            expect renderer.renderViews(ref world, requests)
            let state = unwrap renderer.stateOf(handle)
            let flags = state.screenSpace.fogFrame.inject.flags
            Swag.require(((flags & Shading.FogMediumBins) != 0) == withParticles)
            Swag.require((flags & Shading.FogAuthoredInscattering) != 0)
            Swag.require(((state.screenSpace.fogFrame.inject.slices >> 16) & 255) == copies)
            Swag.require(((flags & Shading.FogSceneBins) != 0) == (copies == 8), "only the eight-volume view should use scene bins")
            let image = expect Prism.readTarget(gpu, target)
            if copies == 0
            {
                clear = image
            }
            else if copies == 1
            {
                Swag.require(differ(ref clear, ref image), "the exhaustive volume does not reach the image")
                expected = image
            }
            else
            {
                for sample, index in image.pixels
                {
                    Swag.require(Math.abs(cast(s32, sample) - cast(s32, expected.pixels[index])) <= 1)
                }
            }
        }
    }

    Swag.require(device.stats().stateMismatches == 0)
}

// A tighter budget in one view changes only that grid and invalidates its history once.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    let scene = screenCube()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}, brdfTableSize: 8, brdfTableSamples: 4})
    expect renderer.upload(ref scene)
    let one = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(one)
    let two = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(two)
    let first = renderer.createView()
    defer renderer.destroyView(first)
    let second = renderer.createView()
    defer renderer.destroyView(second)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var world: RenderWorld
    world.extract(ref scene)
    var settings = lightingSettings()
    settings.samples = 1
    settings.shadows.enabled = false
    settings.volumetricFog = {enabled: true, density: 0.1, noiseStrength: 0, horizon: 0, tileSize: 8, slices: 24,
                              inscattering: {enabled: true, color: {0.4, 0.3, 0.2}}}
    var requests: [2] RenderView = [{view: first, camera: camera, target: one, settings: settings},
                                  {view: second, camera: camera, target: two, settings: settings}]
    for frame in 4
    {
        if frame == 2
        {
            requests[0].settings.volumetricFog.gridMemoryBudget = 80_000
        }

        expect renderer.renderViews(ref world, requests)
        let firstFog = unwrap renderer.stateOf(first)
        let secondFog = unwrap renderer.stateOf(second)
        let limited = ref firstFog.screenSpace.fogFrame
        let original = ref secondFog.screenSpace.fogFrame
        Swag.require(original.columns == 16 and original.rows == 12 and original.slices == 24)
        Swag.require(limited.columns == (frame < 2 ? 16 : 12) and limited.rows == (frame < 2 ? 12 : 9) and limited.slices == 24)
        Swag.require(original.valid == (frame != 0))
        Swag.require(limited.valid == (frame == 1 or frame == 3))
    }

    for view in requests
    {
        let result = expect Prism.readTarget(gpu, view.target)
        Swag.require(result.width == 128 and result.height == 96)
    }

    Swag.require(device.stats().stateMismatches == 0)
}
