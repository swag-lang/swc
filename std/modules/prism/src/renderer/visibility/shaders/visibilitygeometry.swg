#global internal
#global namespace Shading

// What the passes that rasterize or resolve the visibility buffer read of the geometry of its draws.

// Words of the hardware tail before its triangles: the arguments of the indirect draw of its opaque triangles, then of its masked
// ones.
//
// A triangle for each entry of its capacity follows, the opaque ones from the first entry up and the masked ones from the last entry
// down. Then come the first group of each bucket in the dispatch of the opaque buckets, the same for the masked ones, and the lists of
// the mesh tail.
const VisibilityTailHeader = 8_u32

// An instance or a cluster of a bucket.
struct VisibilityEntry
{
    instance:   u32     // Draw record.
    firstIndex: u32     // First index of its triangles, or the corner address of the page of a cluster.
    triangles:  u32
}

struct VisibilityCorner
{
    position: F32x3
    texCoord: F32x2
}

impl VisibilityDraw
{
    // The list of the mesh tail of a bucket of clusters has the arguments of its task draw, the count of its clusters, then their
    // indexed arguments, five words each, and their instance slots, as many as the bucket holds.
    const MeshTailCount    = 3_u32
    const MeshTailHeader   = 4_u32
    const MeshTaskClusters = 32_u32     // That a task workgroup takes.

    const VertexFloats = 12_u32     // Of the first vertex stream: position, normal, first coordinates, tangent.

    // Returns the groups of the software rasterization of each entry of a bucket: one for each chunk of an instance, and one for a
    // cluster, which one raster draws whole.
    mtd const entryGroups()->u32 => .commands != 0 ? 1_u32 : .entryChunks()

    // Returns the word of the list of a bucket in the mesh tail, for a tail of `capacity` triangles and a frame of `buckets` buckets.
    mtd const meshTailList(capacity, buckets: u32)->u32 => VisibilityTailHeader + capacity + 2 * (buckets + 1) + .meshTail - 1

    // Returns entry `index` of the chunks of a bucket, whose lists lie in the buffer `culled`.
    //
    // The entry of a cluster is its place in the first list, where the second phase also appends it. The entries of an instance past the
    // capacity name its second list.
    mtd const entry(index, culled: u32)->VisibilityEntry
    {
        let words = bufferAt!{u32}(culled)
        if .commands != 0
        {
            let command = .commands + index * 5
            return {words[.instance + index], words[command + 3], words[command] / 3}
        }

        let slot = index >= .capacity ? .secondList + index - .capacity : .instance + index
        return {words[slot], .firstIndex, .triangles}
    }

    // Returns the first float of a corner in the first vertex stream, for a draw that is not a cluster.
    private mtd const vertexAt(firstIndex, corner: u32)->[*] const f32
    {
        return ref bufferAt!{f32}(.vertices)[bufferAt!{u32}(.indices)[firstIndex + corner] * VertexFloats]
    }

    // Returns the local positions of the three corners of a triangle of an entry.
    mtd const cornersOf(firstIndex, triangle: u32)->[3] F32x3
    {
        var result: #returntype
        let first = triangle * 3
        if .commands != 0
        {
            for i in 3_u32
            {
                result[i] = cornerPosition(.vertices, firstIndex, first + i)
            }

            return result
        }

        for i in 3_u32
        {
            let floats = .vertexAt(firstIndex, first + i)
            result[i] = [floats[0], floats[1], floats[2]]
        }

        return result
    }

    // Returns the local position and the first texture coordinates of a corner of an entry.
    mtd const cornerOf(firstIndex, corner: u32)->VisibilityCorner
    {
        if .commands != 0
        {
            let page   = ClusterPageView{.vertices, firstIndex >> ClusterPageCornerBits}
            let vertex = page.vertex(page.vertexOf((firstIndex & ClusterPageCornerMask) + corner))
            return {vertex.position, vertex.texCoord}
        }

        let floats = .vertexAt(firstIndex, corner)
        return {[floats[0], floats[1], floats[2]], [floats[6], floats[7]]}
    }

    // Returns the first texture coordinates of the three corners of a triangle of an entry.
    mtd const texCoordsOf(firstIndex, triangle: u32)->[3] F32x2
    {
        var result: #returntype
        let first = triangle * 3
        if .commands != 0
        {
            let page = ClusterPageView{.vertices, firstIndex >> ClusterPageCornerBits}
            for i in 3_u32
            {
                result[i] = page.vertex(page.vertexOf((firstIndex & ClusterPageCornerMask) + first + i)).texCoord
            }

            return result
        }

        for i in 3_u32
        {
            let floats = .vertexAt(firstIndex, first + i)
            result[i] = [floats[6], floats[7]]
        }

        return result
    }
}

// Returns the payload of a texel: the chunk, the triangle in the chunk, then whether it shows its front.
func visibilityPayload(chunk, triangle: u32, isFront: bool)->u32 => (chunk << 7) | (triangle << 1) | (isFront ? 1_u32 : 0)

// Reports whether the normal of a triangle, of any length, gives it a surface that can be resolved.
func hasFiniteArea(normal: F32x3)->bool
{
    const Largest = 3.402823466e38_f32
    return Swag.vecAll(Swag.abs(normal) <= Largest) and Swag.vecAny(normal != 0)
}
