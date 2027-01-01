#global private

using Core, Core.Math

// Decodes every vertex and every corner of the pages of a shape as the CPU does.
#test
{
    var shape   = clusterPageShape(24)
    let streams = GeometryStreams.build(ref shape)
    let view    = streams.view(shape.indices.toSlice())
    let split   = splitClusterPages(geometryHead(ref shape, streams), view, ClusterGrid.of(view, 0))
    for page in split.pages.toSlice()[0 until 3]
    {
        // The page starts past the first unit of its chunk, with narrow then with wide indices.
        for isWide in [false, true]
        {
            const First = 3 * ClusterPagePool.PageUnit
            let geometry = expect ClusterPage.decode(page.toSlice())
            let vertices = cast(u32, geometry.vertices.count)
            let corners  = cast(u32, geometry.indices.count)
            let widened  = ClusterPage.widened(page.toSlice())
            var bytes: Array!{u8}
            bytes.resize(First * 4)
            bytes.add(isWide ? widened.toSlice() : page.toSlice())
            bytes.resize(bytes.count + 8)
            var trial: StageTrial
            trial.add(bytes.toSlice())
            trial.addEmpty(cast(u64, vertices * PageVertexWords + corners * PageCornerWords) * 4)
            let count = Math.max(vertices, corners)
            trial.run!{PageDecodeConstants}(pageDecodeShaders(), {page: First, count: count}, func(push: *PageDecodeConstants, tables: [..] const u32)
            {
                push.pages  = tables[0]
                push.output = tables[1]
            }, [(count + 63) / 64, 1, 1])

            let floats = cast([*] const f32, trial.results[1].toSlice().buffer)
            let words  = cast([*] const u32, trial.results[1].toSlice().buffer)
            for vertex, i in geometry.vertices
            {
                let at     = i * PageVertexWords
                let normal = Vector3{floats[at + 3], floats[at + 4], floats[at + 5]}
                Swag.require(floats[at] == vertex.position.x and
                             floats[at + 1] == vertex.position.y and
                             floats[at + 2] == vertex.position.z)
                Swag.require(floats[at + 6] == vertex.texCoord.x and
                             floats[at + 7] == vertex.texCoord.y and
                             floats[at + 11] == vertex.tangent.w)
                Swag.require((normal - vertex.normal).length() < 1e-6)
                for extra in 6_u64
                {
                    Swag.require(floats[at + 12 + extra] == geometry.extras[i * 6 + extra])
                }
            }

            for index, i in geometry.indices
            {
                let at    = vertices * PageVertexWords + i * PageCornerWords
                let place = geometry.vertices[index].position
                Swag.require(words[at] == index and
                             floats[at + 1] == place.x and
                             floats[at + 2] == place.y and
                             floats[at + 3] == place.z)
            }
        }
    }
}

// Marks the pages that the surfaces of a frame read, over the marks of an earlier pass.
#test
{
    for isOrthographic in [false, true]
    {
        var scene = ScreenScene.create(isOrthographic)
        var pages = LightPages.create(ref scene.view)
        var marks: Array!{u32}
        marks.resize(LightPages.MarkWords)
        marks.fill(0)
        marks[5] = 0xF0
        var trial: StageTrial
        trial.add(pages.texels.toSlice())
        trial.add(marks.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.depth.toSlice())
        let push = Shading.VirtualMarkPush{size: [ScreenScene.Width, ScreenScene.Height], samples: 1, toWorld: scene.view.inverseViewProjection}
        trial.run!{Shading.VirtualMarkPush}(VirtualShadowMaps.markShaders(), push, func(push: *Shading.VirtualMarkPush, tables: [..] const u32)
        {
            push.lights  = tables[0]
            push.marks   = tables[1]
            push.depth   = tables[2]
            push.sampler = tables[3]
        }, [ScreenScene.Width / 8, ScreenScene.Height / 8, 1])

        // Each light marks pages of several levels.
        let words = cast([*] const u32, trial.results[1].toSlice().buffer)
        for light in LightPages.Lights
        {
            var levels: u32
            for level in LightPages.Levels[light]
            {
                var count: u32
                for word in 512_u32
                {
                    count += Swag.countOnes(words[(light * 16 + level) * 512 + word])
                }

                levels += count > 3 ? 1 : 0
            }

            Swag.require(levels >= 2, Format.toString("light % marks % levels", light, levels))
        }
    }
}

