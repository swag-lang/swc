#global private

using Core, Core.Math

internal func particleRenderer(gpu: Prism.IDevice)->Prism.Renderer fail
{
    var result = try Prism.Renderer.create(gpu, {quality: .Reference, brdfTableSize: 32, brdfTableSamples: 32, cook: {enabled: false}})
    result.settings.samples              = 1
    result.settings.solarSky.enabled     = false
    result.settings.environmentIntensity = 0
    result.settings.toneMapper           = .Clamp
    result.settings.exposure             = {1}
    return result
}

// Emitting sprites are refracted by the panes between them and the eye. Reversing the
// submitted sprites and meshes must leave their composite unchanged.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.AlphaResources.supports(gpu.features(), 129, 129) or not gpu.features().sampledDepth
    {
        reportSkippedCase()
        return
    }

    var renderer = expect particleRenderer(gpu)
    renderer.settings.samples = 1
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 1}})
    scene.materials.add(Prism.Material{baseColor: {0.1, 1, 1, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    scene.materials.add(Prism.Material{baseColor: {1, 0.1, 1, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    addSquare(ref scene, 4, -2, 0)
    addSquare(ref scene, 0.9, -0.24, 1)
    addSquare(ref scene, 0.9, 0.24, 2)

    let target = expect gpu.createTarget({width: 129, height: 129})
    defer gpu.destroyTarget(target)
    let view = renderer.createView()
    defer renderer.destroyView(view)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    expect renderer.upload(ref scene)
    var sprites: [3] Prism.ParticleSprite = [
        {position: {-0.42, 0, -0.55}, radius: 0.24, emission: 1},
        {position: {0, 0, 0},         radius: 0.18, emission: 1},
        {position: {0.29, 0, 0.52},   radius: 0.14, emission: 1}]
    let request = Prism.RenderView{view: view, target: target, camera: frontCamera(), settings: renderer.settings, particles: sprites}
    expect renderer.renderViews(ref world, [request])
    let image   = expect Prism.readTarget(gpu, target)
    let rear    = image.pixelColor(46, 64)
    let between = image.pixelColor(64, 64)
    let front   = image.pixelColor(82, 64)
    Swag.require(cast(s32, rear.b) > cast(s32, rear.r) + 30 and cast(s32, rear.b) > cast(s32, rear.g) + 30)
    Swag.require(cast(s32, between.r) > cast(s32, between.g) + 30 and cast(s32, between.b) > cast(s32, between.g) + 30)
    Swag.require(front.g > 120 and front.r > 120 and front.b > 120)

    swap(ref sprites[0], ref sprites[2])
    swap(ref scene.roots[1], ref scene.roots[2])
    world.extract(ref scene)
    expect renderer.upload(ref scene)
    expect renderer.renderViews(ref world, [request])
    let reversed = expect Prism.readTarget(gpu, target)
    for x in [46_s32, 64, 82]
    {
        Swag.require(image.pixelColor(x, 64) == reversed.pixelColor(x, 64))
    }

    // One segment crosses both panes. Its fragments must choose their own layer.
    let points: [2] Prism.ParticleTrailPoint = [{position: {-0.77, 0, -0.81}, radius: 0.12},
                                               {position: {0.65, 0, 0.73}, radius: 0.12}]
    let rearPoints: [2] Prism.ParticleTrailPoint = [{position: {-0.77, 0.30, -0.70}}, {position: {0.72, 0.30, -0.70}}]
    let gapPoints: [2] Prism.ParticleTrailPoint = [{position: {-0.77, -0.31, 0}}, {position: {0.72, -0.31, 0}}]
    let frontPoints: [2] Prism.ParticleTrailPoint = [{position: {-0.77, 0.47, 0.65}}, {position: {0.72, 0.47, 0.65}}]
    let strips: [4] Prism.ParticleTrailStrip = [{points: points, emission: 1},
                                               {points: rearPoints, emission: 1},
                                               {points: gapPoints, emission: 1},
                                               {points: frontPoints, emission: 1}]
    var ribbon = request
    ribbon.particles = []
    ribbon.particleTrails = strips
    ribbon.settings.screenSpace.temporal.jitter = false
    ribbon.settings.screenSpace.antiAliasing.enabled = false
    ribbon.settings.screenSpace.occlusion.enabled = false
    ribbon.settings.screenSpace.reflections.enabled = false
    expect renderer.renderViews(ref world, [ribbon])
    let ribbonImage = expect Prism.readTarget(gpu, target)
    let ribbonRear = ribbonImage.pixelColor(46, 64)
    let ribbonMiddle = ribbonImage.pixelColor(64, 64)
    let ribbonFront = ribbonImage.pixelColor(82, 64)
    Swag.require(cast(s32, ribbonRear.b) > cast(s32, ribbonRear.r) + 30 and cast(s32, ribbonRear.b) > cast(s32, ribbonRear.g) + 30)
    Swag.require(cast(s32, ribbonMiddle.r) > cast(s32, ribbonMiddle.g) + 30 and cast(s32, ribbonMiddle.b) > cast(s32, ribbonMiddle.g) + 30)
    Swag.require(ribbonFront.g > 120 and ribbonFront.r > 120 and ribbonFront.b > 120)

    // Hidden segments bring the view over the optimization threshold without changing its image.
    let hidden: [2] Prism.ParticleTrailPoint = [{position: {-0.24, 0.05, -2.22}}, {position: {0.24, 0.05, -2.22}}]
    var crowded: Array!{Prism.ParticleTrailStrip}
    crowded.add(strips)
    for _ in Prism.ParticleDraws.MinPaneSegments
    {
        crowded.add({points: hidden, emission: 1})
    }

    ribbon.particleTrails = crowded.toSlice()
    expect renderer.renderViews(ref world, [ribbon])
    let culled = expect Prism.readTarget(gpu, target)
    Swag.require(renderer.particlePipelines.paneMasks.isValid())
    for y in 129_s32
    {
        for x in 129_s32
        {
            Swag.require(culled.pixelColor(x, y) == ribbonImage.pixelColor(x, y))
        }
    }
}

// Sorted transparency inserts a sprite between the scene's transparent draws by view depth.
// Select neutral lighting to exercise the sorted path even on a device with fragment atomics.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect particleRenderer(gpu)
    renderer.settings.neutralLighting = true
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {0, 0, 1, 0.9}})
    addSquare(ref scene, 0.9, 0, 0)

    let target = expect gpu.createTarget({width: 65, height: 65})
    defer gpu.destroyTarget(target)
    let view = renderer.createView()
    defer renderer.destroyView(view)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    expect renderer.upload(ref scene)
    var sprite  = Prism.ParticleSprite{position: {0, 0, -0.5}, radius: 0.25, color: {1, 0, 0, 0.9}}
    let request = Prism.RenderView{view: view, target: target, camera: frontCamera(), settings: renderer.settings,
                                   particles: Swag.makeSlice(ref sprite, 1)}
    expect renderer.renderViews(ref world, [request])
    let rearImage = expect Prism.readTarget(gpu, target)
    let rear      = rearImage.pixelColor(32, 32)
    sprite.position.z = 0.5
    expect renderer.renderViews(ref world, [request])
    let frontImage = expect Prism.readTarget(gpu, target)
    let front      = frontImage.pixelColor(32, 32)
    Swag.require(cast(s32, rear.b) > cast(s32, rear.r) + 30 and cast(s32, front.r) > cast(s32, front.b) + 30)
}

// A moving emissive medium lights the view inside the shared fog grid. A second,
// persistent fog medium keeps the history pass active so stale radiance would be visible.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    var renderer = expect particleRenderer(gpu)
    renderer.settings.samples                          = 1
    renderer.settings.toneMapper                       = .Clamp
    renderer.settings.autoExposure.enabled             = false
    renderer.settings.solarSky.enabled                 = false
    renderer.settings.screenSpace.temporal.jitter      = false
    renderer.settings.screenSpace.antiAliasing.enabled = false
    renderer.settings.headlight                        = 0
    renderer.settings.volumetricFog                    = {enabled: true, density: 0.015, maxDistance: 12, tileSize: 4, slices: 64,
                                                          ambient: 0, temporalBlend: 0, noiseStrength: 0}
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 1}})
    addSquare(ref scene, 4, -2, 0)
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    let view = renderer.createView()
    defer renderer.destroyView(view)
    var volume  = Prism.ParticleVolume{radius: 0.45, density: 0.9, emission: {4, 0.2, 0.02}, turbulence: 0}
    var request = Prism.RenderView{view: view, target: target, camera: frontCamera(), settings: renderer.settings,
                                   particleVolumes: Swag.makeSlice(ref volume, 1)}
    expect renderer.renderViews(ref world, [request])
    let first = expect Prism.readTarget(gpu, target)
    let flame = first.pixelColor(48, 32)
    Swag.require(flame.r > 150 and cast(s32, flame.r) > cast(s32, flame.g) + 60)

    volume.position.x = 0.9
    expect renderer.renderViews(ref world, [request])
    let moved = expect Prism.readTarget(gpu, target)
    Swag.require(moved.pixelColor(48, 32).r < flame.r / 3)
    Swag.require(moved.pixelColor(71, 32).r > 140)

    request.settings.volumetricFog.particleLimit = 0
    expect renderer.renderViews(ref world, [request])
    let limited = expect Prism.readTarget(gpu, target)
    Swag.require(limited.pixelColor(71, 32).r < 25)
}

