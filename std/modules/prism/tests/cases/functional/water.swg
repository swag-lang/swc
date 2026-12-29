#global private

using Core, Core.Math

const WaterWidth  = 72_u32
const WaterHeight = 48_u32

#test
{
    var scene: Scene
    scene.waterSurfaces.add({center: {7, -3}, halfSize: {2, 4}, elevation: 1.5})
    scene.waterSurfaces.add({geometry: .Ocean, elevation: -1})
    let summary = SceneSummary.of(ref scene)
    Swag.require(summary.counts.waterSurfaces == 2)
    Swag.require(summary.bounds.min == Vector3{5, 1.5, -7})
    Swag.require(summary.bounds.max == Vector3{9, 1.5, 1})
}

// The longer axis of a detailed simulated rectangle gets closer vertices without thinning its
// shorter axis. Square surfaces, oceans and coarse simulations keep their original grid.
#test
{
    var water: WaterSurface
    water.halfSize = {4, 18}
    Swag.require(WaterPipelines.gridSlot(ref water) == 0)
    water.simulation.texture = {id: 1}
    water.simulation.domain  = {0, 0, 0.125, 0.125}
    water.simulation.cells   = {1.0 / 128, 1.0 / 128}
    let sizes: [4] Vector2 = [{7, 7}, {6, 8}, {4, 7}, {7, 4}]
    let grids: [4] [2] u32 = [[64, 64], [64, 64], [64, 128], [128, 64]]
    for size, index in sizes
    {
        water.halfSize = size
        let actual = WaterPipelines.GridCells[WaterPipelines.gridSlot(ref water)]
        let expected = grids[index]
        Swag.require(actual[0] == expected[0] and actual[1] == expected[1])
    }

    water.geometry = .Ocean
    Swag.require(WaterPipelines.gridSlot(ref water) == 1)
    water.geometry = .Bounded
    water.simulation.cells = {1.0 / 32, 1.0 / 32}
    Swag.require(WaterPipelines.gridSlot(ref water) == 1)
}

