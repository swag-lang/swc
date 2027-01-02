#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Automatic spacing fits the limiting axis of the uploaded scene. Neither
// the camera nor the offset of the scene from the world origin sets its scale.
#test
{
    var settings: GlobalIlluminationSettings
    let board = Bounds{min: {-0.375, 0, -0.375}, max: {0.375, 0.125, 0.375}}
    let tall  = Bounds{min: {10, -5, 0}, max: {10.5, -3, 0.5}}
    let hall  = Bounds{min: {-10, 0, -10}, max: {10, 5, 10}}
    Swag.require(sceneProbeSpacing(settings, board) == 0.0625)
    Swag.require(sceneProbeSpacing(settings, tall) == 0.5)
    Swag.require(sceneProbeSpacing(settings, hall) == 1)
    Swag.require(sceneProbeSpacing(settings, {}) == 1)
    Swag.require(sceneProbeSpacing(settings, {min: {}, max: {0.01, 0.01, 0.01}}) == 0.01)

    settings.probeCounts = [8, 8, 8]
    Swag.require(sceneProbeSpacing(settings, board) == 0.1875)
    settings.probeCounts = [2, 4, 4]
    Swag.require(sceneProbeSpacing(settings, board) == 1)
    settings.probeSpacing = 2
    Swag.require(sceneProbeSpacing(settings, board) == 2)
    Swag.require(sceneProbeSpacing(settings, hall) == 2)
}

// One mesh contains both rooms and the far wall outside. Its world bounds
// never change. The near wall hides the far wall until the eye passes it.
#test
{
    var scene: RayScene
    scene.materials.add(TracedMaterial{})
    scene.primitives.add(TracedPrimitive{triangleCount: 3})
    for z in [-40_f32, 7_f32, -2_f32]
    {
        let start = cast(u32, scene.vertices.count)
        scene.vertices.add(TracedVertex{position: {-100, -100, z}})
        scene.vertices.add(TracedVertex{position: {100, -100, z}})
        scene.vertices.add(TracedVertex{position: {0, 100, z}})

        // The opposite wall faces the camera when it turns toward +Z.
        let second = z > 0 ? start + 2 : start + 1
        let third  = z > 0 ? start + 1 : start + 2
        scene.triangles.add(TracedTriangle{start, second, third, 0})
    }

    let bounds   = Bounds{min: {-100, -100, -40}, max: {100, 100, 7}}
    let instance = TracedInstance{toObject: [{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}]}
    scene.ordered.add(instance)
    scene.instanceBoxes.add(bounds)
    scene.tlasNodes.add(Gpu.BvhNode{bounds.min, 0, bounds.max, 1})
    scene.blasNodes.add(Gpu.BvhNode{bounds.min, 0, bounds.max, 3})

    let projection = Matrix4x4.createPerspective(Math.ConstF32.Pi / 4, 1, 0.1, 100)
    let turn       = Matrix4x4.createLookAt({}, {0, 0, 1}, {0, 1, 0})
    let walk       = Matrix4x4.createLookAt({0, 0, -3}, {0, 0, -4}, {0, 1, 0})
    let room       = ProbeFocus.measure(ref scene, projection)
    let hall       = ProbeFocus.measure(ref scene, turn.multiplied(projection))
    let yard       = ProbeFocus.measure(ref scene, walk.multiplied(projection))
    Swag.require(Math.abs(room.center.z + 2) < 0.001)
    Swag.require(Math.abs(hall.center.z - 7) < 0.001)
    Swag.require(Math.abs(yard.center.z + 40) < 0.001)

    var volume: ProbeVolume
    volume.setLayout({})
    volume.adapt(room)
    volume.follow({}, bounds)
    let initial = volume.spacing[0]
    Swag.require(initial < 1 and not volume.needsLayout({}))
    let origin = volume.origins[0]
    for _ in 20
    {
        volume.adapt({room.center + Vector3{0.001, 0, 0}, room.width * 1.01, room.height})
        volume.follow({}, bounds)
        Swag.require(volume.spacing[0] == initial and volume.origins[0] == origin)
    }

    volume.adapt(hall)
    Swag.require(volume.spacing[0] == initial)
    for _ in 12
    {
        volume.adapt(hall)
        volume.follow({}, bounds)
    }

    let wider = volume.spacing[0]
    Swag.require(wider > initial and volume.origins[0][2] > origin[2])
    for _ in 12
    {
        volume.adapt(yard)
        volume.follow({0, 0, -3}, bounds)
    }

    Swag.require(volume.spacing[0] > wider and volume.spacing[2] == 4)
    for _ in 12
    {
        volume.adapt(room)
        volume.follow({}, bounds)
    }

    Swag.require(volume.spacing[0] == initial and volume.spacing[2] == 4)
    Swag.require(not volume.needsLayout({}))

    // With only sky ahead there is no receiver to anchor the near grid.
    let sky = Matrix4x4.createLookAt({0, 0, -42}, {0, 0, -43}, {0, 1, 0})
    volume.adaptView(ref scene, sky.multiplied(projection))
    volume.follow({0, 0, -42}, bounds)
    Swag.require(volume.focus.width == 0 and volume.spacing[0] == initial)
    Swag.require(volume.origins[0][2] < origin[2])
}

