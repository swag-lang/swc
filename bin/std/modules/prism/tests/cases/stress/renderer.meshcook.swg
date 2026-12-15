#global private

using Core, Assets

// Time both mesh cookers on the same 320,000 triangles, excluding loading and hashing.
// The fingerprints make changes in the cooked bytes visible across benchmark runs.
#[Swag.TestTag("stress")]
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 400, 0.025)
    let scene = expect Scene.load(path.toString())
    let shape = ref scene.meshes[0].primitives[0]

    var watch: Time.Stopwatch
    watch.start()
    let mesh = MeshCook.cook(shape)
    watch.stop()
    let levelsTime = watch.elapsedMicroseconds()

    watch.reset()
    watch.start()
    let streams = GeometryStreams.build(shape)
    let dag     = MeshPageCook.build(shape, geometryHead(shape, streams), streams.view(shape.indices.toSlice()))
    watch.stop()
    Swag.require(mesh.levels.count > 1 and dag.groups.count > 1)

    var levelsHash = Hash.xxHash64(MeshCook.descriptorOf(mesh).toSlice())
    for level in mesh.levels
    {
        levelsHash = Hash.xxHash64(level.toSlice(), levelsHash)
    }

    var pagesHash = Hash.xxHash64(MeshPageCook.descriptorOf(dag).toSlice())
    for part in dag.parts
    {
        pagesHash = Hash.xxHash64(part.toSlice(), pagesHash)
    }

    var finest = 0_u64
    for cluster in dag.clusters where cluster.source == MeshPageCook.NoGroup
    {
        finest += cluster.indexCount
    }

    Swag.require(finest == shape.indices.count)

    // The waves use platform trigonometry. When the classic levels match the
    // reference geometry, every page must match the pre-optimization cook as well. The hash
    // covers hierarchy layout 2, whose clusters are each their own resource.
    if levelsHash == 11569696828371942464_u64
    {
        Swag.require(dag.groups.count == 420)
        Swag.require(dag.clusters.count == 3375)
        Swag.require(pagesHash == 9027648965532861998_u64)
    }

    Console.printf("% levels in % us, hash %\n", mesh.levels.count, levelsTime, levelsHash)
    Console.printf("% clusters in % us, hash %\n", dag.clusters.count, watch.elapsedMicroseconds(), pagesHash)

    watch.reset()
    watch.start()
    var writer = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), 1)
    MeshPageCook.writeDag(ref writer, dag)
    let pack = writer.finish()
    watch.stop()
    discard expect Streaming.Pack.Index.parse(pack.toSlice())
    Console.printf("page pack in % us, % bytes, hash %\n", watch.elapsedMicroseconds(), pack.count, Hash.xxHash64(pack.toSlice()))
}
