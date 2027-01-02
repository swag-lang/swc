#global internal

using Core, Core.Math

// Read the unquantized display color with the clamp tone mapper, then undo its sRGB transfer.
private func waterOpticalSample(gpu: IDevice, target: TargetHandle, x, y: u32)->Shading.F32x3
{
    let readback = expect gpu.readTargetTexels(target)
    let pixel    = Gpu.readTexel(readback.format, readback.bytes.storage(), cast(u64, y) * readback.width + x)
    return Shading.decodeSrgb(cast(Shading.F32x3, [pixel[0], pixel[1], pixel[2]]))
}

// A dry simulated upper body cannot take ownership away from the water below it.
func checkWaterDryOverlap(gpu: IDevice)
{
    const Size  = 21_u32
    const Cells = 24_u32
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 16, brdfTableSamples: 16})
    let target = expect gpu.createTarget({width: Size, height: Size, format: .Rgba16Float})
    defer gpu.destroyTarget(target)
    var world: RenderWorld
    var bed: [Cells * Cells] f32
    for ref level in bed
    {
        deref level = 1.5
    }

    var simulation = expect ShallowWater.create({width: Cells, height: Cells, origin: {-6, -6}, cellSize: 0.5, level: 1}, bed)
    var texture    = expect ShallowWaterTexture.create(gpu, ref simulation)
    let lower: [1] WaterSurface = [{halfSize: {6, 6}, waveHeight: 0, rippleStrength: 0, foam: 0,
                                     absorption: {0.50, 0.10, 0.02}, scattering: {}}]
    let upper = WaterSurface{halfSize: {6, 6}, elevation: 1, waveHeight: 0, rippleStrength: 0, foam: 0,
                             absorption: {0.02, 0.10, 0.50}, scattering: {}, simulation: texture.surface()}
    let ordered = [upper, lower[0]]
    let reversed = [lower[0], upper]
    var views: [1] RenderView = [{view: renderer.createView(), target: target, settings: cpuRenderSettings(),
                                  camera: {target: {0, -2, 0}, distance: 2, pitch: Angle.fromDegrees(15),
                                           nearClip: 0.08, sceneRadius: 16, verticalFov: Angle.fromDegrees(12)},
                                  background: {0.56, 0.72, 0.89, 1}}]
    var baseline: Shading.F32x3
    for halfHeight, i in [0_f32, 0.15_f32]
    {
        views[0].camera.halfHeight = halfHeight
        views[0].settings.samples  = i == 0 ? 1 : 4
        views[0].waterBodies       = lower
        expect renderer.renderViews(ref world, views)
        let reference = waterOpticalSample(gpu, target, Size / 2, Size / 2)
        Swag.require(reference.x < 0.1 and reference.z > 0.05)
        baseline = reference

        for bodies in [ordered, reversed]
        {
            views[0].waterBodies = bodies
            expect renderer.renderViews(ref world, views)
            let actual = waterOpticalSample(gpu, target, Size / 2, Size / 2)
            Swag.check(Swag.vecAll(Swag.abs(actual - reference) < Shading.splat3(0.002)),
                       Format.toString("Dry overlap at % samples: radiance % instead of %",
                                       views[0].settings.samples, vector3Of(actual), vector3Of(reference)))
        }
    }

    // The overlap becomes eligible as the borrowed texture acquires wet cells.
    for ref level in bed
    {
        deref level = -2.0
    }

    let refilled = expect ShallowWater.create(simulation.desc, bed)
    expect texture.update(ref refilled)
    views[0].waterBodies = ordered
    expect renderer.renderViews(ref world, views)
    let flooded = waterOpticalSample(gpu, target, Size / 2, Size / 2)
    Swag.check(flooded.x > baseline.x + 0.03 and flooded.z < baseline.z - 0.03,
               Format.toString("Refilled overlap: radiance % versus lower body %", vector3Of(flooded), vector3Of(baseline)))
}

// Compute unpolarized power reflectance using Snell's law and the two polarizations.
private func dielectricReflectance(incidence: f64, above: bool)->f32
{
    let incident    = above ? 1.0_f64 : 1.333_f64
    let transmitted = above ? 1.333_f64 : 1.0_f64
    let sine        = incident * Math.sin(incidence) / transmitted
    if sine >= 1
    {
        return 1
    }

    let refraction = Math.asin(sine)
    let cosIn      = Math.cos(incidence)
    let cosOut     = Math.cos(refraction)
    let s          = (incident * cosIn - transmitted * cosOut) / (incident * cosIn + transmitted * cosOut)
    let p          = (transmitted * cosIn - incident * cosOut) / (transmitted * cosIn + incident * cosOut)
    return cast(f32, 0.5 * (s * s + p * p))
}

