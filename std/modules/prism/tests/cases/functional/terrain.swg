#global private

using Core, Core.Math

func terrainSlope(x, z: f64)->TerrainSample fail
{
    return {cast(f32, (x + 32_000_000) * 0.125 + (z - 32_000_000) * 0.25), {0.25, 0.5, 0.75}}
}

func terrainFlat(_: f64, _: f64)->TerrainSample fail => {2}

func readTerrainTile(region: *const TerrainRegion, index: u64, bytes: [..] const u8)->Primitive fail
{
    let file  = ref region.region.catalog.meshes[index].primitives[0].deferred
    let range = ref file.ranges[0]
    let ranges: [1] [..] const u8 = [bytes[range.offset until range.offset + range.size]]
    return try file.decode(ranges)
}

// A world at a large, signed offset still has a shared sample lattice, consistent
// winding and a skirt across an edge that can meet a coarser tile.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "ridge.terrain")
    files.names.add("ridge.terrain")
    var scene: Scene
    let options = TerrainCookOptions{quads: 4, skirtDepth: 12}
    let origin  = WorldCell{-1_000_000, 1_000_000}
    requireError(try scene.writeTerrain(path, origin, 1, ref terrainSlope, {maxIndexBytes: 32}))
    Swag.require(not File.exists(path))
    expect scene.writeTerrain(path, origin, 1, ref terrainSlope, options)
    requireError(try scene.writeTerrain(path, origin, 1, ref terrainSlope, options))
    requireError(try TerrainRegion.open(path, 64))
    requireError(try HlodRegion.open(path, 32))
    let region = expect TerrainRegion.open(path, 32)
    Swag.require(region.cellOrigin().id() == origin.id() and region.rootLevel() == 1)
    Swag.require(region.errors.count == 5 and region.errors[0].meters == 0)
    let deferred = ref region.region.catalog.meshes[0].primitives[0].deferred
    Swag.require(region.region.catalog.meshes[0].primitives[0].positions.isEmpty())
    Swag.require(deferred.ranges[0].size < hlodSize(deferred.hlodFlags, deferred.vertexCount, deferred.indexCount))
    let bytes = expect File.readAllBytes(path)
    let root  = expect readTerrainTile(ref region, 0, bytes.toSlice())
    let west  = expect readTerrainTile(ref region, 1, bytes.toSlice())
    let east  = expect readTerrainTile(ref region, 2, bytes.toSlice())
    let receiver = expect region.scatterSurface({origin.x + 1, origin.z})
    Swag.require(receiver.count == 32 and receiver[0].a == east.positions[0])
    Swag.require(receiver[0].b == east.positions[east.indices[1]] and receiver[0].c == east.positions[east.indices[2]])
    requireError(try region.scatterSurface({origin.x - 1, origin.z}))
    Swag.require(root.positions[4].x == 64 and west.positions[4].x == 32)
    Swag.require(root.normals[0].y > 0.9 and root.normals[0].z < 0)
    Swag.require(west.triangleCount() == 64 and west.positions[25].y == west.positions[0].y - 12)
    for row in 5
    {
        let a = row * 5 + 4
        let b = row * 5
        Swag.require(west.positions[a].y == east.positions[b].y)
        Swag.require(west.normals[a] == east.normals[b])
    }

    Swag.require(root.positions[1].y == west.positions[2].y)
    Swag.require(root.colors[0] == Vector4{0.25, 0.5, 0.75, 1})
}

// The cook keeps paint in the region's geometry, including the fourth weight and the skirts.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "painted.terrain")
    files.names.add("painted.terrain")
    var scene: Scene
    scene.materials.add(Material{metallic: 0})
    scene.materials.add(Material{terrain: {layers: [0, 0, 0, 0]}})
    let options = TerrainCookOptions{cellSize: 4, quads: 4, material: 1}
    expect scene.writeTerrain(path, {0, 0}, 1, func||(x, _) fail
    {
        let weight = Math.clamp(cast(f32, x / 8), 0, 1)
        return TerrainSample{weights: {0, 0, 1 - weight, weight}}
    }, options)
    let region = expect TerrainRegion.open(path, options.cellSize)
    let bytes  = expect File.readAllBytes(path)
    let parent = expect readTerrainTile(ref region, 0, bytes.toSlice())
    let child  = expect readTerrainTile(ref region, 1, bytes.toSlice())
    Swag.require(parent.colors[2] == Vector4{0, 0, 0.5, 0.5})
    Swag.require(child.colors[4] == parent.colors[2] and child.colors[29] == child.colors[4])
    let receivers = expect region.scatterSurface({0, 0}, 0b1000)
    Swag.require(Math.abs(receivers[0].density - 1.0 / 24) < 0.002)
}

