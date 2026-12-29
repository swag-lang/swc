#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// What the vertices of a pass that covers the screen give.
struct ScreenVertex
{
    #[Swag.Shader.Position]
    position: F32x4
}

// Returns a corner of one triangle that covers the whole viewport, from the index of the vertex alone.
func screenCorner(depth: f32)->ScreenVertex
{
    let index = Swag.Shader.vertexIndex()
    return {position: [cast(f32, (index << 1) & 2) * 2 - 1, cast(f32, index & 2) * 2 - 1, depth, 1]}
}

// Covers the viewport.
#[Swag.Shader.Vertex]
func coverScreen()->ScreenVertex => screenCorner(0)

// Covers the viewport at the far plane, where the depth was cleared.
#[Swag.Shader.Vertex]
func coverFarPlane()->ScreenVertex => screenCorner(1)

// Returns a corner of the unit square, from the index of a vertex of its two triangles: a bit for each vertex tells the side.
func squareCorner(vertex: u32)->F32x2
{
    const Right = 0b110010_u32
    const Up    = 0b101100_u32
    return [cast(f32, (Right >> vertex) & 1), cast(f32, (Up >> vertex) & 1)]
}
