#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A resident pool follows the CPU simulation through fog and two panes, beside a CPU ribbon.
// Different cameras use the same step. Clearing, expiration and re-emission reuse the pool.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.GpuParticleSystem.isSupported(gpu) or not gpu.features().sampledDepth or
       not Prism.ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    var renderer = expect particleRenderer(gpu)
    renderer.settings.screenSpace.temporal.jitter      = false
    renderer.settings.screenSpace.antiAliasing.enabled = false
    renderer.settings.screenSpace.occlusion.enabled    = false
    renderer.settings.screenSpace.reflections.enabled  = false
    renderer.settings.volumetricFog = {enabled: true, density: 0.08, maxDistance: 12, tileSize: 8, slices: 32,
                                       ambient: 0, temporalBlend: 0, noiseStrength: 0}
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 1}})
    scene.materials.add(Prism.Material{baseColor: {0.1, 1, 1, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    scene.materials.add(Prism.Material{baseColor: {1, 0.1, 1, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    addSquare(ref scene, 4, -2, 0)
    addSquare(ref scene, 0.9, -0.24, 1)
    addSquare(ref scene, 0.9, 0.24, 2)
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    let targetA = expect gpu.createTarget({width: 129, height: 129})
    defer gpu.destroyTarget(targetA)
    let targetB = expect gpu.createTarget({width: 129, height: 129})
    defer gpu.destroyTarget(targetB)
    let viewA = renderer.createView()
    defer renderer.destroyView(viewA)
    let viewB = renderer.createView()
    defer renderer.destroyView(viewB)

    const Capacity = 512_u32
    var system = expect Prism.GpuParticleSystem.create(gpu, Capacity)
    var cpu    = expect Prism.ParticleSystem.create(5)
    let spawns: [5] Prism.ParticleSpawn = [
        {sprite: {position: {-0.42, 0, -0.55}, radius: 0.20, emission: 3}, velocity: {0.25, 0.1, 0}, lifetime: 2, radiusScale: 1.4},
        {sprite: {position: {0, 0, 0}, radius: 0.16, emission: 3},        velocity: {0.12, 0.1, 0}, lifetime: 2, radiusScale: 1.3},
        {sprite: {position: {0.29, 0, 0.52}, radius: 0.13, emission: 3},   velocity: {0.08, 0.1, 0}, lifetime: 2, radiusScale: 1.2},
        {sprite: {position: {100, 0, 0}, radius: 0.15, emission: 3}, lifetime: 2},
        {sprite: {position: {-0.6, 0.4, 0.52}, radius: 0.15, emission: 3}, lifetime: 0.1}]
    let trail: [2] Prism.ParticleTrailPoint = [{position: {-0.67, -0.28, -0.7}, radius: 0.055},
                                              {position: {0.69, -0.28, 0.68}, radius: 0.055}]
    let trails: [1] Prism.ParticleTrailStrip = [{points: trail, emission: 1}]
    var requests: [2] Prism.RenderView = [
        {view: viewA, target: targetA, camera: frontCamera(), settings: renderer.settings, particleTrails: trails},
        {view: viewB, target: targetB, camera: frontCamera(), settings: renderer.settings, particleTrails: trails}]
    requests[1].camera.target.x += 0.2
    let wind = expect Prism.WindField{velocity: {0.1, -0.05, 0}, gustSpeed: 0.06}.prepareSample(0, 0, 0, 0.3)
    let acceleration = Vector3{0, -0.08, 0}
    for ref spawn in spawns
    {
        Swag.require(expect cpu.emit(deref spawn))
    }

    expect cpu.advance(0.25, wind, 0.8, acceleration)
    expect system.advance(0.25, wind, 0.8, acceleration, spawns)
    for ref request in requests
    {
        request.gpuParticles = ref system
    }

    expect renderer.renderViews(ref world, requests)
    let computedA = expect Prism.readTarget(gpu, targetA)
    let computedB = expect Prism.readTarget(gpu, targetB)

    let counts = expect renderer.readGpuParticleStats(viewA)
    Swag.require(counts.available and counts.live == 4 and counts.visible == 3 and counts.rejected == 1)
    Swag.require(counts.budgetRejected == 0 and counts.spawnRejected == 0 and counts.coveragePixels == 0)

    for ref request in requests
    {
        request.gpuParticles = null
        request.particles = cpu.sprites()
    }

    expect renderer.renderViews(ref world, requests)
    let referenceA = expect Prism.readTarget(gpu, targetA)
    let referenceB = expect Prism.readTarget(gpu, targetB)
    for y in 129_s32
    {
        for x in 129_s32
        {
            requireParticleColor(computedA.pixelColor(x, y), referenceA.pixelColor(x, y))
            requireParticleColor(computedB.pixelColor(x, y), referenceB.pixelColor(x, y))
        }
    }

    // With no new spawns, expiration produces an indirect draw with zero vertices.
    expect system.advance(2, wind, 0, {})
    requests[0].particles = []
    requests[0].gpuParticles = ref system
    expect renderer.renderViews(ref world, requests[0 until 1])
    let expired = expect Prism.readTarget(gpu, targetA)
    Swag.require(changedParticlePixels(ref computedA, ref expired, 38, 57) > 8, "expected a sprite behind both panes")
    Swag.require(changedParticlePixels(ref computedA, ref expired, 58, 73) > 8, "expected a sprite between the panes")
    Swag.require(changedParticlePixels(ref computedA, ref expired, 74, 94) > 8, "expected a sprite in front of both panes")

    var catalog: Commands.Catalog
    expect system.registerCommands(ref catalog, "gpu", "GPU sprite pool")
    var capacity: u32
    expect catalog.run("gpu", "prism.particles.capacity", [], func|ref capacity|(value) fail
    {
        capacity = try cast(u32, value)
    })
    Swag.require(capacity == Capacity)
    expect catalog.run("gpu", "prism.particles.clear")
    expect system.advance(0, wind, 0, {}, spawns[2 until 3])
    expect renderer.renderViews(ref world, requests[0 until 1])
    let restarted = expect Prism.readTarget(gpu, targetA)
    Swag.require(changedParticlePixels(ref restarted, ref expired, 74, 94) > 8, "expected a sprite in front of both panes")
    Swag.require(changedParticlePixels(ref restarted, ref expired, 38, 57) == 0)

    // Keep three sprites spanning the panes. A fourth exceeds the entire measured budget.
    // The tight box must also leave the CPU ribbon's alpha resolve in place.
    system.clear()
    expect system.advance(0, wind, 0, {}, spawns[0 until 3])
    requests[0].gpuParticleCoveragePixels = Swag.U32.Max
    expect renderer.renderViews(ref world, requests[0 until 1])
    let boundedReference = expect Prism.readTarget(gpu, targetA)
    let coverage = expect renderer.readGpuParticleStats(viewA)
    Swag.require(coverage.visible == 3 and coverage.coveragePixels > 0)

    system.clear()
    expect system.setBounds({{-0.83, -0.46, -0.91}, {0.64, 0.39, 0.79}})
    expect system.advance(0, wind, 0, {}, spawns[0 until 3])
    requests[0].gpuParticleCoveragePixels = coverage.coveragePixels
    expect renderer.renderViews(ref world, requests[0 until 1])
    let bounded = expect Prism.readTarget(gpu, targetA)
    for y in 129_s32
    {
        for x in 129_s32
        {
            requireParticleColor(bounded.pixelColor(x, y), boundedReference.pixelColor(x, y))
        }
    }

    system.clear()
    expect system.setBounds({{-0.83, -0.5, -0.91}, {0.71, 1.13, 1.21}})
    let budgetBatch = [spawns[0], spawns[1], spawns[2],
                       Prism.ParticleSpawn{sprite: {position: {0, 0.56, 0.58}, radius: 0.39, emission: 4}}]
    expect system.advance(0, wind, 0, {}, budgetBatch)
    requests[1].particles = []
    requests[1].gpuParticles = ref system
    requests[1].gpuParticleCoveragePixels = coverage.coveragePixels
    requests[1].camera.target.x = 24
    expect renderer.renderViews(ref world, requests)
    let budgeted = expect Prism.readTarget(gpu, targetA)
    for y in 129_s32
    {
        for x in 129_s32
        {
            requireParticleColor(budgeted.pixelColor(x, y), boundedReference.pixelColor(x, y))
        }
    }

    let accepted = expect renderer.readGpuParticleStats(viewA)
    Swag.require(accepted.live == 4 and accepted.visible == 3 and accepted.rejected == 1 and accepted.budgetRejected == 1)
    Swag.require(accepted.coveragePixels == coverage.coveragePixels)
    let outside = expect renderer.readGpuParticleStats(viewB)
    Swag.require(outside.available and outside.live == 4 and outside.visible == 0 and outside.rejected == 4)
    Swag.require(outside.budgetRejected == 0 and outside.coveragePixels == 0)
    expect renderer.registerGpuParticleViewCommands(viewA, ref catalog, "camera", "Particle camera")
    var inspected: Prism.GpuParticleViewStats
    expect catalog.run("camera", "prism.particles.viewStats", [], func|ref inspected|(value) fail
    {
        inspected = try cast(Prism.GpuParticleViewStats, value)
    })
    Swag.require(inspected.available and inspected.visible == accepted.visible and inspected.budgetRejected == 1)
    requireError(try catalog.run("camera", "prism.particles.viewStats", ["extra: 1"]), Errors.BadParameterError)

    requests[0].settings.neutralLighting = true
    let invalidBatch = [requests[1], requests[0]]
    var submissions: [2] Prism.ViewSubmission
    let frameCount   = renderer.frames.frameCount()
    requireError(try renderer.renderViews(ref world, invalidBatch, submissions), Errors.BadParameterError)
    Swag.require(renderer.frames.frameCount() == frameCount)
    Swag.require(submissions[0].status == .Skipped and submissions[1].status == .Skipped)
}

func requireParticleColor(a, b: Pixel.Color)
{
    Swag.require(Math.abs(cast(s32, a.r) - b.r) <= 2 and
                 Math.abs(cast(s32, a.g) - b.g) <= 2 and
                 Math.abs(cast(s32, a.b) - b.b) <= 2)
}

// Ignoring changes within two output levels keeps the sample robust to float rounding.
func changedParticlePixels(a, b: *const Pixel.Image, left, right: s32)->u32
{
    var changed = 0_u32
    for y in 53_s32 until 74_s32
    {
        for x in left until right
        {
            let first  = a.pixelColor(x, y)
            let second = b.pixelColor(x, y)
            if Math.abs(cast(s32, first.r) - second.r) > 2 or
               Math.abs(cast(s32, first.g) - second.g) > 2 or
               Math.abs(cast(s32, first.b) - second.b) > 2
            {
                changed += 1
            }
        }
    }

    return changed
}

// A burst overflows a full pool just as one resident expires. The surviving sprites
// include a sprite emitted from the second workgroup. The first eligible spawn takes the space.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.GpuParticleSystem.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    var renderer = expect particleRenderer(gpu)
    renderer.settings.screenSpace.temporal.jitter      = false
    renderer.settings.screenSpace.antiAliasing.enabled = false
    renderer.settings.screenSpace.occlusion.enabled    = false
    renderer.settings.screenSpace.reflections.enabled  = false
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 1}})
    addSquare(ref scene, 4, -2, 0)
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    let target = expect gpu.createTarget({width: 129, height: 129})
    defer gpu.destroyTarget(target)
    let view = renderer.createView()
    defer renderer.destroyView(view)
    const Capacity = 65_u32
    var system = expect Prism.GpuParticleSystem.create(gpu, Capacity)
    var fill: [Capacity] Prism.ParticleSpawn
    for ref spawn in fill
    {
        spawn.sprite.position.x = 100
    }

    fill[0] = {sprite: {position: {0, 0, 0}, radius: 0.13, color: {0, 1, 0, 1}, emission: 4}, lifetime: 0.1}
    fill[Capacity - 1] = {sprite: {position: {-0.42, 0, -0.5}, radius: 0.15, color: {1, 0, 0, 1}, emission: 4}}
    expect system.advance(0, {}, 0, {}, fill)

    let request = Prism.RenderView{view: view, target: target, camera: frontCamera(), settings: renderer.settings,
                                   gpuParticles: ref system}
    expect renderer.renderViews(ref world, [request])
    let filled = expect Prism.readTarget(gpu, target)
    Swag.require(filled.pixelColor(46, 64).r > 140 and filled.pixelColor(64, 64).g > 140)

    let burst: [3] Prism.ParticleSpawn = [
        {sprite: {position: {0, 0, 0}, radius: 0.13, color: {0, 1, 0, 1}, emission: 4}, lifetime: 0.1},
        {sprite: {position: {0, 0, 0}, radius: 0.13, color: {0, 0, 1, 1}, emission: 4}},
        {sprite: {position: {0.29, 0, 0.52}, radius: 0.14, color: {0, 1, 0, 1}, emission: 4}}]
    expect system.advance(0.2, {}, 0, {}, burst)
    expect renderer.renderViews(ref world, [request])
    let recycled = expect Prism.readTarget(gpu, target)
    let center   = recycled.pixelColor(64, 64)
    Swag.require(recycled.pixelColor(46, 64).r > 140, "the overflow must preserve resident sprites")
    Swag.require(center.b > 140 and center.g < 30, "the first eligible spawn must replace the expired sprite")
    Swag.require(recycled.pixelColor(82, 64).g < 30, "the excess spawn must be dropped")
    let overflow = expect renderer.readGpuParticleStats(view)
    Swag.require(overflow.live == Capacity and overflow.visible == 2 and overflow.spawnRejected == 1)
    Swag.require(overflow.rejected == Capacity - 2 and overflow.budgetRejected == 0)

    system.clear()
    for ref spawn in fill
    {
        deref spawn = {sprite: {position: {0, 0, 0.5}, radius: 0.08, emission: 1}}
    }

    expect system.advance(0, {}, 0, {}, fill)
    var budgeted = request
    budgeted.gpuParticleCoveragePixels = Swag.U32.Max
    expect renderer.renderViews(ref world, [budgeted])
    let all = expect renderer.readGpuParticleStats(view)
    Swag.require(all.visible == Capacity and all.coveragePixels > 0 and all.coveragePixels % Capacity == 0)
    let each = all.coveragePixels / Capacity
    budgeted.gpuParticleCoveragePixels = each * (Capacity - 1)
    expect renderer.renderViews(ref world, [budgeted])
    let limited = expect renderer.readGpuParticleStats(view)
    Swag.require(limited.visible == Capacity - 1 and limited.budgetRejected == 1 and limited.rejected == 1)
    Swag.require(limited.coveragePixels == budgeted.gpuParticleCoveragePixels)

    system.clear()
    expect renderer.renderViews(ref world, [budgeted])
    let empty = expect renderer.readGpuParticleStats(view)
    Swag.require(empty.available and empty.live == 0 and empty.rejected == 0 and empty.coveragePixels == 0)

}

// A view chain has no submitted outputs when the middle camera sees incompatible glass.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.GpuParticleSystem.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    var renderer = expect particleRenderer(gpu)
    var scene: Prism.Scene
    scene.materials.add({unlit: true, baseColor: {0.5, 0.3, 0.15, 1}})
    scene.materials.add({baseColor: {0.6, 0.9, 1, 0.5}, alphaMode: .Blend, transmission: 1, ior: 1})
    addSquare(ref scene, 4, -2, 0)
    addSquare(ref scene, 0.9, 0, 1)
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    let first  = expect gpu.createTarget({width: 48, height: 48, sampled: true})
    defer gpu.destroyTarget(first)
    let middle = expect gpu.createTarget({width: 48, height: 48, sampled: true})
    defer gpu.destroyTarget(middle)
    let last   = expect gpu.createTarget({width: 48, height: 48})
    defer gpu.destroyTarget(last)
    let a = renderer.createView()
    defer renderer.destroyView(a)
    let b = renderer.createView()
    defer renderer.destroyView(b)
    let c = renderer.createView()
    defer renderer.destroyView(c)

    var system = expect Prism.GpuParticleSystem.create(gpu, 8)
    let spawn = Prism.ParticleSpawn{sprite: {position: {0, 0, 0.5}, radius: 0.2, emission: 2}}
    expect system.advance(0, {}, 0, {}, [spawn])
    let sourceA: [1] Prism.ViewTexture = [{material: 0, target: first}]
    let sourceB: [1] Prism.ViewTexture = [{material: 0, target: middle}]
    var requests: [3] Prism.RenderView = [
        {view: a, target: first, camera: frontCamera(), settings: renderer.settings},
        {view: b, target: middle, camera: frontCamera(), settings: renderer.settings, textures: sourceA, gpuParticles: ref system},
        {view: c, target: last, camera: frontCamera(), settings: renderer.settings, textures: sourceB}]
    var reports: [3] Prism.ViewSubmission
    requireError(try renderer.renderViews(ref world, requests, reports), Errors.BadParameterError)
    for report in reports
    {
        Swag.require(report.status == .Skipped, "an incompatible middle view allowed a batch draw to start")
        for ticket in report.tickets
        {
            Swag.require(not ticket.isValid())
        }
    }

    // Only the GPU-particle view moves. Glass remains visible in the producer and final view.
    requests[1].camera.target.x += 30
    expect renderer.renderViews(ref world, requests, reports)
    for report in reports
    {
        Swag.require(report.status == .Submitted)
    }

    Swag.require(device.stats().stateMismatches == 0)
}

