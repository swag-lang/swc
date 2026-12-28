#global private

using Core, Core.Math

// The serial build lists in each cluster only lights whose bounds touch its box, and the
// parallel build gives the same lists.
#test
{
    var world = scatteredLights(300)
    let view  = gridView()

    var serial: LightGrid
    serial.parallelAt = Swag.U64.Max
    serial.build(ref world, view)
    Swag.require(serial.lightCount() == 300)
    requireClustersWithin(ref serial)

    var jobs: LightGrid
    jobs.parallelAt = 1
    jobs.build(ref world, view)
    Swag.require(jobs.indices.count == serial.indices.count)
    for index in serial.indices.count
    {
        Swag.require(jobs.indices[index] == serial.indices[index])
    }

    for index in serial.clusters.count
    {
        Swag.require(jobs.clusters[index] == serial.clusters[index])
    }
}

// Rebuilding a view can refine dense, compact lights and return to the coarse grid.
#test
{
    var world: RenderWorld
    let point = Light{kind: .Point, intensity: 10, range: 0.125}
    for _ in 300
    {
        discard world.addLight(point, Matrix4x4.createIdentity())
        discard world.addLight(point, Matrix4x4.createTranslation({2, 0, 0}))
    }

    var view = gridView()
    var grid: LightGrid
    grid.parallelAt = 1
    grid.buildWithSun(ref world, view, {}, refineTiles: true)
    Swag.require(grid.tilesX == 64 and grid.tilesY == 36)
    Swag.require(grid.header.clusterCounts[0] == 64 and grid.header.clusterCounts[1] == 36)
    let depth  = -view.view.transformPoint(Vector3{}).z
    let middle = grid.clusterLights(32, 18, grid.sliceOf(depth))
    Swag.require(middle.count == 300)
    for index in middle.count
    {
        Swag.require(middle[index] == index * 2)
    }

    let broad = world.addLight({kind: .Point, intensity: 10, range: 2}, Matrix4x4.createIdentity())
    grid.buildWithSun(ref world, view, {}, refineTiles: true)
    Swag.require(grid.tilesX == LightGrid.TilesX and grid.tilesY == LightGrid.TilesY)
    world.removeLight(broad)

    view.width  = 640
    view.height = 360
    grid.buildWithSun(ref world, view, {}, refineTiles: true)
    Swag.require(grid.tilesX == 32 and grid.tilesY == 18)
    Swag.require(grid.clusterLights(16, 9, grid.sliceOf(depth)).count == 300)

    var empty: RenderWorld
    grid.buildWithSun(ref empty, view, {}, refineTiles: true)
    Swag.require(grid.tilesX == LightGrid.TilesX and grid.tilesY == LightGrid.TilesY and grid.indices.isEmpty())
    for word in grid.clusters
    {
        Swag.require(word == 0)
    }
}

// Only lights that can reach the image count toward refinement or veto it.
#test
{
    const DenseLights = 576
    var view = gridView()
    view.view       = Matrix4x4.createIdentity()
    view.projection = Matrix4x4.createPerspective(Math.ConstF32.Pi / 2, 16.0 / 9.0, view.nearPlane, view.farPlane)
    let projections = [view.projection, Matrix4x4.createOrthographic(-40, 40, -24, 24, view.nearPlane, view.farPlane)]

    for projection in projections
    {
        view.projection = projection
        var world: RenderWorld
        let point = Light{kind: .Point, intensity: 1, range: 1}
        let center = Matrix4x4.createTranslation({0, 0, -50})
        let outside = Matrix4x4.createTranslation({1000, 0, -50})
        for _ in DenseLights - 1
        {
            discard world.addLight(point, center)
        }

        let edge = world.addLight(point, outside)
        var grid: LightGrid
        grid.buildWithSun(ref world, view, {}, refineTiles: true)
        Swag.require(grid.tilesX == LightGrid.TilesX)

        world.setLightTransform(edge, center)
        grid.buildWithSun(ref world, view, {}, refineTiles: true)
        Swag.require(grid.tilesX == 64 and grid.tilesY == 36)
        let depth = grid.sliceOf(50)
        let baseline = grid.clusterLights(32, 18, depth).count
        Swag.require(baseline == DenseLights)
        let indexCount = grid.indices.count

        // The broad point overlaps the near plane and crosses depth slices while offscreen.
        let broad = world.addLight({kind: .Point, intensity: 1, range: 8}, Matrix4x4.createTranslation({0, -1000, -5}))
        let spot = world.addLight({kind: .Spot, intensity: 2, outerConeAngle: Angle.fromDegrees(12)}, outside)
        grid.buildWithSun(ref world, view, {}, refineTiles: true)
        Swag.require(grid.tilesX == 64 and grid.tilesY == 36)
        Swag.require(grid.indices.count == indexCount and grid.clusterLights(32, 18, depth).count == baseline)

        world.setLightTransform(broad, Matrix4x4.createTranslation({0, 0, -5}))
        grid.buildWithSun(ref world, view, {}, refineTiles: true)
        Swag.require(grid.tilesX == LightGrid.TilesX and grid.tilesY == LightGrid.TilesY)
        let near = grid.clusterLights(8, 4, grid.sliceOf(5))
        Swag.require(near.count == 1 and near[0] == grid.lightIndex(broad.slot))

        world.setLightTransform(broad, Matrix4x4.createTranslation({0, 1000, -5}))
        world.setLightTransform(spot, Matrix4x4.createTranslation({0, 0, -45}))
        grid.buildWithSun(ref world, view, {}, refineTiles: true)
        Swag.require(grid.tilesX == LightGrid.TilesX)
    }
}

