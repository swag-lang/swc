#global private

using Core, Core.Math

private const Width     = 96_u32
private const Height    = 64_u32
private const Capacity  = 4096_u32     // Triangles of the hardware tail.
private const Draws     = 4_u32
private const Triangles = 150_u32     // Of each draw, so of three chunks.
private const Buckets   = 3_u32
private const Instances = 4_u32

// Buffers of a run, in their order.
private enum RasterBuffer: u32
{
    Frame
    Records
    Draws
    Chunks
    Work
    Texels
    Tail
    Culled
    Dispatch
    Counters
    Vertices
    Indices
    Pages
    Materials
}

// Draws of the CPU, then a bucket of instances and two of clusters, over a view. Only the last one has a list in the mesh tail.
#[Swag.NoCopy]
private struct RasterScene
{
    vertices: Array!{f32}
    indices:  Array!{u32}
    pages:    Array!{u8}
    draws:    Array!{Shading.VisibilityDraw}
    chunks:   Array!{u32}
    culled:   Array!{u32}
    records:  Array!{Shading.DrawConstants}
}

impl RasterScene
{
    // Adds a triangle about a point of the view, which goes from -1 to 1.
    mtd addTriangle(random: *Random.Generator, size: f32, isFlat: bool)
    {
        let x = random.nextF32(-1.02, 1.02)
        let y = random.nextF32(-1.02, 1.02)
        let z = random.nextF32(-1.4, 1.4)
        var corners: [3] Shading.F32x2
        for corner in 3
        {
            // A flat one has its three corners on a line.
            let along = cast(f32, corner) * size
            corners[corner] = isFlat ? [x + along, y + along] : [x + random.nextF32(-size, size), y + random.nextF32(-size, size)]
        }

        .addCorners(random, corners, z)
    }

    // Adds a triangle from its corners on the view.
    mtd addCorners(random: *Random.Generator, corners: [3] Shading.F32x2, z: f32)
    {
        let first = cast(u32, .vertices.count / 12)
        for corner, i in corners
        {
            let depth = z + random.nextF32(-0.05, 0.05)
            let w     = 2 + depth * 0.5
            let vertex: [12] f32 = [corner.x * w, corner.y * w, depth, 0, 0, 1, random.nextF32(0, 3), random.nextF32(0, 3), 1, 0, 0, 1]
            .vertices.add(vertex)
            .indices.add(first + cast(u32, i))
        }
    }

    func create()->RasterScene
    {
        var result: RasterScene
        var random: Random.Generator
        random.seedU32(7)
        for i in Instances
        {
            let turn = cast(f32, i) * 0.03
            let grow = 1 - cast(f32, i) * 0.02
            result.records.add({model: [[grow, turn, 0, 0], [-turn, grow, 0, 0], [0, 0, grow, 0], [turn, -turn, turn, 1]]})
        }

        // Triangles of about two pixels, then of twenty, then some of each and a few larger than what a chunk draws, then flat ones.
        for draw in Draws
        {
            let firstIndex = cast(u32, result.indices.count)
            for i in Triangles
            {
                if draw == 1 and i % 40 == 1
                {
                    result.addCorners(ref random, [[-0.9, -0.5], [0.8, -0.4], [cast(f32, i) * 0.003, 0.7]], cast(f32, i) * 0.005)
                    continue
                }

                let size = draw == 0 ? 0.03_f32 : draw == 1 ? 0.4 : i % 50 == 0 ? 1.2 : i % 3 == 0 ? 0.3 : 0.05
                result.addTriangle(ref random, size, draw == 3 and i % 5 == 0)
            }

            let flags = draw == 0 ? 0_u32 : draw == 2 ? Shading.VisibilityDraw.Mirrored : Shading.VisibilityDraw.DoubleSided
            result.draws.add({instance: draw % Instances, material: draw % 2, firstChunk: cast(u32, result.chunks.count), triangles: Triangles, flags: flags, firstIndex: firstIndex})
            for _ in (Triangles + 63) / 64
            {
                result.chunks.add(draw)
            }
        }

        // A shape cut in clusters, each at some word of the chunk of the pool.
        var shape = clusterPageShape(40)
        for ref position in shape.positions
        {
            deref position = {position.x * 0.8, position.y * 0.6 - 0.5, position.z * 0.8}
        }

        let streams = GeometryStreams.build(ref shape)
        let view    = streams.view(shape.indices.toSlice())
        let split   = splitClusterPages(geometryHead(ref shape, streams), view, ClusterGrid.of(view, 0))
        let count   = cast(u32, split.pages.count)
        result.pages.resize(cast(u64, ClusterPagePool.PageUnit) * 4)

        // A list has its slots, its arguments, and the same for the second list. The first list of the instances also overflows.
        result.culled.resize(64 + count * 16)
        result.culled[0] = 5
        result.culled[1] = 1
        result.culled[2] = count
        result.culled[3] = 2
        for i in 8_u64
        {
            result.culled[8 + i] = cast(u32, i % Instances)
        }

        let slots     = 64_u32
        let arguments = slots + count
        let second    = arguments + count * 5
        for page, i in split.pages
        {
            let at = result.pages.count / 4
            result.pages.add(page.toSlice())
            padClusterPage(ref result.pages)
            result.culled[slots + i] = cast(u32, i) % Instances
            let command: [5] u32 = [cast(u32, split.indices[i].count), 1, 0, Shading.cornerAddressOf(cast(u32, at)), slots + cast(u32, i)]
            for word, j in command
            {
                result.culled[arguments + i * 5 + j] = word
            }
        }

        result.pages.resize(result.pages.count + 8)

        // The clusters of the second list, by their places in the first one.
        for place, i in [3_u32, 1]
        {
            result.culled[second + i * 5 + 4] = place
        }

        var chunk = cast(u32, result.chunks.count)
        const Both = Shading.VisibilityDraw.Software | Shading.VisibilityDraw.Second
        result.draws.add({instance: 8, firstChunk: chunk, triangles: Triangles, flags: Both | Shading.VisibilityDraw.DoubleSided, live: 0, capacity: 4, secondLive: 1, secondList: 12})
        chunk += 2 * 4 * 3
        for isMeshed in [0_u32, 1]
        {
            let largest = cast(u32, MeshPageCook.ClusterTriangles)
            result.draws.add({instance: slots, material: 1, firstChunk: chunk, triangles: largest, flags: Both, commands: arguments, live: 2, capacity: count, secondLive: 3, secondList: second, meshTail: isMeshed})
            chunk += count * ((largest + 63) / 64)
        }

        return result
    }