// The raster culls the back of a one-sided wall. A camera that has just walked through one
// sees the room beyond it, so the focus must not place the probes against that wall.
#test
{
    var scene: RayScene
    scene.materials.add(TracedMaterial{})
    scene.primitives.add(TracedPrimitive{triangleCount: 2})
    for z, index in [-0.5_f32, -10_f32]
    {
        let start = cast(u32, scene.vertices.count)

        // The near wall faces away and the far wall faces the camera.
        // Give both the same shading normals to isolate raster winding.
        let facing = Vector3{0, 0, 1}
        scene.vertices.add(TracedVertex{position: {-100, -100, z}, normal: facing})
        scene.vertices.add(TracedVertex{position: {100, -100, z}, normal: facing})
        scene.vertices.add(TracedVertex{position: {0, 100, z}, normal: facing})
        let second = index == 0 ? start + 2 : start + 1
        let third  = index == 0 ? start + 1 : start + 2
        scene.triangles.add(TracedTriangle{start, second, third, 0})
    }

    let bounds   = Bounds{min: {-100, -100, -10}, max: {100, 100, -0.5}}
    let instance = TracedInstance{toObject: [{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}]}
    scene.ordered.add(instance)
    scene.instanceBoxes.add(bounds)
    scene.tlasNodes.add(Gpu.BvhNode{bounds.min, 0, bounds.max, 1})
    scene.blasNodes.add(Gpu.BvhNode{bounds.min, 0, bounds.max, 2})

    let projection = Matrix4x4.createPerspective(Math.ConstF32.Pi / 4, 1, 0.1, 100)
    let beyond     = ProbeFocus.measure(ref scene, projection)
    Swag.require(Math.abs(beyond.center.z + 10) < 0.001)

    scene.materials[0].flags = RayScene.DoubleSidedFlag
    let against = ProbeFocus.measure(ref scene, projection)
    Swag.require(Math.abs(against.center.z + 0.5) < 0.001)

    scene.materials[0].flags       |= RayScene.MaskedFlag
    scene.materials[0].alphaCutoff = 0.5
    scene.materials[0].baseColor.w = 0
    Swag.require(ProbeFocus.measure(ref scene, projection).width == 0)
    scene.materials[0].baseColor.w = 0.5
    Swag.require(Math.abs(ProbeFocus.measure(ref scene, projection).center.z + 0.5) < 0.001)
}

// In a small room, adding an emitter changes the camera grid even at a fixed view.
// The old irradiance must not be reused at the new spacing.
#test
{
    var volume: ProbeVolume
    volume.setLayout({probeSpacing: 0.75})
    let room = ProbeFocus{{0, 0, -3}, 4, 2, 3}
    var before, lit, after: Shading.ProbeConstants
    volume.adapt(room)
    volume.fillConstants(ref before, {}, 1)
    Swag.require(volume.spacing[1] == 1.5)
    volume.adapt(room, true)
    volume.fillConstants(ref lit, {}, 2)
    Swag.require(volume.spacing[1] == 0.75 and volume.spacing[2] == 3)
    Swag.require(before.cascades[1].scaleKey != lit.cascades[1].scaleKey and before.cascades[0].scaleKey == lit.cascades[0].scaleKey)
    volume.adapt(room)
    volume.fillConstants(ref after, {}, 3)
    Swag.require(volume.spacing[1] == 1.5 and before.cascades[1].scaleKey == after.cascades[1].scaleKey)
}

// In a close-up the camera grid bridges the gap to the fine grid. Change both
// pitches together once the wider view has persisted through the dead band.
#test
{
    var volume: ProbeVolume
    volume.setLayout({probeSpacing: 0.5})
    volume.adapt({{0, 0, -2}, 2, 0.75, 2})
    Swag.require(volume.spacing[0] == 0.125 and volume.spacing[1] == 0.5)
    volume.follow({})
    var close, wide: Shading.ProbeConstants
    volume.fillConstants(ref close, {}, 1)
    let room = ProbeFocus{{0, 0, -3}, 4, 1.5, 3}
    for _ in 5
    {
        volume.adapt(room)
        Swag.require(volume.spacing[0] == 0.125 and volume.spacing[1] == 0.5)
    }

    volume.adapt(room)
    volume.fillConstants(ref wide, {}, 7)
    Swag.require(volume.spacing[0] == 0.25 and volume.spacing[1] == 1)
    Swag.require(close.cascades[1].scaleKey != wide.cascades[1].scaleKey and close.cascades[2].scaleKey == wide.cascades[2].scaleKey)
}

// In a courtyard, the middle grid follows the arcade but keeps the eye inside.
// Switching back to a compact grid must invalidate the middle grid's irradiance.
#test
{
    var volume: ProbeVolume
    volume.setLayout({})
    let court = Bounds{min: {-25, 0, -30}, max: {25, 5, 28}}
    let view  = ProbeFocus{{0, 2, -6}, 10, 4, 6}
    volume.adapt(view, false, court)
    volume.follow({}, court)
    Swag.require(volume.spacing[1] == 1.5 and volume.origins[1][2] == -12)
    var wide, compact: Shading.ProbeConstants
    volume.fillConstants(ref wide, {}, 1)
    volume.adapt({{0, 2, -25}, 40, 4, 25}, false, court)
    volume.follow({}, court)
    Swag.require(volume.origins[1][2] >= -14 and volume.origins[1][2] < -12)
    volume.adapt(view, true, court)
    volume.fillConstants(ref compact, {}, 2)
    Swag.require(volume.spacing[1] == 1 and wide.cascades[1].scaleKey != compact.cascades[1].scaleKey)
    volume.adapt(view, false, {min: {-3, 0, -30}, max: {3, 5, 28}})
    Swag.require(volume.spacing[1] == 1)
}

