#global private

using Core, Core.Math

// The cluster table and the index list a GPU build left in the light data, and the time from its
// submission to its completion.
struct GpuLists
{
    clusters: Array!{u32}
    indices:  Array!{u32}
    micros:   u64
}

// Uploads `grid`, built with `onGpu`, as frame `frame`, lists its clusters on `gpu` and reads the
// lists back.
func listOnGpu(gpu: IDevice, grid: *LightGrid, frame: u64)->GpuLists fail
{
    try grid.prepareClusters(gpu)
    try grid.upload(gpu, 0, frame)
    let clusterWord = cast(u64, grid.header.sections[2]) * 4
    let indexWord   = cast(u64, grid.header.sections[3]) * 4
    let words       = indexWord + grid.indexCapacity - clusterWord
    let readback    = try gpu.createBuffer(BufferDesc{size: words * 4, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)

    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(grid.buffer, .AnyRead, .ShaderWrite))
    grid.recordClusters(ref commands)
    commands.barrier(Barrier.ofBuffer(grid.buffer, .ShaderWrite, .CopySource))
    commands.copyBuffer(grid.buffer, clusterWord * 4, readback, 0, words * 4)
    commands.barrier(Barrier.ofBuffer(grid.buffer, .CopySource, .AnyRead))
    let lists: [1] *const CommandList = [ref commands]

    var result: #returntype
    var timer:  Time.Stopwatch
    timer.start()
    let ticket = try gpu.submit(SubmitDesc{lists: lists})
    try gpu.wait(ticket)
    result.micros = timer.elapsedMicroseconds()

    try gpu.invalidateBuffer(readback, 0, words * 4)
    let bytes  = try gpu.mapBuffer(readback)
    let copied = cast([*] const u32, bytes.buffer)
    let count  = grid.clusters.count
    result.clusters.add(Swag.makeSlice(copied, count))
    var total = 0_u64
    for cluster in count / 2
    {
        total = Math.max(total, cast(u64, copied[cluster * 2] + copied[cluster * 2 + 1]))
    }

    Swag.require(total <= grid.indexCapacity, "the GPU lists outgrow their capacity")
    result.indices.add(Swag.makeSlice(copied + (indexWord - clusterWord), total))
    return result
}

// Returns whether the local light of GPU index `light` touches the box of cluster `cluster` to
// within a rounding of the arithmetic of the test, recomputed in double precision: the sphere
// at a relative 1e-5 of its squared radius, or the plane of a one-sided light at 1e-5 of its
// terms. Only such a light may be listed by one build and not the other.
func touchesBoundary(grid: *const LightGrid, cluster, light: u32)->bool
{
    var boundIndex = Swag.U64.Max
    for local, index in grid.localLights where local == light
    {
        boundIndex = index
    }

    Swag.require(boundIndex != Swag.U64.Max, "a listed light has no bound")
    let tiles  = grid.tilesX * grid.tilesY
    let slice  = ref grid.slices[cluster / tiles]
    let tile   = cluster % tiles
    let column = slice.edges[tile % grid.tilesX]
    let row    = slice.edges[grid.tilesX + tile / grid.tilesX]
    let bound  = grid.bounds[boundIndex]
    let c      = bound.center

    func gap(low, high, value: f32)->f64
    {
        let v = cast(f64, value)
        return Math.max(Math.max(cast(f64, low) - v, v - cast(f64, high)), 0.0)
    }

    let dx       = gap(column.x, column.y, c.x)
    let dy       = gap(row.x, row.y, c.y)
    let dz       = gap(slice.near, slice.far, c.z)
    let radiusSq = cast(f64, bound.radius) * cast(f64, bound.radius)
    if Math.abs(dx * dx + dy * dy + dz * dz - radiusSq) <= 1e-5 * radiusSq
    {
        return true
    }

    let p = bound.plane
    if p.x == 0 and p.y == 0 and p.z == 0 and p.w == 0
    {
        return false
    }

    let x     = cast(f64, p.x > 0 ? column.y : column.x) * cast(f64, p.x)
    let y     = cast(f64, p.y > 0 ? row.y : row.x) * cast(f64, p.y)
    let z     = cast(f64, p.z > 0 ? slice.far : slice.near) * cast(f64, p.z)
    let front = x + y + z + cast(f64, p.w)
    return Math.abs(front) <= 1e-5 * (Math.abs(x) + Math.abs(y) + Math.abs(z) + Math.abs(cast(f64, p.w)))
}

