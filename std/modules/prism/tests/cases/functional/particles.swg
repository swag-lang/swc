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


// The only two slots go to the dense and emissive puffs, independent of how the caller orders them.
#test
{
    let projection = Matrix4x4.createPerspective(1, 1, 0.1, 20)
    let camera = CameraFrame{view: Matrix4x4.createIdentity(), projection: projection, viewProjection: projection,
                             outputProjection: projection, planes: CullPlanes.from(projection)}
    let grid = FogVolumeGrid{columns: 16, rows: 16, slices: 24, near: 0.1, far: 20}
    let faint   = ParticleVolume{position: {0, 0, -1.5}, radius: 0.3, density: 0.01}
    let dense   = ParticleVolume{position: {-0.25, 0, -5}, radius: 0.6, density: 1.8}
    let emissive = ParticleVolume{position: {0.35, 0, -6}, radius: 0.6, density: 0, emission: {4, 1, 0}}
    for puffs in [[faint, dense, emissive], [emissive, faint, dense], [dense, emissive, faint]]
    {
        var screen: ScreenSpaceLighting
        let admitted = screen.appendFogMedia(ref camera, grid, puffs, 2, [])
        Swag.require(admitted.count == 2 and admitted.bins)
        let first = screen.fogVolumeTexels[1]
        let other = screen.fogVolumeTexels[4]
        Swag.check((first.w == 1.8 and other.x == 4) or (other.w == 1.8 and first.x == 4),
                   "a faint puff took a slot from an optically significant puff")
        screen.fogVolumeTexels.clear()
        let removed = screen.appendFogMedia(ref camera, grid, puffs, 0, [])
        Swag.require(removed.count == 0 and removed.bins)
        Swag.require(screen.previousParticleFog.isEmpty())
        screen.fogVolumeTexels.clear()
        let empty = screen.appendFogMedia(ref camera, grid, puffs, 0, [])
        Swag.require(empty.count == 0 and not empty.bins)
    }
}

// Expiring and newly emitted sprites cannot borrow another sprite's pose after compaction.
#test
{
    var particles = expect ParticleSystem.create(2)
    Swag.require(expect particles.emit({velocity: {4, 0, 0}, lifetime: 0.5, radiusScale: 2}))
    Swag.require(expect particles.emit({sprite: {position: {0, 3, 0}}, velocity: {2, 0, 0}, lifetime: 2}))
    expect particles.advanceInterpolated(1, {}, 0, {})
    Swag.require(expect particles.emit({sprite: {position: {6, 0, 0}}, lifetime: 2}))

    var displayed: Array!{ParticleSprite}
    expect particles.sampleSprites(0.25, ref displayed)
    Swag.require(displayed.count == 2)
    Swag.require(displayed[0].position == Vector3{1, 0, 0} and displayed[0].color.w == 0.5)
    Swag.require(Math.abs(displayed[0].radius - 0.15) < 1e-6)
    Swag.require(displayed[1].position == Vector3{0.5, 3, 0} and displayed[1].color.w == 0.875)

    expect particles.sampleSprites(0.50, ref displayed)
    Swag.require(displayed.count == 1 and displayed[0].position == Vector3{1, 3, 0})
    expect particles.advanceInterpolated(0, {}, 0, {})
    expect particles.sampleSprites(1.0_f64 - 1e-12, ref displayed)
    Swag.require(displayed.count == 1 and displayed[0].position == Vector3{2, 3, 0})
    expect particles.sampleSprites(1, ref displayed)
    Swag.require(displayed.count == 2 and displayed[1].position == Vector3{6, 0, 0})
    requireError(try particles.sampleSprites(-0.1, ref displayed), BadParameterError)
    Swag.require(displayed.count == 2)

    expect particles.advance(0.25, {}, 0, {})
    expect particles.sampleSprites(0, ref displayed)
    Swag.require(displayed.count == 2 and displayed[0].position == Vector3{2.5, 3, 0})
    particles.clear()
    expect particles.sampleSprites(0, ref displayed)
    Swag.require(displayed.isEmpty())
}