// Integrating a narrow stripe preserves its weight and center at both phases of the
// coarse lattice. Two regions also share the same filtered value at their common edge.
#test
{
    var files = documentFiles()
    var scene: Scene
    scene.materials.add(Material{metallic: 0})
    scene.materials.add(Material{terrain: {layers: [0, 0, 0, 0]}})
    let options = TerrainCookOptions{cellSize: 4, quads: 4, material: 1}
    for peak in [16_f64, 17, 31]
    {
        let sample: TerrainSampler = func|peak|(x, z) fail
        {
            let stripe = cast(f32, Math.max(0, 1 - Math.abs(x - peak)))
            let bank   = z >= 12 ? 1 - stripe : 0
            return TerrainSample{weights: {1 - stripe - bank, 0, bank, stripe}}
        }

        let name = Format.toString("stripe-%.terrain", peak)
        files.names.add(String.from(name.toString()))
        let path = Path.combine(files.directory, name.toString())
        expect scene.writeTerrain(path, {}, 3, sample, options)
        let region = expect TerrainRegion.open(path, options.cellSize)
        let bytes  = expect File.readAllBytes(path)
        let coarse = expect readTerrainTile(ref region, 0, bytes.toSlice())
        Swag.require(region.errors[0].meters == 0)
        Swag.require(coarse.colors[5].z == 0 and coarse.colors[10].z == 1)
        if peak == 31
        {
            const Neighbor = "stripe-neighbor.terrain"
            files.names.add(String.from(Neighbor))
            let pathEast = Path.combine(files.directory, Neighbor)
            expect scene.writeTerrain(pathEast, {8, 0}, 3, sample, options)
            let eastRegion = expect TerrainRegion.open(pathEast, options.cellSize)
            let eastBytes  = expect File.readAllBytes(pathEast)
            let east       = expect readTerrainTile(ref eastRegion, 0, eastBytes.toSlice())
            Swag.require(coarse.colors[4].w == 7.0_f32 / 64)
            for row in 5
            {
                Swag.require(coarse.colors[row * 5 + 4] == east.colors[row * 5])
            }
        }
        else
        {
            let west = coarse.colors[2].w * 8
            let east = coarse.colors[3].w * 8
            Swag.require(west + east == 1 and cast(f64, 16 * west + 24 * east) == peak)
            Swag.require(coarse.colors[0].w == 0 and coarse.colors[1].w == 0 and coarse.colors[4].w == 0)
        }
    }
}

func terrainRavine(x: f64, _: f64)->TerrainSample fail
{
    if x == 8
    {
        return {-140}
    }

    if x == 64
    {
        return {-80}
    }

    return {0}
}

// A wide triangle edge can cross a sample it does not draw. Conversely, a finer edge
// may pass over a low coarser line between two shared lattice vertices.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "ravine.terrain")
    files.names.add("ravine.terrain")
    var scene: Scene
    expect scene.writeTerrain(path, {0, 0}, 3, ref terrainRavine, {quads: 4, skirtDepth: 0})
    let region = expect TerrainRegion.open(path, 32)
    let bytes  = expect File.readAllBytes(path)
    let coarse = expect readTerrainTile(ref region, 0, bytes.toSlice())
    let fine   = expect readTerrainTile(ref region, 3, bytes.toSlice())
    Swag.require(coarse.positions[0].y == 0 and coarse.positions[25].y == -140)
    Swag.require(fine.positions[3].y == 0 and fine.positions[28].y == -40)
}

func terrainOffset(x: f64, _: f64, spacing: f64)->f32 fail
{
    if spacing < 2
    {
        return x <= 0 ? -0.5 : 0.125
    }

    return spacing == 2 ? -1.5 : 0
}

