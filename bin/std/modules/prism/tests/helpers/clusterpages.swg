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
    floats:    u64                     // Bytes of the same clusters as float vertices and 32-bit indices, as the pack stored them before std.prism.099.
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