// Requires that every cluster lists on the GPU the lights the CPU lists, in the same order, but
// for lights on the boundary of its box; returns how many such lights one of the builds left out.
func requireSameLists(grid: *const LightGrid, cpuClusters, cpuIndices: [..] const u32, gpu: GpuLists)->u64
{
    Swag.require(gpu.clusters.count == cpuClusters.count)
    var boundary = 0_u64
    for cluster in cast(u32, cpuClusters.count / 2)
    {
        let cpuFirst = cpuClusters[cluster * 2]
        let gpuFirst = gpu.clusters[cluster * 2]
        let cpuList  = cpuIndices[cpuFirst until cpuFirst + cpuClusters[cluster * 2 + 1]]
        let gpuList  = gpu.indices.toSlice()[gpuFirst until gpuFirst + gpu.clusters[cluster * 2 + 1]]
        if cpuList == gpuList
        {
            continue
        }

        // Both lists follow the GPU light order: walk them together.
        var i, j = 0_u64
        while i < cpuList.count or j < gpuList.count
        {
            if i < cpuList.count and j < gpuList.count and cpuList[i] == gpuList[j]
            {
                i += 1
                j += 1
                continue
            }

            let cpuNext = i < cpuList.count and (j == gpuList.count or cpuList[i] < gpuList[j])
            let light   = cpuNext ? cpuList[i] : gpuList[j]
            Swag.require(touchesBoundary(grid, cluster, light), "the GPU and the CPU list different lights in a cluster")
            boundary += 1
            if cpuNext
            {
                i += 1
            }
            else
            {
                j += 1
            }
        }
    }

    return boundary
}

// Builds the lists of `world` seen from `view` on the CPU, then on the GPU, and requires the same
// lists. Returns the GPU lists.
func compareBuilds(gpu: IDevice, grid: *LightGrid, world: *const RenderWorld, view: LightView, refine: bool, frame: u64)->GpuLists fail
{
    grid.buildWithSun(world, view, {}, refineTiles: refine)
    var cpuClusters, cpuIndices: Array!{u32}
    cpuClusters.add(grid.clusters.toSlice())
    cpuIndices.add(grid.indices.toSlice())

    grid.buildWithSun(world, view, {}, refineTiles: refine, onGpu: true)
    Swag.require(grid.clustersOnGpu and grid.indices.isEmpty())
    var result = try listOnGpu(gpu, grid, frame)
    let edge   = requireSameLists(grid, cpuClusters.toSlice(), cpuIndices.toSlice(), result)
    Console.printf("light clusters: % lights, % by % tiles, % entries, % on a boundary\n",
                   grid.lightCount(),
                   grid.tilesX,
                   grid.tilesY,
                   cpuIndices.count,
                   edge)
    Swag.require(edge * 10000 <= cpuIndices.count, "too many lights differ on cluster boundaries")
    return result
}

// A world of `count` lights of every local kind, one-sided rects and disks included, with or
// without ranges, scattered by `noise` around the origin.
func randomLights(noise: *TestNoise, count: u32, compact: bool)->RenderWorld
{
    var result: #returntype
    let kinds:  [5] LightKind = [.Point, .Spot, .Tube, .Rect, .Disk]
    for _ in count
    {
        var light = Light{kind: kinds[cast(u32, noise.range(0, 4.99))],
                          intensity: noise.range(0.5, 50),
                          range: compact ? noise.range(0.1, 0.6) : (noise.next() < 0.5 ? noise.range(0.5, 8) : 0),
                          radius: noise.range(0.02, 0.8),
                          length: noise.range(0.2, 3),
                          width: noise.range(0.2, 3),
                          height: noise.range(0.2, 3),
                          twoSided: noise.next() < 0.3,
                          outerConeAngle: Angle.fromDegrees(noise.range(10, 80))}
        light.innerConeAngle = light.outerConeAngle * 0.5
        let rotation = Quaternion.fromAxisAngle(Vector3{noise.range(-1, 1), noise.range(-1, 1), noise.range(-1, 1)}.normalized(), noise.range(0, 6))
        let place    = Matrix4x4.createTRS({noise.range(-25, 25), noise.range(-6, 10), noise.range(-45, 12)}, rotation, {1, 1, 1})
        discard result.addLight(light, place)
    }

    return result
}

