#global internal
#global namespace Shading

// The push constants of a draw of a packed page of clusters, with the bytes of [[Prism.PagedConstants]].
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

// Places the vertices of a page of clusters. The index of a vertex holds its page, then its place in the page.
#[Swag.Shader(.Vertex)]
func placePagedSurface!{Key: u64, Options: u64}(given: PagedPush)->SurfaceVertex!{Key, Options}
{
    let push  = ref given
    let index = Swag.Gpu.vertexIndex()
    let page  = ClusterPageView{push.pages.x, index >> ClusterPageCornerBits}
    let input = pagedInput!{Key, Options}(ref page, index & ClusterPageCornerMask)
    return surfaceVertex!{Key, Options}(ref input, input.position, ref push.forward, SurfaceDraw.of!{Key, Options}(ref push.forward))
}
