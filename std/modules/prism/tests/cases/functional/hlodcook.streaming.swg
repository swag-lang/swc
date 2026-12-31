#global private

using Core, Core.Math

// Two independently cooked blocks. A changed placement invalidates just one
// block, even when both use the same source. A warm export survives cache removal.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "release.hlod")
    files.names.add("release.hlod")
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    let options = CookOptions{directory: cache, racyWindow: 0}
    var stats:  Cook.CacheStats
    var scene   = texturedSquares(2, {})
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
    var files  = documentFiles()
    var copy   = documentFiles()
    let first  = writeSpheresDocument(ref files, 1, 2)
    let second = writeSpheresDocument(ref copy, 1, 2)
    let source = expect Scene.load(first.toString(), {deferMeshBuffers: true})
    let other  = expect Scene.load(second.toString(), {deferMeshBuffers: true})
    let cache  = cookDirectory()
    defer catch Directory.delete(cache, true)
    let options = CookOptions{directory: cache, racyWindow: 0}
    var stats:      Cook.CacheStats
    let placements: [1] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}]
    let cold    = expect source.buildHlod(placements, cook: options, cookStats: ref stats)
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
    var stats:      Cook.CacheStats

    // A cache that closes gives the share half a second, then drops the write. A loaded machine can need
    // more, so cook again from nothing until the pack is there.
    var uploads: u64
    for _ in 20
    {
        expect Directory.delete(first, true)
        discard expect scene.buildHlod(placements, cook: {directory: first, shared: shared}, cookStats: ref stats)
        Swag.require(stats.published == 1 and stats.misses == 1)
        uploads = (expect Directory.enumerateFiles(shared, ".swagpack")).count
        if uploads
        {
            break
        }
    }

    Swag.require(uploads == 1, "the shared directory received no pack")
    let options = CookOptions{directory: second, shared: shared, sharedAccess: .Read, sharedTimeout: PatientTimeout, onDemand: false}
    discard expect scene.buildHlod(placements, cook: options, cookStats: ref stats)
    Swag.require(stats.sharedHits == 1 and not stats.localHits)
    discard expect scene.buildHlod(placements, cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 1 and not stats.sharedHits)
    placements[0].transform = Matrix4x4.createTranslation({5, 0, 0})
    for _ in 2
    {
        let local = expect scene.buildHlod(placements, cook: options, cookStats: ref stats)
        Swag.require(stats.misses == 1 and not stats.published and not stats.sharedPublished)
        Swag.require(local.primitives[0].positions[0].x == 4)
    }
}

// Disk builds keep only a reference to each cached block. Combining that
// reference with a fresh block must reproduce an uncached export byte for byte.
#test
{
    var files = documentFiles()
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    let options = CookOptions{directory: cache}
    var stats:  Cook.CacheStats
    var scene   = texturedSquares(2, {})
    var leaves: [2] HlodCell
    leaves[1].origin = {2, 0}
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    leaves[0].placements.add(StreamCellPlacement{1, Matrix4x4.createTranslation({4, 0, 0})})
    leaves[1].placements.add(StreamCellPlacement{1, Matrix4x4.createTranslation({8, 0, 0})})
    discard expect scene.buildHlod(leaves[0].placements.toSlice(), ratio: 1, cook: options)
    scope
    {
        var build: HlodBuild
        expect build.addGroup(scene.meshes.count, leaves[0].placements.toSlice())
        var planned = expect build.finish(ref scene, 1, Swag.F32.Max, options, ref stats, disk: true)
        Swag.require(planned[0].partCount == 2 and planned[0].mesh.primitives.isEmpty())
    }

    let reference = Path.combine(files.directory, "direct.hlod")
    let mixed     = Path.combine(files.directory, "mixed.hlod")
    let warm      = Path.combine(files.directory, "warm.hlod")
    files.names.add("direct.hlod")
    files.names.add("mixed.hlod")
    files.names.add("warm.hlod")
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: reference.toString(), cook: {enabled: false})
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: mixed.toString(), cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 1 and stats.published == 1)
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: warm.toString(), cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 2 and not stats.misses)
    let directBytes = expect File.readAllBytes(reference.toString())
    let mixedBytes  = expect File.readAllBytes(mixed.toString())
    let warmBytes   = expect File.readAllBytes(warm.toString())
    Swag.require(directBytes.toSlice() == mixedBytes.toSlice() and mixedBytes.toSlice() == warmBytes.toSlice())
}