// The sorted and the captured raster paths compile.
#test
{
    for capture in [false, true]
    {
        let shaders = Renderer.particleShaders(capture)
        discard expect compileStage(shaders.vertex)
        discard expect compileStage(shaders.fragment)
    }
}

// Binning leaves distant cell groups empty and can mark the old footprint independently.
#test
{
    let camera     = OrbitCamera{distance: 3}
    let view       = camera.viewMatrix()
    let projection = view.multiplied(camera.projectionMatrix(1))
    let frame      = CameraFrame{view: view, viewProjection: projection, planes: CullPlanes.from(projection)}
    let grid       = FogVolumeGrid{32, 32, 24, 1, 16}
    var words: [48] u32
    grid.mark(words, ref frame, {0, 0, 0, 0.1}, 1 | Shading.FogParticleHistory)
    grid.mark(words, ref frame, {-0.9, 0, 0, 0.1}, Shading.FogParticleHistory)
    Swag.require(words[0] == 0)
    Swag.require((words[26] & 1) != 0 and (words[26] & Shading.FogParticleHistory) != 0)
    var historic = false
    for value in words where value == Shading.FogParticleHistory
    {
        historic = true
    }

    Swag.require(historic)
}

// A turn keeps the preceding head with its original age and appearance. An update at the
// same position and tiny movements around a resting head leave the sample history alone.
#test
{
    var trail = expect ParticleTrail.create({capacity: 3, lifetime: 1, spacing: 1, tailWidthScale: 1})
    let corner = ParticleTrailPoint{position: {0.5, 0, 0}, radius: 0.1, color: {0.25, 0.5, 1, 0.8}}
    let head   = ParticleTrailPoint{position: {0.55, 0.125, 0}}
    expect trail.advance(0, ParticleTrailPoint{})
    expect trail.advance(0.25, corner)
    expect trail.advance(0.25, head)
    let turned = trail.strip().points
    Swag.require(turned.count == 3 and turned[1].position == corner.position and turned[2].position == head.position)
    Swag.require(turned[1].radius == corner.radius and turned[1].color.w == corner.color.w * 0.75)

    expect trail.advance(0.125, head)
    Swag.require(trail.strip().points.count == 3)
    expect trail.advance(0.625)
    Swag.require(trail.strip().points.count == 1 and trail.strip().points[0].position == head.position)

    trail.clear()
    expect trail.advance(0, ParticleTrailPoint{})
    expect trail.advance(0.125, ParticleTrailPoint{position: {0.0625, 0, 0}})
    expect trail.advance(0.125, ParticleTrailPoint{position: {0.046875, 0.015625, 0}})
    Swag.require(trail.strip().points.count == 2)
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

// One pane, two panes and uncovered pixels keep the conservative layers.
#test
{
    const Width  = 24_u32
    const Height = 9_u32
    var limits: [6] Shading.F32x4
    let expectedTiles: [3] Shading.F32x4 = [[0.25, 0.75, 0.25, 0.75], [0.5, 0.5, 2, -1], [1, 2, 2, -1]]
    // The crop omits the uncovered third tile column and must classify it as clear.
    for inputWidth in [Width, 16_u32]
    {
        let count = inputWidth * Height
        var nearest, rear: [Width * Height] f32
        for i in count
        {
            let x = i % inputWidth
            nearest[i] = x < 8 ? 0.25_f32 : x < 16 ? 0.5_f32 : 1.0_f32
            rear[i]    = x < 8 ? 0.75_f32 : 1.0_f32
        }

        var initial: [6] Shading.F32x4
        var reduce: StageTrial
        reduce.add(initial)
        reduce.addTexture(inputWidth, Height, .R32Float, nearest[until count])
        reduce.addTexture(inputWidth, Height, .R32Float, rear[until count])
        reduce.run!{Shading.ParticlePaneTilesPush}(ParticlePipelines.paneShaders(true),
                                                     {size: [Width, Height], paneOrigin: inputWidth == Width ? 0 : 1}, func(push, tables)
        {
            push.destination = tables[0]
            push.nearest     = tables[1]
            push.rear        = tables[2]
        })

        let tiles = Swag.makeSlice(cast([*] const Shading.F32x4, reduce.results[0].toSlice().buffer), limits.count)
        for tile, i in tiles
        {
            let expected = expectedTiles[i % 3]
            Swag.require(tile.x == expected.x and tile.y == expected.y and tile.z == expected.z and tile.w == expected.w)
            limits[i] = tile
        }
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

    var classify: StageTrial
    classify.add(records)
    classify.add(limits)
    classify.add([0_u32, 0, 0, 0, 0, 0, 0])
    let projection: Shading.Columns4x4 = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]]
    classify.run!{Shading.ParticlePaneMaskPush}(ParticlePipelines.paneShaders(false),
                                                   {projection: projection, size: [Width, Height], count: Count}, func(push, tables)
    {
        push.records     = tables[0]
        push.tiles       = tables[1]
        push.destination = tables[2]
    })

    let masks = cast([*] const u32, classify.results[2].toSlice().buffer)
    let expected = [1_u32, 16, 2, 19, 2, 1, 19]
    for mask, i in expected
    {
        Swag.require(masks[i] == mask)
    }
}