// GPU sprites can first need a pane depth or alpha capture variant after the materials are warm.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.GpuParticleSystem.isSupported(gpu) or not gpu.features().sampledDepth
    {
        reportSkippedCase()
        return
    }

    for pane in [true, false]
    {
        var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true,
                                                          brdfTableSize: 8, brdfTableSamples: 4, cook: {enabled: false}})
        renderer.settings.samples = 1
        renderer.settings.solarSky.enabled = false
        renderer.settings.environmentIntensity = 0
        var scene: Prism.Scene
        scene.materials.add({unlit: true, baseColor: {0, 0, 0, 1}})
        scene.materials.add({baseColor: {0.6, 0.9, 1, pane ? 1 : 0.5}, alphaMode: pane ? .Opaque : .Blend,
                             transmission: pane ? 1 : 0, ior: 1, roughness: 0})
        addSquare(ref scene, 4, -2, 0)
        addSquare(ref scene, 0.9, 0, 1)
        expect renderer.upload(ref scene)
        var world: Prism.RenderWorld
        world.extract(ref scene)

        let target = expect gpu.createTarget({width: 48, height: 48})
        defer gpu.destroyTarget(target)
        let view = renderer.createView()
        defer renderer.destroyView(view)
        var requests: [1] Prism.RenderView = [{view: view, target: target, camera: frontCamera(), settings: renderer.settings}]
        let clear = renderer.alphaClearPipeline
        defer renderer.alphaClearPipeline = clear
        if not pane
        {
            // Warm the ordinary transparent draw without requesting its capture variant.
            renderer.alphaClearPipeline = {}
        }

        for _ in 2
        {
            expect renderer.renderViews(ref world, requests)
            device.waitForShaderCooks()
            device.publishCompletedPipelines()
        }

        Swag.require(livePasses(ref renderer, pane ? "transmission copy" : "transparent") == 1)
        let composition = pane ? "transmission depth" : "alpha capture"
        Swag.require(livePasses(ref renderer, composition) == 0)
        renderer.alphaClearPipeline = clear
        var system = expect Prism.GpuParticleSystem.create(gpu, 8)
        let spawn = Prism.ParticleSpawn{sprite: {position: {0, 0, 0.5}, radius: 0.2, emission: 2}}
        expect system.advance(0, {}, 0, {}, [spawn])
        requests[0].gpuParticles = ref system
        expect renderer.renderViews(ref world, requests)
        Swag.require(livePasses(ref renderer, composition) == 1)
        let stats = expect renderer.readGpuParticleStats(view)
        Swag.require(stats.available and stats.visible == 1)
        Swag.require(device.stats().stateMismatches == 0)
    }
}