// A displaced edge can pass below the finest terrain at an intermediate cascade.
// The coarsest skirt must cover it, including coincident lattice endpoints.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "displaced.terrain")
    files.names.add("displaced.terrain")
    var scene: Scene
    expect scene.writeTerrain(path, {0, 0}, 2, ref terrainFlat, {cellSize: 4, quads: 4, skirtDepth: 0, displacement: ref terrainOffset})
    let region = expect TerrainRegion.open(path, 4)
    let bytes  = expect File.readAllBytes(path)
    let coarse = expect readTerrainTile(ref region, 0, bytes.toSlice())
    let middle = expect readTerrainTile(ref region, 1, bytes.toSlice())
    let fine   = expect readTerrainTile(ref region, 2, bytes.toSlice())
    Swag.require(coarse.positions[0].y == 2 and middle.positions[0].y == 0.5 and fine.positions[0].y == 1.5)
    Swag.require(coarse.positions[25].y == 0.5 and fine.positions[25].y == 0.5)
    Swag.require(fine.normals[0].x < 0 and coarse.normals[0].y == 1)
    Swag.require(region.errors[0].meters == 3.125 and region.errors[1].meters == 1.625)
    Swag.require(region.errors[2].meters == 0)
}

struct TerrainCookCalls
{
    samples:      u32
    displacement: u32
}

// Adjacent stencils and skirt segments can reuse samples at the same spacing.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "sample-work.terrain")
    files.names.add("sample-work.terrain")

    var calls:  TerrainCookCalls
    let reads = ref calls
    let sample: TerrainSampler = func|reads|(x, z) fail
    {
        reads.samples += 1
        return TerrainSample{height: cast(f32, x + z)}
    }

    let displacement: TerrainDisplacement = func|reads|(_, _, spacing) fail
    {
        reads.displacement += 1
        return cast(f32, spacing)
    }

    var scene: Scene
    expect scene.writeTerrain(path, {-2, 2}, 1, sample, {cellSize: 4, quads: 4, displacement})

    // Five surface tiles use at most 305 samples. The skirts add at most 36 on the
    // displaced parent and 32 where the children follow the coarser outer edges.
    Swag.require(calls.samples > 0 and calls.samples <= 373)
    Swag.require(calls.displacement == calls.samples)
}

// Coarse coverage appears first. The traced proxies of all four children are
// ready before the terrain swaps representations. Rebase and eviction keep budgets.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "ground.terrain")
    let neighborPath = Path.combine(files.directory, "neighbor.terrain")
    files.names.add("ground.terrain")
    files.names.add("neighbor.terrain")
    var scene = texturedSquares(1, {})
    scene.materials[0].setTexture(.BaseColor, {})
    let texture = writeLevelsFile()
    defer catch File.delete(texture.toString())
    addImageFile(ref scene, texture)
    var ground = Material{metallic: 0}
    ground.setTexture(.BaseColor, {texture: 0})
    scene.materials.add(ground)
    let origin = WorldCell{-500_000, 500_000}
    expect scene.writeTerrain(path, origin, 1, ref terrainFlat,
                              {quads: 4, material: 1, displacement: func||(_, _, spacing) fail => spacing < 16 ? 12_f32 : 0})
    expect scene.writeTerrain(neighborPath, {origin.x + 2, origin.z}, 1, ref terrainFlat, {quads: 4, material: 1})
    var region = expect TerrainRegion.open(path, 32)
    var neighbor = expect TerrainRegion.open(neighborPath, 32)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var world:  RenderWorld
    world.extract(ref scene)
    let original = world.instanceOf(0)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings.emissiveLights = true
    expect renderer.upload(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, origin, 32, 1,
                                                 {regionRadius: 0, maxTiles: 5, requestsPerFrame: 1, transitionSeconds: 4})
    expect terrain.reserveTiles(10)
    Swag.require(not expect terrain.mountStep(ref region, {2, 2, 0}))
    expect terrain.mount(ref neighbor)
    expect terrain.mount(ref region)
    Swag.require((unwrap terrain.trees.tryFind(origin.id())).value.meshes.count == 5)
    Swag.require((unwrap terrain.trees.tryFind(WorldCell{origin.x + 2, origin.z}.id())).value.meshes.isEmpty())
    Swag.require(renderer.meshStreamingStats().active == 0)
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera = OrbitCamera{target: {32, 145, 32}}
    requireError(try terrain.updateView(camera, 0, 0.01))
    let first = expect terrain.updateView(camera, 16, 0.01)
    Swag.require(first.requested == 1 and first.newRequests == 1 and world.instanceCount() == 1)
    Swag.require(not terrain.hasCoverage(origin, 1))
    Threading.waitUntil("the parent terrain appears", func|renderer = ref renderer, world = ref world, terrain = ref terrain, camera = ref camera, target|()->bool
    {
        expect renderer.render(world, deref camera, target, {})
        let stats = expect terrain.updateView(deref camera, 16, 0.01)
        Swag.require(stats.requested == 1 and not stats.newRequests)
        return world.instanceCount() == 2
    })
    Swag.require(terrain.hasCoverage(origin, 1) and not terrain.hasCoverage(origin))
    Swag.require(not terrain.hasCoverage(origin, 1, 0.65))

    // Doubling the viewport crosses the refinement threshold without moving the eye.
    Threading.waitUntil("the terrain cut becomes detailed", func|renderer = ref renderer, world = ref world, terrain = ref terrain, camera = ref camera, target, original|()->bool
    {
        expect renderer.render(world, deref camera, target, {})
        let stats = expect terrain.updateView(deref camera, 32, 0.01)
        Swag.require(stats.newRequests <= 1 and stats.requested <= 5 and world.contains(original))
        Swag.require(world.instanceCount() == 2 or world.instanceCount() == 5)
        for fade in world.cellFades
        {
            Swag.require(fade == 0)
        }

        return world.instanceCount() == 5
    })
    let retained = expect terrain.updateView(camera, 16, 0.01)
    Swag.require(retained.requested == 5 and world.instanceCount() == 5)
    Swag.require(terrain.hasCoverage(origin) and terrain.hasCoverage({origin.x + 1, origin.z + 1}))
    Swag.require(terrain.streamingStats().requested == 5 and renderer.meshStreamingStats().proxies == 5)
    Swag.require(renderer.imageStreamingStats().active == 1 and renderer.imageStreamingStats().drawable == 1)
    expect terrain.setGridOrigin({origin.x + 1, origin.z + 1})
    var scatter = expect WorldStreaming.create(ref renderer, ref world)
    expect terrain.setScatterOrigin(ref scatter, 8)
    Swag.require(scatter.origin.id() == WorldCell{4 * (origin.x + 1), 4 * (origin.z + 1)}.id())
    requireError(try terrain.setScatterOrigin(ref scatter, 3))
    camera.target -= Vector3{32, 0, 32}
    let rebased = expect terrain.updateView(camera, 16, 0.01)
    Swag.require(rebased.requested == 5 and world.instanceCount() == 5)
    camera.target.y = 4096
    let coarse = expect terrain.updateView(camera, 16, 0.01)
    Swag.require(coarse.requested == 1 and world.instanceCount() == 2)
    let gone = expect terrain.update({origin.x + 128, origin.z}, 0.25)
    Swag.require(not gone.requested and world.instanceCount() == 1 and world.contains(original))
    Swag.require(not terrain.hasCoverage(origin, 1))
    Swag.require(renderer.meshStreamingStats().active == 0 and renderer.imageStreamingStats().active == 0)
    let again = expect terrain.update(origin, 0.25)
    Swag.require(again.requested == 1)
}