// Samples the same pixels on the receiver plane regardless of the cluster tile size.
func samplePlane(grid: *const LightGrid, energy: *Array!{Shading.F32x3})->u32
{
    const SamplesX = 64_u32
    const SamplesY = 36_u32
    let slice = grid.sliceOf(50)
    var counts: Array!{u32}
    energy.clear()
    for y in SamplesY
    {
        for x in SamplesX
        {
            let nx = (cast(f32, x) + 0.5) * 2 / SamplesX - 1
            let ny = (cast(f32, y) + 0.5) * 2 / SamplesY - 1
            let place: Shading.F32x3 = [nx * grid.tanX * 50, ny * grid.tanY * 50, -50]
            let lights = grid.clusterLights(x * grid.tilesX / SamplesX, y * grid.tilesY / SamplesY, slice)
            counts.add(cast(u32, lights.count))
            var received: Shading.F32x3
            for index in lights
            {
                let light = ref grid.gpuLights[index]
                received += light.localIlluminance(light.position.xyz - place)
            }

            energy.add(received)
        }
    }

    counts.sort()
    return counts[(counts.count * 95 + 99) / 100 - 1]
}

// A single broader light crossing the viewport must not make a crowded plane fall back to coarse lists.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var view = gridView()
    view.view       = Matrix4x4.createIdentity()
    view.projection = Matrix4x4.createPerspective(Math.ConstF32.Pi / 2, 16.0 / 9.0, view.nearPlane, view.farPlane)
    var world: RenderWorld
    let compact = Light{kind: .Point, intensity: 1, range: 1}
    for y in 100
    {
        for x in 100
        {
            let tx = cast(f32, x) * 1.6 - 79.4
            let ty = cast(f32, y) * 0.9 - 44.6
            discard world.addLight(compact, Matrix4x4.createTranslation({tx, ty, -50}))
        }
    }

    let broad = world.addLight({kind: .Point, intensity: 4, range: 8}, Matrix4x4.createIdentity())
    var grid: LightGrid
    defer grid.release(gpu)
    var coarseEnergy, fineEnergy: Array!{Shading.F32x3}
    for x, frame in [-120.0_f32, -90, 0, 90, 120]
    {
        world.setLightTransform(broad, Matrix4x4.createTranslation({x, 0, -50}))
        grid.build(ref world, view)
        let coarseP95 = samplePlane(ref grid, ref coarseEnergy)
        let coarseBytes = grid.indices.count * 4
        grid.buildWithSun(ref world, view, {}, refineTiles: true)
        Swag.require(grid.tilesX == 64 and grid.tilesY == 36, "one broader light disables fine tiles")
        let fineP95 = samplePlane(ref grid, ref fineEnergy)
        Swag.require(coarseEnergy.toSlice() == fineEnergy.toSlice(), "fine tiles changed incident light")
        Swag.require(fineP95 * 3 < coarseP95)
        Console.printf("mixed light plane at %: p95 % to %, indices % to % bytes\n",
                       x, coarseP95, fineP95, coarseBytes, grid.indices.count * 4)
        discard expect compareBuilds(gpu, ref grid, ref world, view, true, cast(u64, frame + 1))
    }

    // A broad light spanning most of the view depth should keep its coarse lists.
    world.setLight(broad, {kind: .Point, intensity: 4, range: 48})
    world.setLightTransform(broad, Matrix4x4.createTranslation({0, 0, -50}))
    grid.buildWithSun(ref world, view, {}, refineTiles: true)
    Swag.require(grid.tilesX == LightGrid.TilesX)
}