// Lights at the shifted edge must reach the same cluster as the points they illuminate.
#test
{
    const Depth = 10_f32
    let light = Light{kind: .Point, intensity: 1, range: 0.1}
    for kind in [CameraKind.Perspective, .Orthographic]
    {
        for shift in [Vector2{0.65, -0.5}, {-1.35, 1.2}]
        {
            let camera = Camera{kind: kind, verticalFov: Angle.fromDegrees(90), aspect: 1,
                                xMagnify: Depth, yMagnify: Depth, nearPlane: 0.1, farPlane: 100,
                                xShift: shift.x, yShift: shift.y}
            let projection = camera.projectionMatrix(1)
            let view = LightView{view: Matrix4x4.createIdentity(), projection: projection,
                                 nearPlane: camera.nearPlane, farPlane: camera.farPlane, width: 720, height: 720}
            let span = kind == .Orthographic ? 1_f32 : Depth
            let x = span / projection.m[0, 0]
            let y = span / projection.m[1, 1]
            let edgeX = shift.x > 0 ? 0.8_f32 : -0.8_f32
            let edgeY = shift.y > 0 ? 0.65_f32 : -0.65_f32
            let point = Vector3{(shift.x + edgeX) * x, (shift.y + edgeY) * y, -Depth}
            let outside = Vector3{(shift.x - 1.6 * (edgeX > 0 ? 1 : -1)) * x, shift.y * y, -Depth}
            var world: RenderWorld
            let visible = world.addLight(light, Matrix4x4.createTranslation(point))
            let hidden  = world.addLight(light, Matrix4x4.createTranslation(outside))
            var grid: LightGrid
            grid.build(ref world, view)

            let clip   = projection.transformPoint(point)
            let column = cast(u32, (1 + clip.x) * 0.5 * grid.tilesX)
            let row    = cast(u32, (1 + clip.y) * 0.5 * grid.tilesY)
            let listed = grid.clusterLights(column, row, grid.sliceOf(Depth))
            Swag.require(listed.count == 1 and listed[0] == grid.lightIndex(visible.slot))
            for index in grid.indices
            {
                Swag.require(index != grid.lightIndex(hidden.slot))
            }
        }
    }
}

// Changing the last local light to a directional light clears the previous cluster lists.
#test
{
    var world: RenderWorld
    let point = Light{kind: .Point, intensity: 30, range: 7}
    let light = world.addLight(point, Matrix4x4.createIdentity())
    let view  = gridView()
    var grid:  LightGrid
    grid.build(ref world, view)
    let listed = grid.indices.count
    Swag.require(listed > 0)

    world.setLight(light, Light{kind: .Directional, intensity: 30})
    grid.build(ref world, view)
    Swag.require(grid.indices.isEmpty() and grid.lightCount() == 1 and grid.directional.count == 1)
    for word in grid.clusters
    {
        Swag.require(word == 0)
    }

    world.setLight(light, point)
    grid.build(ref world, view)
    Swag.require(grid.indices.count == listed)
    requireClustersWithin(ref grid)
}