func terrainPlateau(x: f64, z: f64)->TerrainSample fail
{
    let height = 180 * Math.cos(x * 0.0007) * Math.sin(z * 0.0006)
    return {cast(f32, height), {0.35, 0.55, 0.25}}
}

// A sparse world leaves its tile budget available to refine the regions that actually exist.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "single-region.terrain")
    files.names.add("single-region.terrain")
    var scene: Scene
    expect scene.writeTerrain(path, {0, 0}, 1, ref terrainFlat, {quads: 4})
    var region = expect TerrainRegion.open(path, 32)
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {0, 0}, 32, 1, {regionRadius: 1, maxTiles: 9})
    expect terrain.mount(ref region)
    var camera = OrbitCamera{target: {16, 2, 16}, distance: 5}
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    Threading.waitUntil("the mounted terrain can refine within a sparse region window", func|renderer = ref renderer, terrain = ref terrain,
                        world = ref world, camera = ref camera, target|()->bool
    {
        let cut = expect terrain.updateView(deref camera, 16, 0.1)
        expect renderer.render(world, deref camera, target, {})
        Swag.require(cut.requested <= 5)
        return terrain.hasCoverage({0, 0})
    })
}

// Only one of two equally distant regions fits at the finer level. A turn transfers the
// detail budget to the region visible in the new view while both roots stay available.
#test
{
    var files = documentFiles()
    let northPath = Path.combine(files.directory, "north.terrain")
    let southPath = Path.combine(files.directory, "south.terrain")
    files.names.add("north.terrain")
    files.names.add("south.terrain")

    let grid = WorldCell{-1024, -1024}
    let north = WorldCell{grid.x, grid.z - 4}
    let south = WorldCell{grid.x, grid.z + 4}
    let options = TerrainCookOptions{cellSize: 16, quads: 4, displacement: func||(_, _, spacing) fail => spacing < 8 ? 8_f32 : 0}
    var scene: Scene
    expect scene.writeTerrain(northPath, north, 2, ref terrainFlat, options)
    expect scene.writeTerrain(southPath, south, 2, ref terrainFlat, options)
    var northRegion = expect TerrainRegion.open(northPath, 16)
    var southRegion = expect TerrainRegion.open(southPath, 16)

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, grid, 16, 2, {regionRadius: 1, maxTiles: 9})
    expect terrain.mount(ref northRegion)
    expect terrain.mount(ref southRegion)
    let target = expect gpu.createTarget({width: 32, height: 16})
    defer gpu.destroyTarget(target)

    var hadCoverage = false
    for southbound in [false, true]
    {
        let front = southbound ? south : north
        let back  = southbound ? north : south
        let camera = OrbitCamera{target: {32, 8, southbound ? 33 : 31}, yaw: Angle.fromDegrees(southbound ? 180 : 0),
                                 sceneRadius: 60, halfHeight: southbound ? 16 : 0}
        Threading.waitUntil("the visible terrain receives the detail budget",
                            func|renderer = ref renderer, terrain = ref terrain, world = ref world, target, camera = ref camera, front, back, hadCoverage|()->bool
        {
            let stats = expect terrain.updateView(deref camera, 16, 0.1, viewportWidth: 32)
            expect renderer.render(world, deref camera, target, {})
            Swag.require(stats.requested <= 9)
            if hadCoverage
            {
                Swag.require(terrain.hasCoverage(front, 2) and terrain.hasCoverage(back, 2))
            }

            return terrain.hasCoverage(front, 1) and terrain.hasCoverage(back, 2) and not terrain.hasCoverage(back, 1)
        })

        hadCoverage = true
    }
}