// The GPU build lists the same lights as the CPU build in every cluster, in the same order, for
// random light sets of every kind seen from random cameras, on coarse and refined tiles. A light
// may differ only where its sphere or plane touches a cluster box to within a rounding.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:  IDevice = device
    var grid: LightGrid
    defer grid.release(gpu)

    var noise = TestNoise{2026}
    let sizes: [3, 2] u32 = [[1280, 720], [640, 360], [1920, 1080]]
    for set in 16
    {
        let compact = set % 4 == 3
        let count   = compact ? 1500 : 1 + cast(u32, noise.range(0, 2500))
        var world   = randomLights(ref noise, count, compact)

        let size = cast(u32, noise.range(0, 2.99))
        var view = gridView()
        view.view = Matrix4x4.createLookAt({noise.range(-8, 8), noise.range(0, 6), noise.range(6, 14)},
                                           {noise.range(-3, 3), noise.range(-1, 2), noise.range(-10, 0)},
                                           {0, 1, 0})
        view.width      = sizes[size, 0]
        view.height     = sizes[size, 1]
        view.exposure   = noise.range(0.25, 4)
        view.projection = Matrix4x4.createPerspective(Math.toRadians(noise.range(35, 80)), cast(f32, view.width) / view.height, view.nearPlane, view.farPlane)
        if set % 4 == 1
        {
            view.projection.m[2, 0] = 0.65
            view.projection.m[2, 1] = -0.5
        }
        else if set % 4 == 2
        {
            view.projection = Matrix4x4.createOrthographic(-9, 23, -12, 4, view.nearPlane, view.farPlane)
        }

        discard expect compareBuilds(gpu, ref grid, ref world, view, refine: set % 2 == 1, frame: cast(u64, set + 1))
    }
}

// The scan gives each shared slice just one list, even across scan lanes. The ordinary slices
// retain their order and use the exact same lights as the CPU build.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Count = 1000_u32
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var world: RenderWorld
    let view = wideAndCompactLights(ref world, Count).view
    var grid: LightGrid
    defer grid.release(gpu)
    let lists = expect compareBuilds(gpu, ref grid, ref world, view, refine: false, frame: 1)

    const Tiles = LightGrid.TilesX * LightGrid.TilesY
    Swag.require(grid.sharedSlices != 0 and grid.indexCapacity < Count * Tiles * LightGrid.Slices / 10)
    let first = lists.clusters[0]
    for tile in Tiles
    {
        Swag.require(lists.clusters[tile * 2] == first and lists.clusters[tile * 2 + 1] == Count)
    }

    Console.printf("mixed depth lists: % indices reserved, % written\n", grid.indexCapacity, lists.indices.count)
}

// Ten thousand lights of a city block build the same lists on the GPU as on the CPU, on the tiles
// the renderer would refine for them. Prints the time of the CPU build, of the CPU part of the GPU
// build, and of the GPU passes from submission to completion.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:  IDevice = device
    var grid: LightGrid
    defer grid.release(gpu)

    var world: RenderWorld
    var noise: TestNoise
    for index in 10000
    {
        var light = Light{kind: index % 4 == 0 ? .Spot : .Point,
                          intensity: noise.range(1, 20),
                          range: noise.range(0.5, 4),
                          outerConeAngle: Angle.fromDegrees(noise.range(15, 60))}
        light.innerConeAngle = light.outerConeAngle * 0.7
        let place = Matrix4x4.createTRS({noise.range(-30, 30), noise.range(-2, 10), noise.range(-55, 8)},
                                        Quaternion.fromAxisAngle({1, 0, 0}, -Math.ConstF32.Pi / 2),
                                        {1, 1, 1})
        discard world.addLight(light, place)
    }

    let view  = gridView()
    let lists = expect compareBuilds(gpu, ref grid, ref world, view, refine: true, frame: 1)
    Swag.require(lists.indices.count > 10000)

    // Times of the second frame, once every allocation is made.
    var timer: Time.Stopwatch
    timer.start()
    grid.buildWithSun(ref world, view, {}, refineTiles: true)
    let cpuMicros = timer.elapsedMicroseconds()
    timer.restart()
    grid.buildWithSun(ref world, view, {}, refineTiles: true, onGpu: true)
    let prepareMicros = timer.elapsedMicroseconds()
    let gpuLists      = expect listOnGpu(gpu, ref grid, 2)
    Console.printf("10000 lights, % by % tiles: CPU build % us; GPU build % us on the CPU, then % us from submission to completion\n",
                   grid.tilesX,
                   grid.tilesY,
                   cpuMicros,
                   prepareMicros,
                   gpuLists.micros)
}