// A valid index can still point to damaged geometry. The deferred read must
// discard its partial file, rebuild the block and publish a usable export.
#test
{
    var files = documentFiles()
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    let options = CookOptions{directory: cache}
    var stats:  Cook.CacheStats
    var scene   = texturedSquares(1, {})
    var leaves: [1] HlodCell
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, cook: options)
    let packs = expect Directory.enumerateFiles(cache, ".swagpack")
    Swag.require(packs.count == 1)
    let path  = packs[0].fullName
    let index = expect Streaming.Pack.Index.load(path)
    var bytes = expect File.readAllBytes(path)
    bytes[index.chunk(0).fileOffset] ^= 1
    discard expect File.writeAllBytes(path, bytes.toSlice())

    let dest = Path.combine(files.directory, "repaired.hlod")
    files.names.add("repaired.hlod")
    let restored = expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: dest.toString(), cook: options, cookStats: ref stats)
    Swag.require(stats.published == 1)
    let proxy = expect scene.buildHlod(restored[0].placements.toSlice(), ratio: 1, cook: {enabled: false})
    Swag.require(proxy.primitives[0].indices.count == 6)
    let entries = expect Directory.enumerateFiles(files.directory, ".tmp")
    Swag.require(entries.isEmpty())
}

// The last source can contribute several primitives and several placements.
// A cold disk build must publish a complete block once and drop its geometry.
#test
{
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    let options = CookOptions{directory: cache}
    var stats: Cook.CacheStats
    var scene   = texturedSquares(3, {})
    scene.meshes[1].primitives.add(scene.meshes[2].primitives[0])
    let placements: [3] StreamCellPlacement = [
        {0, Matrix4x4.createIdentity()},
        {1, Matrix4x4.createTranslation({4, 0, 0})},
        {1, Matrix4x4.createTranslation({8, 0, 0})}]
    var build: HlodBuild
    expect build.addGroup(scene.meshes.count, placements)
    expect build.addGroup(scene.meshes.count, placements[0 until 1])
    let owned = expect build.finish(ref scene, 1, Swag.F32.Max, {directory: cache, onDemand: false}, ref stats, disk: true)
    Swag.require(stats.misses == 2 and not stats.published)
    Swag.require(owned[0].mesh.primitives.count == 3 and owned[1].mesh.primitives.count == 1)

    let cold = expect build.finish(ref scene, 1, Swag.F32.Max, options, ref stats, disk: true)
    Swag.require(stats.misses == 2 and stats.published == 2 and not stats.localHits)
    for ref block, index in cold
    {
        Swag.require(block.mesh.primitives.isEmpty() and block.partCount == owned[index].mesh.primitives.count)
        Swag.require(File.exists(block.cachePath.toString()))
    }

    let warm = expect scene.buildHlod(placements, ratio: 1, cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 1 and not stats.published)
    Swag.require(warm.primitives.count == 3 and warm.primitives[2].indices.count == 12)
    Swag.require(warm.primitives[2].positions[4].x == 7)
}

// Merge uneven instance lists for 19 shared sources. Skip cached blocks at
// the start, middle and end without changing the order of repeated placements.
#test
{
    var files = documentFiles()
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    let options = CookOptions{directory: cache}
    var stats:  Cook.CacheStats
    let source  = writeSpheresDocument(ref files, 19, 1)
    var scene   = expect Scene.load(source.toString(), {deferMeshBuffers: true})
    var leaves: [5] HlodCell
    for ref leaf, index in leaves
    {
        leaf.origin = {cast(s32, index * 2), 0}
        for mesh in 19_u32
        {
            if index and (mesh + index) % 3 == 0
            {
                continue
            }

            let transform = Matrix4x4.createTranslation({cast(f32, mesh), cast(f32, index), 0})
            leaf.placements.add(StreamCellPlacement{cast(u32, mesh), transform})
        }

        leaf.placements.add(StreamCellPlacement{1, Matrix4x4.createIdentity()})
    }

    let reference = Path.combine(files.directory, "reference.hlod")
    let staged    = Path.combine(files.directory, "staged.hlod")
    files.names.add("reference.hlod")
    files.names.add("staged.hlod")
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 0.5, storagePath: reference.toString(), cook: {enabled: false})
    for index in [0, 3, 4]
    {
        discard expect scene.buildHlod(leaves[index].placements.toSlice(), ratio: 0.5, cook: options)
    }

    discard expect scene.buildHlodLevel(leaves, 128, ratio: 0.5, storagePath: staged.toString(), cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 3 and stats.misses == 2 and stats.published == 2)
    let directBytes = expect File.readAllBytes(reference.toString())
    let stagedBytes = expect File.readAllBytes(staged.toString())
    Swag.require(directBytes.toSlice() == stagedBytes.toSlice())

    // Force several partial flushes with deferred sources. Moving the tail
    // must preserve the source order and the keys used by a larger budget.
    let small = cookDirectory()
    defer catch Directory.delete(small, true)
    let split = Path.combine(files.directory, "split.hlod")
    files.names.add("split.hlod")
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 0.5, storagePath: split.toString(), cook: {directory: small}, cookStats: ref stats, stagingBytes: 16384)
    Swag.require(stats.published == leaves.count)
    let splitBytes = expect File.readAllBytes(split.toString())
    Swag.require(directBytes.toSlice() == splitBytes.toSlice())
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 0.5, cook: {directory: small}, cookStats: ref stats)
    Swag.require(stats.localHits == leaves.count and not stats.misses)
}

