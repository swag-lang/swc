#global private

using Core, Core.Math

// Split the waves along the middle column and give each side distinct UVs.
// Time mesh preparation through the initial quadrics, before simplification.
#[Swag.TestTag("stress")]
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 400, 0.025)
    let scene = expect Scene.load(path.toString())
    let shape = ref scene.meshes[0].primitives[0]
    var streams = GeometryStreams.build(shape)
    streams.extraSets = 1
    streams.extras.resize(streams.vertices.count * 2)
    var positions: Array!{Vector3}
    positions.add(shape.positions.toSlice())
    let first = cast(u32, positions.count)
    for row in 401
    {
        let vertex = row * 401 + 200
        let copy = streams.vertices[vertex]
        streams.vertices.add(copy)
        streams.extras.add([1_f32, 0])
        positions.add(copy.position)
    }

    var indices: Array!{u32}
    indices.add(shape.indices.toSlice())
    for ref index, at in indices where (at / 6) % 400 >= 200 and deref index % 401 == 200
    {
        deref index = first + deref index / 401
    }

    var watch: Time.Stopwatch
    watch.start()
    let mesh = weldedSimplifier(positions.toSlice(), streams.view(indices.toSlice()), [])
    watch.stop()
    Swag.require(mesh.triangles() == indices.toSlice())
    let hash = Hash.xxHash64(cast([..] const u8, mesh.triangles()))
    Console.printf("seam in % us, hash %\n", watch.elapsedMicroseconds(), hash)
}