// The exhibit fills both meter grids until the camera approaches a relief.
#test
{
    var volume: ProbeVolume
    volume.setLayout({})
    let bounds = Bounds{min: {-5, -0.2, -5.5}, max: {5, 4.24, 5.5}}
    let room   = ProbeFocus{{0, 2, -3}, 10, 4, 7}
    let detail = ProbeFocus{{0, 2, -3}, 3, 2, 1}
    volume.adapt(room, false, bounds)
    volume.follow({0, 1.45, 4.2}, bounds)
    var wide, close: Shading.ProbeConstants
    volume.fillConstants(ref wide, {}, 1)
    Swag.require(volume.spacing[0] == 1 and volume.spacing[1] == 1.5)
    for _ in 5
    {
        volume.adapt(detail, false, bounds)
        Swag.require(volume.spacing[1] == 1.5)
    }

    volume.adapt(detail, false, bounds)
    volume.fillConstants(ref close, {}, 7)
    Swag.require(volume.spacing[0] == 0.5 and volume.spacing[1] == 1)
    Swag.require(close.cascades[1].scaleKey != wide.cascades[1].scaleKey and close.cascades[2].scaleKey == wide.cascades[2].scaleKey)
}

// A narrow view down a deep hall must cover the far wall even with a small field of view.
// The outer grid changes scale after a sustained move and invalidates only its own tiles.
#test
{
    var volume: ProbeVolume
    volume.setLayout({})
    let room = ProbeFocus{{0, 0, -6}, 8, 4, 6}
    let hall = ProbeFocus{{0, 0, -120}, 32, 24, 120}
    volume.adapt(room)
    volume.follow({})
    var before, after: Shading.ProbeConstants
    volume.fillConstants(ref before, {}, 1)
    volume.adapt(hall)
    Swag.require(volume.spacing[2] == 4)
    for _ in 8
    {
        volume.adapt(hall)
        volume.follow({})
    }

    volume.fillConstants(ref after, {}, 2)
    Swag.require(volume.spacing[2] > 4 and volume.spacing[1] == 1)
    Swag.require(before.cascades[2].scaleKey != after.cascades[2].scaleKey and before.cascades[1].scaleKey == after.cascades[1].scaleKey)
    let first = cast(f32, volume.origins[2][2]) * volume.spacing[2]
    Swag.require(first < hall.center.z and first + 15 * volume.spacing[2] > 0)
    for _ in 8
    {
        volume.adapt(room)
        volume.follow({})
    }

    Swag.require(volume.spacing[2] == 4 and not volume.needsLayout({}))
}

// The median stays on a nearby wall while the cross street opens behind it.
// The distant receivers need the outer grid without changing the near grids.
#test
{
    var volume: ProbeVolume
    volume.setLayout({}, automatic: true)
    let street = Bounds{min: {-5000, -8, -5000}, max: {5000, 44, 5000}}
    let wall   = ProbeFocus{{0, 2, -9}, 13, 4, 9}
    let eye    = Vector3{0, 1, 0}
    volume.adapt(wall, false, street)
    volume.follow(eye, street)
    let count  = volume.storageCount()
    let budget = volume.rayBudget
    Swag.require(volume.spacing[2] == 4)

    var far = wall
    far.farOffset.z = -60
    for _ in 6
    {
        volume.adapt(far, false, street)
        volume.follow(eye, street)
    }

    let spacing = volume.spacing
    let origin  = volume.origins[2]
    Swag.require(spacing[0] == 1 and spacing[1] == 1.5 and spacing[2] == 8)
    Swag.require(cast(f32, origin[2] + 2) * spacing[2] <= -69)
    Swag.require(cast(f32, origin[2] + 13) * spacing[2] >= eye.z)
    for _ in 24
    {
        volume.adapt(wall, false, street)
        volume.follow(eye, street)
        Swag.require(volume.spacing == spacing and volume.origins[2] == origin)
    }

    Swag.require(volume.rayBudget == budget and volume.storageCount() == count)

    // Leave the previous view behind. At the far edge of the world a
    // compact view gets its original spacing and covers the new location.
    var there = wall
    there.center.x = 4900
    for _ in 6
    {
        volume.adapt(there, false, street)
        volume.follow({4900, 1, 0}, street)
    }

    Swag.require(volume.spacing[2] == 4)
    let first = cast(f32, volume.origins[2][0]) * volume.spacing[2]
    Swag.require(first < 4900 and first + 15 * volume.spacing[2] > 4900)
}