// Each frame slot has its own buffers of light data, in upload memory: the next frame of a slot
// rewrites its first buffer, and a second upload of one frame takes another buffer of the slot,
// so that the GPU never reads what a later upload writes. The mapped words hold the header, the
// lights, the cluster table and the index list of the build.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var world = scatteredLights(50)
    var grid:   LightGrid
    defer grid.release(gpu)
    grid.build(ref world, gridView())

    expect grid.upload(gpu, 0, 1)
    let first = grid.buffer.id
    expect grid.upload(gpu, 1, 2)
    let second = grid.buffer.id
    expect grid.upload(gpu, 0, 3)
    Swag.require(grid.buffer.id == first and second != first)
    expect grid.upload(gpu, 0, 3)
    let third = grid.buffer.id
    Swag.require(third != first and third != second)
    expect grid.upload(gpu, 0, 5)
    Swag.require(grid.buffer.id == first and device.flushes == 5)

    let bytes  = expect gpu.mapBuffer(grid.buffer)
    let words  = cast([*] const u32, bytes.buffer)
    let header = Swag.makeSlice(cast([*] const u32, ref grid.header), cast(u64, LightGrid.HeaderTexels) * 4)
    for word, index in header
    {
        Swag.require(words[index] == word)
    }

    let clusterWord = cast(u64, grid.header.sections[2]) * 4
    let indexWord   = cast(u64, grid.header.sections[3]) * 4
    Swag.require(grid.indices.count > 0)
    for word, index in grid.clusters
    {
        Swag.require(words[clusterWord + index] == word)
    }

    for word, index in grid.indices
    {
        Swag.require(words[indexWord + index] == word)
    }
}

// Crowded views can share candidate lists within the storage range. They keep each view's
// own data, and a frame slot recovers its small allocation after the crowd leaves.
#test
{
    const Count = 1024
    const KiB   = 1024_u64
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var grid: LightGrid
    defer grid.release(gpu)
    var crowded, empty: RenderWorld
    let broad = Light{kind: .Point, intensity: 30, range: 100}
    for _ in Count
    {
        discard crowded.addLight(broad, Matrix4x4.createIdentity())
    }

    let view = gridView()
    grid.buildWithSun(ref crowded, view, {}, onGpu: true)
    Swag.require(grid.indexCapacity == Count * LightGrid.TilesX * LightGrid.TilesY * LightGrid.Slices)
    expect grid.upload(gpu, 0, 1)
    let burst = grid.buffer
    Swag.require(grid.clustersOnGpu and grid.slots[0].buffers[0].words.count * 4 > 1024 * KiB)

    grid.build(ref empty, view)
    expect grid.upload(gpu, 0, 2)
    let sparse = grid.buffer
    Swag.require(sparse.id != burst.id and grid.slots[0].buffers[0].words.count * 4 < 64 * KiB)
    Swag.require(grid.buildWords.isEmpty() and grid.indexCapacity == 0)

    device.featureSet.maxStorageBufferBytes = 256 * KiB
    grid.buildWithSun(ref crowded, view, {}, onGpu: true)
    expect grid.upload(gpu, 0, 2)
    let depthLists = grid.buffer
    Swag.require(not grid.clustersOnGpu and grid.indices.count == Count * LightGrid.Slices)
    Swag.require(grid.slots[0].buffers[1].words.count * 4 <= device.featureSet.maxStorageBufferBytes)
    Swag.require(grid.clusterLights(0, 0, 0) == grid.clusterLights(15, 8, 23))

    device.featureSet.maxStorageBufferBytes = 128 * KiB
    grid.buildWithSun(ref crowded, view, {}, onGpu: true)
    expect grid.upload(gpu, 1, 2)
    Swag.require(not grid.clustersOnGpu and grid.indices.count == Count)
    Swag.require(grid.slots[1].buffers[0].words.count * 4 <= device.featureSet.maxStorageBufferBytes)
    let shared = grid.clusterLights(0, 0, 0)
    Swag.require(shared == grid.clusterLights(15, 8, 23))
    for slot in Count
    {
        Swag.require(shared[slot] == slot)
    }

    let older = expect gpu.mapBuffer(depthLists)
    let words = cast([*] const u32, older.buffer)
    let clusters = words[14] * 4
    Swag.require(words[clusters + 1] == Count)

    for frame in 3 to 4
    {
        grid.buildWithSun(ref empty, view, {}, onGpu: true)
        expect grid.upload(gpu, 0, frame)
        Swag.require(grid.buffer.id == sparse.id and grid.indices.isEmpty())
    }

    Swag.require(grid.slots[0].buffers.count == 1)
}

