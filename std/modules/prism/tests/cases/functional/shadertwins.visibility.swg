#global internal

using Core

// The frame that the classification of the visibility buffer reads: draws, buckets of instances and of clusters, and pixels.
#[Swag.NoCopy]
private struct TileScene
{
    draws:   Array!{Shading.VisibilityDraw}
    chunks:  Array!{u32}     // Draw of each chunk of the CPU draws.
    culled:  Array!{u32}
    blocks:  Array!{u32}
    first:   u32     // First chunk of the buckets.
    last:    u32     // The one after their last chunk.
    entries: u32
}

impl TileScene
{
    const Width    = 70_u32
    const Height   = 45_u32
    const Across   = 9_u32
    const Down     = 6_u32
    const CpuDraws = 40_u32
    const Buckets  = 24_u32
    const Groups   = 90_u32
    const Words    = 3_u32

    func create()->TileScene
    {
        var result: TileScene
        var random: Random.Generator
        for i in CpuDraws
        {
            let triangles = 1 + random.nextU32() % 200
            let first     = cast(u32, result.chunks.count)
            result.draws.add({instance: random.nextU32() % 1000, group: i % 6 == 0 ? 0 : 1 + random.nextU32() % Groups, firstChunk: first, triangles: triangles, firstIndex: random.nextU32() % 5000})
            for (triangles + 63) / 64
            {
                result.chunks.add(i)
            }
        }

        result.culled.resize(20000)
        for ref word in result.culled
        {
            deref word = random.nextU32() % 100000
        }

        // A group past the last one is an error of the frame, which the classification counts.
        result.first = cast(u32, result.chunks.count)
        result.last  = result.first
        for i in Buckets
        {
            let capacity  = 1 + random.nextU32() % 90
            let triangles = 1 + random.nextU32() % 150
            let isCluster = i % 3 == 0
            result.draws.add({instance: random.nextU32() % 9000,
                              group: i == 7 ? Groups + 1 : random.nextU32() % (Groups + 1),
                              firstChunk: result.last,
                              triangles: triangles,
                              firstEntry: result.entries,
                              commands: isCluster ? 9000 + random.nextU32() % 9000 : 0,
                              capacity: capacity,
                              secondList: i % 2 == 0 ? random.nextU32() % 9000 : 0,
                              firstIndex: random.nextU32() % 5000})

            // Both lists of a bucket have chunks.
            result.last    += 2 * capacity * ((triangles + 63) / 64)
            result.entries += capacity
        }

        for block in (result.entries + 63) / 64
        {
            var bucket = 0_u32
            while bucket + 1 < Buckets and result.draws[CpuDraws + bucket + 1].firstEntry <= block * 64
            {
                bucket += 1
            }

            result.blocks.add(bucket)
        }

        return result
    }

    // Returns the pixels of the visibility texture. Some name no entry.
    mtd const drawn()->Array!{u32}
    {
        var result: #returntype
        var random: Random.Generator
        for Width * Height
        {
            let kind     = random.nextU32() % 8
            let position = kind < 3 ? random.nextU32() % CpuDraws : CpuDraws + random.nextU32() % (2 * .entries + 10)
            result.add(kind == 7 ? 0_u32 : ((position + 1) << 1) | (random.nextU32() & 1))
            result.add(random.nextU32() % 300)
        }

        return result
    }

    // Returns the 64-bit visibility buffer. Some texels name the visibility texture, and others nothing.
    mtd const texels()->Array!{u32}
    {
        var result: #returntype
        var random: Random.Generator
        for Width * Height
        {
            let kind    = random.nextU32() % 8
            let chunk   = kind < 3 ? random.nextU32() % .first : random.nextU32() % .last
            let payload = (chunk << 7) | (random.nextU32() & 127)
            result.add(kind == 7 ? Shading.VisibilityCulled : payload)
            result.add(kind == 6 ? Shading.VisibilityEmpty : 1000_u32)
        }

        return result
    }
}

// Runs a pass of the classification, and returns what it wrote.
private func runTiles(scene: *const TileScene, pass: u32, hasTexels, hasBuckets: bool, masks, arguments: [..] const u32)->Array!{Array!{u8}}
{
    let drawn  = scene.drawn()
    let texels = scene.texels()
    var twins: ShaderTwins
    twins.addEmpty(4)
    twins.add(texels.toSlice())
    twins.add(scene.chunks.toSlice())
    twins.add(scene.draws.toSlice())
    twins.add(scene.culled.toSlice())
    twins.add(scene.blocks.toSlice())
    twins.addEmpty(cast(u64, TileScene.Width) * TileScene.Height * 16)
    twins.add(masks)
    twins.addEmpty(cast(u64, TileScene.Across) * TileScene.Down * TileScene.Groups * 4)
    twins.add(arguments)
    twins.addEmpty(12)
    twins.addTexture(TileScene.Width, TileScene.Height, .Rg32Uint, drawn.toSlice())
    let text = VisibilityTiles.source(pass)
    let push = Shading.VisibilityTilePush{width: TileScene.Width,
                                          height: TileScene.Height,
                                          bucketChunk: scene.first,
                                          cpuDraws: TileScene.CpuDraws,
                                          entries: scene.entries,
                                          buckets: hasBuckets ? TileScene.Buckets : 0,
                                          tilesPerRow: TileScene.Across,
                                          tiles: TileScene.Across * TileScene.Down,
                                          maskWords: TileScene.Words,
                                          groups: TileScene.Groups,
                                          texels: hasTexels ? 1 : 0}
    let groups: [3] u32 = pass == 1 ? [TileScene.Across, TileScene.Down, 1] : [4, 1, 1]
    twins.compare!{Shading.VisibilityTilePush}(VisibilityTiles.desc(cast(string, text), pass).shaders, push, func(push: *Shading.VisibilityTilePush, tables: [..] const u32)
    {
        push.texels    = push.texels != 0 ? tables[1] : 0
        push.chunks    = tables[2]
        push.draws     = tables[3]
        push.culled    = tables[4]
        push.blocks    = tables[5]
        push.decoded   = tables[6]
        push.masks     = tables[7]
        push.lists     = tables[8]
        push.arguments = tables[9]
        push.counters  = tables[10]
        push.target    = tables[11]
    }, groups)
    return #move twins.swag
}

// The three passes of the classification, for the frames of the hardware and those of the software rasterization.
#test
{
    let scene = TileScene.create()
    for frame in 4_u32
    {
        var dirty: Array!{u32}
        dirty.resize(TileScene.Across * TileScene.Down * TileScene.Words)
        dirty.fill(0xAAAA_u32)
        var drawn: Array!{u32}
        drawn.resize(TileScene.Groups * 4)
        drawn.fill(77)
        let hasTexels  = frame % 2 == 1
        let hasBuckets = frame < 2
        let cleared    = runTiles(ref scene, 0, hasTexels, hasBuckets, dirty.toSlice(), drawn.toSlice())
        func words(bytes: *const Array!{u8})->[..] const u32 => Swag.makeSlice(cast([*] const u32, bytes.toSlice().buffer), bytes.count / 4)
        let marked   = runTiles(ref scene, 1, hasTexels, hasBuckets, words(ref cleared[7]), words(ref cleared[9]))
        let counters = words(ref marked[10])
        Swag.require(counters[0] > 500 and counters[1] > 0 and counters[2] > 0, Format.toString("% resolved, % forward, % rejected", counters[0], counters[1], counters[2]))
        discard runTiles(ref scene, 2, hasTexels, hasBuckets, words(ref marked[7]), words(ref cleared[9]))
    }
}