// Draws a 16 km region from two points on different cascades, then rebases at the
// destination. The center must stay covered during the traversal after the base loaded.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "plateau.terrain")
    files.names.add("plateau.terrain")
    var scene: Scene
    scene.materials.add(Material{metallic: 0, roughness: 1})
    let origin = WorldCell{0, 0}
    expect scene.writeTerrain(path, origin, 3, ref terrainPlateau, {cellSize: 2048, quads: 4, material: 0, skirtDepth: 400})
    var region = expect TerrainRegion.open(path, 2048)
    Swag.require(region.region.remainingMeshes() == 85)

    let device = expect openCpuGoldenDevice()
    defer closeCpuTestDevice(device)
    let gpu:   IDevice = device
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {streamOnUpload: false, brdfTableSize: 16, brdfTableSamples: 16})
    renderer.settings = cpuRenderSettings()
    renderer.settings.shadows.enabled      = false
    renderer.settings.environmentIntensity = 0.5
    with ref renderer.settings.globalIllumination
    {
        .enabled      = true
        .probeCounts  = [3, 3, 3]
        .probeSpacing = 512
        .cascades     = 2
        .raysPerProbe = 32
        .rayBudget    = 1728
    }

    expect renderer.upload(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, origin, 2048, 3, {regionRadius: 0, maxTiles: 21, requestsPerFrame: 8})
    expect terrain.mount(ref region)
    let target = expect gpu.createTarget({width: 9, height: 9})
    defer gpu.destroyTarget(target)
    let background = Vector4{1, 0, 1, 1}

    var camera = OrbitCamera{target: {3072, 0, 3072}, distance: 4096, halfHeight: 800, sceneRadius: 16384, pitch: Angle.fromDegrees(89)}
    Threading.waitUntil("the plateau covers the first camera", func|renderer = ref renderer, world = ref world, terrain = ref terrain, camera = ref camera, target, background = ref background|()->bool
    {
        discard expect terrain.update({1, 1}, 0.125)
        expect renderer.render(world, deref camera, target, deref background)
        return world.instanceCount() > 5
    })

    expect terrain.setGridOrigin({6, 6})
    camera.target = {1024, 0, 1024}
    for _ in 5
    {
        let stats = expect terrain.update({6, 6}, 0.125)
        expect renderer.render(ref world, camera, target, background)
        let image  = expect Prism.readTarget(gpu, target)
        let center = image.pixelColor(4, 4)
        Swag.require(center.r < 225 and stats.requested <= 21 and world.instanceCount() > 0)
    }

    Swag.require(renderer.globalIllumination.updated and renderer.meshStreamingStats().proxies > 0)
}

