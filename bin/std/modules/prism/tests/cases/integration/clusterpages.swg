#global private

using Core, Core.Math

// Push constants of the page decode below.
struct PageDecodeConstants
{
    pages:  u32     // Storage entry of the chunk of the pool.
    output: u32     // Storage entry of the decoded words.
    page:   u32     // Word of the page in its chunk.
    count:  u32     // Invocations: the larger of the vertices and the corners of the page.
}

// Words of one decoded vertex: position, normal, texture coordinates, tangent, then the six
// floats of the second stream of `clusterPageShape`.
const PageVertexWords = 18_u32

// Words of one decoded corner: its index, then the position its corner address decodes to.
const PageCornerWords = 4_u32

// Decodes every vertex and every corner of one page of the pool through `shaders/clusterpage.glsl`.
const PageDecodeBody = """
    layout(local_size_x = 64) in;
    PRISM_PUSH_CONSTANTS { uint pages; uint target; uint page; uint count; } pc;
    PRISM_BUFFER(DecodedWords) { uint words[]; } PRISM_BUFFER_INSTANCE(decodedWords);

    void store(inout uint at, float value)
    {
        prismBuffer(decodedWords, pc.target).words[at] = floatBitsToUint(value);
        at += 1u;
    }

    void main()
    {
        uint item     = gl_GlobalInvocationID.x;
        uint vertices = clusterPageWord(pc.pages, pc.page, ClusterPageCounts) & 0xFFFFu;
        uint corners  = clusterPageTriangles(pc.pages, pc.page) * 3u;
        if (item < vertices)
        {
            ClusterPageVertex vertex = clusterPageVertex(pc.pages, pc.page, item);
            uint at = item * 18u;
            store(at, vertex.position.x); store(at, vertex.position.y); store(at, vertex.position.z);
            store(at, vertex.normal.x);   store(at, vertex.normal.y);   store(at, vertex.normal.z);
            store(at, vertex.texCoord.x); store(at, vertex.texCoord.y);
            store(at, vertex.tangent.x);  store(at, vertex.tangent.y);  store(at, vertex.tangent.z); store(at, vertex.tangent.w);
            vec2 second = clusterPageExtra2(pc.pages, pc.page, item, 0u);
            vec4 color  = clusterPageExtra4(pc.pages, pc.page, item, 2u);
            store(at, second.x); store(at, second.y);
            store(at, color.x);  store(at, color.y); store(at, color.z); store(at, color.w);
        }

        if (item < corners)
        {
            uint at = vertices * 18u + item * 4u;
            prismBuffer(decodedWords, pc.target).words[at] = clusterPageIndex(pc.pages, pc.page, item);
            vec3 position = clusterPageCornerPosition(pc.pages, pc.page << ClusterPageCornerBits, item);
            at += 1u;
            store(at, position.x); store(at, position.y); store(at, position.z);
        }
    }
    """

// Places the pages `pages` in a pool of `gpu`, decodes each in a compute pass and returns the
// words decoded, page after page.
func decodePages(gpu: IDevice, pages: [..] const Array!{u8})->Array!{u32}
{
    var result: #returntype
    var pool:   ClusterPagePool
    defer pool.releaseAll(gpu)

    var source = String.from("#version 450\n")
    source += cast(string, ClusterPagePool.Source)
    source += PageDecodeBody
    let pipeline = expect gpu.createComputePipeline({shaders: {glslCompute: source.toString()}, pushConstantBytes: cast(u32, #sizeof(PageDecodeConstants))})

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
// coordinate, handedness and float of the second stream bit for bit, as Prism.ClusterPage
// decodes them on the CPU, and every normal and tangent within a few units in the last place of
// the normalization. A corner address decodes to the position of the vertex of its index.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var shape   = clusterPageShape(24)
    let streams = GeometryStreams.build(ref shape)
    let view    = streams.view(shape.indices.toSlice())
    let split   = splitClusterPages(geometryHead(ref shape, streams), view, ClusterGrid.of(view.vertices, 0))
    let pages   = split.pages.toSlice()[0 until 6]

    let vulkan = openTestDevice()
    defer closeTestDevice(vulkan)
    let cpu = expect openCpuTestDevice()
    defer closeCpuTestDevice(cpu)
    let fromVulkan = decodePages(vulkan, pages)
    let fromCpu    = decodePages(cpu, pages)
    Swag.require(fromVulkan.count == fromCpu.count)

    // Normals and tangents are normalized: the devices may round their last bits apart.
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
