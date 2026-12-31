#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A single edit in a sparse region cooks exactly one block. The other 255
// reuse the same local tier even after moving the entire region on the grid.
#[Swag.TestTag("stress")]
#test
{
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    let options = CookOptions{directory: cache}
    var scene   = texturedSquares(1, {})
    var leaves: Array!{HlodCell}
    for index in 256
    {
        var leaf      = HlodCell{WorldCell{cast(s32, index * 2), 0}}
        let transform = Matrix4x4.createTranslation({0, cast(f32, index) * 0.125, 0})
        leaf.placements.add(StreamCellPlacement{0, transform})
        leaves.add(#move leaf)
    }

    var stats: Cook.CacheStats
    discard expect scene.buildHlodLevel(leaves.toSlice(), 128, ratio: 1, cook: options, cookStats: ref stats)
    Swag.require(stats.published == 256 and stats.misses == 256)
    for ref leaf in leaves
    {
        leaf.origin.z = Swag.S32.Min
    }

    leaves[127].placements[0].transform = Matrix4x4.createTranslation({0, 100, 0})
    let blocks = expect scene.buildHlodLevel(leaves.toSlice(), 128, ratio: 1, cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 255 and stats.misses == 1 and stats.published == 1)
    for ref block, index in blocks
    {
        let mesh   = block.placements[0].mesh
        let height = index == 127 ? 100_f32 : cast(f32, index) * 0.125
        Swag.require(block.origin.z == Swag.S32.Min and block.children[0] == index)
        Swag.require(scene.meshes[mesh].primitives[0].positions[0].y == height - 1)
    }
}