// Even large classic runs use one command. A larger device can
// schedule more full pages without abandoning per-page selection.
#test
{
    let run = ShadowClusterBucket{capacity: 100000, count: 13, arguments: 12}
    let words = run.binWords()
    Swag.require(words == 200005)
    Swag.require(shadowBinPages(words * 2, words, 8) == 2)
    Swag.require(shadowBinPages(words * 9, words, 8) == 8)
    Swag.require(shadowBinPages(words / 2, words, 8) == 1)
    Swag.require(shadowBinPages(words, 0, 8) == 8)
    Swag.require(shadowBinPages(words, words, 0) == 0)
}

private const Instances   = 64_u32
private const Buckets     = 5_u32
private const BucketRoom  = 40_u32     // More than the 32 tests that stay in a register.
private const FullSlots   = 5_u32
private const EmptySlot   = 2_u32
private const Slots       = FullSlots + 2
private const Keys        = 3_u32
private const Filters     = 2_u32
private const Movings     = 70_u32     // More than a workgroup.
private const Runs        = 4_u32
private const RunRoom     = 90_u32
private const SlotOutput  = (Keys + Filters + Buckets + Runs + Movings) * 5
private const BinnedDraws = 4 + RunRoom * 5
private const BinnedPages = 4 + RunRoom
private const SlotStride  = SlotOutput + BinnedDraws + BinnedPages
private const PoolFirst   = Slots * SlotStride

// The lists that the invocations of a slot fill are in any order: this sorts them, and gives each run of instances of the pool the place
// of its bucket.
private func sortLists(bytes: *Array!{u8})
{
    let words = Swag.makeSlice(cast([*] u32, bytes.toSlice().buffer), bytes.count / 4)
    for slot in Slots
    {
        let output  = slot * SlotStride
        let buckets = output + (slot < FullSlots ? (Keys + Filters) * 5 : 0)
        for bucket in Buckets
        {
            let draw = cast(u64, buckets + bucket * 5)
            let kept = words[draw + 1]
            if kept != 0
            {
                let first = cast(u64, words[draw + 4])
                Slice.sort(words[first until first + kept])
                words[draw + 4] = words[first]
            }
        }

        if slot < FullSlots
        {
            let draws = cast(u64, output + SlotOutput)
            let count = words[draws + 3]
            let first = cast([*] Shading.IndexedDraw, cast(*void, ref words[draws + 4]))
            Slice.sort(Swag.makeSlice(first, count), func(a, b) => a.instance <=> b.instance)
            let pages = draws + BinnedDraws
            Slice.sort(words[pages + 4 until pages + 4 + words[pages + 3]])
        }
    }

    // The runs of the pool are in any order too.
    Slice.sort(words[PoolFirst until words.count])
}

