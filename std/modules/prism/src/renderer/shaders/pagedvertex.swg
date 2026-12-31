#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of a draw of a packed page of clusters.
struct PagedPush
{
    forward: ForwardPush
    pages:   U32x4     // Buffer table entry of the words of the chunk that holds the page.
}

// Returns vertex `vertex` of a page as the vertex buffers of a mesh give it.
func pagedInput!{Key: u64, Options: u64}(page: *const ClusterPageView, vertex: u32)->SurfaceInput!{Key, Options}
{
    var result: #returntype
    #static if SurfaceOptions{Options}.isBare({Key})
    {
        result.position = page.positionOf(vertex).place
    }
    else
    {
        let decoded = page.vertex(vertex)
        result.position = decoded.position
        result.normal   = decoded.normal
        result.texCoord = decoded.texCoord
        result.tangent  = decoded.tangent

        #static if SurfaceKey{Key}.extraSets() != 0 or SurfaceKey{Key}.has(SurfaceKey.VertexColor)
        {
            var extra = page.extraOf(vertex)
            #static if SurfaceKey{Key}.extraSets() != 0
            {
                for set in cast(u32, SurfaceKey{Key}.extraSets())
                {
                    result.texCoords[set] = extra.readSet(set)
                }
            }

            #static if SurfaceKey{Key}.has(SurfaceKey.VertexColor)
            {
                result.color = extra.readColor()
            }
        }
    }

    return result
}

// A page can move between chunks when evicted. Hash the stored origin
// and layout instead of the allocation address or the indirect draw order.
func clusterSignature(page: *const ClusterPageView)->u32
{
    let head = page.head()
    var tag = head.counts
    for axis in 3_u32
    {
        tag = (tag ^ cast #bit (u32, head.positionMin[axis])) * #wrap 16777619_u32
    }

    return (tag ^ (tag >> 16)) | 1_u32
}

// Places the vertices of a page of clusters. The index of a vertex holds its page, then its place in the page.
#[Swag.Shader.Vertex]
func placePagedSurface!{Key: u64, Options: u64}(given: PagedPush)->SurfaceVertex!{Key, Options}
{
    let push  = ref given
    let index = Swag.Shader.vertexIndex()
    let page  = pageOf(push.pages.x, index)
    let input = pagedInput!{Key, Options}(ref page, index & ClusterPageCornerMask)
    var result = surfaceVertex!{Key, Options}(ref input, input.position, ref push.forward, SurfaceDraw.of!{Key, Options}(ref push.forward))
    #static if SurfaceOptions{Options}.hasMotion()
    {
        result.clusterTag = clusterSignature(ref page)
    }

    return result
}
