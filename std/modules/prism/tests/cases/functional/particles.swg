#global private

using Core, Core.Math, Core.Errors

#test
{
    requireError(try ParticleSystem.create(0), BadParameterError)
    var particles = expect ParticleSystem.create(2)
    requireError(try particles.emit({lifetime: 0}), BadParameterError)
    Swag.require(expect particles.emit({sprite: {radius: 0.25}, lifetime: 1, radiusScale: 3}))
    Swag.require(expect particles.emit({lifetime: 0.25}))
    Swag.require(not (expect particles.emit({})))

    let wind = expect WindField{velocity: {4, 0, 0}}.prepareSample(0, 0, 0, 0)
    requireError(try particles.advance(-1, wind, 1, {}), BadParameterError)
    Swag.require(particles.sprites().count == 2)
    expect particles.advance(0.5, wind, 1, {})

    let sprites = particles.sprites()
    Swag.require(sprites.count == 1)
    Swag.require(sprites[0].position == Vector3{1, 0, 0})
    Swag.require(sprites[0].radius == 0.5 and sprites[0].color.w == 0.5)
    expect particles.advance(0.5, wind, 1, {})
    Swag.require(particles.sprites().count == 0)
    Swag.require(expect particles.emit({}))
    var catalog: Commands.Catalog
    expect particles.registerCommands(ref catalog, "fx", "Test Particles")
    Swag.require(catalog.entries("fx").count == 2)
    requireError(try catalog.run("fx", "prism.particles.clear", ["extra: 1"]), BadParameterError)
    var count = 0_u64
    expect catalog.run("fx", "prism.particles.count", [], func|ref count|(result) fail
    {
        if result is u64 as live
        {
            count = deref live
        }
    })
    Swag.require(count == 1)
    expect catalog.run("fx", "prism.particles.clear", [])
    Swag.require(particles.sprites().count == 0)
}

// Volumes use the same motion and capacity as sprites, and fade emission and extinction together.
#test
{
    var particles = expect ParticleSystem.create(1)
    Swag.require(expect particles.emitVolume({volume: {radius: 0.5, density: 2, emission: {4, 2, 1}}, velocity: {0, 2, 0},
                                              lifetime: 2, radiusScale: 3}))
    Swag.require(not (expect particles.emit({})))
    expect particles.advance(1, {}, 0, {})
    let volumes = particles.volumes()
    Swag.require(volumes.count == 1)
    Swag.require(volumes[0].position == Vector3{0, 2, 0} and volumes[0].radius == 1)
    Swag.require(volumes[0].density == 1 and volumes[0].emission == Vector3{2, 1, 0.5})
    expect particles.advance(1, {}, 0, {})
    Swag.require(particles.volumes().count == 0)
}

// Both raster paths are available in both shader languages.
#test
{
    var compiler: Vulkan.Shader.Compiler
    let prelude = Format.toString("#version 450\n%\n", VulkanPrelude)
    for capture in [false, true]
    {
        let shaders  = Renderer.particleShaders(capture)
        let vertex   = vulkanSource(shaders.vertex, prelude)
        let fragment = vulkanSource(shaders.fragment, prelude)
        discard expect compiler.compile({text: vertex, stage: .Vertex, fileName: "particle.vert"})
        discard expect compiler.compile({text: fragment, stage: .Fragment, fileName: "particle.frag"})
        discard expect compileSwagStage(shaders.swagVertex, "main")
        discard expect compileSwagStage(shaders.swagFragment, "main")
    }
}

// Binning leaves distant cell groups empty and can mark the old footprint independently.
#test
{
    let camera     = OrbitCamera{distance: 3}
    let view       = camera.viewMatrix()
    let projection = view.multiplied(camera.projectionMatrix(1))
    let frame      = CameraFrame{view: view, viewProjection: projection, planes: CullPlanes.from(projection)}
    let grid       = ParticleFogGrid{32, 32, 24, 1, 16}
    var words: [48] u32
    grid.mark(words, ref frame, {0, 0, 0, 0.1}, 1 | ParticleFogGrid.History)
    grid.mark(words, ref frame, {-0.9, 0, 0, 0.1}, ParticleFogGrid.History)
    Swag.require(words[0] == 0)
    Swag.require((words[26] & 1) != 0 and (words[26] & ParticleFogGrid.History) != 0)
    var historic = false
    for value in words where value == ParticleFogGrid.History
    {
        historic = true
    }

    Swag.require(historic)
}