// The same close-up refines independently of a distant view through a gap.
// Moving from a landscape to a miniature must not retain kilometer spacing.
#test
{
    var volume: ProbeVolume
    volume.setLayout({}, automatic: true)
    let landscape = ProbeFocus{{0, 0, -1800}, 2000, 150, 1800}
    let detail    = ProbeFocus{{0, 0, -0.15}, 0.2, 0.06, 0.15}
    volume.adapt(landscape)
    volume.follow({})
    Swag.require(volume.spacing[2] >= 1800.0 / 12)
    for _ in 6
    {
        volume.adapt(detail)
        volume.follow({})
    }

    Swag.require(volume.spacing[0] <= 0.02 and volume.spacing[2] == 4)
    volume.setLayout({}, automatic: true)
    volume.adapt({{0, 0, -6}, 12, 4, 6})
    volume.follow({})
    for i in 6
    {
        var view = detail
        if i % 2 == 0
        {
            view.farOffset.x = 100
        }

        volume.adapt(view)
        volume.follow({})
    }

    Swag.require(volume.spacing[0] <= 0.02 and volume.spacing[2] == 4)
}

// A lone grid still covers the room when the central camera rays ask for a finer pitch.
#test
{
    let room   = Bounds{min: {-2, -0.125, -1.125}, max: {2, 2.125, 1.125}}
    let detail = ProbeFocus{{-0.4, 0.75, -0.76}, 2, 1.3, 1}
    let eye    = Vector3{-1.45, 1.05, 0.78}
    var settings = GlobalIlluminationSettings{cascades: 1}
    settings.probeSpacing = sceneProbeSpacing(settings, room)
    var volume: ProbeVolume
    volume.setLayout(settings, automatic: true)
    volume.adapt(detail, false, room)
    volume.follow(eye, room)

    let spacing = volume.spacing[0]
    let low     = cast(f32, volume.origins[0][1]) * spacing
    let high    = low + cast(f32, settings.probeCounts[1] - 1) * spacing
    Swag.require(Math.abs(spacing - 0.45) < 1e-5)
    Swag.require(low <= room.min.y and high >= room.max.y)

    let moved = ProbeFocus{{-0.47, 0.81, -0.75}, 2.1, 1.35, 1}
    for _ in 6
    {
        volume.adapt(moved, false, room)
        Swag.require(volume.follow(eye, room) == 0)
    }

    Swag.require(volume.spacing[0] == spacing)

    var emitters: ProbeVolume
    emitters.setLayout(settings, automatic: true)
    emitters.adapt(detail, true, room)
    emitters.follow(eye, room)
    Swag.require(Math.abs(emitters.spacing[0] - 0.28125) < 1e-5)
    Swag.require(not emitters.compactCoverage)
}

// A measured far receiver alone can widen the grid even without scene bounds.
// A brief glimpse must not invalidate the current layout.
#test
{
    var volume: ProbeVolume
    volume.setLayout({}, automatic: true)
    let wall = ProbeFocus{{0, 0, -8}, 10, 4, 8}
    var view = wall
    view.farOffset.z = -64
    volume.adapt(wall)
    volume.follow({})
    volume.adapt(view)
    volume.adapt(wall)
    Swag.require(volume.spacing[2] == 4)
    for _ in 6
    {
        volume.adapt(view)
        volume.follow({})
    }

    Swag.require(volume.spacing[2] == 8)
    Swag.require(cast(f32, volume.origins[2][2]) * volume.spacing[2] < -72)
}

// Probe updates use the software BVH when ray queries are unavailable, but still need compute
// shaders, storage buffers and storage textures.
#test
{
    var features: DeviceFeatures
    features.compute         = true
    features.storageBuffers  = true
    features.storageTextures = true
    Swag.require(GlobalIllumination.supports(features))

    features.compute = false
    Swag.require(not GlobalIllumination.supports(features))
    features.compute        = true
    features.storageBuffers = false
    Swag.require(not GlobalIllumination.supports(features))
    features.storageBuffers  = true
    features.storageTextures = false
    Swag.require(not GlobalIllumination.supports(features))
}

// A volume of two cascades of 4 by 3 by 5 probes, one meter apart in the first.
func smallVolume()->ProbeVolume
{
    var settings: GlobalIlluminationSettings
    settings.probeCounts  = [4, 3, 5]
    settings.cascades     = 2
    settings.raysPerProbe = 64
    settings.rayBudget    = 64 * 7
    var result: ProbeVolume
    result.setLayout(settings)
    return result
}

// Small errors in the receiver position at a cell edge leave a fresh grid in the same cell.
#test
{
    var exact = smallVolume()
    exact.adapt({center: {0, 2, 0}, width: 1, height: 1})
    exact.follow({})
    Swag.require(exact.origins[0][1] == 1)

    var rounded = smallVolume()
    let below   = cast #bit (f32, 0x3FFF_FFFF_u32)
    rounded.adapt({center: {0, below, 0}, width: 1, height: 1})
    rounded.follow({})
    Swag.require(rounded.origins[0] == exact.origins[0])

    var previous = smallVolume()
    previous.adapt({center: {0, 1.99, 0}, width: 1, height: 1})
    previous.follow({})
    Swag.require(previous.origins[0][1] == 0)
}

// Compact axes keep their probes even when the eye moves along an axis that needs scrolling.
#test
{
    var volume = smallVolume()
    let bounds = Bounds{min: {-12, 0, -0.5}, max: {12, 0, 0.5}}
    volume.follow({1, 2, 8}, bounds)
    let before = volume.origins
    volume.follow({5, 6, 12}, bounds)
    for cascade in volume.cascadeCount
    {
        Swag.require(volume.origins[cascade][0] > before[cascade][0])
        Swag.require(volume.origins[cascade][1] == before[cascade][1])
        Swag.require(volume.origins[cascade][2] == before[cascade][2])
    }
}

