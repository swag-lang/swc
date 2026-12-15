#global private

using Core, Core.Math, Assets

// Two independently cooked blocks. A changed placement invalidates just one
// block, even when both use the same source. A warm export survives cache removal.
#test
{
    var files = documentFiles()
    let path = Path.combine(files.directory, "release.hlod")
    files.names.add("release.hlod")
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    let options = CookOptions{directory: cache, racyWindow: 0}
    var stats: Cook.CacheStats
    var scene = texturedSquares(2, {})
    var leaves: [2] HlodCell
    leaves[1].origin = {2, 0}
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    leaves[1].placements.add(StreamCellPlacement{0, Matrix4x4.createTranslation({4, 0, 0})})
    leaves[1].placements.add(StreamCellPlacement{1, Matrix4x4.createIdentity()})
    let cold = expect scene.buildHlodLevel(leaves, 128, ratio: 1, cook: options, cookStats: ref stats)
    Swag.require(stats.misses == 2 and stats.published == 2 and not stats.localHits)
    let warm = expect scene.buildHlodLevel(leaves, 128, ratio: 1, cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 2 and not stats.misses and not stats.published)
    Swag.require(cold[0].placements[0].mesh == 2 and warm[0].placements[0].mesh == 4)
    Swag.require(scene.meshes[5].primitives.count == 2 and scene.meshes[5].primitives[1].material == 1)
    Swag.require(scene.meshes[5].primitives[0].positions[0].x == 3)

    leaves[1].placements[0].transform = Matrix4x4.createTranslation({8, 0, 0})
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 1 and stats.misses == 1 and stats.published == 1)
    Swag.require(scene.meshes[7].primitives[0].positions[0].x == 7)
    scene.meshes[1].primitives[0].positions[0].y = -3
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 1 and stats.misses == 1)
    Swag.require(scene.meshes[9].primitives[1].positions[0].y == -3)
    let exported = expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 2 and not stats.misses)
    Swag.require(scene.meshes[exported[0].placements[0].mesh].primitives[0].positions.isEmpty())
    expect Directory.delete(cache, true)
    let mesh = expect scene.buildHlod(exported[1].placements.toSlice(), ratio: 1, cook: {enabled: false})
    Swag.require(mesh.primitives.count == 2 and mesh.primitives[1].positions[0].y == -3)
}

// Deferred sources are identified by their content and recipe, independent of
// the source directory. Invalid entries are repaired through the standard cache.
#test
{
    var files = documentFiles()
    var copy = documentFiles()
    let first = writeSpheresDocument(ref files, 1, 2)
    let second = writeSpheresDocument(ref copy, 1, 2)
    let source = expect Scene.load(first.toString(), {deferMeshBuffers: true})
    let other = expect Scene.load(second.toString(), {deferMeshBuffers: true})
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    let options = CookOptions{directory: cache, racyWindow: 0}
    var stats: Cook.CacheStats
    let placements: [1] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}]
    let cold = expect source.buildHlod(placements, cook: options, cookStats: ref stats)
    Swag.require(stats.published == 1 and stats.misses == 1)
    let warm = expect other.buildHlod(placements, cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 1 and not stats.misses)
    Swag.require(cold.primitives[0].indices.toSlice() == warm.primitives[0].indices.toSlice())
    let packs = expect Directory.enumerateFiles(cache, ".swagpack")
    Swag.require(packs.count == 1)
    discard expect File.writeAllText(packs[0].fullName, "damaged")
    let repaired = expect other.buildHlod(placements, cook: options, cookStats: ref stats)
    Swag.require(stats.published == 1 and repaired.primitives[0].indices.toSlice() == cold.primitives[0].indices.toSlice())
    discard expect other.buildHlod(placements, cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 1 and not stats.published)
    discard expect other.buildHlod(placements, ratio: 0.5, cook: options, cookStats: ref stats)
    Swag.require(stats.misses == 1)
    discard expect other.buildHlod(placements, maxError: 0.01, cook: options, cookStats: ref stats)
    Swag.require(stats.misses == 1)
    discard expect other.buildHlod(placements, cook: {directory: cache, meshes: false}, cookStats: ref stats)
    Swag.require(not stats.localHits and not stats.published and not stats.misses)
}

// Two build machines share geometry. A read-only consumer copies the pack
// locally, then builds an edited block without publishing when onDemand is off.
#test
{
    let first = cookDirectory()
    defer catch Directory.delete(first, true)
    let second = cookDirectory()
    defer catch Directory.delete(second, true)
    let shared = cookDirectory()
    defer catch Directory.delete(shared, true)
    let scene = texturedSquares(1, {})
    var placements: [1] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}]
    var stats: Cook.CacheStats
    discard expect scene.buildHlod(placements, cook: {directory: first, shared: shared}, cookStats: ref stats)
    Swag.require(stats.published == 1)
    let options = CookOptions{directory: second, shared: shared, sharedAccess: .Read, onDemand: false}
    discard expect scene.buildHlod(placements, cook: options, cookStats: ref stats)
    Swag.require(stats.sharedHits == 1 and not stats.localHits)
    discard expect scene.buildHlod(placements, cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 1 and not stats.sharedHits)
    placements[0].transform = Matrix4x4.createTranslation({5, 0, 0})
    for 2
    {
        let local = expect scene.buildHlod(placements, cook: options, cookStats: ref stats)
        Swag.require(stats.misses == 1 and not stats.published and not stats.sharedPublished)
        Swag.require(local.primitives[0].positions[0].x == 4)
    }
}
