#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the composition of one view.
struct ComposePush
{
    region: F32x4            // Destination rectangle in clip space: corner, then size.
    source, sampler: u32     // Table entries of the view output.
}

// A corner of the destination rectangle.
struct ComposeVertex
{
    #[Swag.Shader.Position]
    position: F32x4
    uv:       F32x2
}

// Covers the destination rectangle with two triangles.
#[Swag.Shader.Vertex]
func placeView(push: ComposePush)->ComposeVertex
{
    let uv    = squareCorner(Swag.Shader.vertexIndex())
    let place = push.region.xy + uv * push.region.zw
    return {position: [place.x, place.y, 0, 1], uv: uv}
}

// Copies the output of a view into its rectangle.
#[Swag.Shader.Fragment]
func composeView(vertex: ComposeVertex, push: ComposePush)->F32x4
{
    return Swag.Shader.sample(textureAt(push.source), samplerAt(push.sampler), vertex.uv)
}