// The outermost cells stay on a long scene's ends even with the smallest supported
// grid. Moving the scene changes those limits.
#test
{
    var settings: GlobalIlluminationSettings
    settings.probeCounts = [2, 4, 4]
    var volume: ProbeVolume
    volume.setLayout(settings)
    var bounds = Bounds{min: {-12.5, -12.5, -12.5}, max: {12.5, 12.5, 12.5}}
    volume.follow({100, 100, 100}, bounds)
    Swag.require(volume.origins[0][0] == 12 and volume.origins[0][1] == 10)
    Swag.require(volume.follow({150, 150, 150}, bounds) == 0)
    volume.follow({-100, -100, -100}, bounds)
    Swag.require(volume.origins[0][0] == -13 and volume.origins[0][1] == -15)
    bounds.min.x += 50
    bounds.max.x += 50
    volume.follow({-100, -100, -100}, bounds)
    Swag.require(volume.origins[0][0] == 37)
}

// Every probe has one storage slot, one grid coordinate inside its cascade and one atlas tile.
#test
{
    var volume = smallVolume()
    volume.follow({0.5, 1.2, -3.7})
    Swag.require(volume.probeCount() == 120)

    let constants = probeConstants(ref volume)
    let size      = volume.atlasSize(ProbeVolume.IrradianceTexels)
    Swag.require(size.width == 12 * 10 and size.height == 10 * (10 + 8 + 10 + 10))

    var tiles: Array!{u64}
    for index in volume.probeCount()
    {
        let cascade = index / constants.storage.w
        let grid    = constants.gridOf(index)
        Swag.require(constants.isInCascade(cascade, grid) and constants.indexAt(cascade, grid) == index)

        let tile = constants.tileOrigin(index, ProbeVolume.IrradianceTexels)
        Swag.require(tile.x % 10 == 1 and tile.y % 10 == 1)
        Swag.require(tile.x + 9 <= size.width and tile.y + 9 <= size.height)
        let key = cast(u64, tile.x) << 32 | tile.y
        Swag.require(not tiles.contains(key), "two probes share an atlas tile")
        tiles.add(key)
    }
}

// A grid whose planes make atlases wider or taller than the device takes gets rows as wide as it takes, and still one tile by
// probe. A grid that fits keeps one row of tiles by plane, and one too large for any layout says so.
#test
{
    for limit in [4096_u32, 8192, 16384]
    {
        for counts in [cast([3] u32, [32, 30, 2]), cast([3] u32, [8, 8, 60]), cast([3] u32, [16, 8, 16]), cast([3] u32, [2, 2, 64])]
        {
            var settings = GlobalIlluminationSettings{probeCounts: counts, cascades: 4, retainScrolledProbes: false}
            var volume: ProbeVolume
            volume.setLayout(settings)
            let plain = volume.atlasTiles()
            Swag.require(plain.columns == counts[0] * counts[1] and plain.rows == counts[2] * 4)
            Swag.require(volume.fitAtlases(limit), "a grid that fits has no layout")

            let irradiance = volume.atlasSize(ProbeVolume.IrradianceTexels)
            let visibility = volume.atlasSize(ProbeVolume.VisibilityTexels)
            Swag.require(irradiance.width <= limit and
                         irradiance.height <= limit and
                         visibility.width <= limit and
                         visibility.height <= limit)
            if plain.columns * 18 <= limit and plain.rows * 38 <= limit
            {
                Swag.require(volume.atlasTiles().columns == plain.columns)
            }

            let constants = probeConstants(ref volume)
            let columns   = volume.atlasTiles().columns
            for index in volume.storageCount()
            {
                let tile = constants.tileOf(index)
                Swag.require(tile.x == index % columns and tile.y == index / columns, "a tile is not where its slot puts it")
            }

            let last = constants.tileOrigin(volume.storageCount() - 1, ProbeVolume.VisibilityTexels)
            Swag.require(last.x + ProbeVolume.VisibilityTexels < visibility.width and last.y + ProbeVolume.VisibilityTexels < visibility.height)
        }
    }

    var volume: ProbeVolume
    volume.setLayout({probeCounts: [64, 64, 64], cascades: 4, retainScrolledProbes: false})
    Swag.require(not volume.fitAtlases(4096))
}