// Changing the source budget changes only scheduling. Flush one primitive,
// several batches or all sources together, then reuse each cache at another budget.
#test
{
    var scene = texturedSquares(32, {})
    var leaves: [4] HlodCell
    for ref leaf, group in leaves
    {
        leaf.origin = {cast(s32, group * 2), 0}
        for mesh in 32_u32 where not group or mesh % 4 == group
        {
            let transform = Matrix4x4.createTranslation({cast(f32, mesh), cast(f32, group), 0})
            leaf.placements.add(StreamCellPlacement{cast(u32, mesh), transform})
        }
    }

    var reference: Array!{u8}
    let budgets:   [5] u64 = [0, 1, 4096, 16384, 8 * 1024 * 1024]
    for budget in budgets
    {
        var files = documentFiles()
        let cache = cookDirectory()
        defer catch Directory.delete(cache, true)
        let options = CookOptions{directory: cache}
        var stats: Cook.CacheStats
        let cold    = Path.combine(files.directory, "cold.hlod")
        let warm    = Path.combine(files.directory, "warm.hlod")
        files.names.add("cold.hlod")
        files.names.add("warm.hlod")
        discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: cold.toString(), cook: options, cookStats: ref stats, stagingBytes: budget)
        Swag.require(stats.misses == leaves.count and stats.published == leaves.count)
        discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: warm.toString(), cook: options, cookStats: ref stats, stagingBytes: 32768)
        Swag.require(stats.localHits == leaves.count and not stats.misses and not stats.published)
        let coldBytes = expect File.readAllBytes(cold.toString())
        let warmBytes = expect File.readAllBytes(warm.toString())
        if reference.isEmpty()
        {
            reference.add(coldBytes.toSlice())
        }

        Swag.require(coldBytes.toSlice() == reference.toSlice() and warmBytes.toSlice() == reference.toSlice())
    }
}

// Staging must gather every attribute in lockstep, including sparse UV sets.
func checkStagedHlodAttributes(indices: [..] const u32)
{
    var files  = documentFiles()
    let source = Path.combine(files.directory, "source.hlod")
    let direct = Path.combine(files.directory, "direct.hlod")
    let staged = Path.combine(files.directory, "staged.hlod")
    files.names.add("source.hlod")
    files.names.add("direct.hlod")
    files.names.add("staged.hlod")
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    var scene = texturedSquares(1, {})
    var generated: Array!{HlodOutput}
    generated.resize(1)
    generated[0].mesh = scene.meshes[0]
    let part = ref generated[0].mesh.primitives[0]
    part.indices.clear()
    part.indices.add(indices)
    part.texCoordSets.resize(3)
    for index in 4
    {
        let value = cast(f32, index) * 0.25
        part.texCoordSets[2].add({value, 1})
        part.colors.add({value, 0, 1, 1})
        part.tangents.add({1, value, 0, 1})
        part.normals[index] = {0, value, 1}
    }

    var nodes: [1] HlodCell
    nodes[0].level = 1
    nodes[0].children.add(0)
    nodes[0].placements.add(StreamCellPlacement{1, Matrix4x4.createIdentity()})
    Swag.require(expect writeHlodLevel(source.toString(), 128, ref scene, nodes, ref generated, 4096))
    Swag.require(generated.isEmpty())
    discard expect scene.loadHlodLevel(source.toString(), 128)
    var leaves: [2] HlodCell
    for ref leaf, index in leaves
    {
        leaf.origin.x = cast(s32, index * 2)
        let transform = Matrix4x4.createTranslation({cast(f32, index), 0, 0})
        leaf.placements.add(StreamCellPlacement{1, transform})
    }

    var stats: Cook.CacheStats
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: direct.toString(), cook: {enabled: false})
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: staged.toString(), cook: {directory: cache}, cookStats: ref stats)
    Swag.require(stats.published == 2)
    let a = expect File.readAllBytes(direct.toString())
    let b = expect File.readAllBytes(staged.toString())
    Swag.require(a.toSlice() == b.toSlice())
}