// A fixed lamp keeps illuminating a round sprite as the camera passes into its shadow side.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect particleRenderer(gpu)
    renderer.settings.screenSpace.enabled = false
    renderer.settings.shadows.enabled     = false

    var scene: Prism.Scene
    scene.lights.add({kind: .Directional, intensity: 3})
    scene.nodes.add(Prism.Node{light: 0})
    scene.roots.add(0)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    expect renderer.upload(ref scene)

    let target = expect gpu.createTarget({width: 129, height: 129})
    defer gpu.destroyTarget(target)
    let view = renderer.createView()
    defer renderer.destroyView(view)
    let sprites: [1] Prism.ParticleSprite = [{radius: 0.63}]
    var request = Prism.RenderView{view: view, target: target, camera: frontCamera(), settings: renderer.settings,
                                   particles: sprites, background: {0, 0, 0, 1}}

    for halfHeight in [0_f32, 1.12]
    {
        request.camera.halfHeight = halfHeight
        var center: u8
        for angle in [0_s32, 90, 180]
        {
            request.camera.yaw = Angle.fromDegrees(cast(f32, angle))
            expect renderer.renderViews(ref world, [request])
            let image = expect Prism.readTarget(gpu, target)
            let value = image.pixelColor(64, 64).r
            Swag.require(value > 80)
            if angle == 0
            {
                center = value
            }
            else
            {
                Swag.require(Math.abs(cast(s32, value) - cast(s32, center)) <= 2)
            }

            // Across the puff, the side toward the lamp gets more light at the same coverage.
            if angle == 90
            {
                let left  = image.pixelColor(48, 64).r
                let right = image.pixelColor(80, 64).r
                Swag.require(cast(s32, left) > cast(s32, right) + 22)
            }
        }
    }

    // The effect must also receive punctual light from behind, within its range and cone.
    scene.lights[0] = {kind: .Spot, intensity: 30, range: 4, outerConeAngle: Angle.fromDegrees(15)}
    scene.nodes[0].translation = {0, 0, 2}
    world.extract(ref scene)
    request.camera.yaw = Angle.fromDegrees(180)
    expect renderer.renderViews(ref world, [request])
    let lit = (expect Prism.readTarget(gpu, target)).pixelColor(64, 64).r
    Swag.require(lit > 100)

    scene.nodes[0].translation.x = 1
    world.extract(ref scene)
    expect renderer.renderViews(ref world, [request])
    let outsideCone = (expect Prism.readTarget(gpu, target)).pixelColor(64, 64).r
    Swag.require(outsideCone <= 2)

    scene.lights[0].kind  = .Point
    scene.lights[0].range = 1
    world.extract(ref scene)
    expect renderer.renderViews(ref world, [request])
    let outsideRange = (expect Prism.readTarget(gpu, target)).pixelColor(64, 64).r
    Swag.require(outsideRange <= 2)
}