// A failed conversion in any follower leaves the terrain, placements and view histories alone.
#test
{
    var scene = texturedSquares(1, {})
    scene.roots.clear()
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let edge = WorldCell{134_217_727, -134_217_728}
    let start = WorldCell{edge.x - 1, edge.z + 1}
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, start, 128, 1)
    var scatter = expect WorldStreaming.create(ref renderer, ref world)
    var hlod    = expect WorldStreaming.create(ref renderer, ref world)
    let grids: [2] TerrainOriginGrid = [{ref scatter, 8}, {ref hlod, 16}]
    expect terrain.setGridOrigin(start, grids)

    let scatterEdge = WorldCell{cast(s32, cast(s64, edge.x) * 16), Swag.S32.Min}
    let hlodEdge = WorldCell{edge.x * 8, edge.z * 8}
    let local = Matrix4x4.createTranslation({0.125, 3, 0.25})
    let placements: [1] StreamCellPlacement = [{0, local}]
    expect terrain.cells.prefetchCell(edge, placements)
    expect scatter.prefetchCell(scatterEdge, placements)
    expect hlod.prefetchCell(hlodEdge, placements)
    Swag.require(terrain.cells.setVisible(edge.id(), true))
    Swag.require(scatter.setVisible(scatterEdge.id(), true))
    Swag.require(hlod.setVisible(hlodEdge.id(), true))
    let tile = (unwrap terrain.cells.cells.tryFind(edge.id())).value.instances[0]
    let detail = (unwrap scatter.cells.tryFind(scatterEdge.id())).value.instances[0]
    let proxy = (unwrap hlod.cells.tryFind(hlodEdge.id())).value.instances[0]
    let handles = [tile, detail, proxy]
    let shifted = Matrix4x4.createTranslation({128.125, 3, -127.75})
    for handle in handles
    {
        requireMatrix(world.transform(handle), shifted, 0)
    }

    expect terrain.setGridOrigin(edge, grids)
    Swag.require(scatter.origin.id() == scatterEdge.id() and hlod.origin.id() == hlodEdge.id())
    for handle in handles
    {
        requireMatrix(world.transform(handle), local, 0)
    }

    renderer.viewState.post.meteredFrames = 17
    let depth = world.depthRevision
    let wind  = world.windRevision
    for invalid in [WorldCell{edge.x + 1, edge.z}, WorldCell{edge.x, edge.z - 1}]
    {
        requireError(try terrain.setGridOrigin(invalid, grids), Errors.BadParameterError)
        Swag.require(terrain.gridOrigin.id() == edge.id(), "a rejected follower must leave the terrain origin unchanged")
    }

    let unaligned: [2] TerrainOriginGrid = [grids[0], {ref hlod, 3}]
    requireError(try terrain.setGridOrigin(start, unaligned), Errors.BadParameterError)
    let duplicate: [2] TerrainOriginGrid = [grids[0], {ref scatter, 16}]
    requireError(try terrain.setGridOrigin(start, duplicate), Errors.BadParameterError)
    expect terrain.setGridOrigin(edge, grids)

    Swag.require(terrain.gridOrigin.id() == edge.id() and terrain.cells.origin.id() == edge.id())
    Swag.require(scatter.origin.id() == scatterEdge.id() and scatter.cellSize == 8)
    Swag.require(hlod.origin.id() == hlodEdge.id() and hlod.cellSize == 16)
    Swag.require(world.depthRevision == depth and world.windRevision == wind and renderer.viewState.post.meteredFrames == 17)
    for handle in handles
    {
        Swag.require(world.contains(handle))
        requireMatrix(world.transform(handle), local, 0)
    }

    let cursor = world.changeCursor()
    renderer.viewState.temporal.finished = true
    expect terrain.setGridOrigin(start, grids, preserveExposure: true)
    Swag.require(world.windRevision == wind + 1 and renderer.viewState.post.meteredFrames == 17)
    Swag.require(not renderer.viewState.temporal.finished)
    Swag.require(world.depthRevision == depth + 1)
    var changed: Array!{u32}
    Swag.require(world.changedSlots(cursor, ref changed) and changed.toSlice() == [tile.slot, detail.slot, proxy.slot])
    for handle in handles
    {
        Swag.require(world.contains(handle))
        requireMatrix(world.transform(handle), shifted, 0)
    }

    expect terrain.setGridOrigin(edge, grids)
    Swag.require(renderer.viewState.post.meteredFrames == 0)
}