// The unused vertex is discarded along with its attributes.
#test
{
    let triangle: [3] u32 = [2, 0, 3]
    checkStagedHlodAttributes(triangle)
}

// Both full permutations and identity order can release the remap before
// the two blocks are emitted. Output must still match direct generation.
#test
{
    let permuted: [6] u32 = [2, 0, 3, 0, 2, 1]
    let ordered:  [6] u32 = [0, 1, 2, 0, 2, 3]
    checkStagedHlodAttributes(permuted)
    checkStagedHlodAttributes(ordered)
}

// A damaged payload and a simultaneous eviction must not expand the other
// blocks. Even a read-only export can retry with just the missing meshes.
#test
{
    var files = documentFiles()
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    let path = Path.combine(files.directory, "retry.hlod")
    files.names.add("retry.hlod")
    var stats:   Cook.CacheStats
    var scene = texturedSquares(1, {})
    var build:   HlodBuild
    var parents: [4] HlodCell
    for ref parent, index in parents
    {
        let transform = Matrix4x4.createTranslation({cast(f32, index * 4), 0, 0})
        let placements: [1] StreamCellPlacement = [{0, transform}]
        expect build.addGroup(scene.meshes.count, placements)
        parent.origin.x = cast(s32, index * 2)
        parent.level    = 1
        parent.children.add(index)
        parent.placements.add(StreamCellPlacement{cast(u32, index + 1), Matrix4x4.createIdentity()})
    }

    var planned = expect build.finish(ref scene, 1, Swag.F32.Max, {directory: cache}, ref stats, disk: true)
    Swag.require(stats.published == 4)
    let damaged = planned[1].cachePath.toString()
    let index   = expect Streaming.Pack.Index.load(damaged)
    var bytes   = expect File.readAllBytes(damaged)
    bytes[index.chunk(0).fileOffset] ^= 1
    discard expect File.writeAllBytes(damaged, bytes.toSlice())
    expect File.delete(planned[3].cachePath.toString())

    var repair: Array!{bool}
    let written = expect writeHlodLevel(path.toString(), 128, ref scene, parents, ref planned, 4096, ref repair)
    Swag.require(not written and planned.isEmpty() and not File.exists(path.toString()))
    Swag.require(repair.count == 4 and not repair[0] and repair[1] and not repair[2] and repair[3])
    let options = CookOptions{directory: cache, onDemand: false}
    var retry   = expect build.finish(ref scene, 1, Swag.F32.Max, options, ref stats, disk: true, repair: repair.toSlice())
    Swag.require(not stats.published)
    for ref block, group in retry
    {
        Swag.require(block.mesh.primitives.isEmpty() == (not repair[group]))
        Swag.require(block.partCount == (repair[group] ? 0 : 1))
    }

    Swag.require(expect writeHlodLevel(path.toString(), 128, ref scene, parents, ref retry, 4096))
    Swag.require(retry.isEmpty())
    let loaded = expect scene.loadHlodLevel(path.toString(), 128)
    for ref block, group in loaded
    {
        let proxy = expect scene.buildHlod(block.placements.toSlice(), ratio: 1, cook: {enabled: false})
        Swag.require(proxy.primitives[0].positions[0].x == cast(f32, group * 4) - 1)
    }
}

// The disk index needs a 40-byte header, 48 bytes per node and 56 bytes per
// primitive. Reject impossible layouts before publishing any cache entries.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "budget.hlod")
    files.names.add("budget.hlod")
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    let options = CookOptions{directory: cache}
    var scene   = texturedSquares(1, {})
    var leaves: [2] HlodCell
    leaves[1].origin = {2, 0}
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    leaves[1].placements.add(StreamCellPlacement{0, Matrix4x4.createTranslation({4, 0, 0})})
    requireError(try scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), maxIndexBytes: 247, cook: options))
    Swag.require(scene.meshes.count == 1 and not File.exists(path.toString()))

    leaves[1].placements[0].transform = Matrix4x4.createIdentity()
    requireError(try scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), maxIndexBytes: 191, cook: options))
    Swag.require(scene.meshes.count == 1 and not File.exists(path.toString()))
    let packs = expect Directory.enumerateFiles(cache, ".swagpack")
    Swag.require(packs.isEmpty())

    let result = expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), maxIndexBytes: 192, cook: options)
    Swag.require(scene.meshes.count == 2 and result.count == 2)
    Swag.require(result[0].placements[0].mesh == result[1].placements[0].mesh)
}