// The two retained gray sprites leave two differently colored sprites in the tail.
// Depth cues at the center must survive changing the near plane and submission order.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.AlphaResources.supports(gpu.features(), 129, 129)
    {
        reportSkippedCase()
        return
    }

    var renderer = expect particleRenderer(gpu)
    renderer.settings.screenSpace.enabled = false
    renderer.settings.globalIllumination.enabled = false
    renderer.settings.tracedReflections.enabled = false
    let target = expect gpu.createTarget({width: 129, height: 129})
    defer gpu.destroyTarget(target)
    let view = renderer.createView()
    defer renderer.destroyView(view)
    var scene: Prism.Scene
    var world: Prism.RenderWorld
    world.extract(ref scene)
    expect renderer.upload(ref scene)

    let gray = Vector4{0.016, 0.02, 0.028, 0.12}
    let warm = Vector4{1, 0.115, 0.045, 0.92}
    let cool = Vector4{0.03, 0.29, 1, 0.92}
    var sprites: [4] Prism.ParticleSprite = [
        {position: {0, 0, -2}, radius: 0.8, color: gray, emission: 1},
        {position: {0, 0, -2.35}, radius: 0.87, color: gray, emission: 1},
        {position: {0, 0, -3}, radius: 1, color: warm, emission: 1},
        {position: {0, 0, -8}, radius: 2, color: cool, emission: 1}]
    var request = Prism.RenderView{view: view, target: target, settings: renderer.settings, particles: sprites,
                                    camera: {distance: 2, sceneRadius: 60}, background: {0, 0, 0, 1}}

    let lenses: [3] Vector2 = [{0.05, 0}, {0.25, 0}, {0.1, 2}]
    for lens in lenses
    {
        request.camera.nearClip   = lens.x
        request.camera.halfHeight = lens.y
        expect renderer.renderViews(ref world, [request])
        let hot = (expect Prism.readTarget(gpu, target)).pixelColor(64, 64)
        Swag.require(livePasses(ref renderer, "alpha resolve") == 1)
        Swag.check(cast(s32, hot.r) > cast(s32, hot.b) + 60,
                   Format.toString("the nearer warm sprite should dominate the tail for lens %, RGB (%, %, %)", lens, hot.r, hot.g, hot.b))

        swap(ref sprites[0], ref sprites[3])
        swap(ref sprites[1], ref sprites[2])
        expect renderer.renderViews(ref world, [request])
        let reordered = (expect Prism.readTarget(gpu, target)).pixelColor(64, 64)
        Swag.require(reordered == hot)
        swap(ref sprites[1], ref sprites[2])
        swap(ref sprites[0], ref sprites[3])
    }
    Swag.require(device.stats().stateMismatches == 0)
}