// A point a light reaches finds that light in the cluster the shaders compute for it.
#test
{
    var world = scatteredLights(200)
    let view  = gridView()
    var grid: LightGrid
    grid.build(ref world, view)

    let viewProjection = view.view.multiplied(view.projection)
    var noise          = TestNoise{777}
    var checked        = 0
    for _ in 4000
    {
        let point = Vector3{noise.range(-20, 20), noise.range(-5, 8), noise.range(-40, 9)}
        let clip  = viewProjection.transformVector({point.x, point.y, point.z, 1})
        if clip.w <= view.nearPlane or
           Math.abs(clip.x) >= clip.w or
           Math.abs(clip.y) >= clip.w or
           clip.z >= clip.w
        {
            continue
        }

        // Pixel and depth as the shader sees them, then its cluster.
        let pixelX = (clip.x / clip.w + 1) * 0.5 * view.width
        let pixelY = (clip.y / clip.w + 1) * 0.5 * view.height
        let depth  = grid.header.viewDepth.x * point.x + grid.header.viewDepth.y * point.y + grid.header.viewDepth.z * point.z + grid.header.viewDepth.w
        Swag.require(Math.abs(depth - clip.w) < 1e-3)
        let x      = cast(u32, Math.min(Math.floor(pixelX * grid.header.clusterScale.x), cast(f32, LightGrid.TilesX - 1)))
        let y      = cast(u32, Math.min(Math.floor(pixelY * grid.header.clusterScale.y), cast(f32, LightGrid.TilesY - 1)))
        let listed = grid.clusterLights(x, y, grid.sliceOf(depth))

        for light, slot in world.lights.records
        {
            let toPoint = point - light.position
            let reached = toPoint.length() < light.reach(grid.cutoff) and (light.kind != .Spot or LightGrid.recordOf(light).falloff(vectorOf(-toPoint)) > 0)
            if not reached
            {
                continue
            }

            var found = false
            for index in listed where index == grid.lightIndex(cast(u32, slot))
            {
                found = true
            }

            Swag.require(found, "a light reaching a point is missing from its cluster")
            checked += 1
        }
    }

    Swag.require(checked > 100)
}

// Directional lights reach every cluster and are listed apart, the brightest four kept.
#test
{
    var world: RenderWorld
    for index in 6
    {
        discard world.addLight(Light{kind: .Directional, intensity: cast(f32, index + 1)}, Matrix4x4.createIdentity())
    }

    discard world.addLight(Light{kind: .Point, intensity: 1}, Matrix4x4.createTranslation({0, 0, -5}))

    var grid: LightGrid
    grid.build(ref world, gridView())
    Swag.require(grid.lightCount() == 7)
    Swag.require(grid.directional.count == 4 and grid.header.clusterCounts[3] == 4)
    Swag.require(grid.header.directional[0].x == 5 and grid.header.directional[1].x == 4)
    Swag.require(grid.gpuLights[5].shadows.y == 0 and grid.gpuLights[4].shadows.y == 1)
    Swag.require(grid.header.sections[0] == LightGrid.HeaderTexels and grid.header.sections[1] == LightGrid.HeaderTexels + 7 * LightGrid.LightTexels)
}

// Equal directional lights keep their lower world slots when the four-light budget is full.
#test
{
    var world: RenderWorld
    for _ in 6
    {
        discard world.addLight(Light{kind: .Directional, intensity: 10}, Matrix4x4.createIdentity())
    }

    var grid: LightGrid
    grid.build(ref world, gridView())
    Swag.require(grid.directional.count == LightGrid.MaxDirectionalLights)
    for index in LightGrid.MaxDirectionalLights
    {
        Swag.require(grid.directional[index] == index)
    }
}

