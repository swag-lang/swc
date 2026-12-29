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

// A corner of a tile.
struct VisibilityTileCorner
{
    #[Swag.Shader.Position]
    position: F32x4
}

// Places two triangles over each tile of 8 by 8 pixels in the list of the permutation that the resolve shades, one instance per tile,
// which the classification counted in the indirect draw of the resolve.
#[Swag.Shader.Vertex]
func placeVisibilityTile(push: VisibilityResolvePush)->VisibilityTileCorner
{
    let tile   = bufferAt!{u32}(push.tiles.x)[(push.visibility.z - 1) * push.tiles.y + Swag.Shader.instanceIndex()]
    let vertex = Swag.Shader.vertexIndex()

    // The corners of the two triangles, a bit for each: (0, 0), (1, 0), (0, 1), (0, 1), (1, 0), (1, 1).
    const Right = 0b110010_u32
    const Up    = 0b101100_u32
    let corner: U32x2 = [tile % push.tiles.z + ((Right >> vertex) & 1), tile / push.tiles.z + ((Up >> vertex) & 1)]
    let size          = cast(F32x2, push.size.xy)
    let place         = Swag.min(cast(F32x2, corner * 8), size) / size * 2 - 1
    return {position: [place.x, place.y, 0, 1]}
}
