#global private

using Core, Core.Math

struct TessellatedTestTile
{
    vertices: Array!{Vertex}
    paint:    Array!{Vector4}
    indices:  Array!{u32}
}

func tessellatedTestTile(amount: f32, materialHeight = false)->TessellatedTestTile
{
    const Quads = 2_u32
    const Factor = 4_u32
    const Dense = Quads * Factor
    const Side = Dense + 1
    const Vertices = Side * Side + 4 * (Quads + 1)
    const Indices = 6 * (Dense * Dense + 4 * Quads)
    const VertexBytes = Vertices * #sizeof(Vertex)
    const PaintBytes = Vertices * #sizeof(Vector4)
    const IndexBytes = Indices * #sizeof(u32)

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
        scene.images.add(Pixel.Image.create(1, 1, .RGBA8, [128_u8, 255, 0, 255]))
        scene.textures.add(Texture{image: 0})
        expect renderer.upload(ref scene)
        expect renderer.uploadMaterialTable()
        materialTable = renderer.materialBuffers[renderer.drawTableSlot].descriptor.index
        const HeightBytes = Side * Side * #sizeof(f32)
        heightCache = expect gpu.createBuffer({size: HeightBytes, usage: .Storage}, [])
        heightEntry = expect gpu.createBufferDescriptor(heightCache, 0, HeightBytes)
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
            source.add({position: {cast(f32, x), cast(f32, x * z), cast(f32, z)}, normal: Vector3.UnitY,
                        texCoord: {cast(f32, x), cast(f32, z)}, tangent: {1, 0, 0, -1}})
            colors.add({cast(f32, x) / 2, cast(f32, z) / 2, 0, 1})
        }
    }

    for 4 * (Quads + 1)
    {
        source.add({position: {0, -3, 0}})
        colors.add({1, 0, 0, 0})
    }

    let packed = Swag.makeSlice(cast([*] const u8, source.storage()), source.count * #sizeof(Vertex))
    let tint   = Swag.makeSlice(cast([*] const u8, colors.storage()), colors.count * #sizeof(Vector4))
    let input    = expect gpu.createBuffer({size: packed.count, usage: .Storage}, packed)
    let paint    = expect gpu.createBuffer({size: tint.count, usage: .Storage}, tint)
    let vertices = expect gpu.createBuffer({size: VertexBytes, usage: .Storage | .CopySource}, [])
    let weights  = expect gpu.createBuffer({size: PaintBytes, usage: .Storage | .CopySource}, [])
    let indices  = expect gpu.createBuffer({size: IndexBytes, usage: .Storage | .CopySource}, [])
    let readback = expect gpu.createBuffer({size: VertexBytes + PaintBytes + IndexBytes, usage: .CopyDest, memory: .Readback}, [])
    defer
    {
        for buffer in [input, paint, vertices, weights, indices, readback]
        {
            gpu.destroyBuffer(buffer)
        }
    }

    let inputEntry = expect gpu.createBufferDescriptor(input, 0, packed.count)
    let paintEntry = expect gpu.createBufferDescriptor(paint, 0, tint.count)
    let vertexEntry = expect gpu.createBufferDescriptor(vertices, 0, VertexBytes)
    let weightEntry = expect gpu.createBufferDescriptor(weights, 0, PaintBytes)
    let indexEntry  = expect gpu.createBufferDescriptor(indices, 0, IndexBytes)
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
                                              Quads, Factor, 131, 1, amount, 0.25, heightEntry.index, materialTable, 0}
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
        commands.dispatch((Side * Side + 63) / 64)
        commands.barrier(Barrier.ofBuffer(heightCache, .ShaderWrite, .AnyRead))
    }

    commands.setPipeline(pipeline)
    commands.setPushConstants(push)
    commands.dispatch((Math.max(Vertices, Indices / 6) + 63) / 64)
    for buffer in [vertices, weights, indices]
    {
        commands.barrier(Barrier.ofBuffer(buffer, .ShaderWrite, .CopySource))
    }

    commands.copyBuffer(vertices, 0, readback, 0, VertexBytes)
    commands.copyBuffer(weights, 0, readback, VertexBytes, PaintBytes)
    commands.copyBuffer(indices, 0, readback, VertexBytes + PaintBytes, IndexBytes)
    let lists: [1] *const CommandList = [ref commands]
    expect gpu.wait(expect gpu.submit({lists: lists}))
    expect gpu.invalidateBuffer(readback, 0, VertexBytes + PaintBytes + IndexBytes)
    let bytes = expect gpu.mapBuffer(readback)
    var result: TessellatedTestTile
    result.vertices.add(Swag.makeSlice(cast([*] const Vertex, bytes.buffer), Vertices))
    result.paint.add(Swag.makeSlice(cast([*] const Vector4, bytes.buffer + VertexBytes), Vertices))
    result.indices.add(Swag.makeSlice(cast([*] const u32, bytes.buffer + VertexBytes + PaintBytes), Indices))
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

func checkSettledTerrainKeepsFrame(renderer: *Renderer, terrain: *TerrainStreaming, world: *RenderWorld, camera: OrbitCamera, target: TargetHandle)
{
    let height = 9_u32
    for 6
    {
        discard expect terrain.updateView(camera, height, 0.025)
        expect renderer.render(world, camera, target, {})
    }
    Swag.require(not terrain.refinement.ticket.isValid() and terrain.streamingStats().refinedPatches == 1)
    let request = terrain.refinement.wanted[0]

    let finish = func||(failure: string) { Swag.require(failure == "") }
    expect renderer.renderPrepared(world, func||(_: Threading.TaskJob) fail {},
                                   {camera: camera, target: target, settings: renderer.settings, background: {0, 0, 0, 1}}, finish)
    Swag.require(renderer.hasFrameInFlight())

    let options = terrain.options.tessellation
    terrain.refinement.begin(ref terrain.cells, options.relief)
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
    retired.begin(ref terrain.cells, 0.12)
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