// The cascades center on the eye, and moving by one probe of a cascade replaces only the plane of
// probes that leaves it: every other probe keeps its slot, and so its maps.
#test
{
    var volume = smallVolume()
    volume.follow({0.5, 1.2, -3.7})
    Swag.require(volume.origins[0][0] == -2 and volume.origins[0][1] == 0 and volume.origins[0][2] == -6)
    Swag.require(volume.origins[1][0] == -2 and volume.origins[1][1] == -1 and volume.origins[1][2] == -4)
    let start = probeConstants(ref volume)
    Swag.require(start.cascades[1].spacing == 2 and Swag.vecAll(start.gridOf(start.indexAt(1, [-2, -1, -4])) == cast(Shading.S32x3, [-2, -1, -4])))
    Swag.require(volume.follow({1.05, 1.2, -3.7}) == 0)
    Swag.require(volume.follow({0.95, 1.2, -3.7}) == 0)

    Swag.require(volume.follow({1.5, 1.2, -3.7}) == 1)
    let after = probeConstants(ref volume)
    var moved = 0
    for index in volume.probeCount()
    {
        let before = start.gridOf(index)
        let grid   = after.gridOf(index)
        if Swag.vecAny(grid != before)
        {
            // The leaving plane, X = -2, comes back on the far side, X = 2.
            Swag.require(index < after.storage.w and before.x == -2 and grid.x == 2)
            moved += 1
        }
    }

    Swag.require(moved == 3 * 5)

    // A small reversal after scrolling keeps the new plane until the eye leaves the margin.
    Swag.require(volume.follow({0.95, 1.2, -3.7}) == 0)

    // Back where it was, every probe returns to its first coordinate.
    volume.follow({0.5, 1.2, -3.7})
    let back = probeConstants(ref volume)
    for index in volume.probeCount()
    {
        Swag.require(Swag.vecAll(back.gridOf(index) == start.gridOf(index)))
    }

    Swag.require(back.isInCascade(0, [-2, 0, -6]) and
                 not back.isInCascade(0, [-3, 0, -6]) and
                 not back.isInCascade(0, [2, 0, -6]))
}

// Every probe active and blended at its place, none changed: each takes its turn, once per round
// of the budget, as the schedule pass of the GPU lists them.
#test
{
    var volume = smallVolume()
    Swag.require(volume.rayBudget == 64 * 7)
    var probes: Array!{ProbeStatus}
    for _ in volume.probeCount()
    {
        probes.add(ProbeStatus{current: true, state: Shading.ProbeActive, updates: 4})
    }

    var counts: Array!{u32}
    counts.resize(volume.probeCount())
    var cursors: [3] u32
    for _ in (volume.probeCount() + 6) / 7
    {
        let batch = scheduleProbes(ref volume, probes.toSlice(), cursors)
        Swag.require(batch.full.count == 7 and batch.partial.isEmpty())
        for probe in batch.full
        {
            counts[probe] += 1
        }

        cursors = batch.cursors
    }

    for count in counts
    {
        Swag.require(count == 1 or count == 2)
    }

    Swag.require(volume.needsLayout({probeCounts: [4, 3, 5], cascades: 2, raysPerProbe: 64, rayBudget: 64 * 7}) == false)
    Swag.require(volume.needsLayout({probeCounts: [4, 3, 5], cascades: 3, raysPerProbe: 64, rayBudget: 64 * 7}))
    Swag.require(volume.needsLayout({probeCounts: [4, 3, 5], cascades: 2, raysPerProbe: 64, rayBudget: 64 * 8}))
}

// Fresh probes come first, then the probes whose light changed, then the others in turn, whatever
// the turn: the fresh probes, which entered the volume or wait for a complete ray set, then the
// changed ones, are served before any other, and the first probe the budget no longer covers is
// where its sweep starts next.
#test
{
    var volume = smallVolume()
    var probes: Array!{ProbeStatus}
    for _ in volume.probeCount()
    {
        probes.add(ProbeStatus{current: true, state: Shading.ProbeActive, updates: 4})
    }

    // Three probes that entered the volume, one pending after it moved or woke up, two changed.
    let fresh:   [4] u32 = [40, 3, 100, 77]
    let changed: [2] u32 = [90, 10]
    probes[40].current = false
    probes[3].current  = false
    probes[100]        = {}
    probes[77].state   = Shading.ProbePending
    probes[77].updates = 0
    probes[90].excess  = Shading.ChangePriority
    probes[10].excess  = 5
    probes[11].excess  = Shading.ChangePriority * 0.9

    let batch = scheduleProbes(ref volume, probes.toSlice(), [50, 50, 50])
    Swag.require(batch.full.count == 7 and batch.partial.isEmpty())

    // In turn from probe 50, each sweep wrapping past the last probe.
    let expected: [7] u32 = [77, 100, 3, 40, 90, 10, 50]
    for probe, index in expected
    {
        Swag.require(batch.full[index] == probe)
    }

    for probe in fresh
    {
        Swag.require(probes[probe].sweep().sweep == 0)
    }

    for probe in changed
    {
        Swag.require(probes[probe].sweep().sweep == 1)
    }

    Swag.require(probes[11].sweep().sweep == 2)
    Swag.require(batch.cursors[0] == 50 and batch.cursors[1] == 50 and batch.cursors[2] == 51)

    // Fresh probes beyond the budget: the fresh sweep ends the schedule, and the others keep
    // their place.
    for index in 20 until 30
    {
        probes[index].current = false
    }

    let flooded = scheduleProbes(ref volume, probes.toSlice(), [50, 50, 50])
    Swag.require(flooded.full.count == 7)
    for probe in flooded.full
    {
        Swag.require(probes[probe].sweep().sweep == 0)
    }

    Swag.require(flooded.cursors[0] == 24 and flooded.cursors[1] == 50 and flooded.cursors[2] == 50)
}

