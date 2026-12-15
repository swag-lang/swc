#global private

using Core, Core.Math

// All candidate errors tie on a plane. Pin the collapse order across passes.
#[Swag.TestTag("stress")]
#test
{
    const Side = 400_u32
    var positions: Array!{Vector3}
    var indices:   Array!{u32}
    for y in 0 to Side
    {
        for x in 0 to Side
        {
            positions.add(Vector3{cast(f32, x), cast(f32, y), 0})
            if x < Side and y < Side
            {
                let a = y * (Side + 1) + x
                let c = a + Side + 1
                let quad: [6] u32 = [a, a + 1, c + 1, a, c + 1, c]
                indices.add(quad)
            }
        }
    }

    var mesh = MeshSimplifier.create(positions.toSlice(), indices.toSlice())
    var watch: Time.Stopwatch
    watch.start()
    Swag.require(mesh.reduce(indices.count / 4, 0))
    watch.stop()
    let triangles = mesh.triangles()
    let hash = Hash.xxHash64(cast([..] const u8, triangles))
    Swag.require(triangles.count == 240000 and hash == 5197364616499257773)
    Console.printf("flat grid in % us, % indices, hash %\n", watch.elapsedMicroseconds(), triangles.count, hash)
}

// Constant quadrics make the serial reference exact. Reject the first runs
// completely and alternate afterwards, leaving gaps even in the last run.
#[Swag.TestTag("stress")]
#test
{
    let sphere = icosphere(6)
    var mesh = MeshSimplifier.create(sphere.positions.toSlice(), sphere.indices.toSlice())
    for ref quadric, vertex in mesh.quadrics
    {
        let rejected = vertex < 4096 or vertex % 2 == 0
        deref quadric = SimplifyQuadric{w: 1, c: rejected ? 1 : 0}
    }

    Swag.require(mesh.reduce(sphere.indices.count - 6, 0))
    // A consistently wound closed sphere has each directed edge exactly once.
    // Enumerate them from the original triangles, independently of adjacency.
    var expected: Array!{u64}
    for triangle in sphere.indices.count / 3
    {
        for corner in 3
        {
            let from = sphere.indices[triangle * 3 + corner]
            let onto = sphere.indices[triangle * 3 + (corner + 1) % 3]
            expected.add((cast(u64, from) << 32) | onto)
        }
    }

    Slice.sort(expected.toSlice())
    Swag.require(mesh.candidates.count == expected.count and expected.count > 65536)
    var kept = 0_u64
    for candidate, index in mesh.candidates
    {
        Swag.require(candidate == expected[index])
        let vertex = candidate >> 32
        if vertex >= 4096 and vertex % 2 == 1
        {
            Swag.require(kept < mesh.keys.count and mesh.keys[kept] == index)
            kept += 1
        }
    }

    Swag.require(kept > 0 and kept == mesh.keys.count)
}
