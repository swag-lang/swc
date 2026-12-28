#global internal

using Core, Core.Math

// Read the unquantized display color with the clamp tone mapper, then undo its sRGB transfer.
private func waterOpticalSample(gpu: IDevice, target: TargetHandle, x, y: u32)->Shading.F32x3
{
    let readback = expect gpu.readTargetTexels(target)
    let pixel    = Gpu.readTexel(readback.format, readback.bytes.storage(), cast(u64, y) * readback.width + x)
    return Shading.decodeSrgb(cast(Shading.F32x3, [pixel[0], pixel[1], pixel[2]]))
}

// A flat surface and a uniform receiver give independent Beer–Lambert references.
func checkWaterOpticalPaths(gpu: IDevice)
{
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 16, brdfTableSamples: 16})
    const Floor = -220_f32
    var receiver = primitiveOf(0)
    addQuad(ref receiver, {-32, Floor, -32}, {0, 0, 64}, {64, 0, 0})
    var parts: Array!{Primitive}
    parts.add(#move receiver)
    var scene: Scene
    scene.materials.add(Material{baseColor: {1, 1, 1, 1}, unlit: true})
    placeMesh(ref scene, #move parts)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    const Size = 24_u32
    let target = expect gpu.createTarget({width: Size, height: Size, format: .Rgba16Float})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{pitch: Angle.fromDegrees(89), distance: 2, sceneRadius: 130,
                             halfHeight: 6, nearClip: 0.1}
    var water: [1] WaterSurface = [{waveHeight: 0, scattering: {}, foam: 0,
                                    reflectionDistance: 0, rippleStrength: 0}]
    var views: [1] RenderView = [{view: renderer.createView(), camera: camera, target: target,
                                  settings: cpuRenderSettings(), background: {1, 1, 1, 1}}]
    views[0].waterBodies = water

    // Measured paths reach the receiver on either side of the legacy 80 m fallback.
    let extinction = Vector3{0.01, 0.02, 0}
    for distance in [40_f32, 80_f32, 200_f32]
    {
        water[0].elevation       = Floor + distance
        views[0].camera.target.y = water[0].elevation
        water[0].absorption      = {}
        expect renderer.renderViews(ref world, views)
        let clear = waterOpticalSample(gpu, target, Size / 2, Size / 2)

        // Opaque water isolates its reflection of the same environment.
        water[0].absorption = {10, 10, 10}
        expect renderer.renderViews(ref world, views)
        let reflected = waterOpticalSample(gpu, target, Size / 2, Size / 2)

        water[0].absorption = extinction
        expect renderer.renderViews(ref world, views)
        let measured    = waterOpticalSample(gpu, target, Size / 2, Size / 2)
        let transmitted = (measured - reflected) / (clear - reflected)
        let path        = distance / camera.pitch.sin()
        let expected    = Swag.exp(-vectorOf(extinction) * path)
        Swag.check(Swag.vecAll(Swag.abs(transmitted - expected) < Shading.splat3(0.01)),
                   Format.toString("% m through the surface: transmission % instead of %, clear %",
                                   distance,
                                   vector3Of(transmitted),
                                   vector3Of(expected),
                                   vector3Of(clear)))
    }

    // An opaque floor hides the surface. The full-screen medium covers the measured path.
    views[0].camera.target.y = -20
    water[0].elevation       = -16
    views[0].waterBodies     = []
    expect renderer.renderViews(ref world, views)
    let bare = waterOpticalSample(gpu, target, Size / 2, Size / 2)
    views[0].waterBodies = water
    expect renderer.renderViews(ref world, views)
    let immersed = waterOpticalSample(gpu, target, Size / 2, Size / 2) / bare
    let length   = (views[0].camera.position().y - Floor) / camera.pitch.sin() - camera.nearClip
    let expected = Swag.exp(-vectorOf(extinction) * length)
    Swag.check(Swag.vecAll(Swag.abs(immersed - expected) < Shading.splat3(0.01)),
               Format.toString("% m immersed: transmission % instead of %, bare %", length, vector3Of(immersed), vector3Of(expected), vector3Of(bare)))

    // With no depth along a horizontal sky ray, use the unresolved 80 m path.
    views[0].camera.pitch      = {}
    views[0].camera.halfHeight = 1
    water[0].halfSize          = {200, 200}
    water[0].absorption        = {}
    expect renderer.renderViews(ref world, views)
    let clearSky = waterOpticalSample(gpu, target, Size / 2, Size / 2)
    water[0].absorption = extinction
    expect renderer.renderViews(ref world, views)
    let foggedSky = waterOpticalSample(gpu, target, Size / 2, Size / 2) / clearSky
    let fallback  = Swag.exp(-vectorOf(extinction) * 80)
    Swag.check(Swag.vecAll(Swag.abs(foggedSky - fallback) < Shading.splat3(0.01)),
               Format.toString("Sky transmission % instead of %", vector3Of(foggedSky), vector3Of(fallback)))

    // A submerged foreground quad just below the interface covers half the view.
    var foreground = primitiveOf(0)
    addQuad(ref foreground, {0, -20.01, -12}, {12, 0, 0}, {0, 0, 24})
    var foregroundParts: Array!{Primitive}
    foregroundParts.add(#move foreground)
    placeMesh(ref scene, #move foregroundParts)
    expect renderer.upload(ref scene)
    world.extract(ref scene)

    // Looking up from below, orthographic rays reach both surfaces on almost identical paths.
    views[0].camera.pitch      = Angle.fromDegrees(-89)
    views[0].camera.halfHeight = camera.halfHeight
    water[0].elevation         = -20
    water[0].halfSize          = {24, 24}
    let columns      = [2_u32, Size / 2 - 1, Size / 2, Size - 3]
    let transmission = Math.exp(-0.35 * (camera.distance - camera.nearClip))
    for samples in [1_u32, 4_u32]
    {
        views[0].settings.samples = samples
        water[0].absorption       = {}
        expect renderer.renderViews(ref world, views)
        var clear: [columns.count] Shading.F32x3
        for x, i in columns
        {
            clear[i] = waterOpticalSample(gpu, target, x, Size / 2)
        }

        water[0].absorption = {0.35, 0.35, 0.35}
        expect renderer.renderViews(ref world, views)
        for x, i in columns
        {
            let measured = waterOpticalSample(gpu, target, x, Size / 2) / clear[i]
            Swag.check(Swag.vecAll(Swag.abs(measured - transmission) < Shading.splat3(0.01)),
                       Format.toString("Orthographic column % at % samples: transmission % instead of %",
                                       x,
                                       samples,
                                       vector3Of(measured),
                                       transmission))
        }
    }
}

// A simulated wave focuses the same direct light after shifting the whole scene in world Y.
func checkWaterTranslatedCaustics(gpu: IDevice)
{
    const Size = 24_u32
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 16, brdfTableSamples: 16})
    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)
    let sun      = Vector3{0.22, 0.93, 0.29}.normalized()
    let view     = renderer.createView()
    var settings = cpuRenderSettings()
    settings.shadows = {enabled: false, atlasSize: 256, cascadeCount: 1, cascadeSize: 256, virtual: {enabled: false}}
    var waveImages: [2] Pixel.Image
    for level, i in [0_f32, 2000_f32]
    {
        var floor = primitiveOf(0)
        addQuad(ref floor, {-6, level - 1, -6}, {0, 0, 12}, {12, 0, 0})
        var parts: Array!{Primitive}
        parts.add(#move floor)
        var scene: Scene
        scene.materials.add(Material{baseColor: {0.58, 0.53, 0.45, 1}, unlit: true})
        placeMesh(ref scene, #move parts)
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        discard world.addLight({kind: .Directional, intensity: 3},
                               Matrix4x4.createLookAt({}, -sun, {0, 1, 0}).inverted())

        var bed: [Size * Size] f32
        for ref height in bed
        {
            deref height = level - 1
        }

        let grid       = ShallowWaterDesc{width: Size, height: Size, cellSize: 0.4, origin: {-4.8, -4.8}, level: level}
        var simulation = expect ShallowWater.create(grid, bed)
        var texture    = expect ShallowWaterTexture.create(gpu, ref simulation)
        let water: [1] WaterSurface = [{elevation: level + 0.3, halfSize: {4.8, 4.8}, simulation: texture.surface(),
                                        waveHeight: 0, foam: 0, rippleStrength: 0, scattering: {}}]
        let camera = OrbitCamera{target: {0, level - 1, 0}, pitch: Angle.fromDegrees(34), distance: 1.15, sceneRadius: 16}
        let views: [1] RenderView = [{view, camera, target, settings: settings, waterBodies: water}]
        expect renderer.renderViews(ref world, views)
        let flat = expect Prism.readTarget(gpu, target)

        for ref cell, index in simulation.cells
        {
            cell.x += 0.1 * Math.cos(1.8 * cast(f32, index % Size))
        }

        expect texture.update(ref simulation)
        expect renderer.renderViews(ref world, views)
        Swag.require(livePasses(ref renderer, "water caustics") == 1)
        waveImages[i] = expect Prism.readTarget(gpu, target)
        var variation = 0_s32
        for y in 4 until Size - 4
        {
            for x in 4 until Size - 4
            {
                variation += Math.abs(cast(s32, waveImages[i].pixelColor(x, y).r) - flat.pixelColor(x, y).r)
            }
        }

        Swag.check(variation > 32, Format.toString("At % m the wave changed the red sum by %", level, variation))
    }

    var error = 0_s32
    for y in 4 until Size - 4
    {
        for x in 4 until Size - 4
        {
            error += Math.abs(cast(s32, waveImages[0].pixelColor(x, y).r) - waveImages[1].pixelColor(x, y).r)
        }
    }

    Swag.check(error < 2 * (Size - 8) * (Size - 8), Format.toString("Translating the wave changed the red sum by %", error))
}

// With no shoreline, foam or ripples, frame-to-frame motion comes from the FFT bands.
func checkWaterSpectrumTime(gpu: IDevice)
{
    const Width  = 56_u32
    const Height = 36_u32
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 16, brdfTableSamples: 16})
    var floor = primitiveOf(0)
    addQuad(ref floor, {-20, -1.6, -20}, {0, 0, 40}, {40, 0, 0})
    var pieces: Array!{Primitive}
    pieces.add(#move floor)
    var scene: Scene
    scene.materials.add(Material{baseColor: {0.72, 0.50, 0.30, 1}, unlit: true})
    placeMesh(ref scene, #move pieces)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)

    let camera = OrbitCamera{target: {0, 0.3, 0}, pitch: Angle.fromDegrees(13), distance: 5.2, sceneRadius: 22}
    let water: [1] WaterSurface = [{geometry: .Ocean, current: {0.32, -0.17}, foam: 0,
                                    rippleStrength: 0, reflectionDistance: 0, waveHeight: 0.43}]
    var views: [1] RenderView = [{view: renderer.createView(), camera: camera, target: target,
                                  settings: cpuRenderSettings(), waterBodies: water,
                                  background: {0.24, 0.46, 0.67, 1}, waterTime: 604800}]
    expect renderer.renderViews(ref world, views)
    Swag.require(livePasses(ref renderer, "water FFT rows") == 1)
    let before = expect Prism.readTarget(gpu, target)
    views[0].waterTime += 1.0_f64 / 60
    expect renderer.renderViews(ref world, views)
    let after = expect Prism.readTarget(gpu, target)
    var changed = 0_u32
    for y in Height
    {
        for x in Width
        {
            if before.pixelColor(x, y) != after.pixelColor(x, y)
            {
                changed += 1
            }
        }
    }

    Swag.check(changed > 24, Format.toString("After seven days one FFT frame changed % pixels", changed))
}