// Inactive probes trace their fixed rays only, and cost those rays of the budget, not the slot of
// a probe that traces every ray: with most probes inactive, the budget still serves as many
// active probes as with none, plus the inactive ones its rest covers.
#test
{
    var volume = smallVolume()
    var probes: Array!{ProbeStatus}
    for index in volume.probeCount()
    {
        probes.add(ProbeStatus{current: true, state: index % 4 == 0 ? Shading.ProbeActive : Shading.ProbeInactive, updates: 4})
    }

    let batch = scheduleProbes(ref volume, probes.toSlice(), [0, 0, 0])
    var rays  = 0_u32
    for probe in batch.full
    {
        Swag.require(probes[probe].state == Shading.ProbeActive)
        rays += volume.raysPerProbe
    }

    for probe in batch.partial
    {
        Swag.require(probes[probe].state == Shading.ProbeInactive)
        rays += ProbeVolume.FixedRays
    }

    // In turn from probe 0, the seven slots of 64 rays serve three active probes and the eight
    // inactive ones among them, every ray of the budget.
    Swag.require(batch.full.count == 3 and batch.partial.count == 8, "inactive probes take whole slots of the budget")
    Swag.require(rays == volume.rayBudget)
    Swag.require(batch.cursors[2] == 11)
}

// Returns the direction of a point of the octahedral square, by the function of the shaders.
func decoded(p: Vector2)->Vector3
{
    let direction = Shading.probeDecode([p.x, p.y])
    return {direction.x, direction.y, direction.z}
}

// The octahedral map covers the sphere and returns every direction it encodes.
#test
{
    var noise: TestNoise
    for _ in 500
    {
        let direction = Vector3{noise.range(-1, 1), noise.range(-1, 1), noise.range(-1, 1)}
        if direction.lengthSquared() < 1e-4
        {
            continue
        }

        let unit = direction.normalized()
        let p    = Shading.probeEncode([direction.x, direction.y, direction.z])
        Swag.require(Math.abs(p.x) <= 1 and Math.abs(p.y) <= 1)
        Swag.require(decoded({p.x, p.y}).isEqualEpsilon(unit, 1e-4))
    }

    Swag.require(Swag.vecAll(Shading.probeEncode([0, 0, 1]) == 0))
    Swag.require(decoded({1, 1}).isEqualEpsilon({0, 0, -1}, 1e-5))
}

// Returns the point of the octahedral square that `p`, just past its edge, stands for: an edge
// folds onto itself, mirrored, and a corner onto the opposite one.
func unfold(p: Vector2)->Vector2
{
    var q = p
    if q.x < -1
    {
        q = {-2 - q.x, -q.y}
    }
    else if q.x > 1
    {
        q = {2 - q.x, -q.y}
    }

    if q.y < -1
    {
        q = {-q.x, -2 - q.y}
    }
    else if q.y > 1
    {
        q = {-q.x, 2 - q.y}
    }

    return q
}

// The border of a map takes each of its texels once from the interior texel that the sphere puts beyond the edge: the direction of the
// source is the nearest interior direction to the one a quarter texel past the edge.
#test
{
    let texels = ProbeVolume.IrradianceTexels
    let size   = cast(s32, texels)
    var written: Array!{bool}
    written.resize(cast(u64, texels + 2) * (texels + 2))
    for y in size
    {
        for x in size
        {
            let border  = Shading.borderTexels([x, y], size)
            let isSide  = x == 0 or x == size - 1
            let isEnd   = y == 0 or y == size - 1
            let source  = Shading.texelDirection([cast(u32, x), cast(u32, y)], texels)
            let found   = Vector3{source.x, source.y, source.z}
            let places  = [border.side, border.end, border.corner]
            let isTaken = [isSide, isEnd, isSide and isEnd]
            for place, i in places where isTaken[i]
            {
                Swag.require((place.x == -1 or place.x == size) == (i != 1) and (place.y == -1 or place.y == size) == (i != 0))
                let at = cast(u64, (place.y + 1) * (size + 2) + place.x + 1)
                Swag.require(not written[at], "two texels write one texel of the border")
                written[at] = true

                let edge   = Vector2{Math.clamp(cast(f32, place.x), -0.75, cast(f32, size) - 0.25), Math.clamp(cast(f32, place.y), -0.75, cast(f32, size) - 0.25)}
                let wanted = decoded(unfold({(edge.x + 0.5) / texels * 2 - 1, (edge.y + 0.5) / texels * 2 - 1}))
                var best   = 0_f32
                for sy in texels
                {
                    for sx in texels
                    {
                        let inner = Shading.texelDirection([sx, sy], texels)
                        best = Math.max(best, Vector3{inner.x, inner.y, inner.z}.dot(wanted))
                    }
                }

                Swag.require(found.dot(wanted) >= best - 1e-4, "a border texel repeats the wrong interior texel")
            }
        }
    }

    var count = 0
    for one in written where one
    {
        count += 1
    }

    Swag.require(count == texels * 4 + 4)
}

// The random rays of a probe turn with the frame, keep their lengths, and cover the sphere evenly.
#test
{
    let first  = ProbeVolume.rayRotation(1)
    let second = ProbeVolume.rayRotation(2)
    Swag.require(Math.abs(first.length() - 1) < 1e-4 and Math.abs(second.length() - 1) < 1e-4)
    Swag.require(Math.abs(first.dot(second)) < 0.9999)
    Swag.require(Math.abs(ProbeVolume.rayRotation(Swag.U32.Max).length() - 1) < 1e-4)

    let volume = smallVolume()
    let before = probeConstants(ref volume, 1)
    let after  = probeConstants(ref volume, 2)
    var sum: Shading.F32x3
    for ray in 96_u32
    {
        let d = Shading.probeSphericalFibonacci(ray, 96)
        let a = before.turned(0, d)
        let b = after.turned(0, d)
        Swag.require(Math.abs(Swag.vecLength(b) - 1) < 1e-4 and Swag.vecLength(a - b) > 1e-6)

        // The pattern of the first probe is that of all of them, so only the rotation of the frame is left.
        let wanted = second.rotate({d.x, d.y, d.z})
        Swag.require(Vector3{b.x, b.y, b.z}.isEqualEpsilon(wanted, 1e-4))
        Swag.require(Swag.vecLength(after.turned(1, d) - b) > 1e-6, "two neighbors trace the same rays")
        sum += b
    }

    Swag.require(Swag.vecLength(sum) < 0.5, "the spiral does not spread its points evenly")
}