// Change only the radiance behind a flat interface to isolate direct transmission.
func checkWaterDielectric(gpu: IDevice)
{
    const Size = 21_u32
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 16, brdfTableSamples: 16})
    let reflectionSource = Vector3{0.25, 0.50, 0.75}
    expect renderer.useEnvironment(constantImage(reflectionSource), {cubeSize: 8, specularSize: 8, specularLowestSize: 8,
                                                                      specularSamples: 16, irradianceSize: 4, sheenSize: 8, sheenSamples: 16},
                                    panorama: false)
    let target = expect gpu.createTarget({width: Size, height: Size, format: .Rgba16Float})
    defer gpu.destroyTarget(target)
    var world: RenderWorld
    let flat = WaterSurface{halfSize: {16, 16}, waveHeight: 0, reflectionDistance: 0,
                            rippleStrength: 0, absorption: {}, scattering: {}, foam: 0}
    var body = [flat]
    let bright = Vector4{0.56, 0.72, 0.89, 1}
    let black  = Vector4{0, 0, 0, 1}
    let sky    = Vector3{0.25, 0.37, 0.51}
    var views: [1] RenderView = [{view: renderer.createView(), target: target,
                                  camera: {distance: 4, sceneRadius: 16, halfHeight: 0.2,
                                           nearClip: 0.08, verticalFov: Angle.fromDegrees(2)},
                                  settings: cpuRenderSettings(), background: bright}]
    for samples in [1_u32, 4_u32]
    {
        views[0].settings.samples   = samples
        views[0].camera.halfHeight  = samples == 1 ? 0.2 : 0
        views[0].camera.pitch       = Angle.fromDegrees(60)
        views[0].background         = bright
        views[0].waterBodies        = []
        expect renderer.renderViews(ref world, views)
        let bare = waterOpticalSample(gpu, target, Size / 2, Size / 2)
        Swag.require(Swag.vecAll(bare > Shading.splat3(0.20)))
        views[0].waterBodies = body
        for signedDegrees in [1_f32, 45, 70, 85, -1, -35, -48.1, -49.1, -70]
        {
            let above     = signedDegrees > 0
            let degrees   = Math.abs(signedDegrees)
            let incidence = cast(f64, degrees) * ConstF64.Pi / 180
            let reference = dielectricReflectance(incidence, above)
            views[0].camera.pitch = Angle.fromDegrees((above ? 1 : -1) * (90 - degrees))
            views[0].background   = black
            expect renderer.renderViews(ref world, views)
            let reflected = waterOpticalSample(gpu, target, Size / 2, Size / 2)
            views[0].background = bright
            expect renderer.renderViews(ref world, views)
            let mixed        = waterOpticalSample(gpu, target, Size / 2, Size / 2)
            let transmission = (mixed - reflected) / bare
            let reflection   = reflected / vectorOf(reflectionSource * (views[0].settings.exposure.scale * views[0].settings.environmentIntensity))
            let tolerance    = Shading.splat3(0.005)
            Swag.check(Swag.vecAll(Swag.abs(transmission - (1 - reference)) < tolerance) and
                       Swag.vecAll(Swag.abs(reflection - reference) < tolerance),
                       Format.toString("Incidence % degrees, % samples: reflection % transmission %, reference % / %",
                                       signedDegrees, samples, vector3Of(reflection), vector3Of(transmission), reference, 1 - reference))

            if signedDegrees == 45
            {
                // With sky behind the interface, the 80 m fallback distance is known.
                body[0].absorption    = {0.016, 0.014, 0.009}
                body[0].scattering    = {0.005, 0.017, 0.001}
                body[0].turbidity     = 0.011
                body[0].turbidityTint = {0.7, 0.4, 0.5}
                views[0].background   = black
                expect renderer.renderViews(ref world, views)
                let dark = waterOpticalSample(gpu, target, Size / 2, Size / 2)
                views[0].background = bright
                expect renderer.renderViews(ref world, views)
                let lit = waterOpticalSample(gpu, target, Size / 2, Size / 2)

                let extinction = vectorOf(body[0].absorption + body[0].scattering) + body[0].turbidity
                let beam       = Swag.exp(-extinction * 80)
                let scatter    = vectorOf(body[0].scattering + body[0].turbidityTint * body[0].turbidity)
                let incoming   = vectorOf(sky * (0.68 * views[0].settings.exposure.scale))
                let expected   = incoming * scatter / extinction * ((1 - reference) * (1 - beam))
                Swag.check(Swag.vecAll(Swag.abs(dark - reflected - expected) < tolerance) and
                           Swag.vecAll(Swag.abs((lit - dark) / bare - (1 - reference) * beam) < tolerance),
                           Format.toString("Turbid water, % samples: in-scattering % instead of %, transmission %",
                                           samples, vector3Of(dark - reflected), vector3Of(expected), vector3Of((lit - dark) / bare)))
                body[0] = flat
            }
        }
    }
}

