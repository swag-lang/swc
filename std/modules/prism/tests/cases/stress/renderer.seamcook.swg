#global private

using Core, Core.Math

// Split the waves along the middle column and give each side distinct UVs.
// Time mesh preparation through the initial quadrics, before simplification.
#[Swag.TestTag("stress")]
#test
{
    var files   = documentFiles()
    let path    = writeWavesDocument(ref files, 400, 0.025)
    let scene   = expect Scene.load(path.toString())
    let shape   = ref scene.meshes[0].primitives[0]
    var streams = GeometryStreams.build(shape)
    streams.extraSets = 1
    streams.extras.resize(streams.vertices.count * 2)
    var positions: Array!{Vector3}
    positions.add(shape.positions.toSlice())
    let first = cast(u32, positions.count)
    for row in 401
    {
        let vertex = row * 401 + 200
        let copy   = streams.vertices[vertex]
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
    var mesh = weldedSimplifier(positions.toSlice(), streams.view(indices.toSlice()), [])
    watch.stop()
    Swag.require(mesh.triangles() == indices.toSlice())
    let triangles = mesh.triangles()
    let hash      = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, triangles.buffer), triangles.count * #sizeof(u32)))
    Swag.require(hash == 14920622817892713493_u64)
    Console.printf("seam in % us, hash %\n", watch.elapsedMicroseconds(), hash)

    // Stop after one collapse to inspect the original parallel candidates.
    // At the seam only the two neighbours on each side are eligible.
    // A regular vertex to the right must retain the local seam copy.
    Swag.require(mesh.reduce(indices.count - 6, 1))
    const Center = 200_u32 * 401 + 200
    let expected: [4] u32 = [Center - 401, Center + 401, first + 199, first + 201]
    var seen  = 0_u64
    var right = false
    for candidate in mesh.candidates
    {
        let from = candidate >> 32
        let onto = candidate & 0xFFFF_FFFF
        if from == Center
        {
            Swag.require(seen < expected.count and onto == expected[seen])
            seen += 1
        }
        else if from == Center + 1 and onto == first + 200
        {
            right = true
        }
    }

    Swag.require(seen == expected.count and right)
}
