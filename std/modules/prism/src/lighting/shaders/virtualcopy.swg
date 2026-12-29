#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// Copies what the page slots of the virtual shadow maps drew into their tiles of the staging texture to the tiles of their physical
// pages in the pool ([[Prism.VirtualShadowMaps]]): two triangles for each slot, and none for an empty one.
//
// The copy of the tints takes the staging filters to a filter pool the same way.
struct VirtualCopyPush
{
    state:          u32       // Descriptors of the state
    source:         u32       // and of the texture to read.
    poolColumns:    u32       // Pages across the pool,
    stagingColumns: u32       // and slots across the staging texture.
    slots:          u32       // The [[VirtualCopySlots]].
    size:           U32x2     // Texels across and down the target.
    unused:         u32
}

// The slots of a copy, and its way.
enum VirtualCopySlots: u32
{
    All        // Every slot, from the staging texture to the pool.
    Full       // The full slots, the same way, which keeps the static depths of their pages.
    Moving     // The moving slots, from the pool to the staging texture: their tiles start from these static depths.
}

struct VirtualCopyVertex
{
    #[Swag.Shader.Position]
    position: F32x4

    #[Swag.Shader.Flat]
    offset: S32x2     // From a texel of the target to the one to read.
}

struct VirtualCopyDepth
{
    #[Swag.Shader.Depth]
    depth: f32
}

// Places a corner of the tile of a slot, of `Texels` texels across.
#[Swag.Shader.Vertex]
func placeCopy!{Texels: u32}(push: VirtualCopyPush)->VirtualCopyVertex
{
    let vertex   = Swag.Shader.vertexIndex()
    let slot     = vertex / 6
    let corner   = vertex % 6
    let drawn    = bufferAt!{VirtualState}(push.state)[0].slots[slot]
    let isMoving = drawn.group & MovingSlot != 0
    let takes    = push.slots == cast(u32, VirtualCopySlots.Moving)
    if drawn.page == 0 or
       (takes and not isMoving) or
       (push.slots == cast(u32, VirtualCopySlots.Full) and isMoving)
    {
        return {position: [2, 2, 0, 1]}
    }

    let page           = drawn.page - 1
    let tile:    S32x2 = [cast(s32, page % push.poolColumns * Texels), cast(s32, page / push.poolColumns * Texels)]
    let staging: S32x2 = [cast(s32, slot % push.stagingColumns * Texels), cast(s32, slot / push.stagingColumns * Texels)]
    let target         = takes ? staging : tile
    let source         = takes ? tile : staging

    // A bit for each corner tells its side.
    let unit: F32x2 = [cast(f32, (0b010110_u32 >> corner) & 1), cast(f32, (0b110100_u32 >> corner) & 1)]
    let place       = (cast(F32x2, target) + unit * cast(f32, Texels)) / cast(F32x2, push.size) * 2 - 1
    return {[place.x, place.y, 0, 1], source - target}
}

private func readCopy(push: VirtualCopyPush, vertex: VirtualCopyVertex)->F32x4
{
    return fetchTexel(push.source, cast(S32x2, Swag.Shader.fragmentPosition().xy) + vertex.offset)
}

#[Swag.Shader.Fragment]
func copyPageDepth(vertex: VirtualCopyVertex, push: VirtualCopyPush)->VirtualCopyDepth => {readCopy(push, vertex).x}

#[Swag.Shader.Fragment]
func copyPageTint(vertex: VirtualCopyVertex, push: VirtualCopyPush)->F32x4 => readCopy(push, vertex)
