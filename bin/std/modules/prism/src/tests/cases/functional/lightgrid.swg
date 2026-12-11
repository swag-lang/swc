#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A world of `count` point and spot lights scattered in front of the camera, with ranges.
func scatteredLights(count: u32)->RenderWorld
{
    var result: #returntype
    var noise:  TestNoise
    for index in count
    {
        var light = Light{kind: index % 3 == 0 ? .Spot : .Point,
                          intensity: noise.range(0.5, 50),
                          range: index % 2 == 0 ? noise.range(0.5, 6) : 0,
                          outerConeAngle: Angle.fromDegrees(noise.range(10, 80))}
        light.innerConeAngle = light.outerConeAngle * 0.5
        let rotation = Quaternion.fromAxisAngle(Vector3{noise.range(-1, 1), noise.range(-1, 1), 0.3}.normalized(), noise.range(0, 6))
        let place    = Matrix4x4.createTRS({noise.range(-20, 20), noise.range(-5, 8), noise.range(-40, 9)}, rotation, {1, 1, 1})
        discard result.addLight(light, place)
    }

    return result
}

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

    var jobs:   LightGrid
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

// A point a light reaches finds that light in the cluster the shaders compute for it.
#test
{
    var world = scatteredLights(200)
    let view  = gridView()
    var grid: LightGrid
    grid.build(ref world, view)

    let viewProjection = view.view.multiplied(view.projection)
    var noise = TestNoise{777}
    var checked = 0
    for 4000
    {
        let point = Vector3{noise.range(-20, 20), noise.range(-5, 8), noise.range(-40, 9)}
        let clip  = viewProjection.transformVector({point.x, point.y, point.z, 1})
        if clip.w <= view.nearPlane or Math.abs(clip.x) >= clip.w or Math.abs(clip.y) >= clip.w or clip.z >= clip.w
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
            let reached = toPoint.length() < light.reach(grid.cutoff) and (light.kind != .Spot or light.spotFalloff(toPoint.normalized()) > 0)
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
    Swag.require(grid.header.directional[0] == 5 and grid.header.directional[4] == 4)
    Swag.require(grid.gpuLights[5].words[15] == 0 and grid.gpuLights[4].words[15] == 1)
    Swag.require(grid.header.sections[0] == LightGrid.HeaderTexels and grid.header.sections[1] == LightGrid.HeaderTexels + 28)
}

// An exposure that brightens the frame lets a light without range reach farther.
#test
{
    var world: RenderWorld
    let light = world.addLight(Light{kind: .Point, intensity: 1}, Matrix4x4.createTranslation({0, 0, -5}))
    var view = gridView()
    var grid: LightGrid
    grid.build(ref world, view)
    let dim = grid.bounds[0].radius
    Swag.require(Math.abs(dim - 64) < 1e-3)

    view.exposure = 4
    grid.build(ref world, view)
    Swag.require(Math.abs(grid.bounds[0].radius - dim * 2) < 1e-3)
    Swag.require(grid.lightIndex(light.slot) == 0)
}
