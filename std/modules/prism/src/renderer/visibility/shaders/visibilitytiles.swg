#global internal
#global namespace Shading

// The push constants of the resolves of the visibility buffer that place their tiles, past those of a forward draw.
struct TileResolvePush
{
    forward:    [3] U32x4
    visibility: U32x4     // Decoded pixels, draws, then the permutation resolved, from one.
    tiles:      U32x4     // Buffer table entry of the tiles of each permutation, tiles a list holds, tiles a row.
    size:       U32x4     // Width and height of the view.
}

// A corner of a tile.
struct VisibilityTileCorner
{
    #[Swag.ShaderField(.Position)]
    position: F32x4
}

// Places two triangles over each tile of 8 by 8 pixels in the list of the permutation that the resolve shades, one instance per tile,
// which the classification counted in the indirect draw of the resolve.
#[Swag.Shader(.Vertex)]
func placeVisibilityTile(push: TileResolvePush)->VisibilityTileCorner
{
    let tile   = bufferAt!{u32}(push.tiles.x)[(push.visibility.z - 1) * push.tiles.y + Swag.Gpu.instanceIndex()]
    let vertex = Swag.Gpu.vertexIndex()

    // The corners of the two triangles, a bit for each: (0, 0), (1, 0), (0, 1), (0, 1), (1, 0), (1, 1).
    const Right = 0b110010_u32
    const Up    = 0b101100_u32
    let corner: U32x2 = [tile % push.tiles.z + ((Right >> vertex) & 1), tile / push.tiles.z + ((Up >> vertex) & 1)]
    let size          = cast(F32x2, push.size.xy)
    let place         = Swag.min(cast(F32x2, corner * 8), size) / size * 2 - 1
    return {position: [place.x, place.y, 0, 1]}
}
