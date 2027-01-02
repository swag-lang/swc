#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of a resolve of the visibility buffer.
struct VisibilityResolvePush
{
    forward:    ForwardPush
    visibility: U32x4     // Buffer table entries of the decoded pixels and of the draws, permutation resolved, from one, then G-buffer texture.
    tiles:      U32x4     // Buffer table entry of the tiles of each permutation, tiles a list holds, tiles a row, width of the packed permutation and face bits.
    size:       U32x4     // Width and height of the view, then the sampler of the G-buffer.
}

// The square of a tile.
struct VisibilityTileSquare
{
    #[Swag.Shader.Position]
    position: F32x4

    #[Swag.Shader.PointSize]
    side: f32
}

// Places a square over each tile of 8 by 8 pixels in the list of the permutation that the resolve shades, one instance per tile,
// which the classification counted in the indirect draw of the resolve.
//
// A device can drop a point whose center is out of the view. The center of a tile that the edge of the view cuts stays on that
// edge: its square still covers the tile, and shades a few pixels of the one before it again, to the same color.
#[Swag.Shader.Vertex]
func placeVisibilityTile(push: VisibilityResolvePush)->VisibilityTileSquare
{
    const Side = 8_u32
    let tile   = bufferAt!{u32}(push.tiles.x)[(push.visibility.z - 1) * push.tiles.y + Swag.Shader.instanceIndex()]
    let size   = push.size.xy
    let center = Swag.min(cast(U32x2, [tile % push.tiles.z, tile / push.tiles.z]) * Side + Side / 2, size)
    let place  = cast(F32x2, center) / cast(F32x2, size) * 2 - 1
    return {position: [place.x, place.y, 0, 1], side: cast(f32, Side)}
}