// Relocation and classification of a probe from what its fixed rays found.
#test
{
    func place(seen: Shading.ProbeSurroundings, offset: Shading.F32x3, state = Shading.ProbeFresh)->Shading.ProbePlacement
    {
        return Shading.placeProbe(ref seen, 1, {offset: offset, state: state})
    }

    // Inside a wall: most rays hit back faces. The probe crosses the nearest one and is inactive.
    let inside  = Shading.ProbeSurroundings{backfaces: 20, rays: 32, nearestBack: 0.1, nearestBackRay: [1, 0, 0], isCellNear: true}
    let crossed = place(inside, [0, 0, 0])
    Swag.require(crossed.state == Shading.ProbeInactive and crossed.isMoved)
    Swag.require(Swag.vecLength(crossed.offset - cast(Shading.F32x3, [0.2, 0, 0])) < 1e-5)

    // In open space: no surface in its cell.
    let open = Shading.ProbeSurroundings{rays: 32, nearestFront: 3, nearestFrontRay: [0, -1, 0], farthest: 9, farthestRay: [0, 1, 0]}
    let kept = place(open, [0, 0, 0])
    Swag.require(kept.state == Shading.ProbeInactive and not kept.isMoved and Swag.vecAll(kept.offset == 0))

    // Near a floor, a new probe moves up by what keeps the floor at the least distance, then waits for all its rays. An active one stays.
    let floor  = Shading.ProbeSurroundings{rays: 32, nearestFront: 0.1, nearestFrontRay: [0, -1, 0], farthest: 2, farthestRay: [0, 1, 0], isCellNear: true}
    let lifted = place(floor, [0, 0, 0])
    Swag.require(lifted.state == Shading.ProbePending and Swag.vecLength(lifted.offset - cast(Shading.F32x3, [0, 0.2, 0])) < 1e-5)
    let steady = place(floor, [0, 0.05, 0], Shading.ProbeActive)
    Swag.require(steady.state == Shading.ProbeActive and not steady.isMoved and steady.offset.y == 0.05)

    // A probe that touches a surface leaves it along its normal, whatever its state.
    let touching = Shading.ProbeSurroundings{rays: 32, contacts: [0, 0, 2], isCellNear: true}
    let left     = place(touching, [0, 0, 0], Shading.ProbeActive)
    Swag.require(left.state == Shading.ProbePending and Math.abs(left.offset.z - 0.1) < 1e-5)

    // The offset never leaves the half cell of the probe.
    Swag.require(Math.abs(place(inside, [0.4, 0, 0]).offset.x - 0.45) < 1e-5)
}

// The end of a long corridor just past the middle grid widens it, so that the last grid does not light that wall with
// probes that the walls hide. The eye stays inside, and a brief glimpse or a farther wall changes nothing.
#test
{
    var volume: ProbeVolume
    volume.setLayout({}, automatic: true)
    let building = Bounds{min: {-50, -4, -50}, max: {50, 8, 50}}
    let eye      = Vector3{0, 1.6, 0}
    let near     = ProbeFocus{{0, 2, -6.5}, 9, 3.5, 6.5}
    var corridor = near
    corridor.farOffset.z = -15.5
    volume.adapt(near, false, building)
    volume.follow(eye, building)
    Swag.require(volume.spacing[1] == 1.5)

    volume.adapt(corridor, false, building)
    volume.adapt(near, false, building)
    Swag.require(volume.spacing[1] == 1.5)
    for _ in 6
    {
        volume.adapt(corridor, false, building)
        volume.follow(eye, building)
    }

    // A whole cell beyond the wall gives it the full share of the grid.
    let first = cast(f32, volume.origins[1][2]) * volume.spacing[1]
    Swag.require(volume.spacing[1] == 2 and volume.spacing[2] == 4)
    Swag.require(first + 2 <= -22 and first + 30 >= eye.z + 2)

    corridor.farOffset.z = -60
    for _ in 6
    {
        volume.adapt(corridor, false, building)
        volume.follow(eye, building)
    }

    Swag.require(volume.spacing[1] == 1.5)
}

// A camera that looks at a distant object keeps the middle grid fine: the grid around the focus already holds what it sees.
#test
{
    var volume: ProbeVolume
    volume.setLayout({}, automatic: true)
    let building = Bounds{min: {-50, -4, -50}, max: {50, 8, 50}}
    var focus    = ProbeFocus{{0, 2, -18}, 7, 3.5, 18}
    focus.farOffset.z = -3
    for _ in 7
    {
        volume.adapt(focus, false, building)
        volume.follow({0, 1.6, 0}, building)
    }

    Swag.require(volume.spacing[1] == 1.5)
}
