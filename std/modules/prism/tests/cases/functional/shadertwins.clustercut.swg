#global private

using Core, Core.Math

// The cut on the CPU device equals that of the CPU, with the shader in GLSL and in Swag.
#test
{
    for language in [ShaderLanguage.Glsl, .Swag]
    {
        let device = expect CpuDevice.open({cacheDirectory: testShaderDirectory(), checkShaders: true, shaderLanguage: language})
        defer CpuDevice.close(device)
        compareClusterCuts(device, not #run Swag.compiler().getBuildCfg()!.backend.math.fma, [1, 3])
    }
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

    for Views * Clusters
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
    for Tests
    {
        output.add([(random.nextU32() % Views) | (random.nextU32() % 3 == 0 ? 0x80000000_u32 : 0), random.nextU32() % Clusters])
    }

    for view in Views
    {
        var record = Shading.ResolvedView{mesh: view, bucket: view * Chunks, slot: 7 + view, visibility: view * 5}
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

    var twins: ShaderTwins
    twins.add(tables.toSlice())
    twins.add(places.toSlice())
    twins.add(words.toSlice())
    twins.add(output.toSlice())
    twins.addEmpty(Views * 5 * #sizeof(u32))
    twins.addLevels(ScreenScene.PyramidWidth, ScreenScene.PyramidHeight, 6, .Rgba32Float, pyramid.toSlice())
    let push = Shading.ClusterCutPush{testBase: testsAt,
                                      testCapacity: Tests,
                                      bucketTable: bucketsAt,
                                      meshRecords: recordsAt,
                                      bucketCount: Chunks * Views,
                                      levels: 6,
                                      viewSize: [ScreenScene.Width, ScreenScene.Height],
                                      pyramidSize: [ScreenScene.PyramidWidth, ScreenScene.PyramidHeight]}
    let glsl = ClusterCutTables.stage(ClusterCutTables.Modes[2])
    twins.compare!{Shading.ClusterCutPush}(ClusterCutTables.shaders(glsl, 2), push, func(push: *Shading.ClusterCutPush, tables: [..] const u32)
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
    let counts  = Swag.makeSlice(cast([*] const u32, twins.swag[3].toSlice().buffer) + countsAt, Buckets)
    let visible = Swag.makeSlice(cast([*] const u32, twins.swag[4].toSlice().buffer), Views * 5)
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

private func addRecord!{T}(words: *Array!{u32}, record: T)
{
    words.add(Swag.makeSlice(cast([*] const u32, cast(*const void, ref record)), #sizeof(T) / 4))
}