// CPU lists, GPU lists and the bounded fallback light the same ground under two hundred ranged
// point, spot and one-sided rect lights. Each slot of the frame ring uploads its own light data.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const Size = 96_u32

    var scene: Scene
    var mesh:  Mesh
    let sides: [2] f32 = [30, 2]
    for side, index in sides
    {
        var square:  Primitive
        let half   = side * 0.5
        let height = cast(f32, index)
        let corners: [4] Vector3 = [{-half, height, -half}, {half, height, -half}, {half, height, half}, {-half, height, half}]
        for corner in corners
        {
            square.positions.add(corner)
            square.normals.add({0, 1, 0})
        }

        let indices: [6] u32 = [0, 2, 1, 0, 3, 2]
        square.indices.add(indices)
        mesh.primitives.add(#move square)
    }

    scene.meshes.add(#move mesh)
    scene.materials.add(Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 0.6})
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    var noise = TestNoise{77}
    let kinds: [3] LightKind = [.Point, .Spot, .Rect]
    for index in 200
    {
        var light = Light{kind: kinds[index % 3],
                          color: {noise.range(0.2, 1), noise.range(0.2, 1), noise.range(0.2, 1)},
                          intensity: noise.range(0.5, 4),
                          range: noise.range(1, 5),
                          radius: noise.range(0, 0.1),
                          width: 0.4,
                          height: 0.4,
                          outerConeAngle: Angle.fromDegrees(noise.range(20, 70))}
        light.innerConeAngle = light.outerConeAngle * 0.5
        scene.lights.add(light)
        let at   = Vector3{noise.range(-12, 12), noise.range(0.5, 3), noise.range(-12, 12)}
        var node = Node{light: cast(u32, index), hasMatrix: true}
        node.matrix = Matrix4x4.createLookAt(at, at + Vector3{noise.range(-1, 1), -1, noise.range(-1, 1)}, {0, 0, 1}).inverted()
        scene.nodes.add(#move node)
        scene.roots.add(cast(u32, scene.nodes.count - 1))
    }

    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 14, pitch: Angle.fromDegrees(50), sceneRadius: 20}

    let storageLimit = gpu.features().maxStorageBufferBytes
    defer Gpu.Diagnostics.setStorageBufferLimit(device, storageLimit)
    var fallbackLimit = 0_u64
    var images: [3, 2] Pixel.Image
    for mode in 3
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference})
        renderer.settings.solarSky.enabled     = false
        renderer.settings.environmentIntensity = 0
        renderer.settings.gpuLightClusters     = mode != 0
        expect renderer.upload(ref scene)
        if mode == 2
        {
            Gpu.Diagnostics.setStorageBufferLimit(device, fallbackLimit)
        }

        for frame in 2
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
            images[mode, frame] = expect Prism.readTarget(gpu, target)
            let grid = ref renderer.lightGrid
            Swag.require(grid.clustersOnGpu == (mode == 1))
            if mode == 1
            {
                let fixed = cast(u64, grid.header.sections[3]) * 16
                fallbackLimit = fixed + grid.localLights.count * 4
                Swag.require(grid.indexCapacity > grid.localLights.count)
            }
        }
    }

    // At least a tenth of the color bytes are lit; the fourth byte of a pixel is its alpha.
    var lit = 0_u64
    for value, index in images[0, 0].pixels where index % 4 != 3
    {
        lit += value > 16 ? 1 : 0
    }

    Swag.require(lit * 40 > images[0, 0].pixels.count * 3, "the lights leave the ground dark")
    for frame in 2
    {
        Swag.require(images[0, frame].pixels.toSlice() == images[1, frame].pixels.toSlice(), "the GPU lists light the ground differently")
        Swag.require(images[0, frame].pixels.toSlice() == images[2, frame].pixels.toSlice(), "the shared lists light the ground differently")
    }
}