    // Returns the words of a tail, which the clearing prepares, for one kind of buckets.
    mtd const startTail(tail, dispatch: *Array!{u32}, isSecond: bool, kind: u32)
    {
        let first = Shading.VisibilityTailHeader + Capacity + kind * (Buckets + 1)
        tail.resize(Shading.VisibilityTailHeader + Capacity + 2 * (Buckets + 1) + 4 + 6 * .draws.back().capacity)
        tail.fill(0)
        dispatch.resize(8)
        dispatch.fill(1)
        tail[1] = 1
        tail[5] = 1
        var total = 0_u32
        for i in Buckets
        {
            let bucket = ref .draws[Draws + i]
            tail[first + i] = total
            total += Math.min(.culled[isSecond ? bucket.secondLive : bucket.live], bucket.capacity) * bucket.entryGroups()
        }

        tail[first + Buckets] = total
        dispatch[kind * 4]    = total
    }
}

// Returns the texels of a mask with soft edges.
private func maskTexels()->Array!{u8}
{
    var result: #returntype
    var random: Random.Generator
    for _ in 16 * 16
    {
        let texel: [4] u8 = [255, 255, 255, cast(u8, random.nextU32() & 255)]
        result.add(texel)
    }

    return result
}

private func wordsOf(bytes: *const Array!{u8})->[..] const u32 => Swag.makeSlice(cast([*] const u32, bytes.toSlice().buffer), bytes.count / 4)

// Returns the words of a tail, whose triangles and clusters are in any order, in one order.
private func sortedTail(bytes: *const Array!{u8}, kind: u32)->Array!{u32}
{
    var result: Array!{u32}
    result.add(wordsOf(bytes))
    let first = cast(u64, Shading.VisibilityTailHeader)
    let count = cast(u64, result[kind * 4] / 3)
    let start = kind == 0 ? first : first + Capacity - count
    Slice.sort(result.toSlice()[start until start + count])
    let list     = first + Capacity + 2 * (Buckets + 1)
    let clusters = cast(u64, result[list + 3])
    let room     = (result.count - list - 4) / 6
    let commands = cast([*] [5] u32, cast(*void, ref result.toSlice()[list + 4]))
    Slice.sort(Swag.makeSlice(commands, clusters), func(a, b) => a[3] <=> b[3])
    Slice.sort(result.toSlice()[list + 4 + room * 5 until list + 4 + room * 5 + clusters])
    return result
}