// An exposure that brightens the frame lets a light without range reach farther.
#test
{
    var world: RenderWorld
    let light = world.addLight(Light{kind: .Point, intensity: 1}, Matrix4x4.createTranslation({0, 0, -5}))
    var view  = gridView()
    var grid:  LightGrid
    grid.build(ref world, view)
    let dim = grid.bounds[0].radius
    Swag.require(Math.abs(dim - 64) < 1e-3)

    view.exposure = 4
    grid.build(ref world, view)
    Swag.require(Math.abs(grid.bounds[0].radius - dim * 2) < 1e-3)
    Swag.require(grid.lightIndex(light.slot) == 0)
}

// Even coincident lights collectively lose at most the exposed budget. An authored range
// keeps its contribution when an otherwise equivalent unbounded light has faded below it.
#test
{
    var world: RenderWorld
    let at = Matrix4x4.createIdentity()
    for _ in 1000
    {
        discard world.addLight({kind: .Point, intensity: 1}, at)
    }

    let authored = world.addLight({kind: .Point, intensity: 0.00001, range: 70}, at)
    var view = gridView()
    view.view       = at
    view.nearPlane  = 64.5
    view.farPlane   = 70
    view.projection = Matrix4x4.createPerspective(Math.ConstF32.Pi / 2, 16.0 / 9.0, view.nearPlane, view.farPlane)

    var grid: LightGrid
    for exposure in [1.0_f32, 1.02, 1.04]
    {
        view.exposure = exposure
        grid.build(ref world, view)
        let listed = grid.clusterLights(LightGrid.TilesX / 2, LightGrid.TilesY / 2, grid.sliceOf(65))
        Swag.require(listed.count == 1001 and listed[1000] == grid.lightIndex(authored.slot))
    }

    world.removeLight(authored)
    grid.buildWithSun(ref world, view, {}, onGpu: true)
    Swag.require(not grid.clustersOnGpu and grid.indices.count == 1000)
    Swag.require(grid.clusterLights(0, 0, 0) == grid.clusterLights(LightGrid.TilesX - 1, LightGrid.TilesY - 1, LightGrid.Slices - 1))

    view.nearPlane = 2070
    view.farPlane  = 2085
    view.projection = Matrix4x4.createPerspective(Math.ConstF32.Pi / 2, 16.0 / 9.0, view.nearPlane, view.farPlane)
    grid.build(ref world, view)
    let listed = grid.clusterLights(LightGrid.TilesX / 2, LightGrid.TilesY / 2, grid.sliceOf(2075))
    let omitted = cast(f32, 1000 - listed.count) * view.exposure / (2075.0 * 2075.0)
    Swag.require(omitted > 0)
    Swag.require(omitted <= LightGrid.ExposedCutoff)
}

// Wide lights share the slices that the compact lamp cannot reach. Only the mixed slices need
// separate tile lists, and the original light order still applies where the two sets overlap.
#test
{
    const Count = 1000_u32
    var world: RenderWorld
    let {view: view, small: small} = wideAndCompactLights(ref world, Count)
    var grid: LightGrid
    grid.build(ref world, view)
    let middle = grid.sliceOf(4)
    let lit    = grid.clusterLights(LightGrid.TilesX / 2, LightGrid.TilesY / 2, middle)
    let side   = grid.clusterLights(0, 0, middle)
    let far    = grid.clusterLights(0, 0, LightGrid.Slices - 1)
    Swag.require(lit.count == Count + 1 and lit[Count / 2] == grid.lightIndex(small.slot))
    Swag.require(side.count == Count and side == far)
    Swag.require(grid.indices.count < Count * LightGrid.TilesX * LightGrid.TilesY * LightGrid.Slices / 10,
                 "unmixed depth slices replicate a full list per tile")
}

// A world of `count` sized lights of every local kind scattered in front of the camera.
func scatteredAreaLights(count: u32)->RenderWorld
{
    var result: #returntype
    var noise = TestNoise{4242}
    let kinds:  [5] LightKind = [.Point, .Spot, .Tube, .Rect, .Disk]
    for index in count
    {
        var light = Light{kind: kinds[index % 5],
                          intensity: noise.range(0.5, 50),
                          range: index % 4 == 0 ? noise.range(1, 8) : 0,
                          radius: noise.range(0.05, 1),
                          length: noise.range(0.5, 4),
                          width: noise.range(0.2, 3),
                          height: noise.range(0.2, 3),
                          twoSided: index % 3 == 0,
                          outerConeAngle: Angle.fromDegrees(noise.range(10, 80))}
        light.innerConeAngle = light.outerConeAngle * 0.5
        let rotation = Quaternion.fromAxisAngle(Vector3{noise.range(-1, 1), noise.range(-1, 1), 0.3}.normalized(), noise.range(0, 6))
        let place    = Matrix4x4.createTRS({noise.range(-20, 20), noise.range(-5, 8), noise.range(-40, 9)}, rotation, {1, 1, 1})
        discard result.addLight(light, place)
    }

    return result
}

