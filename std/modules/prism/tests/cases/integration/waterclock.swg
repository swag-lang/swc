#global private

using Core, Core.Math

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    checkWaterSpectrumTime(device)
}

struct SpectrumClockProbe
{
    target: u32
    frequency, wholeTime, fractionalTime: f32
}

#[Swag.Shader.Compute(1)]
func sampleSpectrumClock(push: SpectrumClockProbe)
{
    Shading.writableAt!{Shading.F32x2}(push.target)[0] = Shading.waterSpectrumRotation(push.frequency, push.wholeTime, push.fractionalTime)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let code = Swag.shaderOf(sampleSpectrumClock)
    let pipeline = expect gpu.createComputePipeline({shaders: {compute: code}})
    defer gpu.destroyPipeline(pipeline)
    const Bytes = #sizeof(Shading.F32x2)
    let value    = expect gpu.createBuffer({size: Bytes, usage: .Storage | .CopySource}, [])
    let readback = expect gpu.createBuffer({size: Bytes, usage: .CopyDest, memory: .Readback}, [])
    let entry    = expect gpu.createBufferDescriptor(value, 0, 0)
    defer
    {
        gpu.destroyDescriptor(entry)
        gpu.destroyBuffer(readback)
        gpu.destroyBuffer(value)
    }

    const Time = 604800_f64 + 1.0_f64 / 60
    let whole = cast(f32, Time)
    let fraction = cast(f32, Time - whole)
    for frequency in [-21.2_f32, -4.7, -0.26, 0.11, 0.87, 2.8, 24.9]
    {
        var commands: CommandList
        commands.barrier(Barrier.ofBuffer(value, .AnyRead, .ShaderWrite))
        commands.setPipeline(pipeline)
        commands.setPushConstants(SpectrumClockProbe{entry.index, frequency, whole, fraction})
        commands.dispatch(1)
        commands.barrier(Barrier.ofBuffer(value, .ShaderWrite, .CopySource))
        commands.copyBuffer(value, 0, readback, 0, Bytes)
        commands.barrier(Barrier.ofBuffer(value, .CopySource, .AnyRead))
        expect gpu.wait(expect submitList(gpu, ref commands))
        expect gpu.invalidateBuffer(readback, 0, Bytes)
        var phase: [2] f32
        Memory.copy(ref phase, (expect gpu.mapBuffer(readback)).buffer, Bytes)
        let angle = Math.wrap(frequency * Time, -ConstF64.Pi, ConstF64.Pi)
        Swag.check(Math.abs(phase[0] - Math.cos(angle)) < 0.00002 and Math.abs(phase[1] - Math.sin(angle)) < 0.00002,
                   Format.toString("Spectrum frequency %: Vulkan phase % %, reference % %",
                                   frequency, phase[0], phase[1], Math.cos(angle), Math.sin(angle)))
    }
}