// A single mesh can need more than one primitive record. Check the exact
// index after cooking and ignore disk limits for in-memory levels.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "materials.hlod")
    files.names.add("materials.hlod")
    var scene = texturedSquares(2, {})
    var leaves: [1] HlodCell
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    leaves[0].placements.add(StreamCellPlacement{1, Matrix4x4.createIdentity()})
    let options = CookOptions{enabled: false}
    requireError(try scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), maxIndexBytes: 199, cook: options))
    Swag.require(scene.meshes.count == 2 and not File.exists(path.toString()))
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), maxIndexBytes: 200, cook: options)
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, maxIndexBytes: 0, cook: options)
    Swag.require(scene.meshes.count == 4 and scene.meshes[3].primitives.count == 2)
}

// A block appends geometry after each header. Earlier records must survive
// buffer growth and must not contribute to the next primitive's digest.
#test
{
    var scene = texturedSquares(2, {})
    scene.meshes[0].primitives[0].texCoordSets.clear()
    let first  = ref scene.meshes[0].primitives[0]
    let second = ref scene.meshes[1].primitives[0]
    var combined, standalone: Array!{u8}
    let a      = expect appendHlodPart(first, 0, ref combined)
    let split  = combined.count
    let b      = expect appendHlodPart(second, 0, ref combined)
    let single = expect appendHlodPart(second, 0, ref standalone)
    Swag.require(split == hlodSize(a.flags, a.vertices, a.indices) and split < standalone.count)
    Swag.require(combined.count == split + standalone.count)
    Swag.require(Hash.xxHash64(combined.toSlice()[0 until split]) == a.digest)
    Swag.require(combined.toSlice()[split until combined.count] == standalone.toSlice())
    Swag.require(b.digest == single.digest and b.digest == Hash.xxHash64(standalone.toSlice()))
}

// A late failure must release the written block and the remaining geometry,
// discard the partial file and leave the caller's catalog untouched.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "partial.hlod")
    files.names.add("partial.hlod")
    var scene = texturedSquares(1, {})
    var generated: Array!{HlodOutput}
    generated.resize(3)
    var nodes: [3] HlodCell
    for ref node, index in nodes
    {
        generated[index].mesh = scene.meshes[0]
        node.origin.x         = cast(s32, index * 2)
        node.level            = 1
        node.children.add(index)
        node.placements.add(StreamCellPlacement{cast(u32, index + 1), Matrix4x4.createIdentity()})
    }

    generated[1].mesh.primitives[0].material = 1
    var descriptors: Array!{Mesh}
    requireError(try writeHlodLevel(path.toString(), 128, ref scene, nodes, ref generated, 4096, descriptors: ref descriptors))
    Swag.require(generated.isEmpty() and descriptors.isEmpty())
    Swag.require(scene.meshes.count == 1 and scene.meshes[0].primitives[0].material == 0)
    let leftovers = expect Directory.enumerateFiles(files.directory, ".tmp")
    Swag.require(leftovers.isEmpty() and not File.exists(path.toString()))
}

// The second block finishes first and the third is already in the cache.
// A read-only export must preserve block order without publishing the misses.
#test
{
    var files     = documentFiles()
    let path      = Path.combine(files.directory, "readonly.hlod")
    let reference = Path.combine(files.directory, "published.hlod")
    files.names.add("readonly.hlod")
    files.names.add("published.hlod")
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    var scene = texturedSquares(2, {})
    var leaves: [3] HlodCell
    for ref leaf, index in leaves
    {
        leaf.origin.x = cast(s32, index * 2)
        leaf.placements.add(StreamCellPlacement{0, Matrix4x4.createTranslation({cast(f32, index), 0, 0})})
    }

    leaves[0].placements.add(StreamCellPlacement{1, Matrix4x4.createIdentity()})
    discard expect scene.buildHlod(leaves[2].placements.toSlice(), ratio: 1, cook: {directory: cache})
    var stats: Cook.CacheStats
    let blocks = expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), cook: {directory: cache, onDemand: false}, cookStats: ref stats, stagingBytes: 0)
    Swag.require(stats.localHits == 1 and stats.misses == 2 and not stats.published)
    let entries = expect Directory.enumerateFiles(cache, ".swagpack")
    Swag.require(entries.count == 1)
    let leftovers = expect Directory.enumerateFiles(files.directory, ".tmp")
    Swag.require(leftovers.isEmpty())
    let mesh = expect scene.buildHlod(blocks[0].placements.toSlice(), ratio: 1, cook: {enabled: false})
    Swag.require(mesh.primitives.count == 2 and mesh.primitives[1].material == 1)
    discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: reference.toString(), cook: {directory: cache})
    let a = expect File.readAllBytes(path.toString())
    let b = expect File.readAllBytes(reference.toString())
    Swag.require(a.toSlice() == b.toSlice())
}