// A froxel bin must contain every sample inside its projected local box, including when
// the fog extends past the camera's far plane or the box crosses its near plane.
#test
{
    var frame: CameraFrame
    frame.view = Matrix4x4.createLookAt({0, 0, 6}, {}, {1, 1, 0})
    let grid = FogVolumeGrid{columns: 81, rows: 57, slices: 37, near: 0.25, far: 40}
    for kind in [CameraKind.Perspective, .Orthographic]
    {
        let authored = Camera{kind: kind, nearPlane: 0.25, farPlane: 12, xShift: 0.4, yShift: -0.3}
        frame.viewProjection = frame.view.multiplied(authored.projectionMatrix(1.5))
        for depth in [0.35_f32, 2, 8, 24]
        {
            var toWorld = Matrix4x4.createScale({0.6, 0.4, 0.3})
            toWorld.m[1, 0] = 0.21
            toWorld.m[3, 2] = 6 - depth
            let world = WorldBox{{}, {1, 1, 1}}.transformed(toWorld)
            let view  = world.transformed(frame.view)
            var masks: Core.Array!{u32}
            masks.resize(grid.length())
            grid.markBounds(masks.toSlice(), frame.viewProjection, world, -view.center.z - view.extent.z,
                            -view.center.z + view.extent.z, 1)
            for x in 7
            {
                for y in 7
                {
                    for z in 7
                    {
                        let local = Vector3{cast(f32, x) / 4 - 0.75, cast(f32, y) / 4 - 0.75, cast(f32, z) / 4 - 0.75}
                        let point = toWorld.transformPoint(local)
                        let depth = -frame.view.transformPoint(point).z
                        if depth < grid.near or depth >= grid.far
                        {
                            continue
                        }

                        let ndc = frame.viewProjection.transformPoint(point)
                        if ndc.x <= -1 or ndc.x >= 1 or ndc.y <= -1 or ndc.y >= 1
                        {
                            continue
                        }

                        let column = cast(u32, (ndc.x * 0.5 + 0.5) * grid.columns)
                        let row    = cast(u32, (ndc.y * 0.5 + 0.5) * grid.rows)
                        let slice  = cast(u32, Math.log(depth / grid.near) / Math.log(grid.far / grid.near) * grid.slices)
                        let block  = column / 8 + (row / 8 + slice / 8 * grid.height()) * grid.width()
                        Swag.require(masks[block] == 1, "a visible fog sample is absent from its bin")
                    }
                }
            }
        }
    }
}
