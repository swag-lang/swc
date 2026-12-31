#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Fog beyond the grid ends at the same ray distance for an opaque surface,
// a blended pane and the sky. A short horizon still keeps the grid intact.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Near = 0.1_f32
    const GridEnd = 5.0_f32
    const Density = 0.1_f32
    const DirectionalStart = 6.0_f32

    func closeColor(actual: Pixel.Color, expected: Shading.F32x3)->bool
    {
        return Math.abs(cast(f32, actual.r) - expected.x * 255) <= 2 and
               Math.abs(cast(f32, actual.g) - expected.y * 255) <= 2 and
               Math.abs(cast(f32, actual.b) - expected.z * 255) <= 2
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    let target = expect gpu.createTarget({width: 33, height: 33})
    defer gpu.destroyTarget(target)
    let handle = renderer.createView()
    defer renderer.destroyView(handle)

    var settings = renderer.settings
    settings.solarSky.enabled = false
    settings.shadows.enabled = false
    settings.screenSpace.enabled = true
    settings.toneMapper = .Clamp
    settings.volumetricFog = {enabled: true, density: Density, heightFalloff: 0, noiseStrength: 0,
                              ambient: 0, maxDistance: GridEnd, slices: 64, temporalBlend: 1,
                              inscattering: {enabled: true, color: {0, 0.5, 0}, directionalColor: {0.5, 0, 0},
                                             directionalStartDistance: DirectionalStart}}
    var scene = texturedSquares(1, {})
    scene.lights.add(Light{kind: .Directional, intensity: 1})
    let sun = Matrix4x4.createLookAt({}, {0, 0, 1}, Vector3.UnitY).inverted()
    scene.nodes.add(Node{light: 0, hasMatrix: true, matrix: sun})
    scene.roots.add(1)

    for alphaMode in [AlphaMode.Opaque, .Blend]
    {
        scene.materials[0] = {baseColor: {0, 0, 0, 1}, unlit: true, alphaMode: alphaMode}
        expect renderer.upload(ref scene)
        for kind in [CameraKind.Perspective, .Orthographic]
        {
            let lens = Camera{kind: kind, nearPlane: Near, farPlane: 100}
            let camera = RenderCamera{view: Matrix4x4.createIdentity(), projection: lens.projectionMatrix(1)}
            var world: RenderWorld
            world.extract(ref scene)
            let first = world.instancesOf(0)[0]
            world.remove(first)

            let samples: [2] s32 = [16, 24]
            for horizon in [0.0_f32, 4, 10]
            {
                settings.volumetricFog.horizon = horizon
                let request: [1] RenderView = [{view: handle, explicitCamera: ref camera,
                                                settings: settings, target: target, background: {0, 0, 0, 1}}]
                expect renderer.renderViews(ref world, request)
                let sky = expect Prism.readTarget(gpu, target)
                var expected: [2] Shading.F32x3
                for x, index in samples
                {
                    let clip = ((cast(f32, x) + 0.5) * 2 / 33 - 1) / camera.projection.m[0, 0]
                    let stretch = kind == .Orthographic ? 1 : Math.sqrt(1 + clip * clip)
                    let end = Math.max(GridEnd * stretch, horizon)
                    let alpha = 1 - Math.exp(-Density * (end - Near * stretch))
                    let lit = 1 - Math.exp(-Density * Math.max(end - DirectionalStart, 0))
                    let radiance: Shading.F32x3 = [0.5 * lit / Math.pow(stretch, 4), 0.5 * alpha, 0]

                    // The opaque clear color is composited in linear light before the display transfer.
                    expected[index] = Pixel.linearToSrgb(radiance)
                    Swag.check(closeColor(sky.pixelColor(x, 16), expected[index]), "the sky fog did not end at the expected distance")
                }

                for depth in [10.0_f32, 40]
                {
                    let model = Matrix4x4.createScale({20, 20, 1}).multiplied(Matrix4x4.createTranslation({0, 0, -depth}))
                    let card = world.add(0, model)
                    expect renderer.renderViews(ref world, request)
                    let surface = expect Prism.readTarget(gpu, target)
                    for x, index in samples
                    {
                        Swag.check(closeColor(surface.pixelColor(x, 16), expected[index]),
                                   "a surface beyond the fog horizon did not use the capped ray")
                    }

                    world.remove(card)
                }
            }
        }
    }
}

// The authored directional gain applies on either side of the fog grid, for
// both the opaque composite and a blended receiver's own ray.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Near = 0.1_f32
    const Density = 0.08_f32
    const ReceiverDepth = 16.0_f32
    const Intensity = 8.0_f32
    let color = Vector3{1, 0.38, 0.12}

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    let target = expect gpu.createTarget({width: 33, height: 33})
    defer gpu.destroyTarget(target)
    let handle = renderer.createView()
    defer renderer.destroyView(handle)

    var settings = cpuRenderSettings()
    settings.exposure = {1}
    settings.shadows.enabled = false
    settings.screenSpace.enabled = true
    settings.volumetricFog = {enabled: true, density: Density, heightFalloff: 0, anisotropy: 0,
                              noiseStrength: 0, ambient: 0, albedo: 1, horizon: 25, slices: 64,
                              temporalBlend: 1, localLights: 0}
    let lens = Camera{kind: .Orthographic, nearPlane: Near, farPlane: 40}
    let camera = RenderCamera{view: Matrix4x4.createIdentity(), projection: lens.projectionMatrix(1)}
    var request: [1] RenderView = [{view: handle, explicitCamera: ref camera,
                                    settings: settings, target: target, background: {0, 0, 0, 1}}]
    var scene = texturedSquares(1, {})

    for alphaMode in [AlphaMode.Opaque, .Blend]
    {
        scene.materials[0] = {baseColor: {0, 0, 0, 1}, unlit: true, alphaMode: alphaMode}
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        world.remove(world.instancesOf(0)[0])
        let card = Matrix4x4.createScale({20, 20, 1}).multiplied(Matrix4x4.createTranslation({0, 0, -ReceiverDepth}))
        discard world.add(0, card)
        let vertical = Matrix4x4.createLookAt({}, {0, -1, 0}, {0, 0, 1}).inverted()
        var light = Light{kind: .Directional, intensity: Intensity, color: color}
        let source = world.addLight(light, vertical)

        for scale in [0_f32, 0.5_f32, 1.5_f32]
        {
            light.scatteringScale = scale
            world.setLight(source, light)
            let scattered = (1 - Math.exp(-Density * (ReceiverDepth - Near))) * (Intensity * scale / (4 * Shading.Pi))
            let expected  = Pixel.linearToSrgb(vectorOf(color) * scattered) * 255
            for reach in [7_f32, 22_f32]
            {
                request[0].settings.volumetricFog.maxDistance = reach
                expect renderer.renderViews(ref world, request)
                let image = expect Prism.readTarget(gpu, target)
                let pixel = image.pixelColor(16, 16)
                let actual = cast(Shading.F32x3, [cast(f32, pixel.r), cast(f32, pixel.g), cast(f32, pixel.b)])
                Swag.check(Swag.vecAll(Swag.abs(actual - expected) <= Shading.splat3(2)),
                           Format.toString("Fog gain % at grid end % gives % instead of %",
                                           scale, reach, vector3Of(actual), vector3Of(expected)))
            }
        }
    }
}