// A failure after staging must discard both temporary files.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "failed.hlod")
    files.names.add("failed.hlod")
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    var scene = texturedSquares(2, {})
    scene.meshes[1].primitives[0].material = 2
    var leaves: [2] HlodCell
    leaves[1].origin = {2, 0}
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    leaves[1].placements.add(StreamCellPlacement{1, Matrix4x4.createIdentity()})
    requireError(try scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), cook: {directory: cache, onDemand: false}, stagingBytes: 0))
    Swag.require(scene.meshes.count == 2 and not File.exists(path.toString()))
    let leftovers = expect Directory.enumerateFiles(files.directory, ".tmp")
    Swag.require(leftovers.isEmpty())
}

// Two encoded squares fill the first batch. The third stays in memory.
// Reusing the temporary stream for a repair must forget the previous tail.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "batches.hlod")
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    var scene = texturedSquares(1, {})
    var build: HlodBuild
    for index in 3
    {
        let placement: [1] StreamCellPlacement = [{0, Matrix4x4.createTranslation({cast(f32, index), 0, 0})}]
        expect build.addGroup(scene.meshes.count, placement)
    }

    let options = CookOptions{directory: cache, onDemand: false}
    scope
    {
        var spool = HlodSpool{destination: path.toString(), limit: 400}
        for pass in 2
        {
            if pass
            {
                spool.reset()
                scene.meshes[0].primitives[0].positions[0].y = -5
            }

            let outputs = expect build.finish(ref scene, 1, Swag.F32.Max, options, null, disk: true, spool: ref spool)
            Swag.require(spool.written > 0 and spool.pending.count > 0)
            for ref output, index in outputs
            {
                Swag.require(output.mesh.primitives.isEmpty() and
                             output.partCount == 1 and
                             output.spoolLength > 0)
                var scratch: Array!{u8}
                let payload = expect spool.payload(output.spoolOffset, output.spoolLength, ref scratch)
                let mesh    = expect HlodCook.decode(payload)
                let point   = mesh.primitives[0].positions[0]
                Swag.require(point.x == cast(f32, index) - 1 and point.y == (pass ? -5 : -1))
            }
        }
    }

    let leftovers = expect Directory.enumerateFiles(files.directory, ".tmp")
    Swag.require(leftovers.isEmpty())
}

