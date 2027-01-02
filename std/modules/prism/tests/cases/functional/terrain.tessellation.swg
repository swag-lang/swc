#global private

using Core, Core.Math

struct TessellatedTestTile
{
    vertices: Array!{Vertex}
    paint:    Array!{Vector4}
    indices:  Array!{u32}
}

func tessellatedTestTile(amount: f32, materialHeight = false, factor = 4_u32, origin: WorldCell = {}, heightRamp = false)->TessellatedTestTile
{
    const Quads = 2_u32
    let dense = Quads * factor
    let side = dense + 1
    let vertexCount = side * side + 4 * (Quads + 1)
    let indexCount = 6 * (dense * dense + 4 * Quads)
    let vertexBytes = vertexCount * #sizeof(Vertex)
    let paintBytes = vertexCount * #sizeof(Vector4)
    let indexBytes = indexCount * #sizeof(u32)

    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, brdfTableSize: 16, brdfTableSamples: 16})
    var heightCache: BufferHandle
    var heightEntry: Descriptor
    var materialTable: u32
    if materialHeight
    {
        var scene: Scene
        scene.materials.add(Material{metallic: 0, terrain: {layers: [1, NoMaterial, NoMaterial, NoMaterial], triplanarPeriod: 1}})
        var layer = Material{metallic: 0}
        layer.setTexture(.MetallicRoughness, {texture: 0})
        scene.materials.add(layer)
        if heightRamp
        {
            var ramp: Array!{u8}
            for x in 16_u32
            {
                ramp.add([cast(u8, 64 + x * 8), 255_u8, 0, 255])
            }

            scene.images.add(Pixel.Image.create(16, 1, .RGBA8, ramp.toSlice()))
        }
        else
        {
            scene.images.add(Pixel.Image.create(1, 1, .RGBA8, [128_u8, 255, 0, 255]))
        }

        scene.textures.add(Texture{image: 0})
        expect renderer.upload(ref scene)
        settleUploadedImages(ref renderer)
        expect renderer.uploadMaterialTable()
        materialTable = renderer.materialBuffers[renderer.drawTableSlot].descriptor.index
        let heightBytes = side * side * #sizeof(f32)
        heightCache = expect gpu.createBuffer({size: heightBytes, usage: .Storage}, [])
        heightEntry = expect gpu.createBufferDescriptor(heightCache, 0, heightBytes)
    }

    defer
    {
        gpu.destroyDescriptor(heightEntry)
        gpu.destroyBuffer(heightCache)
    }
    var source: Array!{Vertex}
    var colors: Array!{Vector4}
    for z in Quads + 1
    {
        for x in Quads + 1
        {
            let worldX = cast(f32, origin.x + cast(s32, x))
            let worldZ = cast(f32, origin.z + cast(s32, z))
            let normal = Vector3{-worldZ * 0.25, 1, -worldX * 0.25}
            source.add({position: {worldX, worldX * worldZ, worldZ}, normal: normal,
                        texCoord: {heightRamp ? 0.125 + worldX * 0.35 : worldX, worldZ}, tangent: {1, 0, 0, -1}})
            colors.add({Math.clamp(worldX * 0.5, 0, 1), Math.clamp(worldZ * 0.5, 0, 1), 0, 1})
        }
    }

    for _ in 4 * (Quads + 1)
    {
        source.add({position: {0, -3, 0}})
        colors.add({1, 0, 0, 0})
    }

    let packed = Swag.makeSlice(cast([*] const u8, source.storage()), source.count * #sizeof(Vertex))
    let tint   = Swag.makeSlice(cast([*] const u8, colors.storage()), colors.count * #sizeof(Vector4))
    let input    = expect gpu.createBuffer({size: packed.count, usage: .Storage}, packed)
    let paint    = expect gpu.createBuffer({size: tint.count, usage: .Storage}, tint)
    let vertices = expect gpu.createBuffer({size: vertexBytes, usage: .Storage | .CopySource}, [])
    let weights  = expect gpu.createBuffer({size: paintBytes, usage: .Storage | .CopySource}, [])
    let indices  = expect gpu.createBuffer({size: indexBytes, usage: .Storage | .CopySource}, [])
    let readback = expect gpu.createBuffer({size: vertexBytes + paintBytes + indexBytes, usage: .CopyDest, memory: .Readback}, [])
    defer
    {
        for buffer in [input, paint, vertices, weights, indices, readback]
        {
            gpu.destroyBuffer(buffer)
        }
    }

    let inputEntry = expect gpu.createBufferDescriptor(input, 0, packed.count)
    let paintEntry = expect gpu.createBufferDescriptor(paint, 0, tint.count)
    let vertexEntry = expect gpu.createBufferDescriptor(vertices, 0, vertexBytes)
    let weightEntry = expect gpu.createBufferDescriptor(weights, 0, paintBytes)
    let indexEntry  = expect gpu.createBufferDescriptor(indices, 0, indexBytes)
    defer
    {
        for entry in [inputEntry, paintEntry, vertexEntry, weightEntry, indexEntry]
        {
            gpu.destroyDescriptor(entry)
        }
    }

    let pipeline = expect gpu.createComputePipeline({shaders: TerrainTessellationShaders,
                                                     pushConstantBytes: #sizeof(Shading.TerrainTessellationPush)})
    defer gpu.destroyPipeline(pipeline)
    var detailPipeline: PipelineHandle
    if materialHeight
    {
        detailPipeline = expect gpu.createComputePipeline({shaders: TerrainDetailShaders,
                                                           pushConstantBytes: #sizeof(Shading.TerrainTessellationPush)})
    }
    defer gpu.destroyPipeline(detailPipeline)
    let push = Shading.TerrainTessellationPush{inputEntry.index, paintEntry.index, vertexEntry.index, weightEntry.index, indexEntry.index,
                                              Quads, factor, 131, 1, amount, 1.0_f32 / factor, heightEntry.index, materialTable, 0}
    var commands: CommandList
    for buffer in [vertices, weights, indices]
    {
        commands.barrier(Barrier.ofBuffer(buffer, .AnyRead, .ShaderWrite))
    }

    if heightCache.isValid()
    {
        commands.barrier(Barrier.ofBuffer(heightCache, .AnyRead, .ShaderWrite))
        commands.setPipeline(detailPipeline)
        commands.setPushConstants(push)
        commands.dispatch((side * side + 63) / 64)
        commands.barrier(Barrier.ofBuffer(heightCache, .ShaderWrite, .AnyRead))
    }

    commands.setPipeline(pipeline)
    commands.setPushConstants(push)
    commands.dispatch((Math.max(vertexCount, indexCount / 6) + 63) / 64)
    for buffer in [vertices, weights, indices]
    {
        commands.barrier(Barrier.ofBuffer(buffer, .ShaderWrite, .CopySource))
    }

    commands.copyBuffer(vertices, 0, readback, 0, vertexBytes)
    commands.copyBuffer(weights, 0, readback, vertexBytes, paintBytes)
    commands.copyBuffer(indices, 0, readback, vertexBytes + paintBytes, indexBytes)
    let lists: [1] *const CommandList = [ref commands]
    expect gpu.wait(expect gpu.submit({lists: lists}))
    expect gpu.invalidateBuffer(readback, 0, vertexBytes + paintBytes + indexBytes)
    let bytes = expect gpu.mapBuffer(readback)
    var result: TessellatedTestTile
    result.vertices.add(Swag.makeSlice(cast([*] const Vertex, bytes.buffer), vertexCount))
    result.paint.add(Swag.makeSlice(cast([*] const Vector4, bytes.buffer + vertexBytes), vertexCount))
    result.indices.add(Swag.makeSlice(cast([*] const u32, bytes.buffer + vertexBytes + paintBytes), indexCount))
    return result
}

// The same authored texture drives the generated heights.
#test
{
    let base = tessellatedTestTile(0)
    let raised = tessellatedTestTile(0.2, true)
    let center = 4 * 9 + 4
    Swag.require(Math.abs(raised.vertices[center].position.y - base.vertices[center].position.y - 0.2 * (128.0 / 255)) < 1e-4)
    Swag.require(raised.vertices[4].position == base.vertices[4].position)
    Swag.require(raised.vertices[81].position == base.vertices[81].position)

    // The constant height texture adds no material slope, even where the
    // displaced surface ramps back to its original border.
    for vertex, index in base.vertices
    {
        Swag.require((raised.vertices[index].normal - vertex.normal).length() < 1e-5,
                     "the height fade introduces an artificial shading slope")
    }
}

// A material slope remains visible inside the pinned geometry band.
#test
{
    let base = tessellatedTestTile(0)
    let raised = tessellatedTestTile(0.2, materialHeight: true, heightRamp: true)
    let edge = 4 * 9
    let inner = edge + 1
    let center = edge + 4
    Swag.require(raised.vertices[edge].position == base.vertices[edge].position)
    Swag.require(raised.vertices[inner].position == base.vertices[inner].position)
    let nearSlope = raised.vertices[inner].normal.x - base.vertices[inner].normal.x
    let fullSlope = raised.vertices[center].normal.x - base.vertices[center].normal.x
    let edgeSlope = raised.vertices[edge].normal.x - base.vertices[edge].normal.x
    Swag.require(fullSlope < -0.02 and Math.abs(nearSlope - fullSlope) < 1e-4 and Math.abs(edgeSlope - fullSlope) < 1e-4)
}

// The generated patch starts on the source triangles, including the saddle's
// diagonal. The detail changes no border, paint, indices or skirt during a morph.
#test
{
    let base = tessellatedTestTile(0)
    let lifted = tessellatedTestTile(0.15)
    Swag.require(base.indices.toSlice() == lifted.indices.toSlice())
    let first: [6] u32 = [0, 9, 1, 1, 9, 10]
    let skirt: [6] u32 = [0, 4, 81, 4, 82, 81]
    Swag.require(base.indices.toSlice()[0 until 6] == first)
    Swag.require(base.indices.toSlice()[384 until 390] == skirt)
    for index in base.indices
    {
        Swag.require(index < base.vertices.count)
    }

    Swag.require(base.vertices[2 * 9 + 2].position == Vector3{0.5, 0, 0.5})
    Swag.require(base.vertices[3 * 9 + 3].position == Vector3{0.75, 0.5, 0.75})
    Swag.require(lifted.paint.toSlice() == base.paint.toSlice())
    var maxLift: f32
    for vertex, index in base.vertices
    {
        let other = lifted.vertices[index]
        let lift  = other.position.y - vertex.position.y
        Swag.require(lift >= 0 and lift <= 0.15 + 1e-6 and other.texCoord == vertex.texCoord)
        if index >= 81 or index % 9 == 0 or index % 9 == 8 or index < 9 or index >= 72
        {
            Swag.require(other.position == vertex.position and other.normal == vertex.normal)
        }

        maxLift = Math.max(maxLift, lift)
    }

    Swag.require(maxLift > 0.025)
}

struct TessellatedTestEdge
{
    first, stride: u32
}

func requireSharedTerrainEdge(fine, coarse: *const TessellatedTestTile, fineEdge, coarseEdge: TessellatedTestEdge)
{
    for i in 9_u32
    {
        let fineIndex = fineEdge.first + i * fineEdge.stride
        let low = coarseEdge.first + i / 2 * coarseEdge.stride
        let high = coarseEdge.first + Math.min(i / 2 + 1, 4) * coarseEdge.stride
        let weight = cast(f32, i & 1) * 0.5
        let vertex = ref fine.vertices[fineIndex]
        let a = ref coarse.vertices[low]
        let b = ref coarse.vertices[high]
        Swag.require(vertex.position == a.position + (b.position - a.position) * weight)
        Swag.require(vertex.normal == a.normal + (b.normal - a.normal) * weight)
        Swag.require(fine.paint[fineIndex] == coarse.paint[low] + (coarse.paint[high] - coarse.paint[low]) * weight)
    }
}

// Four tiles span the origin with different relief amounts and subdivision factors.
#test
{
    let northwest = tessellatedTestTile(0.18, materialHeight: true, origin: {-2, -2})
    let northeast = tessellatedTestTile(0.12, materialHeight: true, factor: 2, origin: {0, -2})
    let southwest = tessellatedTestTile(0.07, materialHeight: true, factor: 2, origin: {-2, 0})
    let southeast = tessellatedTestTile(0.16, materialHeight: true)

    Swag.require(northwest.vertices[40].position.y > 1)
    Swag.require(northeast.vertices[12].position.y > -1)
    requireSharedTerrainEdge(ref northwest, ref northeast, {8, 9}, {0, 5})
    requireSharedTerrainEdge(ref northwest, ref southwest, {72, 1}, {0, 1})
    requireSharedTerrainEdge(ref southeast, ref southwest, {0, 9}, {4, 5})
    requireSharedTerrainEdge(ref southeast, ref northeast, {0, 1}, {20, 1})
}

// Subdivision changes the samples along the ramp, but the authored grid
// determines its width. Shared sample locations retain the same elevation.
#test
{
    const Amount = 0.2_f32
    let original = tessellatedTestTile(0)
    for materialHeight in [false, true]
    {
        let fine = tessellatedTestTile(Amount, materialHeight)
        let coarse = tessellatedTestTile(Amount, materialHeight, factor: 2)
        var innerLift: f32
        for z in 5
        {
            for x in 5
            {
                let index = 2 * z * 9 + 2 * x
                let height = fine.vertices[index].position.y
                Swag.require(Math.abs(height - coarse.vertices[z * 5 + x].position.y) < 1e-6)
                innerLift = Math.max(innerLift, height - original.vertices[index].position.y)
            }
        }

        Swag.require(innerLift > 0.01)
        for i in 1 until 8
        {
            Swag.require(fine.vertices[9 + i].position == original.vertices[9 + i].position)
            Swag.require(fine.vertices[63 + i].position == original.vertices[63 + i].position)
            Swag.require(fine.vertices[i * 9 + 1].position == original.vertices[i * 9 + 1].position)
            Swag.require(fine.vertices[i * 9 + 7].position == original.vertices[i * 9 + 7].position)
        }
    }
}

func checkSettledTerrainKeepsFrame(renderer: *Renderer, terrain: *TerrainStreaming, world: *RenderWorld, camera: OrbitCamera, target: TargetHandle)
{
    let height = 9_u32
    for _ in 6
    {
        discard expect terrain.updateView(camera, height, 0.025)
        expect renderer.render(world, camera, target, {})
    }
    Swag.require(not terrain.refinement.ticket.isValid() and terrain.streamingStats().refinedPatches == 1)
    let request = terrain.refinement.wanted[0]

    let finish = func||(failure: maybe any) { Swag.require(not failure) }
    expect renderer.renderPrepared(world, func||(_: Threading.TaskJob) fail {},
                                   {camera: camera, target: target, settings: renderer.settings, background: {0, 0, 0, 1}}, finish)
    Swag.require(renderer.hasFrameInFlight())

    let options = terrain.options.tessellation
    expect terrain.refinement.begin(ref terrain.cells, options.relief)
    Swag.require(renderer.hasFrameInFlight())
    terrain.refinement.wanted.add(request)
    expect terrain.refinement.update(ref terrain.cells, options, 0.025)
    Swag.require(renderer.hasFrameInFlight() and not terrain.refinement.ticket.isValid())

    renderer.finishFrames()
}

// A resident tile grows a patch and returns to the same streamed allocation.
// Its world instance and traced coverage remain present while the new indexed
// geometry is consumed by the visibility rasterizer.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "tessellation.terrain")
    files.names.add("tessellation.terrain")
    var scene: Scene
    scene.materials.add(Material{metallic: 0, terrain: {layers: [1, NoMaterial, NoMaterial, NoMaterial]}})
    scene.materials.add(Material{baseColor: {0.35, 0.6, 0.2, 1}, metallic: 0})
    expect scene.writeTerrain(path, {0, 0}, 0, func||(_, _) fail => TerrainSample{}, {cellSize: 4, quads: 4, material: 0})
    var region = expect TerrainRegion.open(path, 4)
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, brdfTableSize: 16, brdfTableSamples: 16})
    renderer.settings = cpuRenderSettings()
    renderer.settings.visibilityBuffer = true
    renderer.settings.softwareRaster = true
    renderer.settings.screenSpace.enabled = false
    renderer.settings.volumetricFog = {enabled: true, density: 0.001, maxDistance: 16}
    renderer.settings.globalIllumination = {enabled: true, probeCounts: [3, 3, 3], probeSpacing: 4, cascades: 1, raysPerProbe: 16, rayBudget: 64}
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    expect renderer.setVisibilityRasterCounting(true, 0)
    var world: RenderWorld
    world.extract(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {0, 0}, 4, 0,
                                                 {regionRadius: 0, maxTiles: 1,
                                                  tessellation: {radius: 6, seconds: 0.1, subdivisions: 1, maxPatches: 1}})
    // An unload can remove the last patch before its submission completes.
    // Once that ticket retires, new tiles must be allowed to submit again.
    let commands = CommandList{}
    let lists: [1] *const CommandList = [ref commands]
    var retired = TerrainRefinement{ticket: expect gpu.submit({lists: lists})}
    Swag.require(retired.ticket.isValid())
    expect retired.begin(ref terrain.cells, 0.12)
    Swag.require(not retired.ticket.isValid())

    expect terrain.mount(ref region)
    let target = expect gpu.createTarget({width: 9, height: 9})
    defer gpu.destroyTarget(target)
    var camera = OrbitCamera{target: {2, 1, 2}, distance: 1, pitch: Angle.fromDegrees(75), sceneRadius: 8}
    let eager = renderer.meshStreamingStats().residentBytes
    var baseBytes: u64
    var before: InstanceHandle
    Threading.waitUntil("the terrain patch becomes drawable", func|renderer = ref renderer, terrain = ref terrain,
                        world = ref world, camera = ref camera, baseBytes = ref baseBytes, before = ref before, eager, target|()->bool
    {
        let cut = expect terrain.updateView(deref camera, 9, 0.025)
        expect renderer.render(world, deref camera, target, {})
        let stats = renderer.meshStreamingStats()
        if not deref baseBytes and stats.residentBytes > eager
        {
            deref baseBytes = stats.residentBytes
        }

        if world.instanceCount() == 1 and not before.isValid()
        {
            deref before = {slot: 0, generation: world.generations[0]}
        }

        return cut.refinedPatches == 1 and stats.proxies == 1
    })
    let high = renderer.meshStreamingStats().residentBytes
    Swag.require(high > baseBytes and baseBytes > eager)
    let terrainRaster = expect renderer.visibilityRasterStats()
    Swag.require(livePasses(ref renderer, "volumetric fog composite") > 0)
    Swag.require(terrainRaster.computeTriangles > 0 and terrainRaster.computeSamples > 0)

    // The layer is sampled during shading. It submits no geometry of its own.
    expect renderer.setVisibilityRasterCounting(true, 1)
    Swag.require(not (expect renderer.visibilityRasterStats()).computeTriangles)
    expect renderer.render(ref world, camera, target, {})
    let layerRaster = expect renderer.visibilityRasterStats()
    Swag.require(not layerRaster.computeTriangles and not layerRaster.computeSamples and not layerRaster.hardwareTail)
    expect renderer.setVisibilityRasterCounting(true, 0)
    expect renderer.render(ref world, camera, target, {})
    Swag.require((expect renderer.visibilityRasterStats()).computeTriangles > 0)

    renderer.settings.softwareRaster = false
    expect renderer.render(ref world, camera, target, {})
    Swag.require(not (expect renderer.visibilityRasterStats()).computeTriangles)
    renderer.settings.softwareRaster = true
    expect renderer.setVisibilityRasterCounting(false)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(not (expect renderer.visibilityRasterStats()).computeTriangles)

    renderer.deviceThread = ref executor
    checkSettledTerrainKeepsFrame(ref renderer, ref terrain, ref world, camera, target)
    renderer.deviceThread = null

    camera.target.y = 25
    Threading.waitUntil("the terrain patch returns to the streamed tile", func|renderer = ref renderer, terrain = ref terrain,
                        world = ref world, camera = ref camera, baseBytes, target|()->bool
    {
        discard expect terrain.updateView(deref camera, 9, 0.025)
        expect renderer.render(world, deref camera, target, {})
        return renderer.meshStreamingStats().residentBytes == baseBytes
    })
    Swag.require(renderer.meshStreamingStats().proxies == 1 and world.instanceCount() == 1 and world.contains(before))
    terrain.clear()
    Swag.require(renderer.meshStreamingStats().residentBytes == eager and world.instanceCount() == 0)
}

// Two tiles with the same lattice share one GPU index allocation. A retired
// patch keeps its reference until the frame that borrowed it completes.
#test
{
    var files = documentFiles()
    var scene: Scene
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings = cpuRenderSettings()
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    let eager = renderer.meshResidentBytes()
    var world: RenderWorld
    world.extract(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {}, 4, 0,
                        {regionRadius: 1, maxTiles: 9, tessellation: {radius: 8, maxPatches: 2}})
    for x in 2_s32
    {
        let name = Format.toString("terrain-topology-%.terrain", x)
        files.names.add(name)
        let path = Path.combine(files.directory, name)
        expect scene.writeTerrain(path, {x, 0}, 0, func||(_, _) fail => TerrainSample{}, {cellSize: 4, quads: 4})
        var region = expect TerrainRegion.open(path, 4)
        expect terrain.mount(ref region)
    }

    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {4, 0, 2}, distance: 4, halfHeight: 0.75, pitch: Angle.fromDegrees(75), sceneRadius: 8}
    Threading.waitUntil("both cooked terrain tiles are ready", func|renderer = ref renderer, terrain = ref terrain,
                        world = ref world, camera = ref camera, target|()->bool
    {
        discard expect terrain.update({0, 0}, 0.1)
        expect renderer.render(world, deref camera, target, {})
        return terrain.hasCoverage({0, 0}) and terrain.hasCoverage({1, 0})
    })

    const Triangles = 544_u64
    const IndexBytes = Triangles * 3 * #sizeof(u32)
    const BufferBytes = 309_u64 * (2 * #sizeof(Vertex) + #sizeof(Vector4)) + 2 * 289 * #sizeof(f32)
    let baseBytes = renderer.meshResidentBytes()
    renderer.setMeshMemoryBudget(baseBytes + 2 * BufferBytes + IndexBytes)
    for _ in 12
    {
        discard expect terrain.updateView(camera, 32, 0.075)
    }

    let stats = terrain.streamingStats()
    Swag.require(stats.refinedPatches == 2 and stats.refinedTriangles == 2 * Triangles)
    Swag.require(stats.refinedBytes == 2 * BufferBytes + IndexBytes)
    Swag.require(stats.refinementTopologyBuilds == 1 and stats.refinementTopologyBytes == IndexBytes)
    let first = terrain.refinement.patches[0].request
    let second = terrain.refinement.patches[1].request
    let indices = renderer.primitives[first.primitive].indices
    Swag.require(indices == renderer.primitives[second.primitive].indices)
    Swag.require(renderer.primitives[first.primitive].vertices != renderer.primitives[second.primitive].vertices)

    device.holdQueues = true
    let commands = CommandList{}
    let lists: [1] *const CommandList = [ref commands]
    let draw = expect gpu.submit({queue: .Compute, lists: lists})
    renderer.frames.track(draw)
    terrain.refinement.remove(ref terrain.cells, first.tile)
    expect terrain.refinement.begin(ref terrain.cells, 0.12)
    Swag.require(renderer.meshResidentBytes() == baseBytes + 2 * BufferBytes + IndexBytes)
    Swag.require(renderer.primitives[second.primitive].indices == indices and not gpu.isComplete(draw))

    renderer.deviceThread = ref executor
    let finish = func||(failure: maybe any) { Swag.require(not failure) }
    expect renderer.renderPrepared(ref world, func||(_: Threading.TaskJob) fail {},
                                   {camera: camera, target: target, settings: renderer.settings}, finish)
    terrain.refinement.wanted.add(first)
    terrain.refinement.wanted.add(second)
    expect terrain.refinement.update(ref terrain.cells, terrain.options.tessellation, 0.075)
    Swag.require(renderer.hasFrameInFlight() and not terrain.refinement.ticket.isValid(),
                 "requests blocked by a retiring patch must leave the CPU frame in flight")
    renderer.finishFrames()
    renderer.deviceThread = null

    expect gpu.wait(draw)
    expect terrain.refinement.begin(ref terrain.cells, 0.12)
    Swag.require(renderer.meshResidentBytes() == baseBytes + BufferBytes + IndexBytes)
    Swag.require(renderer.primitives[second.primitive].indices == indices)
    terrain.clear()
    Swag.require(renderer.meshResidentBytes() == eager and world.instanceCount() == 0)
}
