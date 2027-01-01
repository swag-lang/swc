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
        random.seedU32(5417)
        for i in CpuDraws
        {
            let triangles = 1 + random.nextU32() % 200
            let first     = cast(u32, result.chunks.count)
            result.draws.add({instance: random.nextU32() % 1000, group: i % 6 == 0 ? 0 : 1 + random.nextU32() % Groups, firstChunk: first, triangles: triangles, firstIndex: random.nextU32() % 5000})
            for _ in (triangles + 63) / 64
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
        random.seedU32(7513)
        for _ in Width * Height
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
        random.seedU32(9653)
        for _ in Width * Height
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
private func runTiles(scene: *const TileScene, pass: u32, hasTexels, hasBuckets: bool,
                      masks, arguments: [..] const u32, packedBits = 0_u32, lightingGroup = 0_u32)->Array!{Array!{u8}}
{
    let drawn  = scene.drawn()
    let texels = scene.texels()
    var trial: StageTrial
    trial.addEmpty(4)
    trial.add(texels.toSlice())
    trial.add(scene.chunks.toSlice())
    trial.add(scene.draws.toSlice())
    trial.add(scene.culled.toSlice())
    trial.add(scene.blocks.toSlice())
    trial.addEmpty(cast(u64, TileScene.Width) * TileScene.Height * (packedBits ? 12 : 16))
    trial.add(masks)
    trial.addEmpty(cast(u64, TileScene.Across) * TileScene.Down * TileScene.Groups * 4)
    trial.add(arguments)
    trial.addEmpty(12)
    trial.addTexture(TileScene.Width, TileScene.Height, .Rg32Uint, drawn.toSlice())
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
                                          lightingGroup: lightingGroup,
                                          packedBits: packedBits,
                                          texels: hasTexels ? 1 : 0}
    let groups: [3] u32 = pass == 1 ? [TileScene.Across, TileScene.Down, 1] : [4, 1, 1]
    trial.run!{Shading.VisibilityTilePush}(VisibilityTiles.desc(pass).shaders, push, func(push: *Shading.VisibilityTilePush, tables: [..] const u32)
    {
        push.texels    = push.texels.exists() ? tables[1] : 0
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
    return #move trial.results
}

// The shared list contains a tile once when any recorded material covers a pixel in it.
#test
{
    var scene = TileScene.create()
    for ref draw, index in scene.draws
    {
        if draw.group == TileScene.Groups
        {
            draw.group -= 1
        }
        if draw.group != 0 and index % 3 == 0
        {
            draw.flags |= Shading.VisibilityDraw.StoredSurface
        }
    }

    var masks, arguments: Array!{u32}
    masks.resize(TileScene.Across * TileScene.Down * TileScene.Words)
    arguments.resize(TileScene.Groups * 4)
    let marked = runTiles(ref scene, 1, false, true, masks.toSlice(), arguments.toSlice(), lightingGroup: TileScene.Groups)
    func words(bytes: *const Array!{u8})->[..] const u32 => Swag.makeSlice(cast([*] const u32, bytes.toSlice().buffer), bytes.count / 4)
    let decoded = words(ref marked[6])
    let result = words(ref marked[7])
    var expected = 0_u32
    for tile in TileScene.Across * TileScene.Down
    {
        var contains = false
        for y in 8_u32
        {
            for x in 8_u32
            {
                let px = (tile % TileScene.Across) * 8 + x
                let py = (tile / TileScene.Across) * 8 + y
                if px < TileScene.Width and py < TileScene.Height
                {
                    let at = (py * TileScene.Width + px) * 4
                    if decoded[at + 3] != 0 and scene.draws[decoded[at]].flags & Shading.VisibilityDraw.StoredSurface
                    {
                        contains = true
                    }
                }
            }
        }

        let bit = 1_u32 << ((TileScene.Groups - 1) % 32)
        let markedTile = (result[tile * TileScene.Words + (TileScene.Groups - 1) / 32] & bit) != 0
        Swag.require(markedTile == contains)
        expected += contains ? 1_u32 : 0_u32
    }

    let listed = runTiles(ref scene, 2, false, true, result, arguments.toSlice(), lightingGroup: TileScene.Groups)
    let counts = words(ref listed[9])
    Swag.require(expected > 0 and counts[(TileScene.Groups - 1) * 4 + 1] == expected)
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

        const PackedBits = 8_u32     // Seven permutation bits for the 90 groups, then one face bit.
        let packed = runTiles(ref scene, 1, hasTexels, hasBuckets, words(ref cleared[7]), words(ref cleared[9]), PackedBits)
        Swag.require(Slice.equals(packed[7].toSlice(), marked[7].toSlice()))
        Swag.require(Slice.equals(packed[10].toSlice(), marked[10].toSlice()))
        let wideWords = words(ref marked[6])
        let packedWords = words(ref packed[6])
        Swag.require(wideWords.count == cast(u64, TileScene.Width) * TileScene.Height * 4)
        Swag.require(packedWords.count == cast(u64, TileScene.Width) * TileScene.Height * 3)
        for pixel in cast(u64, TileScene.Width) * TileScene.Height
        {
            let key = packedWords[pixel * 3]
            Swag.require(key >> PackedBits == wideWords[pixel * 4])
            Swag.require((key & ((1_u32 << PackedBits) - 1)) == wideWords[pixel * 4 + 3])
            Swag.require(packedWords[pixel * 3 + 1] == wideWords[pixel * 4 + 1])
            Swag.require(packedWords[pixel * 3 + 2] == wideWords[pixel * 4 + 2])
        }

        discard runTiles(ref scene, 2, hasTexels, hasBuckets, words(ref marked[7]), words(ref cleared[9]))
    }
}

// A layout checks the independent size of the lists and both decoded pixel encodings.
#test
{
    const Limit = 128_u64 * 1024 * 1024
    let uhd = VisibilityTiles.layout(3840, 2160, 258, 256, Limit)
    Swag.require(uhd.bytes == 3840_u64 * 2160 * 16 and uhd.packedBits == 0)
    Swag.require(VisibilityTiles.layout(3840, 2160, 259, 256, Limit).bytes == 0)

    let dci = VisibilityTiles.layout(4096, 2160, 242, 256, Limit)
    Swag.require(dci.bytes == 4096_u64 * 2160 * 12 and dci.packedBits == 9)
    Swag.require(VisibilityTiles.layout(4096, 2160, 243, 256, Limit).bytes == 0)
    Swag.require(VisibilityTiles.layout(4096, 2160, 242, 1_u64 << 23, Limit).bytes == dci.bytes)
    Swag.require(VisibilityTiles.layout(4096, 2160, 242, (1_u64 << 23) + 1, Limit).bytes == 0)
    Swag.require(VisibilityTiles.layout(4096, 2160, 242, 256, dci.bytes - 1).bytes == 0)
}