// Direct transfer must check the geometry even when the block is never
// decoded into a mesh. Reject a broken digest and an out-of-range index
// with a matching digest, including when the first primitive was valid.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "invalid-range.hlod")
    files.names.add("invalid-range.hlod")
    var scene = texturedSquares(2, {})
    var nodes: [1] HlodCell
    nodes[0].level = 1
    nodes[0].children.add(0)
    nodes[0].placements.add(StreamCellPlacement{2, Matrix4x4.createIdentity()})
    for refresh in 2
    {
        var spool = HlodSpool{destination: path.toString(), limit: 4096}
        var blocks: Array!{HlodOutput}
        blocks.resize(1)
        blocks[0].mesh = scene.meshes[0]
        blocks[0].mesh.primitives.add(scene.meshes[1].primitives[0])
        expect spool.store(ref blocks[0])
        blocks[0].partCount = 2
        blocks[0].mesh      = {}

        var cursor: u64
        var entry:  HlodPart
        discard expect HlodCook.nextPart(spool.pending.toSlice(), ref cursor, ref entry)
        let header   = cursor
        let geometry = expect HlodCook.nextPart(spool.pending.toSlice(), ref cursor, ref entry)
        if not refresh
        {
            spool.pending[header + #sizeof(HlodPart)] ^= 1
        }
        else
        {
            Memory.copy(spool.pending.storage() + (cursor - #sizeof(u32)), ref entry.vertices, #sizeof(u32))
            entry.digest = Hash.xxHash64(geometry)
            Memory.copy(spool.pending.storage() + header, ref entry, #sizeof(HlodPart))
        }

        requireError(try writeHlodLevel(path.toString(), 128, ref scene, nodes, ref blocks, 4096, spool: ref spool))
        Swag.require(not File.exists(path.toString()))
    }
}

// The local cache can reject a write after the disk cooker has released
// the mesh. Both single-block and staged exports must still be complete.
#test
{
    var files   = documentFiles()
    let blocked = Path.combine(files.directory, "not-a-directory")
    files.names.add("not-a-directory")
    discard expect File.writeAllText(blocked, "occupied")
    var leaves: [2] HlodCell
    leaves[1].origin = {2, 0}
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    leaves[0].placements.add(StreamCellPlacement{1, Matrix4x4.createIdentity()})
    leaves[1].placements.add(StreamCellPlacement{1, Matrix4x4.createIdentity()})

    let names:      [3] string = ["single.hlod", "staged.hlod", "buffered.hlod"]
    let references: [3] string = ["single-reference.hlod", "staged-reference.hlod", "buffered-reference.hlod"]
    for name, index in names
    {
        var scene     = texturedSquares(2, {})
        let cells     = leaves[0 until (index ? 2 : 1)]
        let reference = references[index]
        files.names.add(name)
        files.names.add(reference)
        let path  = Path.combine(files.directory, name)
        let other = Path.combine(files.directory, reference)
        var stats: Cook.CacheStats
        discard expect scene.buildHlodLevel(cells, 128, ratio: 1, storagePath: path.toString(), cook: {directory: blocked}, cookStats: ref stats, stagingBytes: index == 2 ? 4096 : 0)
        Swag.require(stats.misses == cells.count and not stats.published)
        discard expect scene.buildHlodLevel(cells, 128, ratio: 1, storagePath: other.toString(), cook: {enabled: false})
        let a = expect File.readAllBytes(path.toString())
        let b = expect File.readAllBytes(other.toString())
        Swag.require(a.toSlice() == b.toSlice())
    }

    let leftovers = expect Directory.enumerateFiles(files.directory, ".tmp")
    Swag.require(leftovers.isEmpty())
}

// Disk staging also applies without a cache key pass. Count each primitive
// of a repeated source before releasing a block, even across source batches.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "uncached.hlod")
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    var scene = texturedSquares(3, {})
    scene.meshes[0].primitives.add(scene.meshes[2].primitives[0])
    let placements: [3] StreamCellPlacement = [
        {0, Matrix4x4.createIdentity()},
        {1, Matrix4x4.createTranslation({4, 0, 0})},
        {0, Matrix4x4.createTranslation({8, 0, 0})}]
    var build: HlodBuild
    expect build.addGroup(scene.meshes.count, placements)
    expect build.addGroup(scene.meshes.count, placements[1 until 2])
    let owned = expect build.finish(ref scene, 1, Swag.F32.Max, {enabled: false}, null)
    Swag.require(owned[0].mesh.primitives.count == 3 and owned[1].mesh.primitives.count == 1)
    for pass in 2
    {
        let options = CookOptions{enabled: pass != 0, meshes: pass == 0, directory: cache}
        let budget  = pass ? 8192_u64 : 0_u64
        var spool   = HlodSpool{destination: path.toString(), limit: budget}
        var stats: Cook.CacheStats
        let outputs = expect build.finish(ref scene, 1, Swag.F32.Max, options, ref stats, disk: true, stagingBytes: budget, spool: ref spool)
        Swag.require(not stats.localHits and not stats.misses and not stats.published)
        Swag.require(pass ? not spool.written and spool.pending.count > 0 : spool.written > 0 and not spool.pending.count)
        for ref output, index in outputs
        {
            Swag.require(not output.remaining and output.mesh.primitives.isEmpty())
            Swag.require(not output.cachePath.count and output.partCount == owned[index].mesh.primitives.count)
            var scratch, expected: Array!{u8}
            expect HlodCook.encode(ref owned[index].mesh, ref expected)
            let bytes = expect spool.payload(output.spoolOffset, output.spoolLength, ref scratch)
            Swag.require(bytes == expected.toSlice())
        }
    }

    let leftovers = expect Directory.enumerateFiles(files.directory, ".tmp")
    Swag.require(leftovers.isEmpty())
}

// A second eviction forces an independent final pass. Keep using the cook
// cache, but remove every pack before writing the region to prove that both
// hits and rebuilt blocks were staged.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "evicted.hlod")
    files.names.add("evicted.hlod")
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    let options = CookOptions{directory: cache}
    var stats:   Cook.CacheStats
    var scene   = texturedSquares(1, {})
    var build:   HlodBuild
    var parents: [3] HlodCell
    for ref parent, index in parents
    {
        let transform = Matrix4x4.createTranslation({cast(f32, index * 4), 0, 0})
        let placements: [1] StreamCellPlacement = [{0, transform}]
        expect build.addGroup(scene.meshes.count, placements)
        parent.origin.x = cast(s32, index * 2)
        parent.level    = 1
        parent.children.add(index)
        parent.placements.add(StreamCellPlacement{cast(u32, index + 1), Matrix4x4.createIdentity()})
    }

    scope
    {
        var spool = HlodSpool{destination: path.toString(), limit: 400}
        var repair: Array!{bool}
        for pass in 2
        {
            spool.reset()
            var planned = expect build.finish(ref scene, 1, Swag.F32.Max, options, ref stats, true, 400, repair.toSlice(), ref spool)
            expect File.delete(planned[pass].cachePath.toString())
            repair.clear()
            Swag.require(not expect writeHlodLevel(path.toString(),
                                                   128,
                                                   ref scene,
                                                   parents,
                                                   ref planned,
                                                   4096,
                                                   ref repair,
                                                   spool: ref spool))
            Swag.require(repair.count == 3 and repair[pass] and not File.exists(path.toString()))
        }

        // Of the two remaining hits, one has a readable index but bad data.
        let packs = expect Directory.enumerateFiles(cache, ".swagpack")
        Swag.require(packs.count == 2)
        let damaged = packs[0].fullName
        let table   = expect Streaming.Pack.Index.load(damaged)
        var bytes   = expect File.readAllBytes(damaged)
        bytes[table.chunk(0).fileOffset] ^= 1
        discard expect File.writeAllBytes(damaged, bytes.toSlice())

        spool.reset()
        spool.standalone = true
        var blocks = expect build.finish(ref scene, 1, Swag.F32.Max, options, ref stats, true, 400, spool: ref spool)
        Swag.require(stats.localHits == 2 and stats.misses == 1 and stats.published == 2 and stats.damaged == 1)
        Swag.require(spool.written > 0 and spool.pending.count > 0)
        for ref block in blocks
        {
            Swag.require(block.mesh.primitives.isEmpty() and not block.cachePath.count)
            Swag.require(block.partCount == 1 and block.spoolLength > 0)
        }

        expect Directory.delete(cache, true)
        Swag.require(expect writeHlodLevel(path.toString(), 128, ref scene, parents, ref blocks, 4096, spool: ref spool))
    }

    let leftovers = expect Directory.enumerateFiles(files.directory, ".tmp")
    Swag.require(leftovers.isEmpty())
    let loaded = expect scene.loadHlodLevel(path.toString(), 128)
    Swag.require(loaded.count == 3)
    for ref block, index in loaded
    {
        let proxy = expect scene.buildHlod(block.placements.toSlice(), ratio: 1, cook: {enabled: false})
        Swag.require(proxy.primitives[0].positions[0].x == cast(f32, index * 4) - 1)
    }
}

// HLOD preparation reserves before decoding or emitting blocks, even when it
// does not have a writable cache. An admitted cook in another cache can defer it.
#test
{
    let scene = texturedSquares(1, {})
    let placements: [1] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}]
    const Limit = 4 * 1024 * 1024_u64
    var cache: Cook.Cache
    cache.open({cookMemoryBudget: Limit})
    var competing = cache.reserveCookMemory(Limit)
    let options = CookOptions{enabled: false, cookMemoryBudget: Limit}
    requireError(try scene.buildHlod(placements, ratio: 1, cook: options), Cook.MemoryBudgetError)
    competing = {}
    let result = expect scene.buildHlod(placements, ratio: 1, cook: options)
    Swag.require(result.primitives.count != 0 and cache.reserveCookMemory(Limit).hasValue())
}

// Cached blocks need less memory to restore than to prepare from their sources.
#test
{
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    let scene = texturedSquares(1, {})
    let placements: [1] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}]
    let cold = expect scene.buildHlod(placements, ratio: 1, cook: {directory: cache})
    var stats: Cook.CacheStats
    let restored = expect scene.buildHlod(placements, ratio: 1,
                                          cook: {directory: cache, cookMemoryBudget: 256 * 1024}, cookStats: ref stats)
    Swag.require(stats.localHits == 1 and stats.otherCookLimited == 0 and stats.published == 0)
    Swag.check(restored.primitives[0].indices.toSlice() == cold.primitives[0].indices.toSlice())
}