// A point a sized light reaches, from its shape and the cutoff, finds that light in the cluster
// the shaders compute for it, on the lit side of a one-sided light.
#test
{
    var world = scatteredAreaLights(250)
    let view  = gridView()
    var grid: LightGrid
    grid.build(ref world, view)

    let viewProjection = view.view.multiplied(view.projection)
    var noise          = TestNoise{99}
    var checked        = 0
    for _ in 4000
    {
        let point = Vector3{noise.range(-20, 20), noise.range(-5, 8), noise.range(-40, 9)}
        let clip  = viewProjection.transformVector({point.x, point.y, point.z, 1})
        if clip.w <= view.nearPlane or
           Math.abs(clip.x) >= clip.w or
           Math.abs(clip.y) >= clip.w or
           clip.z >= clip.w
        {
            continue
        }

        let x      = cast(u32, Math.min(Math.floor((clip.x / clip.w + 1) * 0.5 * view.width * grid.header.clusterScale.x), cast(f32, LightGrid.TilesX - 1)))
        let y      = cast(u32, Math.min(Math.floor((clip.y / clip.w + 1) * 0.5 * view.height * grid.header.clusterScale.y), cast(f32, LightGrid.TilesY - 1)))
        let listed = grid.clusterLights(x, y, grid.sliceOf(clip.w))
        for light, slot in world.lights.records
        {
            let toPoint = point - light.position
            if toPoint.length() >= light.reach(grid.cutoff) or (light.isOneSided() and toPoint.dot(light.direction) < 0)
            {
                continue
            }

            if light.kind == .Spot and
               light.extentX == 0 and
               LightGrid.recordOf(light).falloff(vectorOf(-toPoint)) == 0
            {
                continue
            }

            var found = false
            for index in listed where index == grid.lightIndex(cast(u32, slot))
            {
                found = true
            }

            Swag.require(found, "a sized light reaching a point is missing from its cluster")
            checked += 1
        }
    }

    Swag.require(checked > 100)
}

// A one-sided rectangle is listed only in clusters in front of its plane: facing the camera, it
// is missing from every slice beyond the plane, where the same rectangle lighting both ways is
// still listed.
#test
{
    var world: RenderWorld
    let facing = Matrix4x4.createTRS({0, 0, 0}, Quaternion.fromAxisAngle({0, 1, 0}, Math.ConstF32.Pi), {1, 1, 1})
    let one    = world.addLight(Light{kind: .Rect, width: 1, height: 1, intensity: 20, range: 5}, facing)
    let two    = world.addLight(Light{kind: .Rect, width: 1, height: 1, intensity: 20, range: 5, twoSided: true}, facing)
    requireVector(world.lightDirection(one), {0, 0, 1})

    var grid: LightGrid
    grid.build(ref world, gridView())

    // Seen from (0, 2, 10), the plane Z = 0 within the reach of the light lies at view depths
    // below 11.2.
    var oneSided, twoSided, oneBeyond, twoBeyond = 0
    for slice in LightGrid.Slices
    {
        let beyond = grid.sliceDepth(slice) > 11.5
        for y in LightGrid.TilesY
        {
            for x in LightGrid.TilesX
            {
                for index in grid.clusterLights(x, y, slice)
                {
                    let isOne = index == grid.lightIndex(one.slot)
                    let isTwo = index == grid.lightIndex(two.slot)
                    oneSided  += isOne ? 1 : 0
                    twoSided  += isTwo ? 1 : 0
                    oneBeyond += isOne and beyond ? 1 : 0
                    twoBeyond += isTwo and beyond ? 1 : 0
                }
            }
        }
    }

    Swag.require(oneSided > 0 and oneSided < twoSided)
    Swag.require(oneBeyond == 0 and twoBeyond > 0)
    Swag.require(grid.bounds[0].plane.z != 0 and grid.bounds[1].plane.isZero())
}
