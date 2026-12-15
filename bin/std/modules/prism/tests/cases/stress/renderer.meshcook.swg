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

    // The last run is the only short leaf. Publication may reorder the leaves.
    let capacity = MeshPageCook.ClusterTriangles * 3
    var full = 0_u64
    var partial = 0_u64
    var finest = 0_u64
    for cluster in dag.clusters where cluster.source == MeshPageCook.NoGroup
    {
        if cluster.indexCount == capacity
        {
            full += 1
        }
        else
        {
            Swag.require(cluster.indexCount == shape.indices.count % capacity)
            partial += 1
        }

        finest += cluster.indexCount
    }

    Swag.require(finest == shape.indices.count)
    Swag.require(full == shape.indices.count / capacity and partial == 1)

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

// The teacup repeats positions with both identical and split attributes.
// Check the local lists against the full attribute table for both meshes.
#[Swag.TestTag("stress")]
#test
{
    let scene = expect Scene.load(testFixturePath("rendering/teacup.gltf"))
    Swag.require(scene.meshes.count == 2)
    var watch: Time.Stopwatch
    var hash = 0_u64
    for number in scene.meshes.count
    {
        let shape = ref scene.meshes[number].primitives[0]
        let streams = GeometryStreams.build(shape)
        let view = streams.view(shape.indices.toSlice())
        let positions = shape.positions.toSlice()
        let remap = attributeRemap(view, [], view.extras.count / view.vertices.count)
        var indices: Array!{u32}
        for index in view.indices
        {
            indices.add(remap[index] ? remap[index] - 1 : index)
        }

        let reference = MeshSimplifier.create(positions, indices.toSlice())
        let actual = weldedSimplifier(positions, view, [])
        Swag.require(actual.triangles().count > 0 and actual.triangles() == reference.triangles())

        watch.start()
        let cooked = MeshCook.cook(shape)
        watch.stop()
        hash = Hash.xxHash64(MeshCook.descriptorOf(cooked).toSlice(), hash)
        for level in cooked.levels
        {
            hash = Hash.xxHash64(level.toSlice(), hash)
        }
    }

    Console.printf("teacup levels in % us, hash %\n", watch.elapsedMicroseconds(), hash)
}

// Repeat two triangle centers across worker boundaries and end on a partial run.
// Equal Morton codes must keep the original triangle order.
#[Swag.TestTag("stress")]
#test
{
    var shape: Primitive
    shape.positions.add({0, 0, 0})
    shape.positions.add({1, 0, 0})
    shape.positions.add({0, 1, 0})
    shape.positions.add({1, 1, 0})
    for triangle in 65537
    {
        shape.indices.add(1)
        shape.indices.add(2)
        shape.indices.add(triangle % 2 == 0 ? 3 : 0)
    }

    let points  = shape.positions.toSlice()
    let indices = shape.indices.toSlice()
    let bounds  = shape.bounds()
    let pair    = MeshPageCook.mortonOrder(points, indices[0 until 6], bounds)
    let order   = MeshPageCook.mortonOrder(points, indices, bounds)
    Swag.require(pair.count == 2 and pair[0] >> 32 < pair[1] >> 32)
    Swag.require(order.count == 65537)
    for key, index in order
    {
        let group = index < 32768 ? 0 : 1
        let item = group == 0 ? index * 2 + 1 : (index - 32768) * 2
        Swag.require(key >> 32 == pair[group] >> 32 and (key & 0xFFFF_FFFF) == item)
    }
}