// The left stripe lies on the straight ray and the right stripe on the bent
// ray. The bent ray supplies the transmitted marking on the flat bed.
private func checkWaterPlanarRefraction(gpu: IDevice)
{
    const Size = 21_u32
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 16, brdfTableSamples: 16})
    var scene: Scene
    scene.materials.add({baseColor: {0.02, 0.02, 0.02, 1}, unlit: true})
    scene.materials.add({baseColor: {0.9, 0.9, 0.9, 1}, unlit: true})
    var floor = primitiveOf(0)
    addQuad(ref floor, {-3, -0.25, 3}, {6, 0, 0}, {0, 0, -6})
    var stripes = primitiveOf(1)
    addQuad(ref stripes, {-0.12, -0.249, -0.22}, {0.12, 0, 0}, {0, 0, -0.065})
    addQuad(ref stripes, {0, -0.249, -0.128}, {0.12, 0, 0}, {0, 0, -0.057})
    var parts: Array!{Primitive}
    parts.add(#move floor)
    parts.add(#move stripes)
    placeMesh(ref scene, #move parts)
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    var world: RenderWorld
    world.extract(ref scene)

    let target = expect gpu.createTarget({width: Size, height: Size, format: .Rgba16Float})
    defer gpu.destroyTarget(target)
    let water: [1] WaterSurface = [{waveHeight: 0, rippleStrength: 0, foam: 0, reflectionDistance: 0, absorption: {}, scattering: {}}]
    var views: [1] RenderView = [{view: renderer.createView(), target: target, settings: cpuRenderSettings(),
                                  camera: {distance: 4, sceneRadius: 16, halfHeight: 0.2, nearClip: 0.08,
                                           pitch: Angle.fromDegrees(45)}}]
    let center = Size / 2
    for samples in [1_u32, 4_u32]
    {
        views[0].settings.samples = samples
        views[0].waterBodies = []
        expect renderer.renderViews(ref world, views)
        let bare = waterOpticalSample(gpu, target, center - 2, center).x
        let dark = waterOpticalSample(gpu, target, center + 2, center).x
        Swag.require(bare > dark + 0.3)

        views[0].waterBodies = water
        expect renderer.renderViews(ref world, views)
        let direct = waterOpticalSample(gpu, target, center - 2, center).x
        let bent   = waterOpticalSample(gpu, target, center + 2, center).x
        let empty  = waterOpticalSample(gpu, target, 1, center).x
        Swag.check(Math.abs(direct - empty) < 0.008, "the submerged stripe still shows along the straight ray")
        Swag.check(bent - empty > 0.92 * (bare - dark), "the stripe loses radiance on the refracted ray")
    }
}

// The wider target keeps the post away from the border at the same projection
// scale. The reflected red signal should agree in their common part of the view.
func checkWaterReflectionEdge(gpu: IDevice)
{
    const Width  = 256_u32
    const Height = 144_u32
    const Pad    = 80_u32
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    let target = expect gpu.createTarget({width: Width, height: Height, format: .Rgba16Float})
    defer gpu.destroyTarget(target)
    let wider = expect gpu.createTarget({width: Width + 2 * Pad, height: Height, format: .Rgba16Float})
    defer gpu.destroyTarget(wider)

    var scene: Scene
    scene.materials.add(Material{baseColor: {0.92, 0.21, 0.06, 1}, unlit: true})
    var post = primitiveOf(0)
    addQuad(ref post, {6.86, 0, -8}, {0.50, 0, 0}, {0, 3.2, 0})
    var parts: Array!{Primitive}
    parts.add(#move post)
    placeMesh(ref scene, #move parts)
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    var world: RenderWorld
    world.extract(ref scene)

    let camera = OrbitCamera{target: {-0.42, 0, -6}, distance: 12, pitch: Angle.fromDegrees(13),
                             sceneRadius: 38, nearClip: 0.12, verticalFov: Angle.fromDegrees(37)}
    var settings = cpuRenderSettings()
    settings.environmentIntensity = 0
    settings.exposure = {0.88}
    var water: [1] WaterSurface = [{halfSize: {28, 20}, center: {0, -7.5}, waveHeight: 0,
                                    roughness: 0.042, foam: 0, rippleStrength: 0}]
    var views: [1] RenderView = [{view: renderer.createView(), camera: camera, settings: settings,
                                  waterBodies: water, background: {0.10, 0.18, 0.25, 1}}]
    var signal: [2] f32
    for view, i in [target, wider]
    {
        views[0].target = view
        let offset = i == 0 ? 0_u32 : Pad
        for reach in [0_f32, 32_f32]
        {
            water[0].reflectionDistance = reach
            expect renderer.renderViews(ref world, views)
            let readback = expect gpu.readTargetTexels(view)
            let sign     = reach == 0 ? -1.0_f32 : 1.0_f32
            for y in 72 until 108
            {
                for x in 220 until Width
                {
                    let pixel = Gpu.readTexel(readback.format, readback.bytes.storage(), cast(u64, y) * readback.width + offset + x)
                    signal[i] += sign * Shading.decodeSrgb(pixel[0])
                }
            }
        }
    }

    Swag.check(signal[1] > 4 and signal[0] > signal[1] * 0.65,
               Format.toString("Red reflection near the border % versus the wider view %", signal[0], signal[1]))
}

// A flat surface and a uniform receiver give independent Beer–Lambert references.
func checkWaterOpticalPaths(gpu: IDevice)
{
    checkWaterPlanarRefraction(gpu)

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
    settleUploadedImages(ref renderer)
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
    settleUploadedImages(ref renderer)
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

// A perspective ray measures the wet segment even when its entry is clipped.
func checkWaterPerspectiveExtinction(gpu: IDevice)
{
    const Size = 33_u32
    const Distance = 0.82_f32
    let extinction = Vector3{1.35, 0.46, 0.19}
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 16, brdfTableSamples: 16})
    var receiver = primitiveOf(0)
    addQuad(ref receiver, {-2, -2, -Distance}, {4, 0, 0}, {0, 1.98, 0})
    var parts: Array!{Primitive}
    parts.add(#move receiver)
    var scene: Scene
    scene.materials.add(Material{baseColor: {0.8, 0.65, 0.5, 1}, unlit: true})
    placeMesh(ref scene, #move parts)
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    var world: RenderWorld
    world.extract(ref scene)

    let target = expect gpu.createTarget({width: Size, height: Size, format: .Rgba16Float})
    defer gpu.destroyTarget(target)
    let pitch = Angle.fromDegrees(25)
    var camera = OrbitCamera{distance: 2, pitch: pitch, verticalFov: Angle.fromDegrees(30), sceneRadius: 16}
    let water: [1] WaterSurface = [{halfSize: {4, 4}, waveHeight: 0, rippleStrength: 0, foam: 0,
                                    reflectionDistance: 0, absorption: extinction, scattering: {}}]
    var views: [1] RenderView = [{view: renderer.createView(), target: target, settings: cpuRenderSettings()}]

    for samples in [1_u32, 4_u32]
    {
        views[0].settings.samples = samples
        for nearClip in [0.16_f32, 0.32_f32]
        {
            camera.nearClip = nearClip
            for height in [0.03_f32, 0.004_f32, -0.004_f32, -0.25_f32, -0.72_f32]
            {
                camera.target = {0, height - camera.distance * pitch.sin(), -camera.distance * pitch.cos()}
                views[0].camera      = camera
                views[0].waterBodies = []
                expect renderer.renderViews(ref world, views)
                let dry = waterOpticalSample(gpu, target, Size / 2, Size / 2)

                views[0].waterBodies = water
                expect renderer.renderViews(ref world, views)
                let transmission = waterOpticalSample(gpu, target, Size / 2, Size / 2) / dry
                let wetLength    = Distance / pitch.cos() - Math.max(height, 0_f32) / pitch.sin()
                let expected     = Swag.exp(-vectorOf(extinction) * wetLength)
                Swag.check(Swag.vecAll(Swag.abs(transmission - expected) < Shading.splat3(0.008)),
                           Format.toString("Perspective at % m, near % m and % samples: transmission % instead of %",
                                           height, nearClip, samples, vector3Of(transmission), vector3Of(expected)))
            }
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
        settleUploadedImages(ref renderer)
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
    settleUploadedImages(ref renderer)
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
