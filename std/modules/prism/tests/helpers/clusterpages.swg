#global internal

using Core, Core.Math

// Builders of the packed cluster pages the page tests read (std.prism.099).

// Returns a turned piece ([[lathePrimitive]] of `segments` around its axis) with every stream a
// page holds: tangents of both handednesses, a second coordinate set, and colors.
func clusterPageShape(segments: u32)->Primitive
{
    var result = lathePrimitive(segments)
    var second: Array!{Vector2}
    for position, index in result.positions
    {
        var tangent = Vector3{-position.z, 0, position.x}.normalizedOrZero()
        if tangent.lengthSquared() == 0
        {
            tangent = {1, 0, 0}
        }

        result.tangents.add({tangent.x, tangent.y, tangent.z, (index & 1) ? -1 : 1})
        second.add({position.x * 3, position.y * 0.5 - 7})
        result.colors.add({cast(f32, index % 7) / 7, position.y / 2.4, 0.25, 1})
    }

    result.texCoordSets.add(#move second)
    return result
}

// The pages of the triangles of a view, cut in runs of `MeshPageCook.ClusterTriangles`.
struct ClusterPageSplit
{
    pages:     Array!{Array!{u8}}
    vertices:  Array!{Array!{u32}}     // The vertex of the view each local vertex of each page stands for.
    indices:   Array!{Array!{u32}}     // The local indices of each page.
    floats:    u64     // Bytes of the same clusters as float vertices and 32-bit indices, as the pack stored them before std.prism.099.
    triangles: u64
}

impl ClusterPageSplit
{
    // Returns the bytes of the pages.
    mtd const bytes()->u64
    {
        var result = 0_u64
        for page in .pages
        {
            result += page.count
        }

        return result
    }
}

// Returns the pages of the triangles of `view` under `head`, on `grid`, each with the vertices
// its run of `MeshPageCook.ClusterTriangles` consecutive triangles uses, in their order.
func splitClusterPages(head: StreamedGeometry, view: GeometryView, grid: ClusterGrid)->ClusterPageSplit
{
    var result: #returntype
    var slots:  Array!{u32}
    slots.resize(view.vertices.count)
    result.triangles = view.indices.count / 3
    var first = 0_u64
    while first < result.triangles
    {
        let last = Math.min(first + MeshPageCook.ClusterTriangles, result.triangles)
        var vertexOf: Array!{u32}
        var local:    Array!{u32}
        for index in view.indices[first * 3 until last * 3]
        {
            if not slots[index]
            {
                vertexOf.add(index)
                slots[index] = cast(u32, vertexOf.count)
            }

            local.add(slots[index] - 1)
        }

        for vertex in vertexOf
        {
            slots[vertex] = 0
        }

        var cluster = view
        cluster.indices = local.toSlice()
        var page: Array!{u8}
        ClusterPage.encode(ref page, head, cluster, vertexOf.toSlice(), grid)
        var floats: Array!{u8}
        encodeGeometry(ref floats, head, cluster, vertexOf.toSlice())
        result.floats += floats.count
        result.pages.add(#move page)
        result.vertices.add(#move vertexOf)
        result.indices.add(#move local)
        first = last
    }

    return result
}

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
private const PageDecodeBody = """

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

// The same in Swag, through `shaders/clusterpage.swg`.
private const PageDecodeSwag = """
    #global internal
    #global namespace Shading

    struct PageDecode { pages, output, page, count: u32 }

    #[Swag.Shader(.Compute), Swag.Workgroup(64)]
    func decodePage(push: PageDecode)
    {
        let item     = Swag.Gpu.globalInvocationId().x
        let output   = writableAt!{f32}(push.output)
        let page     = ClusterPageView{push.pages, push.page}
        let counts   = page.head().counts
        let vertices = counts & 0xFFFF
        if item < vertices
        {
            let vertex = page.vertex(item)
            let second = page.extra2(item, 0)
            let color  = page.extra4(item, 2)
            let values: [18] f32 = [vertex.position.x, vertex.position.y, vertex.position.z, vertex.normal.x, vertex.normal.y, vertex.normal.z,
                                    vertex.texCoord.x, vertex.texCoord.y, vertex.tangent.x, vertex.tangent.y, vertex.tangent.z, vertex.tangent.w,
                                    second.x, second.y, color.x, color.y, color.z, color.w]
            for i in 18_u32
            {
                output[item * 18 + i] = values[i]
            }
        }

        if item < (counts >> 16) * 3
        {
            let at    = vertices * 18 + item * 4
            let place = cornerPosition(push.pages, push.page << ClusterPageCornerBits, item)
            writableAt!{u32}(push.output)[at] = page.vertexOf(item)
            output[at + 1] = place.x
            output[at + 2] = place.y
            output[at + 3] = place.z
        }
    }

    """

// Returns the GLSL of the decode, and the decode in both languages.
func pageDecodeSource()->String
{
    var result = String.from("#version 450\n")
    result += ClusterPagePool.Source
    result += PageDecodeBody
    return result
}

func pageDecodeShaders(glsl: string)->ShaderSources
{
    const Swag = #run kept(swagStage("decodePage", [SwagCommon, ClusterPagePool.SwagFile, swagFile("test.swg", cast([..] const u8, PageDecodeSwag))]))
    return {glslCompute: glsl, swagCompute: Swag, name: "test.clusterpages"}
}