// Rebase the camera and water at a fixed time, keeping both at the same absolute positions.
// The bounded waves, ocean cascades, surface detail and caustics retain their phases.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().compute or not gpu.features().storageTextures
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    var scene = screenCube()
    scene.roots.clear()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)

    let display = expect gpu.createTarget({width: 48, height: 36})
    defer gpu.destroyTarget(display)
    let camera = OrbitCamera{pitch: Angle.fromDegrees(28), distance: 9, sceneRadius: 16}
    let body = WaterSurface{center: {0.7, -0.5}, halfSize: {8, 8}, wind: {0.4, -0.8}, current: {0.7, -0.3},
                            waveHeight: 0.22, wavelength: 7.3}
    var bodies = [body]
    var views: [1] RenderView = [{view: renderer.createView(), camera, target: display, settings: cpuRenderSettings(),
                                 background: {0.12, 0.28, 0.46, 1}, waterBodies: bodies, waterTime: 1.65}]

    func requirePhase(first, second, period: f32)
    {
        let distance = Math.abs(Math.wrap(first - second, -period * 0.5, period * 0.5))
        Swag.require(distance < 0.0002, "rebasing the water changed its sampled phase")
    }

    for home in [WorldCell{}, WorldCell{134_217_726, -134_217_727}]
    {
        for geometry in [WaterGeometry.Bounded, WaterGeometry.Ocean]
        {
            expect cells.setGridOrigin(home, 128)
            views[0].camera = camera
            bodies[0] = body
            bodies[0].geometry = geometry
            expect renderer.renderViews(ref world, views)

            let original = ref (unwrap renderer.viewPasses).waterPasses[0]
            let initial  = original.constants
            let caustic  = original.causticBody(views[0].waterTime)
            let first    = expect Prism.readTarget(gpu, display)

            let shift = Vector3{128, 0, -128}
            expect cells.setGridOrigin({home.x + 1, home.z - 1}, 128)
            views[0].camera.target -= shift
            bodies[0].center -= Vector2{shift.x, shift.z}
            expect renderer.renderViews(ref world, views)
            let updated = ref renderer.viewPasses.waterPasses[0]
            let next    = ref updated.constants
            let nextCaustic = updated.causticBody(views[0].waterTime)

            for wave, index in initial.waves
            {
                requirePhase(wave.w, next.waves[index].w, ConstF32.TwoPi)
            }

            for band in 4
            {
                requirePhase(initial.ripplePhases[band], next.ripplePhases[band], 1)
                requirePhase(initial.streamPhases[band], next.streamPhases[band], 1)
            }

            requirePhase(caustic.flow.x, nextCaustic.flow.x, 1)
            requirePhase(caustic.flow.y, nextCaustic.flow.y, 1)
            requirePhase(caustic.capillary.x, nextCaustic.capillary.x, 1)
            requirePhase(caustic.capillary.y, nextCaustic.capillary.y, 1)
            for band in 3
            {
                requirePhase(initial.cascadeOrigins[band].x, next.cascadeOrigins[band].x, 1)
                requirePhase(initial.cascadeOrigins[band].y, next.cascadeOrigins[band].y, 1)
            }

            Swag.require(Math.abs(initial.origin.x - (next.origin.x + shift.x)) < 0.0002)
            Swag.require(Math.abs(initial.origin.z - (next.origin.z + shift.z)) < 0.0002)
            let second = expect Prism.readTarget(gpu, display)
            var changed = 0_u32
            for y in first.height
            {
                for x in first.width
                {
                    let a = first.pixelColor(x, y)
                    let b = second.pixelColor(x, y)
                    if Math.abs(cast(s32, a.r) - b.r) > 2 or Math.abs(cast(s32, a.g) - b.g) > 2 or Math.abs(cast(s32, a.b) - b.b) > 2
                    {
                        changed += 1
                    }
                }
            }

            Swag.require(changed < first.width * first.height / 50, "rebasing changed the rendered water")
        }
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// An enlarged view of the ocean still resolves the animation of distant swells.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().compute or not gpu.features().storageTextures
    {
        reportSkippedCase()
        return
    }

    var scene: Scene
    scene.lights.add({kind: .Directional, intensity: 9, color: {1, 0.77, 0.49}})
    var sun = Node{light: 0, hasMatrix: true}
    sun.matrix = Matrix4x4.createLookAt({}, {-0.045, -0.162, 1}, {0, 1, 0}).inverted()
    scene.nodes.add(#move sun)
    scene.roots.add(0)
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}, brdfTableSize: 8, brdfTableSamples: 4})
    expect renderer.upload(ref scene)

    let display = expect gpu.createTarget({width: 385, height: 217})
    defer gpu.destroyTarget(display)
    let view = renderer.createView()
    defer renderer.destroyView(view)
    var settings = cpuRenderSettings()
    settings.environmentIntensity = 0
    settings.shadows.enabled      = false
    settings.toneMapper           = .PbrNeutral
    settings.exposure             = {0.72}

    let camera = OrbitCamera{target: {0, 0, -142}, distance: 142, pitch: Angle.fromDegrees(9.2),
                             yaw: Angle.fromDegrees(2.4), sceneRadius: 900, nearClip: 0.05, verticalFov: Angle.fromDegrees(14)}
    var bodies = [WaterSurface{geometry: .Ocean, wavelength: 12.5, waveHeight: 0.63, wind: {0.38, -1}, roughness: 0.14,
                               foam: 0, reflectionDistance: 0, rippleStrength: 0}]
    var views: [1] RenderView = [{view, camera, target: display, settings: settings,
                                  background: {0.12, 0.21, 0.37, 1}, waterBodies: bodies, waterTime: 27.5}]
    for height in [0.63_f32, 0]
    {
        bodies[0].waveHeight = height
        views[0].waterTime   = 27.5
        expect renderer.renderViews(ref world, views)
        let first = expect Prism.readTarget(gpu, display)
        views[0].waterTime = 28.7
        expect renderer.renderViews(ref world, views)
        let next = expect Prism.readTarget(gpu, display)

        var changed: u32
        for y in 30_s32 until 100
        {
            for x in 195_s32 until 330
            {
                let difference = Math.abs(cast(s32, next.pixelColor(x, y).r) - cast(s32, first.pixelColor(x, y).r))
                changed += difference >= 5 ? 1 : 0
            }
        }

        if height > 0
        {
            Swag.require(changed > 800, "the telephoto view lost the animated swell beyond the fine ocean mesh")
        }
        else
        {
            Swag.require(changed == 0, "flat water changes with the spectrum clock")
        }
    }
}