// Returns the buffers that the passes read, in the order of [[RasterBuffer]].
private func rasterTrial(scene: *const RasterScene, tail, dispatch: [..] const u32)->StageTrial
{
    var frame: Shading.FrameConstants
    frame.viewProjection = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0.5], [0, 0, 0, 2]]
    frame.viewport       = [Width, Height, 0, -0.5]

    // The second material has a map for its opacity too, and moves the first one.
    var materials: [2] Shading.MaterialConstants
    for ref material in materials
    {
        material.baseColor  = [1, 1, 1, 0.9]
        material.dielectric = [1.5, 1, 0.4, 0]
        for i in 20
        {
            material.mappings[i * 2]     = [1, 0, 0, 0]
            material.mappings[i * 2 + 1] = [0, 1, 0, 0]
        }
    }

    materials[1].mappings[0]  = [0.7, 0.2, 0.3, 0]
    materials[1].mappings[1]  = [-0.2, 0.7, 0.1, 0]
    materials[1].dielectric.z = 0.2
    var work, texels: Array!{u32}
    for i in scene.chunks.count
    {
        work.add(cast(u32, i))
    }

    for _ in Width * Height * 2
    {
        texels.add(Shading.VisibilityEmpty)
    }

    var trial: StageTrial
    trial.add([frame])
    trial.add(scene.records.toSlice())
    trial.add(scene.draws.toSlice())
    trial.add(scene.chunks.toSlice())
    trial.add(work.toSlice())
    trial.add(texels.toSlice())
    trial.add(tail)
    trial.add(scene.culled.toSlice())
    trial.add(dispatch)
    trial.addEmpty(64)
    trial.add(scene.vertices.toSlice())
    trial.add(scene.indices.toSlice())
    trial.add(scene.pages.toSlice())
    trial.add(materials)
    let mask = maskTexels()
    trial.addTexture(16, 16, .Rgba8, mask.toSlice())

    // The descriptors in the draws and in the materials.
    const DrawWords     = cast(u32, #sizeof(Shading.VisibilityDraw) / 4)
    const MaterialWords = cast(u32, #sizeof(Shading.MaterialConstants) / 4)
    const MapsWord      = cast(u32, #offsetof(Shading.MaterialConstants.maps) / 4)
    const Mask          = cast(u32, RasterBuffer.Materials) + 1
    for draw, i in scene.draws
    {
        let first = cast(u32, i) * DrawWords
        trial.links.add({cast(u32, RasterBuffer.Draws), first + 2, cast(u32, draw.commands != 0 ? RasterBuffer.Pages : RasterBuffer.Vertices)})
        trial.links.add({cast(u32, RasterBuffer.Draws), first + 3, cast(u32, RasterBuffer.Indices)})
    }

    for place in [MapsWord, MaterialWords + MapsWord, MaterialWords + MapsWord + 2 * cast(u32, Shading.SurfaceMap.Opacity)]
    {
        trial.links.add({cast(u32, RasterBuffer.Materials), place, Mask})
        trial.links.add({cast(u32, RasterBuffer.Materials), place + 1, Mask + 1})
    }

    return trial
}

// What a run rasterizes: the chunks of the CPU draws, the first lists of the buckets or their second ones.
private func rasterize(scene: *const RasterScene, kind, bucketDispatch, smallPixels: u32)->[8] u32
{
    var tail, dispatch: Array!{u32}
    scene.startTail(ref tail, ref dispatch, bucketDispatch == 2, kind)
    var trial = rasterTrial(scene, tail.toSlice(), dispatch.toSlice())
                    (1 << cast(u32, RasterBuffer.Tail)) |
                    (1 << cast(u32, RasterBuffer.Counters))

    let index = kind == 0 ? 1_u32 : 3
    let count = bucketDispatch == 0 ? cast(u32, scene.chunks.count) : dispatch[kind * 4]
    let push  = Shading.VisibilityRasterPush{width: Width,
                                             height: Height,
                                             workCount: count,
                                             rowGroups: count,
                                             smallPixels: smallPixels,
                                             culledIds: Draws,
                                             buckets: Buckets,
                                             tailCapacity: Capacity,
                                             bucketDispatch: bucketDispatch,
                                             countedMaterial: Swag.U32.Max}
    trial.run!{Shading.VisibilityRasterPush}(VisibilityRaster.computeDesc(index).shaders, push, func(push: *Shading.VisibilityRasterPush, tables: [..] const u32)
    {
        push.frameRecord   = tables[cast(u32, RasterBuffer.Frame)]
        push.drawTable     = tables[cast(u32, RasterBuffer.Records)]
        push.draws         = tables[cast(u32, RasterBuffer.Draws)]
        push.chunks        = tables[cast(u32, RasterBuffer.Chunks)]
        push.work          = tables[cast(u32, RasterBuffer.Work)]
        push.texels        = tables[cast(u32, RasterBuffer.Texels)]
        push.tail          = tables[cast(u32, RasterBuffer.Tail)]
        push.culled        = tables[cast(u32, RasterBuffer.Culled)]
        push.dispatch      = tables[cast(u32, RasterBuffer.Dispatch)]
        push.counters      = tables[cast(u32, RasterBuffer.Counters)]
        push.materialTable = tables[cast(u32, RasterBuffer.Materials)]
    }, [count, 1, 1])

    let counts = wordsOf(ref trial.results[cast(u32, RasterBuffer.Counters)])
    var result: [8] u32
    for i in 16_u32
    {
        if i / 8 == kind
        {
            result[i % 8] = counts[i]
        }
        else
        {
            Swag.require(counts[i] == 0)
        }
    }

    return result
}

// CPU draws and both GPU lists share the memory ceiling of the hardware tail.
#test
{
    var raster: Prism.VisibilityRaster
    raster.beginFrame(true)
    let tail  = cast(u32, Prism.VisibilityRaster.MaxTailTriangles)
    let chunk = Prism.VisibilityRaster.ChunkTriangles
    discard raster.addChunks(0, 1, tail - 2 * chunk, true, false)
    Swag.require(not raster.fitsTail(2 * chunk + 1))
    Swag.require(raster.addBucketChunks(1, 2, false, true) == Swag.U32.Max)
    Swag.require(raster.addBucketChunks(1, 1, false, true) != Swag.U32.Max)
    Swag.require(not raster.fitsTail(1))
}

// Rasterizes the chunks of the CPU draws, opaque then masked, from the chunks that all go to the hardware to the ones that all stay.
#test
{
    let scene = RasterScene.create()
    for kind in 2_u32
    {
        let none  = rasterize(ref scene, kind, 0, 0)
        let usual = rasterize(ref scene, kind, 0, 32)
        let all   = rasterize(ref scene, kind, 0, 1 << 20)
        Swag.require(none[0] == 0 and none[1] != 0 and none[2] == 0)
        Swag.require(usual[0] != 0 and
                     usual[1] != 0 and
                     usual[2] != 0 and
                     usual[3] != 0 and
                     usual[4] != 0 and
                     usual[5] != 0)
        Swag.require(all[1] == 0 and all[2] > usual[2] and all[6] != 0)
    }
}

// Rasterizes the instances and the clusters of the buckets, of both lists.
#test
{
    let scene = RasterScene.create()
    for kind in 2_u32
    {
        for list in 1_u32 to 2
        {
            let usual = rasterize(ref scene, kind, list, 1)
            let all   = rasterize(ref scene, kind, list, 1 << 20)
            Swag.require((list == 2 or usual[0] != 0) and usual[1] != 0 and usual[7] != 0 and usual[7] < usual[1])
            Swag.require(all[0] == usual[0] + usual[1] and all[7] == 0)
        }
    }
}

// Clears the buffers and lays out the buckets, for both phases of occlusion.
#test
{
    let scene = RasterScene.create()
    var draws: Array!{Shading.VisibilityDraw}
    draws.add(scene.draws.toSlice())

    // A masked bucket of clusters, then one that only its second list draws in software.
    draws[Draws + 1].flags |= Shading.VisibilityDraw.Masked
    draws[Draws + 2].flags = Shading.VisibilityDraw.Second
    for phase in 1_u32 to 2
    {
        for isCounted in [false, true]
        {
            var words: Array!{u32}
            words.resize(5000)
            words.fill(77)
            var trial: StageTrial
            trial.add(draws.toSlice())
            trial.add(scene.culled.toSlice())
            trial.add(words.toSlice())
            trial.add(words.toSlice()[0 until 2 * 200])
            trial.add(words.toSlice()[0 until 8])
            trial.add(words.toSlice()[0 until 16])
            let push = Shading.VisibilityRasterPush{width: 20, height: 9, rowGroups: 2, culledIds: Draws, buckets: Buckets, tailCapacity: Capacity, bucketDispatch: phase == 2 ? 2 : 0, counters: isCounted ? 1 : 0}
            trial.run!{Shading.VisibilityRasterPush}(VisibilityRaster.computeDesc(0).shaders, push, func(push: *Shading.VisibilityRasterPush, tables: [..] const u32)
            {
                push.draws    = tables[0]
                push.culled   = tables[1]
                push.tail     = tables[2]
                push.texels   = tables[3]
                push.dispatch = tables[4]
                push.counters = push.counters != 0 ? tables[5] : 0
            }, [2, 2, 1])

            let dispatch = wordsOf(ref trial.results[4])
            Swag.require(dispatch[0] != 0 and dispatch[4] != 0)
        }
    }
}

// Merges the surfaces of the visibility pass.
#test
{
    var random: Random.Generator
    let scene = RasterScene.create()
    var draws:  Array!{Shading.VisibilityDraw}
    draws.add(scene.draws.toSlice())
    draws[1].group = 2
    draws[2].group = 2
    var drawn, texels: Array!{u32}
    var depths:        Array!{f32}
    for _ in Width * Height
    {
        // Names nothing, a draw or an instance culled on the GPU. The triangle can be in the next draw of a run.
        let name = random.nextU32() % 8
        drawn.add(name << 1 | (random.nextU32() & 1))
        drawn.add(random.nextU32() % (3 * Triangles))
        let depth = cast(f32, random.nextU32() % 6) / 8
        depths.add(cast(f32, random.nextU32() % 6) / 8)
        texels.add(random.nextU32() % 1000)
        texels.add(random.nextU32() % 4 == 0 ? Shading.VisibilityEmpty : cast #bit (u32, depth))
    }

    var trial: StageTrial
    trial.add(draws.toSlice())
    trial.add(texels.toSlice())
    trial.addTexture(Width, Height, .Rg32Uint, drawn.toSlice())
    trial.addTexture(Width, Height, .R32Float, depths.toSlice())
    trial.run!{Shading.VisibilityRasterPush}(VisibilityRaster.computeDesc(2).shaders, {width: Width, height: Height, culledIds: Draws}, func(push: *Shading.VisibilityRasterPush, tables: [..] const u32)
    {
        push.draws  = tables[0]
        push.texels = tables[1]
        push.target = tables[2]
        push.depth  = tables[3]
    }, [(Width + 63) / 64, Height, 1])
}

// Draws a tail with triangles of the CPU draws, of the instances of both lists and of the clusters, opaque then masked.
#test
{
    let scene = RasterScene.create()
    var tail, dispatch: Array!{u32}
    scene.startTail(ref tail, ref dispatch, false, 0)
    let first    = cast(u32, scene.chunks.count)
    let last     = scene.draws[Draws + 2].firstChunk
    var count    = 0_u32
    let clusters = ref scene.draws[Draws + 1]
    for chunk in last where chunk < first or chunk % 5 != 4
    {
        var triangles = 20_u32
        if chunk >= clusters.firstChunk
        {
            // A cluster has as many chunks as the largest one, which few fill.
            let relative = chunk - clusters.firstChunk
            let command  = clusters.commands + relative / clusters.entryChunks() * 5
            triangles = relative % clusters.entryChunks() != 0 ? 0_u32 : Math.min(triangles, scene.culled[command] / 3)
        }

        for local in triangles
        {
            let entry = chunk * Shading.VisibilityChunkTriangles + local
            tail[Shading.VisibilityTailHeader + count] = entry
            tail[Shading.VisibilityTailHeader + Capacity - 1 - count] = entry
            count += 1
        }
    }

    Swag.require(count > 300 and count * 2 <= Capacity)
    for index in 2_u32
    {
        var trial  = rasterTrial(ref scene, tail.toSlice(), dispatch.toSlice())
        let push = Shading.VisibilityTailPush{culledIds: Draws, buckets: Buckets, bucketChunk: first, entries: 4 + 2 * scene.draws[Draws + 1].capacity, capacity: Capacity}
        trial.draw!{Shading.VisibilityTailPush}({desc: VisibilityRaster.tailDesc(index), vertices: count * 3, width: Width, height: Height}, push, func(push: *Shading.VisibilityTailPush, tables: [..] const u32)
        {
            push.frame         = tables[cast(u32, RasterBuffer.Frame)]
            push.drawTable     = tables[cast(u32, RasterBuffer.Records)]
            push.draws         = tables[cast(u32, RasterBuffer.Draws)]
            push.chunks        = tables[cast(u32, RasterBuffer.Chunks)]
            push.tail          = tables[cast(u32, RasterBuffer.Tail)]
            push.culled        = tables[cast(u32, RasterBuffer.Culled)]
            push.materialTable = tables[cast(u32, RasterBuffer.Materials)]
        })
    }
}