// A pending head follows motion below the spacing threshold without consuming another sample.
#test
{
    requireError(try ParticleTrail.create({capacity: 1}), BadParameterError)
    var trail = expect ParticleTrail.create({capacity: 3, lifetime: 1, spacing: 0.25, tailWidthScale: 0.25})
    expect trail.advance(0, ParticleTrailPoint{position: {0, 0, 0}, radius: 0.125})
    expect trail.advance(0.25, ParticleTrailPoint{position: {0.125, 0, 0}})
    Swag.require(trail.strip().points.count == 2)
    Swag.require(trail.strip().points[0].color.w == 0.75)
    Swag.require(trail.strip().points[0].radius < 0.125)
    expect trail.advance(0.125, ParticleTrailPoint{position: {0.1875, 0, 0}})
    Swag.require(trail.strip().points.count == 2 and trail.strip().points[1].position.x == 0.1875)
    expect trail.advance(0.125, ParticleTrailPoint{position: {0.50, 0, 0}})
    expect trail.advance(0.125, ParticleTrailPoint{position: {0.75, 0, 0}})
    expect trail.advance(0.125, ParticleTrailPoint{position: {1, 0, 0}})
    let wrapped = trail.strip().points
    Swag.require(wrapped.count == 3 and wrapped[0].position.x == 0.50 and wrapped[2].position.x == 1)
    requireError(try trail.advance(1, ParticleTrailPoint{radius: -1}), BadParameterError)
    Swag.require(trail.strip().points.count == 3)
    expect trail.advance(0.875)
    Swag.require(trail.strip().points.count == 1)
    expect trail.advance(0.125)
    Swag.require(trail.strip().points.count == 0)

    expect trail.advance(0, ParticleTrailPoint{})
    var catalog: Commands.Catalog
    expect trail.registerCommands(ref catalog, "ribbon", "Test trail")
    Swag.require(catalog.entries("ribbon").count == 2)
    requireError(try catalog.run("ribbon", "prism.particleTrail.clear", ["extra: 1"]), BadParameterError)
    var count = 0_u64
    expect catalog.run("ribbon", "prism.particleTrail.count", [], func|ref count|(result) fail
    {
        if result is u64 as live
        {
            count = deref live
        }
    })
    Swag.require(count == 1)
    expect catalog.run("ribbon", "prism.particleTrail.clear", [])
    Swag.require(trail.strip().points.count == 0)
}

// One pane, two panes and uncovered pixels keep exactly the same conservative layers in both shaders.
#test
{
    const Width  = 24_u32
    const Height = 9_u32
    var nearest, rear: [Width * Height] f32
    for i in nearest.count
    {
        let x = i % Width
        nearest[i] = x < 8 ? 0.25_f32 : x < 16 ? 0.5_f32 : 1.0_f32
        rear[i]    = x < 8 ? 0.75_f32 : 1.0_f32
    }

    var reduce: ShaderTwins
    var limits: [6] Shading.F32x4
    reduce.add(limits)
    reduce.addTexture(Width, Height, .R32Float, nearest)
    reduce.addTexture(Width, Height, .R32Float, rear)
    let tileSource = ParticlePipelines.paneSource(true)
    reduce.compare!{Shading.ParticlePaneTilesPush}(ParticlePipelines.paneShaders(tileSource.toString(), true), {size: [Width, Height]},
                                                  func(push, tables)
    {
        push.destination = tables[0]
        push.nearest     = tables[1]
        push.rear        = tables[2]
        push.sampler     = tables[3]
    })

    let tiles = Swag.makeSlice(cast([*] const Shading.F32x4, reduce.swag[0].toSlice().buffer), limits.count)
    let expectedTiles: [3] Shading.F32x4 = [[0.25, 0.75, 0.25, 0.75], [0.5, 0.5, 2, -1], [1, 2, 2, -1]]
    for tile, i in tiles
    {
        let expected = expectedTiles[i % 3]
        Swag.require(tile.x == expected.x and tile.y == expected.y and tile.z == expected.z and tile.w == expected.w)
    }

    const Count = 7_u32
    const RibbonCount = Count - 1
    let inputs: [RibbonCount] Shading.F32x3 = [[-0.66, -0.75, -0.75], [-0.66, 0, 0], [-0.66, 0.75, 0.75],
                                               [-0.66, -0.75, 0.75], [0, 0.25, 0.25], [0.66, 0.75, 0.75]]
    var records: [Count + 2 * RibbonCount] Shading.ParticleRecord
    for item, i in inputs
    {
        let end = Count + i * 2
        records[i]       = {sphere: [item.x - 0.015, 0, item.y, 0], effect: [0, 0, cast(f32, end), 0]}
        records[end]     = {sphere: [item.x + 0.015, 0, item.z, 0], effect: [0, 0.05, 0, 0]}
        records[end + 1] = {sphere: [0, 0.05, 0, 0]}
    }

    var classify: ShaderTwins
    classify.add(records)
    classify.add(tiles)
    classify.add([0_u32, 0, 0, 0, 0, 0, 0])
    let projection: Shading.Columns4x4 = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]]
    let maskSource = ParticlePipelines.paneSource(false)
    classify.compare!{Shading.ParticlePaneMaskPush}(ParticlePipelines.paneShaders(maskSource.toString(), false),
                                                   {projection: projection, size: [Width, Height], count: Count}, func(push, tables)
    {
        push.records     = tables[0]
        push.tiles       = tables[1]
        push.destination = tables[2]
    })

    let masks = cast([*] const u32, classify.swag[2].toSlice().buffer)
    let expected = [1_u32, 16, 2, 19, 2, 1, 19]
    for mask, i in expected
    {
        Swag.require(masks[i] == mask)
    }
}