// A symmetric crest has zero slope at its peak and equal and opposite slopes on its flanks.
#test
{
    const Probe = #run testStage("waterSlopes", """
        struct SlopePush
        {
            output:  u32
            surface: Sampled
            sampler: SamplerSlot
        }

        #[Swag.Shader.Compute(3, 3)]
        func waterSlopes(push: SlopePush)
        {
            let at = Swag.Shader.globalInvocationId().xy
            let uv = 0.5 + (cast(F32x2, at) - 1) * 0.125
            writableAt!{F32x2}(push.output)[at.x + 3 * at.y] =
                shallowWaterSlope(push.surface, push.sampler, uv, [0.125, 0.125], [0.25, 0.125])
        }
        """, [], [WaterPipelines.BlendFile, WaterPipelines.SurfaceFile])

    struct SlopePush
    {
        output, surface, sampler: u32
    }

    var heights: [64] f32
    for ref height, index in heights
    {
        let x = cast(f32, index % 8) - 3.5
        let z = cast(f32, index / 8) - 3.5
        deref height = 1 - 0.08 * x * x - 0.04 * z * z
    }

    var trial: StageTrial
    trial.addEmpty(9 * #sizeof(Shading.F32x2))
    trial.addTexture(8, 8, .R32Float, heights)
    trial.run!{SlopePush}({compute: Probe, name: "test.waterSlopes"}, {}, func(push, tables)
    {
        deref push = {tables[0], tables[1], tables[2]}
    })

    let slope = cast([*] const Shading.F32x2, trial.results[0].toSlice().buffer)
    for index in 9
    {
        let x = cast(f32, index % 3) - 1
        let z = cast(f32, index / 3) - 1
        Swag.require(Math.abs(slope[index].x + 0.32 * x) < 1e-5 and
                     Math.abs(slope[index].y + 0.08 * z) < 1e-5, "a shallow-water slope was not centered on its height")
    }
}

func waterTestBeach()->Scene
{
    var floor = primitiveOf(0)
    addQuad(ref floor, {-10, 0.6, -4}, {0, -2.4, 16}, {20, 0, 0})
    var post = primitiveOf(1)
    addQuad(ref post, {-0.42, -0.5, 2.7}, {0.84, 0, 0}, {0, 2.3, 0})
    var parts: Array!{Primitive}
    parts.add(#move floor)
    parts.add(#move post)

    var result: Scene
    result.materials.add(Material{baseColor: {0.56, 0.38, 0.21, 1}, unlit: true})
    result.materials.add(Material{baseColor: {0.92, 0.006, 0.004, 1}, unlit: true})
    placeMesh(ref result, #move parts)
    return result
}

func waterTestFrames()->[9] Pixel.Image
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}, brdfTableSize: 16, brdfTableSamples: 16})
    var scene        = waterTestBeach()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let target = expect gpu.createTarget({width: WaterWidth, height: WaterHeight})
    defer gpu.destroyTarget(target)
    let camera   = OrbitCamera{target: {0, -0.3, 2.1}, pitch: Angle.fromDegrees(27), distance: 9, sceneRadius: 16}
    let settings = cpuRenderSettings()
    var views: [1] RenderView = [{view: renderer.createView(), camera: camera, target: target, settings: settings, background: {0.32, 0.48, 0.7, 1}}]

    var result: #returntype
    expect renderer.renderViews(ref world, views)
    Swag.require(livePasses(ref renderer, "water scene capture") == 0)
    Swag.require(livePasses(ref renderer, "water surface") == 0)
    result[0] = expect Prism.readTarget(gpu, target)

    var bodies: [1] WaterSurface = [{halfSize: {8, 8}, current: {1.5, 0.2}, waveHeight: 0.22, wavelength: 7,
                                     shore: {slope: 0.15, offshore: {0, 1}, runup: 0.19}}]
    views[0].waterBodies = bodies
    expect renderer.renderViews(ref world, views)
    Swag.require(livePasses(ref renderer, "water scene capture") == 1)
    Swag.require(livePasses(ref renderer, "water surface") == 1)
    result[1] = expect Prism.readTarget(gpu, target)

    views[0].waterTime = 1.65
    expect renderer.renderViews(ref world, views)
    result[2] = expect Prism.readTarget(gpu, target)

    bodies[0].geometry        = .Ocean
    views[0].settings.samples = 4
    expect renderer.renderViews(ref world, views)
    Swag.require(renderer.water.capture[1].isValid())
    Swag.require(livePasses(ref renderer, "water FFT rows") == 1 and livePasses(ref renderer, "water FFT columns") == 1)
    Swag.require(livePasses(ref renderer, "water surface") == 1)
    result[3] = expect Prism.readTarget(gpu, target)

    var bed: [24 * 24] f32
    for ref elevation, i in bed
    {
        deref elevation = -0.75 - 0.02 * cast(f32, i / 24)
    }

    let desc = ShallowWaterDesc{width: 24, height: 24, origin: {-6, -6}, cellSize: 0.5,
                                south: {open: true, amplitude: 0.38, inwardSpeed: 0.45, foam: 0.95}}
    var simulation = expect ShallowWater.create(desc, bed)
    var texture    = expect ShallowWaterTexture.create(gpu, ref simulation)
    views[0].settings.samples = 1
    bodies[0].simulation      = texture.surface()
    expect simulation.advance(2.4)
    expect texture.update(ref simulation)
    expect renderer.renderViews(ref world, views)
    Swag.require(renderer.water.grids[1].isValid())
    Swag.require(livePasses(ref renderer, "water surface") == 1)
    result[4] = expect Prism.readTarget(gpu, target)

    bodies[0].breaker = {center: {1.4, 3.6}, halfWidth: 2.2, elevation: 0.05, height: 0.7, speed: 1.24, plunge: 0.87}
    expect renderer.renderViews(ref world, views)
    Swag.require(livePasses(ref renderer, "water surface") == 1)
    result[5] = expect Prism.readTarget(gpu, target)

    var calm = expect ShallowWater.create(desc, bed)
    expect texture.update(ref calm)
    bodies[0] = {halfSize: {3, 3}, simulation: texture.surface(), waveHeight: 0, foam: 0}
    expect renderer.renderViews(ref world, views)
    result[6]      = expect Prism.readTarget(gpu, target)
    bodies[0].foam = 2.5
    expect renderer.renderViews(ref world, views)
    result[7] = expect Prism.readTarget(gpu, target)

    bodies[0].turbidity     = 3.4
    bodies[0].turbidityTint = {0.31, 0.47, 0.16}
    expect renderer.renderViews(ref world, views)
    result[8] = expect Prism.readTarget(gpu, target)
    return result
}

func waterPixelDelta(a, b: Pixel.Color)->s32
{
    return Math.max(Math.abs(cast(s32, a.r) - b.r),
                    Math.max(Math.abs(cast(s32, a.g) - b.g), Math.abs(cast(s32, a.b) - b.b)))
}

func waterWetnessFrames()->[4] Pixel.Image
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}, brdfTableSize: 16, brdfTableSamples: 16})
    var scene        = waterTestBeach()
    scene.materials[0].unlit = false
    scene.materials[0].wetnessResponse = 1
    expect renderer.upload(ref scene)
    Swag.require((renderer.materials[0].key & ShaderKey.SurfaceLayersBit) != 0)
    Swag.require((renderer.materials[1].key & ShaderKey.SurfaceLayersBit) == 0)

    // The dry and wet receivers are outside the decal domain. Its rejection still leaves wetness active.
    scene.decals.add({boxToWorld: Matrix4x4.createTranslation({1000, 1000, 1000}), material: 1})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let target = expect gpu.createTarget({width: WaterWidth, height: WaterHeight})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {0, -0.3, 2.1}, pitch: Angle.fromDegrees(27), distance: 9, sceneRadius: 16}
    var views:  [1] RenderView = [{view: renderer.createView(), camera: camera, target: target, settings: cpuRenderSettings(), background: {0.32, 0.48, 0.7, 1}}]
    var result: #returntype
    expect renderer.renderViews(ref world, views)
    result[0] = expect Prism.readTarget(gpu, target)

    var bed: [20 * 20] f32
    for ref height in bed
    {
        deref height = -0.8
    }

    var simulation = expect ShallowWater.create({width: 20, height: 20, origin: {-5, -3}, cellSize: 0.5,
                                                 level: 0.75, dryingTime: 0.5},
                                                bed)
    var texture = expect ShallowWaterTexture.create(gpu, ref simulation)
    let fields  = [texture.surfaceWetness()]
    views[0].wetnessFields = fields
    expect renderer.renderViews(ref world, views)
    Swag.require(livePasses(ref renderer, "water surface") == 0)
    result[1] = expect Prism.readTarget(gpu, target)

    for ref cell in simulation.cells
    {
        deref cell = {}
    }

    expect texture.update(ref simulation)
    expect renderer.renderViews(ref world, views)
    result[2] = expect Prism.readTarget(gpu, target)

    expect simulation.advance(6)
    expect texture.update(ref simulation)
    expect renderer.renderViews(ref world, views)
    result[3] = expect Prism.readTarget(gpu, target)
    return result
}

#test
{
    let frames   = waterWetnessFrames()
    var changed  = 0_u32
    var keptPost = 0_u32
    for y in WaterHeight
    {
        for x in WaterWidth
        {
            let dry = frames[0].pixelColor(x, y)
            let wet = frames[2].pixelColor(x, y)
            changed += waterPixelDelta(dry, wet) > 4 ? 1 : 0
            if dry.r > 150 and dry.g < 30 and dry.b < 30 and waterPixelDelta(dry, wet) <= 1
            {
                keptPost += 1
            }

            Swag.require(waterPixelDelta(dry, frames[1].pixelColor(x, y)) <= 1)
            Swag.require(waterPixelDelta(dry, frames[3].pixelColor(x, y)) <= 1)
        }
    }

    Swag.require(changed > 100 and keptPost > 30)
}

#test
{
    let frames = waterTestFrames()
    var waterPixels, animatedPixels, retainedPost     = 0_u32
    var changedOcean, changedSimulation, changedCrest = 0_u32
    var changedTurbidity, retainedTurbidPost          = 0_u32
    for y in WaterHeight
    {
        for x in WaterWidth
        {
            let dry   = frames[0].pixelColor(x, y)
            let river = frames[1].pixelColor(x, y)
            let later = frames[2].pixelColor(x, y)
            let ocean = frames[3].pixelColor(x, y)
            waterPixels       += waterPixelDelta(dry, river) > 8 ? 1 : 0
            animatedPixels    += waterPixelDelta(river, later) > 6 ? 1 : 0
            changedOcean      += waterPixelDelta(dry, ocean) > 8 ? 1 : 0
            changedSimulation += waterPixelDelta(ocean, frames[4].pixelColor(x, y)) > 8 ? 1 : 0
            changedCrest      += waterPixelDelta(frames[4].pixelColor(x, y), frames[5].pixelColor(x, y)) > 8 ? 1 : 0
            Swag.require(waterPixelDelta(frames[6].pixelColor(x, y), frames[7].pixelColor(x, y)) <= 1)
            let clear = frames[7].pixelColor(x, y)
            let muddy = frames[8].pixelColor(x, y)
            changedTurbidity += waterPixelDelta(clear, muddy) > 8 ? 1 : 0
            if dry.r > 150 and dry.g < 30 and dry.b < 30 and waterPixelDelta(dry, muddy) <= 1
            {
                retainedTurbidPost += 1
            }

            if dry.r > 150 and dry.g < 30 and dry.b < 30 and waterPixelDelta(dry, river) <= 1
            {
                retainedPost += 1
            }
        }
    }

    Swag.require(waterPixels > 500 and animatedPixels > 55 and changedOcean > 500 and changedSimulation > 200)
    Swag.require(retainedPost > 30 and changedCrest > 8)
    Swag.require(changedTurbidity > 100 and retainedTurbidPost > 30)
}

// The water clock cannot create caustics on a sunlit surface without slopes.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                    brdfTableSize: 16, brdfTableSamples: 16})
    var scene = waterTestBeach()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let sunlight = Vector3{0.25, 0.94, 0.22}.normalized()
    discard world.addLight({kind: .Directional, intensity: 3},
                           Matrix4x4.createLookAt({}, -sunlight, {0, 1, 0}).inverted())

    let target = expect gpu.createTarget({width: WaterWidth, height: WaterHeight})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {0, -0.3, 2.1}, pitch: Angle.fromDegrees(52),
                             distance: 5, sceneRadius: 16}
    let bodies: [1] WaterSurface = [{halfSize: {8, 8}, waveHeight: 0, rippleStrength: 0, foam: 0}]
    var views:  [1] RenderView   = [{view: renderer.createView(), camera: camera, target: target,
                                     settings: cpuRenderSettings(), waterBodies: bodies}]
    expect renderer.renderViews(ref world, views)
    let first = expect Prism.readTarget(gpu, target)
    views[0].waterTime = 1.65
    expect renderer.renderViews(ref world, views)
    let later = expect Prism.readTarget(gpu, target)
    for y in WaterHeight
    {
        for x in WaterWidth
        {
            Swag.require(waterPixelDelta(first.pixelColor(x, y), later.pixelColor(x, y)) <= 1)
        }
    }
}

#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene           = waterTestBeach()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var water: [1] WaterSurface = [{halfSize: {0, 8}}]
    var views: [1] RenderView   = [{view: renderer.createView(), camera: camera, target: target, waterBodies: water}]
    requireError(try renderer.renderViews(ref world, views), Errors.BadParameterError)
    water[0].halfSize  = {4, 4}
    water[0].turbidity = -0.5
    requireError(try renderer.renderViews(ref world, views), Errors.BadParameterError)
    water[0].turbidity     = 0.5
    water[0].turbidityTint = {0.3, 1.1, 0.2}
    requireError(try renderer.renderViews(ref world, views), Errors.BadParameterError)
    water[0].turbidityTint = {0.3, 0.6, 0.2}
    views[0].waterTime     = Swag.F64.Inf
    requireError(try renderer.renderViews(ref world, views), Errors.BadParameterError)
    Swag.require(renderer.frames.frameCount() == 0 and not renderer.water.grids[0].isValid())
}

// Water uses a directional light admitted by the same budget as raster receivers, preferring
// the procedural sun when it survives. A neutral view must not read the preceding light table.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let scene = waterTestBeach()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let toward = Vector3{0.25, 0.94, 0.22}.normalized()
    let basis  = Matrix4x4.createLookAt({}, -toward, {0, 1, 0}).inverted()
    let primary = world.addLight({kind: .Directional, intensity: 30}, basis)
    var brightest: LightHandle
    for light in 4
    {
        brightest = world.addLight({kind: .Directional, color: {1, 0, 0}, intensity: 3 + light * 2}, basis)
    }

    let target = expect gpu.createTarget({width: WaterWidth, height: WaterHeight})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {0, -0.3, 2.1}, pitch: Angle.fromDegrees(52), distance: 5, sceneRadius: 16}
    let bodies: [1] WaterSurface = [{halfSize: {8, 8}, waveHeight: 0, rippleStrength: 0, foam: 0}]
    var views: [1] RenderView = [{view: renderer.createView(), camera: camera, target: target,
                                  settings: cpuRenderSettings(), waterBodies: bodies}]
    views[0].settings.shadows.enabled      = false
    views[0].settings.environmentIntensity = 0
    views[0].settings.solarSky.enabled     = true
    views[0].settings.solarSky.sunColor    = {0, 0, 0.01}
    let exposure = views[0].settings.exposure.scale

    expect renderer.renderViews(ref world, views)
    let dimSlot = renderer.lightGrid.lightIndex(primary.slot)
    Swag.require(renderer.lightGrid.directional.count == 4)
    for index in renderer.lightGrid.directional
    {
        Swag.require(index != dimSlot)
    }
    let dim = (unwrap renderer.viewPasses).waterPasses[0].constants
    Swag.require(vector3Of(dim.sunlight.xyz).isEqualEpsilon(Vector3{9, 0, 0} * exposure, Tolerance),
                 "water keeps the dim sun instead of the brightest admitted light")
    Swag.require(vector3Of(dim.sunDirection.xyz).isEqualEpsilon(-world.lightDirection(brightest), Tolerance),
                 "water does not use the brightest admitted direction")

    views[0].settings.solarSky.sunColor = {0, 0, 1}
    expect renderer.renderViews(ref world, views)
    let solar = renderer.lightGrid.gpuLights[renderer.lightGrid.lightIndex(primary.slot)]
    let admitted = renderer.viewPasses.waterPasses[0].constants
    Swag.require(vector3Of(admitted.sunlight.xyz).isEqualEpsilon(vector3Of(solar.intensity) * exposure, Tolerance),
                 "water does not keep the admitted sun")
    Swag.require(vector3Of(admitted.sunDirection.xyz).isEqualEpsilon(-vector3Of(solar.direction), Tolerance),
                 "water does not keep the admitted sun's direction")

    views[0].settings.neutralLighting = true
    expect renderer.renderViews(ref world, views)
    let neutral = renderer.viewPasses.waterPasses[0].constants
    Swag.require(neutral.sunDirection.w == 0)
    Swag.require(vector3Of(neutral.sunlight.xyz).isZero())
}

// The camera medium also reaches opaque geometry that hides the water surface.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                    brdfTableSize: 16, brdfTableSamples: 16})
    var scene = waterTestBeach()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let target = expect gpu.createTarget({width: WaterWidth, height: WaterHeight})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {0, -1.60, 0.2}, distance: 4.8,
                             pitch: Angle.fromDegrees(16), sceneRadius: 16}
    let body:  [1] WaterSurface = [{halfSize: {8, 8}, waveHeight: 0, foam: 0, absorption: {1.3, 0.15, 0.05}}]
    var views: [1] RenderView   = [{view: renderer.createView(), camera: camera, target: target,
                                    settings: cpuRenderSettings(), background: {0.32, 0.48, 0.7, 1}}]
    expect renderer.renderViews(ref world, views)
    let dry = expect Prism.readTarget(gpu, target)
    Swag.require(livePasses(ref renderer, "water camera medium") == 0)

    views[0].waterBodies = body
    expect renderer.renderViews(ref world, views)
    let wet = expect Prism.readTarget(gpu, target)
    Swag.require(livePasses(ref renderer, "water camera medium") == 1)
    var reached = 0_u32
    for y in WaterHeight / 2 until WaterHeight
    {
        for x in WaterWidth
        {
            let a = dry.pixelColor(x, y)
            let b = wet.pixelColor(x, y)
            if a.r > a.g and cast(s32, a.r) - b.r > 15 and cast(s32, b.b) >= cast(s32, a.b) - 12
            {
                reached += 1
            }
        }
    }

    Swag.require(reached > WaterWidth * WaterHeight / 4)

    // The view may keep its borrowed frame while the texture is updated.
    var bed: [48 * 96] f32
    for ref cell in bed
    {
        deref cell = -1.6
    }

    var grid      = ShallowWaterDesc{width: 48, height: 96, cellSize: 0.25, origin: {-6, -2}, level: -0.95}
    var low       = expect ShallowWater.create(grid, bed)
    var texture   = expect ShallowWaterTexture.create(gpu, ref low)
    var simulated = body
    simulated[0].simulation = texture.surface()
    views[0].waterBodies    = simulated
    expect renderer.renderViews(ref world, views)
    Swag.require(livePasses(ref renderer, "water camera medium") == 0)

    grid.level = 0.1
    var high = expect ShallowWater.create(grid, bed)
    expect texture.update(ref high)
    expect renderer.renderViews(ref world, views)
    Swag.require(livePasses(ref renderer, "water camera medium") == 1)

    views[0].camera.target.y += 2
    expect renderer.renderViews(ref world, views)
    Swag.require(livePasses(ref renderer, "water camera medium") == 0)

    views[0].camera      = {target: {0, 0.008, 0.2}, distance: 4.8, nearClip: 0.060, sceneRadius: 16}
    views[0].waterBodies = []
    expect renderer.renderViews(ref world, views)
    let bare = expect Prism.readTarget(gpu, target)
    var flat = body
    flat[0].reflectionDistance = 0
    flat[0].rippleStrength     = 0
    views[0].waterBodies       = flat
    expect renderer.renderViews(ref world, views)
    let split = expect Prism.readTarget(gpu, target)
    Swag.require(livePasses(ref renderer, "water camera medium") == 1)
    Swag.require(livePasses(ref renderer, "waterline mask") == 1)
    var air, underwater = 0_u32
    for y in WaterHeight / 4
    {
        for x in WaterWidth
        {
            air += waterPixelDelta(bare.pixelColor(x, y), split.pixelColor(x, y)) <= 1 ? 1 : 0
            let bottom = WaterHeight - 1 - y
            underwater += waterPixelDelta(bare.pixelColor(x, bottom), split.pixelColor(x, bottom)) > 8 ? 1 : 0
        }
    }

    Swag.require(air > WaterWidth * WaterHeight / 5)
    Swag.require(underwater > WaterWidth * WaterHeight / 8)

    // Keep the fill ratio while moving the camera port back from the eye.
    views[0].camera.target.y = 0.032
    views[0].camera.nearClip = 0.24
    expect renderer.renderViews(ref world, views)
    let fartherNear = expect Prism.readTarget(gpu, target)
    air        = 0
    underwater = 0
    for y in WaterHeight / 4
    {
        for x in WaterWidth
        {
            air += waterPixelDelta(bare.pixelColor(x, y), fartherNear.pixelColor(x, y)) <= 1 ? 1 : 0
            let bottom = WaterHeight - 1 - y
            underwater += waterPixelDelta(bare.pixelColor(x, bottom), fartherNear.pixelColor(x, bottom)) > 8 ? 1 : 0
        }
    }

    Swag.require(air > WaterWidth * WaterHeight / 5)
    Swag.require(underwater > WaterWidth * WaterHeight / 8)

    // The rectangular surface and the near-plane mask use the same grid.
    grid.level = 0
    var level = expect ShallowWater.create(grid, bed)
    expect texture.update(ref level)
    flat[0].simulation = texture.surface()
    flat[0].halfSize = {8, 14}
    expect renderer.renderViews(ref world, views)
    Swag.require(renderer.water.grids[3].isValid())
    Swag.require(livePasses(ref renderer, "water surface") == 1)
    Swag.require(livePasses(ref renderer, "waterline mask") == 1)
    let simulatedSplit = expect Prism.readTarget(gpu, target)
    Swag.require(waterPixelDelta(bare.pixelColor(WaterWidth / 2, 0), simulatedSplit.pixelColor(WaterWidth / 2, 0)) <= 1)
    Swag.require(waterPixelDelta(bare.pixelColor(WaterWidth / 2, WaterHeight - 1), simulatedSplit.pixelColor(WaterWidth / 2, WaterHeight - 1)) > 8)
}

#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    checkWaterOpticalPaths(device)
    checkWaterPerspectiveExtinction(device)
}

#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    checkWaterDielectric(device)
}

#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    checkWaterDryOverlap(device)
}

#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    checkWaterReflectionEdge(device)
}

// The inlet fixture has a sloping seabed and banks on both sides of the water plane.
#test
{
    var coast  = expect Scene.load(testFixturePath("tern-inlet.gltf"))
    let bounds = coast.bounds()
    Swag.require(coast.triangleCount() > 70000 and coast.meshes.count >= 8)
    Swag.require(bounds.min.y < -2 and bounds.max.y > 2 and bounds.min.z < -25 and bounds.max.z > 25)
}

// A shoreline's normal includes the change from one surface height and chop to the other.
#test
{
    const Step = 0.001_f32
    let offset: Shading.F32x3 = [0.30, 0.25, -0.18]
    let dx:     Shading.F32x3 = [1, 0, 0]
    let dz:     Shading.F32x3 = [0, 0, 1]
    func blendAt(position, inverseExtent: Shading.F32x2)->Shading.F32x3
        => Shading.shallowWaterBlend(position * inverseExtent, inverseExtent)

    for extent in [cast(Shading.F32x2, [12, 12]), cast(Shading.F32x2, [3, 5])]
    {
        let inverse = 1 / extent
        for x in [0_f32, 0.55, 1.1, extent.x / 2, extent.x - 1.1, extent.x - 0.55, extent.x]
        {
            for z in [0_f32, 0.55, 1.1, extent.y / 2, extent.y - 1.1, extent.y - 0.55, extent.y]
            {
                let point                = cast(Shading.F32x2, [x, z])
                let blend                = blendAt(point, inverse)
                let stepX: Shading.F32x2 = [Step, 0]
                let stepZ: Shading.F32x2 = [0, Step]
                let gradientX            = (blendAt(point + stepX, inverse).x - blendAt(point - stepX, inverse).x) / (2 * Step)
                let gradientZ            = (blendAt(point + stepZ, inverse).x - blendAt(point - stepZ, inverse).x) / (2 * Step)
                for excursion in [offset, -offset]
                {
                    let tangents  = Shading.shallowWaterTangents(dx, dz, excursion, blend.yz)
                    let normal    = Shading.normalize(Swag.vecCross(tangents.z, tangents.x))
                    let reference = Shading.normalize(Swag.vecCross(dz + excursion * gradientZ, dx + excursion * gradientX))
                    Swag.require(Swag.vecLength(normal - reference) < 0.001)
                }
            }
        }
    }

    let flat  = blendAt([1.1, 6], [1.0 / 12, 1.0 / 12])
    let angle = Angle.fromRadians(Math.atan(0.25 * flat.y)).toDegrees()
    Swag.require(Math.abs(angle - 9.67) < 0.1 and Math.abs(flat.z) < 1e-5)
}
