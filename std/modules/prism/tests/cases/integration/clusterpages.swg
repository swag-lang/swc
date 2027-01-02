#global private

using Core, Core.Math

// Places the pages `pages` in a pool of `gpu`, decodes each in a compute pass and returns the
// words decoded, page after page.
func decodePages(gpu: IDevice, pages: [..] const Array!{u8})->Array!{u32}
{
    var result: #returntype
    var pool:   ClusterPagePool
    defer pool.releaseAll(gpu)

    let pipeline = expect gpu.createComputePipeline({shaders: pageDecodeShaders(), pushConstantBytes: cast(u32, #sizeof(PageDecodeConstants))})

    for page in pages
    {
        let place    = expect pool.place(gpu, page.toSlice())
        let geometry = expect ClusterPage.decode(page.toSlice())
        let vertices = cast(u32, geometry.vertices.count)
        let corners  = cast(u32, geometry.indices.count)
        let words    = cast(u64, vertices * PageVertexWords + corners * PageCornerWords)
        let size     = words * #sizeof(u32)
        let output   = expect gpu.createBuffer(BufferDesc{size: size, usage: .Storage | .CopySource}, [])
        defer gpu.destroyBuffer(output)
        let entry = expect gpu.createBufferDescriptor(output, 0, 0)
        defer gpu.destroyDescriptor(entry)
        let readback = expect gpu.createBuffer(BufferDesc{size: size, usage: .CopyDest, memory: .Readback}, [])
        defer gpu.destroyBuffer(readback)

        var commands: CommandList
        commands.barrier(Barrier.ofBuffer(output, .AnyRead, .ShaderWrite))
        commands.setPipeline(pipeline)
        commands.setPushConstants(PageDecodeConstants{pool.chunks[place.chunk].storage.index, entry.index, place.words.first, Math.max(vertices, corners)})
        commands.dispatch((Math.max(vertices, corners) + 63) / 64)
        commands.barrier(Barrier.ofBuffer(output, .ShaderWrite, .CopySource))
        commands.copyBuffer(output, 0, readback, 0, size)
        commands.barrier(Barrier.ofBuffer(output, .CopySource, .AnyRead))
        let ticket = expect submitList(gpu, ref commands)
        expect gpu.wait(ticket)
        expect gpu.invalidateBuffer(readback, 0, size)
        let bytes = expect gpu.mapBuffer(readback)
        result.add(Swag.makeSlice(cast([*] const u32, bytes.buffer), words))
    }

    gpu.destroyPipeline(pipeline)
    return result
}

// The CPU device and Vulkan read the same packed pages the same: every index, position, texture
// coordinate of either set, handedness and channel of the color bit for bit, as Prism.ClusterPage
// decodes them on the CPU, and every normal and tangent within a few units in the last place of
// the normalization. A corner address decodes to the position of the vertex of its index.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var shape = clusterPageShape(24)
    for vertex in shape.positions.count
    {
        shape.normals[vertex] *= 0.5 + cast(f32, vertex % 7) * 0.25
        let tangent = shape.tangents[vertex]
        let axis    = tangent.xyz() * (0.25 + cast(f32, vertex % 5) * 0.5)
        shape.tangents[vertex] = {axis.x, axis.y, axis.z, tangent.w}
    }

    let streams = GeometryStreams.build(ref shape)
    let view    = streams.view(shape.indices.toSlice())
    let split   = splitClusterPages(geometryHead(ref shape, streams), view, ClusterGrid.of(view, 0))
    let pages   = split.pages.toSlice()[0 until 6]

    let vulkan = openTestDevice()
    defer closeTestDevice(vulkan)
    let cpu = expect openCpuTestDevice()
    defer closeCpuTestDevice(cpu)
    let fromVulkan = decodePages(vulkan, pages)
    let fromCpu    = decodePages(cpu, pages)
    Swag.require(fromVulkan.count == fromCpu.count)

    // Octahedral directions are normalized before multiplying by their stored lengths.
    func near(a, b: u32)->bool => Math.abs(cast #bit (f32, a) - cast #bit (f32, b)) <= 1e-6

    var at        = 0_u64
    var differing = 0
    for page in pages
    {
        let geometry = expect ClusterPage.decode(page.toSlice())
        let stride   = geometry.extras.count / geometry.vertices.count
        Swag.require(stride == 6)
        for vertex, local in geometry.vertices
        {
            let expected: [PageVertexWords] f32 = [vertex.position.x, vertex.position.y, vertex.position.z,
                                                   vertex.normal.x, vertex.normal.y, vertex.normal.z,
                                                   vertex.texCoord.x, vertex.texCoord.y,
                                                   vertex.tangent.x, vertex.tangent.y, vertex.tangent.z, vertex.tangent.w,
                                                   geometry.extras[local * 6], geometry.extras[local * 6 + 1], geometry.extras[local * 6 + 2],
                                                   geometry.extras[local * 6 + 3], geometry.extras[local * 6 + 4], geometry.extras[local * 6 + 5]]
            for value, word in expected
            {
                let bits      = cast #bit (u32, value)
                let direction = (word >= 3 and word < 6) or (word >= 8 and word < 11)
                if direction
                {
                    Swag.require(near(fromVulkan[at], bits) and near(fromCpu[at], bits), "a device reads a direction apart")
                    differing += fromVulkan[at] != fromCpu[at] ? 1 : 0
                }
                else
                {
                    Swag.require(fromVulkan[at] == bits and fromCpu[at] == bits, "a device reads a vertex apart")
                }

                at += 1
            }
        }

        for index in geometry.indices
        {
            let position = geometry.vertices[index].position
            let expected: [PageCornerWords] u32 = [index, cast #bit (u32, position.x), cast #bit (u32, position.y), cast #bit (u32, position.z)]
            for word in expected
            {
                Swag.require(fromVulkan[at] == word and fromCpu[at] == word, "a device reads a corner apart")
                at += 1
            }
        }
    }

    Console.printf("cluster pages on both devices: % pages, % words, % direction words apart\n", pages.count, at, differing)
    Swag.require(at == fromVulkan.count)
}

// A wide page with trailing padding for controlled allocations, without changing its decoded geometry.
func clusterPoolTestPage(bytes: u64)->Array!{u8}
{
    var shape = clusterPageShape(24)
    let streams = GeometryStreams.build(ref shape)
    let view = streams.view(shape.indices.toSlice())
    let split = splitClusterPages(geometryHead(ref shape, streams), view, ClusterGrid.of(view, 0))
    var page = ClusterPage.widened(split.pages[0].toSlice())
    if page.isEmpty()
    {
        page.add(split.pages[0].toSlice())
    }

    Swag.require(page.count <= bytes)
    page.resize(bytes)
    return page
}

// A chunk whose first staging allocation is refused must yield its device memory after retirement.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const MiB = 1024 * 1024_u64
    const ChunkBytes = cast(u64, ClusterPagePool.ChunkWords + ClusterPagePool.SpareWords) * 4
    let device = openTestDevice({validation: true, memoryBudget: 32 * MiB})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let baseline = device.stats().allocatedBytes
    let desc = BufferDesc{size: ChunkBytes, usage: .Storage | .Index}
    let probe = expect gpu.createBuffer(desc, [])
    let chunkAllocation = device.stats().allocatedBytes - baseline
    gpu.destroyBuffer(probe)
    // The device frees the probe once a later submission completes.
    var retireProbe: CommandList
    expect gpu.wait(expect submitList(gpu, ref retireProbe))
    expect device.beginStreamingUploads()
    device.endStreamingUploads()
    let available = device.availableMemory()
    Swag.require(available > 2 * chunkAllocation)
    let filler = expect gpu.createBuffer({size: available - chunkAllocation, usage: .Storage}, [])
    defer gpu.destroyBuffer(filler)

    // Padding makes the write larger than Vulkan's reusable staging and allocation blocks.
    let page = clusterPoolTestPage(5 * MiB)
    var pool: ClusterPagePool
    defer pool.releaseAll(gpu)
    let before = device.stats()
    discard catch pool.place(gpu, page.toSlice()) as error
    {
        Swag.require(error is GpuMemoryBudgetError)
    }
    let refused = device.stats()
    Swag.require(refused.budgetDenials == before.budgetDenials + 1)
    Swag.require(refused.allocatedBytes - before.allocatedBytes == chunkAllocation, "the chunk must allocate before its write fails")

    var commands: CommandList
    expect gpu.wait(expect submitList(gpu, ref commands))
    let retired = device.stats()
    Console.printf("failed cluster placement: % bytes committed, % bytes left after retirement\n",
                   chunkAllocation, retired.allocatedBytes - before.allocatedBytes)
    Swag.require(retired.allocatedBytes == before.allocatedBytes)
    let replacement = expect gpu.createBuffer(desc, [])
    gpu.destroyBuffer(replacement)
}

// A single live page pins the full allocation, even if the free run can be reused.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Chunks = 3
    const PageBytes = 4096_u64
    const ChunkBytes = cast(u64, ClusterPagePool.ChunkWords) * 4
    let device = openTestDevice({validation: true, memoryBudget: (Chunks + 4) * ChunkBytes})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let small = clusterPoolTestPage(PageBytes)
    let bulk = clusterPoolTestPage(ChunkBytes - PageBytes)
    var pool: ClusterPagePool
    defer pool.releaseAll(gpu)
    let refused = expect pool.place(gpu, small.toSlice(), room: PageBytes)
    Swag.require(refused.chunk == ClusterPagePool.NoChunk and not pool.committedBytes)
    var pages: [Chunks] ClusterPagePlace
    var fillers: [Chunks] ClusterPagePlace
    var driverBaseline = 0_u64
    let request = ChunkBytes + cast(u64, ClusterPagePool.SpareWords) * 4
    let least   = (expect gpu.bufferMemory({size: request, usage: .Storage | .Index})).size
    for index in Chunks
    {
        let before = pool.committedBytes
        pages[index] = expect pool.place(gpu, small.toSlice())
        fillers[index] = expect pool.place(gpu, bulk.toSlice())
        Swag.require(pages[index].chunk == index and fillers[index].chunk == index)

        // A chunk grows with the pool: no smaller than the first, and no larger than all those before.
        let added = pool.committedBytes - before
        Swag.require(added >= least and added <= (expect gpu.bufferMemory({size: Math.max(request, before), usage: .Storage | .Index})).size)
        var commands: CommandList
        expect gpu.wait(expect submitList(gpu, ref commands))
        if not index
        {
            // The first upload has allocated the staging buffers that the rest can reuse.
            driverBaseline = device.stats().allocatedBytes - pool.committedBytes
        }
    }

    let committed = pool.committedBytes
    Swag.require(pool.payloadBytes == Chunks * ChunkBytes)
    for filler in fillers
    {
        pool.release(gpu, filler)
    }

    Swag.require(pool.committedBytes == committed and pool.payloadBytes == Chunks * PageBytes)
    Swag.require(device.stats().allocatedBytes - driverBaseline == committed)
    let reused = expect pool.place(gpu, small.toSlice(), room: 0)
    Swag.require(reused.chunk == pages[0].chunk and pool.committedBytes == committed)
    pool.release(gpu, reused)
    for page in pages
    {
        pool.release(gpu, page)
    }

    var commands: CommandList
    expect gpu.wait(expect submitList(gpu, ref commands))
    Swag.require(not pool.committedBytes and not pool.payloadBytes)
    Swag.require(device.stats().allocatedBytes == driverBaseline)
    Console.printf("cluster pool fragmentation: % chunks retained % bytes for % bytes of pages; reuse committed no new bytes\n",
                   Chunks, committed, Chunks * PageBytes)
}

// Writes a glTF document of the rippled square of `cells` by `cells` squares, with two texture
// coordinate sets and colors, whose material reads its base color through the second set from a
// small image, all in one buffer file and the image inline; returns its path. The second set
// and the colors are off the grids of the pages, and the blue channel holds dark linear values.
func writeAttributedWaves(files: *DocumentFiles, cells: u32)->String
{
    let side = cells + 1
    var positions: Array!{f32}
    var normals:   Array!{f32}
    var first:     Array!{f32}
    var second:    Array!{f32}
    var colors:    Array!{f32}
    for row in side
    {
        for column in side
        {
            let x      = cast(f32, column) * 2 / cells - 1
            let z      = cast(f32, row) * 2 / cells - 1
            let y      = 0.05 * Math.sin(4 * x) * Math.sin(4 * z)
            let normal = Vector3{-0.2 * Math.cos(4 * x) * Math.sin(4 * z), 1, -0.2 * Math.sin(4 * x) * Math.cos(4 * z)}.normalized()
            positions.add([x, y, z])
            normals.add([normal.x, normal.y, normal.z])
            first.add([x * 0.5 + 0.5, z * 0.5 + 0.5])
            second.add([x * 1.37 + 0.311, z * 0.93 - 0.217])
            colors.add([0.5 + 0.49 * Math.sin(7.3 * x), (z + 1) / 2.07, 0.003 * (x + 1.11), 1])
        }
    }

    var indices: Array!{u32}
    for row in cells
    {
        for column in cells
        {
            let a = row * side + column
            indices.add([a, a + side, a + 1, a + 1, a + side, a + side + 1])
        }
    }

    // A pattern of 16 by 16 texels whose every texel differs, so that the second set shows.
    var texels: Array!{u8}
    for texel in 256
    {
        texels.add([cast(u8, (texel % 16) * 16 + 15), cast(u8, (texel / 16) * 16 + 15), cast(u8, (texel * 37) % 256), 255])
    }

    let png = expect Pixel.Image.create(16, 16, .RGBA8, texels.toSlice()).encodeToBytes("pattern.png")

    let streams:   [5] [..] const f32 = [positions.toSlice(), normals.toSlice(), first.toSlice(), second.toSlice(), colors.toSlice()]
    let types:     [5] string         = ["VEC3", "VEC3", "VEC2", "VEC2", "VEC4"]
    let count = side * side
    var bytes:     Array!{u8}
    var accessors: String
    var views:     String
    for stream, index in streams
    {
        accessors += Format.toString("{\"bufferView\": %, \"componentType\": 5126, \"count\": %, \"type\": \"%\"%}, ", index, count, types[index], index ? "" : ", \"min\": [-1, -0.05, -1], \"max\": [1, 0.05, 1]")
        views     += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}, ", bytes.count, stream.count * #sizeof(f32))
        bytes.add(bytesOf(stream))
    }

    accessors += Format.toString("{\"bufferView\": 5, \"componentType\": 5125, \"count\": %, \"type\": \"SCALAR\"}", indices.count)
    views     += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}", bytes.count, indices.count * #sizeof(u32))
    bytes.add(Swag.makeSlice(cast([*] const u8, indices.storage()), indices.count * #sizeof(u32)))
    discard files.write("attributed.bin", bytes.toSlice())

    var json = String.from("{\"asset\": {\"version\": \"2.0\"}, \"scenes\": [{\"nodes\": [0]}], \"nodes\": [{\"mesh\": 0}], ")
    json += "\"meshes\": [{\"primitives\": [{\"attributes\": {\"POSITION\": 0, \"NORMAL\": 1, \"TEXCOORD_0\": 2, \"TEXCOORD_1\": 3, \"COLOR_0\": 4}, \"indices\": 5, \"material\": 0}]}], "
    json += "\"materials\": [{\"pbrMetallicRoughness\": {\"baseColorTexture\": {\"index\": 0, \"texCoord\": 1}, \"metallicFactor\": 0, \"roughnessFactor\": 1}}], "
    json += Format.toString("\"textures\": [{\"source\": 0}], \"images\": [{\"uri\": \"data:image/png;base64,%\"}], ", Base64.encode(png.toSlice()))
    json += Format.toString("\"accessors\": [%], \"bufferViews\": [%], ", accessors, views)
    json += Format.toString("\"buffers\": [{\"byteLength\": %, \"uri\": \"attributed.bin\"}]}", bytes.count)
    return files.write("attributed.gltf", json.toSlice())
}

// Moves the attributes of the primitives of `scene` to those the pages of their cluster
// hierarchies decode to: positions and the first coordinate set on their grids, normals through
// their octahedral encoding, and, when `extras`, the further coordinate sets and the colors on
// their grids too.
func quantizeAsPages(scene: *Prism.Scene, extras: bool)
{
    for ref mesh in scene.meshes
    {
        for ref primitive in mesh.primitives
        {
            let streams = GeometryStreams.build(primitive)
            let dag     = MeshPageCook.build(primitive, geometryHead(primitive, streams), streams.view(primitive.indices.toSlice()))
            Swag.require(not dag.clusters.isEmpty())
            for ref position in primitive.positions
            {
                deref position = dag.grid.position(deref position)
            }

            for ref normal in primitive.normals
            {
                let encoded = ClusterPage.octahedral(deref normal, ClusterPage.NormalBits)
                deref normal = ClusterPage.fromOctahedral(encoded.u, encoded.v, ClusterPage.NormalBits)
            }

            for ref set, number in primitive.texCoordSets
            {
                if number and not extras
                {
                    break
                }

                for ref texCoord in set
                {
                    deref texCoord = number ? dag.grid.extraTexCoord(cast(u32, number - 1), deref texCoord) : dag.grid.texCoord(deref texCoord)
                }
            }

            for ref color in primitive.colors where extras
            {
                deref color = dag.grid.color(deref color)
            }
        }
    }
}

// Draws `count` frames of `world` seen through `camera` into `target`, and reads the last one.
func drawWorld(gpu: Prism.IDevice, renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, count: u32)->Pixel.Image
{
    for _ in count
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
    }

    return expect Prism.readTarget(gpu, target)
}

// Returns the frame of the synchronous upload of `scene`.
func referenceFrame(gpu: Prism.IDevice, scene: *Prism.Scene, camera: Prism.OrbitCamera, target: Prism.TargetHandle)->Pixel.Image
{
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.toneMapper = .Clamp
    expect renderer.upload(scene)
    settleUploadedImages(ref renderer)
    var world: Prism.RenderWorld
    world.extract(scene)
    return drawWorld(gpu, ref renderer, ref world, camera, target, 4)
}

// A primitive whose pages hold two coordinate sets and colors, its base color read through the
// second set, draws from its pages the frame of its synchronous upload whose attributes are moved
// to the grids of the pages, pixel for pixel, and that of its upload with the second set and the
// colors left in floats within one unit of the 8-bit target on each channel. The quantized
// coordinates lie within 2^-17 of theirs, under 1/8000 of a texel of the 16-texel image, and
// the colors within their range over 65535, both far under half a unit of the target (1/510):
// only a pixel that lay on the rounding boundary of a unit can move, by one.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)

    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path     = writeAttributedWaves(ref files, 48)
    var deferred = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
    var exact    = expect Prism.Scene.load(path.toString())
    var floats   = expect Prism.Scene.load(path.toString())
    Swag.require(exact.meshes[0].primitives[0].texCoordSets.count == 2 and exact.meshes[0].primitives[0].colors.count > 0)
    var camera: Prism.OrbitCamera
    camera.pitch = Angle.fromDegrees(50)
    camera.fit(exact.bounds())
    quantizeAsPages(ref exact, true)
    quantizeAsPages(ref floats, false)

    var world: Prism.RenderWorld
    world.extract(ref deferred)
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {directory: directory.toString(), racyWindow: 0}})
    renderer.settings.toneMapper = .Clamp
    renderer.setMeshLevelFade(0)
    renderer.setMeshLevelError(0)
    renderer.setMeshShadowLevelError(0)
    expect renderer.upload(ref deferred)
    // The finest cut can draw its pages without first loading every classic level.
    drawMeshesUntil(ref renderer, ref world, camera, target, ref finestMeshReady)
    let stats = renderer.meshStreamingStats()
    Swag.require(stats.cooked == 1 and stats.regions > 0 and stats.failed == 0)
    Swag.require(stats.drawnRegions > 0, "the finest frame draws no pages")
    let paged = drawWorld(gpu, ref renderer, ref world, camera, target, 4)

    let expected = referenceFrame(gpu, ref exact, camera, target)
    let float    = referenceFrame(gpu, ref floats, camera, target)
    Swag.require(paged.width == expected.width and paged.height == expected.height)
    var lit       = 0
    var differing = 0
    var largest   = 0_s32
    for y in paged.height
    {
        for x in paged.width
        {
            let p = paged.pixelColor(x, y)
            let e = expected.pixelColor(x, y)
            let f = float.pixelColor(x, y)
            Swag.require(p.r == e.r and p.g == e.g and p.b == e.b and p.a == e.a, "the paged frame differs from its quantized reference")
            lit += (p.r != 0 or p.g != 0 or p.b != 0) ? 1 : 0
            let channels: [4] s32 = [Math.abs(cast(s32, p.r) - cast(s32, f.r)), Math.abs(cast(s32, p.g) - cast(s32, f.g)),
                                     Math.abs(cast(s32, p.b) - cast(s32, f.b)), Math.abs(cast(s32, p.a) - cast(s32, f.a))]
            let difference = Math.max(Math.max(channels[0], channels[1]), Math.max(channels[2], channels[3]))
            differing += difference ? 1 : 0
            largest   = Math.max(largest, difference)
        }
    }

    Console.printf("cluster pages with quantized second stream drawn: % lit pixels of %, % apart from the float attributes by at most % units\n",
                   lit,
                   paged.width * paged.height,
                   differing,
                   largest)
    Swag.require(lit * 4 > paged.width * paged.height)
    Swag.require(largest <= 1)
}