// Keeps the casters of each page slot that reach its page: those of the CPU, those that the culling kept, and the clusters of the cut.
#test
{
    var random: Random.Generator
    random.seedU32(31)

    // The boxes and the transforms of the instances. One has no box.
    var boxes, models, records: Array!{f32}
    for instance in Instances
    {
        let x    = random.nextF32(-6, 6)
        let y    = random.nextF32(-6, 6)
        let half = random.nextF32(0.05, 0.8)
        boxes.add([x, y, random.nextF32(-3, 3), 0, instance == 9 ? -1 : half, half * 0.7, half, 0])
        let model: [Shading.DrawRecordVectors * 4] f32 = [0.4, 0.1, 0, 0, -0.1, 0.4, 0, 0, 0, 0.05, 0.3, 0, x, y, 0, 1]
        models.add(model)
    }

    // Pages of a level: the same axes, moved.
    var stateBytes: Array!{u8}
    stateBytes.resize(#sizeof(Shading.VirtualState))
    stateBytes.fill(0)
    let state = cast(*Shading.VirtualState, cast(*void, stateBytes.toSlice().buffer))
    records.resize(cast(u64, Slots) * Shading.SlotRecordWords)
    for slot in Slots
    {
        let record = cast(u64, slot) * Shading.SlotRecordWords
        let across = cast(f32, slot % 3)
        records[record]      = 0.45
        records[record + 1]  = -0.05
        records[record + 4]  = 0.06
        records[record + 5]  = 0.5
        records[record + 8]  = 0.1
        records[record + 9]  = 0.12
        records[record + 12] = (across - 1) * 2
        records[record + 13] = cast(f32, slot / 3) - 0.5
        if slot != EmptySlot
        {
            state.slots[slot] = {slot + 3, 1 | (slot >= FullSlots ? Shading.MovingSlot : 0), [cast(s32, slot), 2]}
        }
    }

    // What the culling kept for the view: the draws of the buckets, then their lists.
    var culled: Array!{u32}
    for bucket in Buckets
    {
        let count = bucket == 1 ? 0 : bucket == 3 ? BucketRoom : 1 + random.nextU32() % 19
        culled.add([30 + bucket, count, bucket * 100, bucket, 0])
    }

    for _ in Buckets * BucketRoom
    {
        culled.add(random.nextU32() % Instances)
    }

    // The clusters of the cut: the number of each run, the instances of each, then its draws. The draws of the last one name pages.
    var shape   = clusterPageShape(24)
    let streams = GeometryStreams.build(ref shape)
    let view    = streams.view(shape.indices.toSlice())
    let split   = splitClusterPages(geometryHead(ref shape, streams), view, ClusterGrid.of(view, 0))
    var chunk:  Array!{u8}
    var starts: Array!{u32}
    for page in split.pages
    {
        starts.add(cast(u32, chunk.count / 4))
        chunk.add(page.toSlice())
        padClusterPage(ref chunk)
    }

    var cut: Array!{u32}
    cut.add([80_u32, 1, 85, RunRoom + 10])
    let listsAt = cast(u32, cut.count)
    for _ in Runs * RunRoom
    {
        cut.add(random.nextU32() % Instances)
    }

    let drawsAt = cast(u32, cut.count)
    for i in Runs * RunRoom
    {
        let page = i < 3 * RunRoom ? i : Shading.cornerAddressOf(starts[i % starts.count])
        let shared = i / RunRoom == 2     // The draws of the third run take the same indices.
        cut.add([shared ? 90 : 90 + i, 1, shared ? 12 : i * 3, shared ? 0 : page, i % RunRoom])
    }

    // One command that draws all of them.
    let commandAt = cast(u32, cut.count)
    cut.add([90_u32, cut[2], 12, 0, 0])

    // The table.
    var table, templates, runs, jobs: Array!{u32}
    for _ in Keys + Filters + Movings
    {
        let x = random.nextF32(-6, 6)
        let y = random.nextF32(-6, 6)
        let h = random.nextF32(0.1, 0.9)
        addRecord(ref templates, Shading.CasterTemplate{draw: {random.nextU32() % 300, 1, 6, 7, 8}, center: [x, y, 0.5], extent: [random.nextU32() % 10 == 0 ? -1 : h, h, h]})
    }

    for run in Runs
    {
        addRecord(ref runs, Shading.CutRun{run, RunRoom, listsAt + run * RunRoom, run >= 2 ? 1 : 0, run == 1 ? drawsAt + run * RunRoom * 5 : Shading.NoDraw})
        if run >= 2
        {
            addRecord(ref jobs, Shading.BinJob{firstSlot: 0, slotCount: FullSlots, count: run, capacity: RunRoom, instances: listsAt + run * RunRoom, arguments: drawsAt + run * RunRoom * 5, chunk: Shading.NoDraw, offset: run == 2 ? 0 : BinnedDraws})
        }
    }

    let slotsAt     = cast(u32, #sizeof(Shading.SlotTable) / 4) + Buckets
    let templatesAt = slotsAt + Slots * cast(u32, #sizeof(Shading.SlotCasters) / 4)
    let runsAt      = templatesAt + cast(u32, templates.count)
    let jobsAt      = runsAt + cast(u32, runs.count)
    addRecord(ref table, Shading.SlotTable{Slots, Buckets, PoolFirst, Slots * Buckets * BucketRoom, templatesAt, runsAt, jobsAt})
    for bucket in Buckets
    {
        table.add(Buckets * 5 + bucket * BucketRoom)
    }

    for slot in Slots
    {
        let output = slot * SlotStride
        let isFull = slot < FullSlots
        addRecord(ref table,
                  Shading.SlotCasters{keys: 0,
                                      keyCount: isFull ? Keys : 0,
                                      filters: Keys,
                                      filterCount: isFull ? Filters : 0,
                                      arguments: isFull ? 0 : Shading.NoDraw,
                                      runCount: isFull ? Runs : 0,
                                      output: output,
                                      moving: Keys + Filters,
                                      movingCount: Movings,
                                      movingOutput: output + (isFull ? Keys + Filters + Buckets + Runs : Buckets) * 5,
                                      slotCount: FullSlots,
                                      bins: isFull ? output + SlotOutput : 0})
    }

    table.add(templates.toSlice())
    table.add(runs.toSlice())
    table.add(jobs.toSlice())

    // The paged boxes, then the only command of a run, list the same draws.
    var reference: Array!{u8}
    for way in 3
    {
        let paged = way == 1
        if way == 2
        {
            table[jobsAt + cast(u32, #offsetof(Shading.BinJob.count) / 4)]     = commandAt + 1
            table[jobsAt + cast(u32, #offsetof(Shading.BinJob.arguments) / 4)] = commandAt
        }

        var trial: StageTrial
        trial.add(stateBytes.toSlice())
        trial.add(table.toSlice())
        trial.add(records.toSlice())
        trial.addEmpty(cast(u64, PoolFirst + Slots * Buckets * BucketRoom) * 4)
        trial.add(culled.toSlice())
        if paged
        {
            const Directory: [6] u32 = [5, 0, 0, 0, 0, 0]
            trial.add(Directory)
        }
        else
        {
            trial.add(boxes.toSlice())
        }

        trial.add(cut.toSlice())
        trial.add(chunk.toSlice())
        trial.add(models.toSlice())
        if paged
        {
            trial.add(boxes.toSlice()[0 until 32 * 8])
            trial.add(boxes.toSlice()[32 * 8 until boxes.count])
            trial.links.add({5, 4, 9})
            trial.links.add({5, 5, 10})
        }

        trial.links.add({1, cast(u32, #offsetof(Shading.SlotTable.models) / 4), 8})
        trial.links.add({1, jobsAt + cast(u32, (#sizeof(Shading.BinJob) + #offsetof(Shading.BinJob.chunk)) / 4), 7})
        trial.run!{Shading.VirtualCullPush}(VirtualShadowMaps.pageDesc(6).shaders, {}, func|paged|(push: *Shading.VirtualCullPush, tables: [..] const u32)
        {
            push.state   = tables[0]
            push.table   = tables[1]
            push.records = tables[2]
            push.draws   = tables[3]
            push.culled  = tables[4]
            push.boxes   = tables[5] | (paged ? Shading.PagedDrawRecords : 0)
            push.cut     = tables[6]
        }, [Slots + 2, 1, 1])

        // Every way keeps some casters and leaves some out.
        let after = cast(*const Shading.VirtualState, cast(*const void, trial.results[0].toSlice().buffer))
        Swag.require(after.counters.drawingSlots == Slots - 1)
        Swag.require(after.counters.casterDraws > 200 and
                     after.counters.casterDraws < after.counters.viewDraws * 3 / 4,
                     Format.toString("% casters drawn for %", after.counters.casterDraws, after.counters.viewDraws))
        Swag.require(after.counters.short == 0 and after.counters.poolUsed > 10)
        let draws = cast([*] const u32, trial.results[3].toSlice().buffer)
        if way == 2
        {
            // Compare the compact (instance, offset) pairs against each
            // original indexed command, independent of workgroup order.
            let expected = cast([*] const u32, reference.toSlice().buffer)
            for slot in FullSlots
            {
                let at = slot * SlotStride + SlotOutput
                let count = draws[at + 1]
                Swag.require(count == expected[at + 3] and draws[at] == 90 and draws[at + 2] == 12 and draws[at + 4] == 0)
                var before, afterPairs: Array!{u64}
                for i in count
                {
                    let source = listsAt + RunRoom * 2 + expected[at + 4 + i * 5 + 4]
                    before.add((cast(u64, cut[source]) << 32) | cut[source + RunRoom])
                    afterPairs.add((cast(u64, draws[at + 5 + i]) << 32) | draws[at + 5 + i + RunRoom])
                }

                Slice.sort(before.toSlice())
                Slice.sort(afterPairs.toSlice())
                Swag.require(Slice.equals(before.toSlice(), afterPairs.toSlice()))
            }

            continue
        }

        for list in [0_u32, BinnedDraws]
        {
            var kept: u32
            for slot in FullSlots
            {
                let count = draws[slot * SlotStride + SlotOutput + list + 3]
                Swag.require(slot != EmptySlot or count == 0)
                kept += count
            }

            Swag.require(kept > 20 and kept < RunRoom * 3, Format.toString("a job keeps % draws", kept))
        }

        sortLists(ref trial.results[3])
        if way != 0
        {
            Swag.require(Slice.equals(reference.toSlice(), trial.results[3].toSlice()))
        }
        else
        {
            reference.add(trial.results[3].toSlice())
        }
    }
}

private func addRecord!{T}(words: *Array!{u32}, record: T)
{
    words.add(Swag.makeSlice(cast([*] const u32, cast(*const void, ref record)), #sizeof(T) / 4))
}
