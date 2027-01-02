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

// Fills a chunk of pages up to where its next page can start.
func padClusterPage(words: *Array!{u8})
{
    let unit = cast(u64, ClusterPagePool.PageUnit) * 4
    words.resize((words.count + unit - 1) / unit * unit)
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

// Decodes every vertex and every corner of one page of the pool through `shaders/clusterpage.swg`.
private const PageDecodeSource = """
    #global internal
    #global namespace Shading

    struct PageDecode { pages, output, page, count: u32 }

    #[Swag.Shader.Compute(64)]
    func decodePage(push: PageDecode)
    {
        let item     = Swag.Shader.globalInvocationId().x
        let output   = writableAt!{f32}(push.output)
        let page     = ClusterPageView.at(bufferAt!{u32}(push.pages), push.page)
        let counts   = page.head().counts
        let vertices = counts & 0xFFFF
        if item < vertices
        {
            let vertex = page.vertex(item)
            var extra  = page.extraOf(item, page.extraHead())
            let second = extra.readSet(0)
            let color  = extra.readColor()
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
            let place = cornerPosition(push.pages, cornerAddressOf(push.page), item)
            writableAt!{u32}(push.output)[at] = page.vertexOf(item)
            output[at + 1] = place.x
            output[at + 2] = place.y
            output[at + 3] = place.z
        }
    }

    """

func pageDecodeShaders()->ShaderSources
{
    const Stage = #run kept(swagStage("decodePage", [SwagCommon, ClusterPagePool.SwagFile, swagFile("test.swg", cast([..] const u8, PageDecodeSource))]))
    return {compute: Stage, name: "test.clusterpages"}
}