// Releasing a mesh read while its GPU copy is queued keeps the mapping and its staging charge.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let shape = clusterPageShape(16)
    let streams = GeometryStreams.build(ref shape)
    let dag = MeshPageCook.build(ref shape, geometryHead(ref shape, streams), streams.view(shape.indices.toSlice()), uploadReady: true)
    let bytes = dag.parts[0].toSlice()
    let capacity = Memory.align(bytes.count, 4096)
    discard expect ClusterPage.check(bytes)
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var shared: Streaming.StagingBudget
    shared.limit = capacity
    var pool = MappedUploadPool{device: device, budget: capacity, shared: ref shared}
    let upload = unwrap expect pool.acquire(bytes.count)
    Swag.require(pool.chargedBytes == capacity and shared.used == capacity)

    var source: FakeSource
    source.add("raw page", cast(string, bytes))
    var loader = Streaming.Loader.create({manual: true})
    let request = loader.requestInto({source: ref source, resource: "raw page", size: bytes.count},
                                     upload.bytes[until bytes.count], func|upload|()
    {
        discard upload.released.raise()
    })

    var delivered: Array!{Streaming.Request}
    loader.pump(ref delivered)
    source.flush()
    loader.pump(ref delivered)
    Swag.require(loader.state(request) == .Ready)

    var pages: ClusterPagePool
    var gate = Sync.Event.create()
    var worker: Swag.Work
    Gpu.Diagnostics.submitTransferWork(device, ref worker, func|ref gate|() { gate.wait() })
    defer
    {
        gate.signal()
        worker.wait()
        device.setTransferCapture(false)
        device.drainStreamTransfers()
    }

    device.setTransferCapture(true)
    let placed = expect pages.reserve(gpu, bytes.count)
    Swag.require(placed.chunk != ClusterPagePool.NoChunk and pages.payloadBytes == bytes.count)
    defer pages.release(gpu, placed)
    expect pages.writeReserved(gpu, placed, loader.data(request), ref loader, request, upload)
    let sequence = device.transferSequence()
    device.setTransferCapture(false)
    device.sealStreamBatch()
    loader.release(request)
    Swag.require(not device.streamDone(sequence) and not upload.released.isRaised())
    Swag.require((expect pool.acquire(bytes.count)) == null and shared.used == capacity)

    gate.signal()
    worker.wait()
    Threading.waitUntil("the queued cluster copy returns its mapped upload range", func|device, sequence, upload|()->bool
    {
        expect device.checkStreamTransfers()
        device.collectStreamTransfers()
        return device.streamDone(sequence) and upload.released.isRaised()
    })
    pool.reclaimCharges()
    Swag.require(not shared.used and not pool.chargedBytes)
    Swag.require((expect pool.acquire(bytes.count)) == upload)
    discard upload.released.raise()
    pool.reclaimCharges()

    let readback = expect gpu.createBuffer({size: bytes.count, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    let chunk = pages.chunks[placed.chunk].words
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(chunk, .AnyRead, .CopySource))
    commands.copyBuffer(chunk, placed.byteOffset(), readback, 0, bytes.count)
    expect gpu.wait(expect gpu.submit({lists: [ref commands]}))
    expect gpu.invalidateBuffer(readback, 0, bytes.count)
    Swag.require((expect gpu.mapBuffer(readback)) == bytes)
    Swag.require(not device.stats().validationMessages)
}
