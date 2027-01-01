#global private

using Core, Core.Math

// The cut on the CPU device equals that of the CPU.
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    compareClusterCuts(device, not #run Swag.compiler().getBuildCfg()!.backend.math.fma, [1, 3])
}

// The second phase draws the clusters that the pyramid shows and that the first one left out, and keeps the visibility of all of them.
#test
{
    const Views    = 2_u32
    const Clusters = 40_u32
    const Tests    = 64_u32
    const Chunks   = 3_u32
    const Buckets  = Chunks * Views * 2
    const Room     = 12_u32     // Too few draws for some buckets.
    let scene   = ScreenScene.create()
    let pyramid = pyramidOf(ref scene, 6)
    var random: Random.Generator
    random.seedU32(23)

    // Two hierarchies of one group, without what this pass does not read.
    var tables, places: Array!{u32}
    for mesh in Views
    {
        addRecord(ref tables, Shading.ClusterMesh{clusters: Views * Shading.ClusterMeshWords + mesh * Clusters * Shading.ClusterWords, clusterCount: Clusters, placements: mesh * Clusters * 2})
    }

    for _ in Views * Clusters
    {
        let center: Shading.F32x3 = [random.nextF32(-4, 4), random.nextF32(-1.5, 2.5), random.nextF32(-5, 5)]
        let half = random.nextF32(0.02, 0.4)
        addRecord(ref tables, Shading.Cluster{low: [center.x - half, center.y - half, center.z - half], high: [center.x + half, center.y + half, center.z + half], indices: random.nextU32() % 300})
        places.add([random.nextU32() << 10, random.nextU32() % Chunks])
    }

    // The clusters to test, the views, then the draws of the buckets.
    let testsAt   = Shading.CutHeaderWords
    let viewsAt   = testsAt + Tests * 2
    let countsAt  = viewsAt + Views * Shading.ResolvedWords
    let recordsAt = countsAt + Buckets
    let drawsAt   = recordsAt + Buckets * 3
    var output: Array!{u32}
    addRecord(ref output, Shading.CutHeader{tested: Tests - 4})
    for _ in Tests
    {
        output.add([(random.nextU32() % Views) | (random.nextU32() % 3 == 0 ? 0x80000000_u32 : 0), random.nextU32() % Clusters])
    }

    for view in Views
    {
        var record = Shading.ResolvedView{view: {mesh: view, bucket: view * Chunks, slot: 7 + view}, visibility: view * 5}
        let scale  = 1 + cast(f32, view) * 0.2
        record.model = [scale, 0.1, 0, 0, -0.1, scale, 0, 0, 0, 0.05, scale, 0, 0.1, 0.2, -0.3, 1]
        addRecord(ref output, record)
    }

    output.resize(cast(u64, drawsAt) + Buckets * Room * 7)
    var frame = Shading.CutFrame{resolved: viewsAt}
    for i in 16
    {
        frame.toClip[i] = scene.view.viewProjection[i / 4][i % 4]
    }

    var words: Array!{u32}
    addRecord(ref words, frame)
    let bucketsAt = cast(u32, words.count)
    for bucket in Buckets
    {
        let first = drawsAt + bucket * Room * 7
        addRecord(ref words, Shading.CutBucket{countsAt + bucket, first, first + Room * 5, Room})
    }

    var trial: StageTrial
    trial.add(tables.toSlice())
    trial.add(places.toSlice())
    trial.add(words.toSlice())
    trial.add(output.toSlice())
    trial.addEmpty(Views * 5 * #sizeof(u32))
    trial.addLevels(ScreenScene.PyramidWidth, ScreenScene.PyramidHeight, 6, .Rgba32Float, pyramid.toSlice())
    let push = Shading.ClusterCutPush{testBase: testsAt,
                                      testCapacity: Tests,
                                      bucketTable: bucketsAt,
                                      meshRecords: recordsAt,
                                      bucketCount: Chunks * Views,
                                      levels: 6,
                                      viewSize: [ScreenScene.Width, ScreenScene.Height],
                                      pyramidSize: [ScreenScene.PyramidWidth, ScreenScene.PyramidHeight]}
    trial.run!{Shading.ClusterCutPush}(ClusterCutTables.shaders(ClusterCutTables.TestMode), push, func(push: *Shading.ClusterCutPush, tables: [..] const u32)
    {
        push.tables     = tables[0]
        push.residency  = tables[1]
        push.views      = tables[2]
        push.outputs    = tables[3]
        push.visibility = tables[4]
        push.pyramid    = tables[5]
        push.sampler    = tables[6]
    })

    // Some clusters show and are drawn in both lists of their bucket, and others are hidden.
    let counts  = Swag.makeSlice(cast([*] const u32, trial.results[3].toSlice().buffer) + countsAt, Buckets)
    let visible = Swag.makeSlice(cast([*] const u32, trial.results[4].toSlice().buffer), Views * 5)
    var drawn, shown: u32
    for count, bucket in counts
    {
        drawn += bucket < Chunks * Views ? count : 0
    }

    for bits in visible
    {
        shown += Swag.countOnes(bits)
    }

    Swag.require(drawn > 5 and shown > 10 and shown < 45, Format.toString("% clusters drawn, % visible", drawn, shown))
}

// The views of the primitives without a gate can take every word of the pool, when it has no room for all of them. A gated view that comes
// next then draws its classic level, and no view writes past the pool.
#test
{
    const Seeds     = 3_u32
    const ViewWords = 4_u32     // For a hierarchy of one group.
    const PoolWords = ViewWords * 2
    const Guard     = 0xABCD_1234_u32

    var tables: Array!{u32}
    addRecord(ref tables, Shading.ClusterMesh{groups: Shading.ClusterMeshWords, groupCount: 1})
    addRecord(ref tables, Shading.ClusterGroup{reachLow: [-1, -1, -1], reachHigh: [1, 1, 1]})

    // The instances: the rows of an identity transform, then what this step does not need.
    var draws: Array!{f32}
    for _ in Seeds
    {
        draws.add([1.0_f32, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])
        draws.resize(draws.count + (Shading.DrawRecordVectors - 4) * 4)
    }

    // The frame, the seeding of a primitive without a gate and of one with a gate, then this gate.
    let primitiveAt = cast(u32, #sizeof(Shading.CutFrame) / 4)
    let gateAt      = primitiveAt + 2 * cast(u32, #sizeof(Shading.CutPrimitive) / 4)
    let seedBase    = Shading.CutHeaderWords
    let pool        = seedBase + Shading.CutWorkWords + Seeds * 3
    let resolved    = pool + PoolWords + ViewWords
    let queue       = resolved + Seeds * Shading.ResolvedWords
    var frame = Shading.CutFrame{pool: pool, poolWords: PoolWords, gatedPool: ViewWords, resolved: resolved, queue: queue, queueSize: Seeds,
                                 pixels: 1, error: 1, cullTable: Shading.CutNone}
    frame.toClip = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
    var words: Array!{u32}
    addRecord(ref words, frame)
    addRecord(ref words, Shading.CutPrimitive{mesh: 0})
    addRecord(ref words, Shading.CutPrimitive{mesh: 0, gates: [Shading.CutNone, gateAt]})
    addRecord(ref words, Shading.CutGate{levels: 1})
    addRecord(ref words, Shading.CutLevel{measure: 3, indices: 3})

    // The seeds, those of the gated primitive last, then the pool, with a guard behind it.
    var output: Array!{u32}
    output.resize(seedBase)
    addRecord(ref output, Shading.CutWork{seeds: Seeds})
    for seed in Seeds
    {
        addRecord(ref output, Shading.CutSeed{slot: seed, primitive: seed == Seeds - 1 ? 2 : 0})
    }

    output.resize(cast(u64, pool) + PoolWords)
    for _ in ViewWords
    {
        output.add(Guard)
    }

    output.resize(cast(u64, queue) + Seeds * 2)
    var trial: StageTrial
    trial.add(tables.toSlice())
    trial.add(words.toSlice())
    trial.add(output.toSlice())
    trial.add(draws.toSlice())
    let push = Shading.ClusterCutPush{seedBase: seedBase, seedTable: primitiveAt, seedCapacity: Seeds, cutStamp: 1, step: cast(u32, Shading.ClusterCutStep.Setup)}
    trial.run!{Shading.ClusterCutPush}(ClusterCutTables.shaders(ClusterCutTables.modeOf(.Setup)), push, func(push: *Shading.ClusterCutPush, tables: [..] const u32)
    {
        push.tables    = tables[0]
        push.views     = tables[1]
        push.outputs   = tables[2]
        push.drawTable = tables[3]
    })

    let result = Swag.makeSlice(cast([*] const u32, trial.results[2].toSlice().buffer), output.count)
    for word in ViewWords
    {
        Swag.require(result[pool + PoolWords + word] == Guard, "a view wrote past the pool")
    }

    let views = Swag.makeSlice(cast([*] const Shading.ResolvedView, cast(*const void, ref result[resolved])), Seeds)
    Swag.require(views[0].isValid != 0 and views[0].visited == 1)
    Swag.require(views[1].isValid != 0 and views[1].visited == 1)
    Swag.require(views[2].isValid != 0 and views[2].visited == 0, "a gated view without room did not draw its classic level")
}

// A view takes values only from the first group that its error can reach: all of them near the camera, the last ones far from it.
#test
{
    const Seeds  = 2_u32
    const Groups = 4_u32
    const Far    = 100_f32

    // Seen from `Far` with as many pixels, a group covers its error: only the last two are over one pixel.
    let errors: [Groups] f32 = [0.5, 0.9, 2, 1000]
    var tables: Array!{u32}
    addRecord(ref tables, Shading.ClusterMesh{groups: Shading.ClusterMeshWords, groupCount: Groups})
    for error in errors
    {
        addRecord(ref tables, Shading.ClusterGroup{error: error, reachLow: [-1, -1, -1], reachHigh: [1, 1, 1], errorTo: error, reachTo: error})
    }

    var draws: Array!{f32}
    for seed in Seeds
    {
        draws.add([1.0_f32, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, cast(f32, seed) * Far, 1])
        draws.resize(draws.count + (Shading.DrawRecordVectors - 4) * 4)
    }

    let primitiveAt = cast(u32, #sizeof(Shading.CutFrame) / 4)
    let seedBase    = Shading.CutHeaderWords
    let pool        = seedBase + Shading.CutWorkWords + Seeds * 3
    let poolWords   = Seeds * Groups * 4
    let resolved    = pool + poolWords
    let queue       = resolved + Seeds * Shading.ResolvedWords
    var frame = Shading.CutFrame{pool: pool, poolWords: poolWords, resolved: resolved, queue: queue, queueSize: Seeds, pixels: Far, error: 1,
                                 cullTable: Shading.CutNone}
    frame.toClip = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0]
    var words: Array!{u32}
    addRecord(ref words, frame)
    addRecord(ref words, Shading.CutPrimitive{mesh: 0, gates: [Shading.CutNone, Shading.CutNone]})

    var output: Array!{u32}
    output.resize(seedBase)
    addRecord(ref output, Shading.CutWork{seeds: Seeds})
    for seed in Seeds
    {
        addRecord(ref output, Shading.CutSeed{slot: seed})
    }

    output.resize(cast(u64, queue) + Seeds * 2)
    var trial: StageTrial
    trial.add(tables.toSlice())
    trial.add(words.toSlice())
    trial.add(output.toSlice())
    trial.add(draws.toSlice())
    let push = Shading.ClusterCutPush{seedBase: seedBase, seedTable: primitiveAt, seedCapacity: Seeds, cutStamp: 1, step: cast(u32, Shading.ClusterCutStep.Setup)}
    trial.run!{Shading.ClusterCutPush}(ClusterCutTables.shaders(ClusterCutTables.modeOf(.Setup)), push, func(push: *Shading.ClusterCutPush, tables: [..] const u32)
    {
        push.tables    = tables[0]
        push.views     = tables[1]
        push.outputs   = tables[2]
        push.drawTable = tables[3]
    })

    let result = Swag.makeSlice(cast([*] const u32, trial.results[2].toSlice().buffer), output.count)
    let views  = Swag.makeSlice(cast([*] const Shading.ResolvedView, cast(*const void, ref result[resolved])), Seeds)
    let work   = cast(*const Shading.CutWork, cast(*const void, ref result[seedBase]))
    Swag.require(views[0].firstGroup == 0 and views[1].firstGroup == 2, Format.toString("first groups % and %", views[0].firstGroup, views[1].firstGroup))
    Swag.require(work.pool == (Groups + 2) * 4, Format.toString("% words taken", work.pool))
}

private func addRecord!{T}(words: *Array!{u32}, record: T)
{
    words.add(Swag.makeSlice(cast([*] const u32, cast(*const void, ref record)), #sizeof(T) / 4))
}
