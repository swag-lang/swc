#global private

using Core, Core.Math

// Exact hash collisions must not weld different positions. Source order
// selects the representative, including for seams that differ by signed zero.
#[Swag.TestTag("stress")]
#test
{
    const Count = 262144_u64
    var positions: Array!{Vector3}
    positions.reserve(Count + 40)
    positions.add({117499, 0, 0})
    positions.add({120655, 0, 0})
    positions.add({78628, 0, 0})
    positions.add({157470, 0, 0})
    positions.add({0, 0, 0})
    let negativeZero = cast #bit (f32, 0x80000000_u32)
    for index in Count
    {
        positions.add({cast(f32, index), 1, 0})
    }

    positions.add({negativeZero, 0, 0})
    positions.add({78628, 0, 0})
    for index in 32
    {
        positions.add({index % 2 ? 117499 : 120655, 0, 0})
    }

    let source   = positions.toSlice()
    let expected = canonicalMeshPositions!{true}(source)
    let actual   = canonicalLargePagePositions(source)
    Swag.require(actual.count == expected.count)
    for index in actual.count
    {
        Swag.require(actual[index] == expected[index])
    }
}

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
    let hash      = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, triangles.buffer), triangles.count * #sizeof(u32)))
    Swag.require(triangles.count == 240000 and hash == 6984984519810683798)
    Console.printf("flat grid in % us, % indices, hash %\n", watch.elapsedMicroseconds(), triangles.count, hash)
}

// Constant quadrics make the serial reference exact. Reject the first runs
// completely and alternate afterwards, leaving gaps even in the last run.
#[Swag.TestTag("stress")]
#test
{
    let sphere = icosphere(6)
    var mesh   = MeshSimplifier.create(sphere.positions.toSlice(), sphere.indices.toSlice())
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
        for corner in 3_u32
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

// A whole run of unused vertices between two occupied ranges must emit
// no candidates and leave the next range at the exact previous end.
#[Swag.TestTag("stress")]
#test
{
    let sphere = icosphere(6)
    const Gap   = 2048_u32
    const Split = 8192_u32
    var points: Array!{Vector3}
    points.add(sphere.positions.toSlice()[0 until Split])
    points.resize(Split + Gap)
    points.add(sphere.positions.toSlice()[Split to])
    var indices: Array!{u32}
    for vertex in sphere.indices
    {
        indices.add(vertex < Split ? vertex : vertex + Gap)
    }

    var compact = MeshSimplifier.create(sphere.positions.toSlice(), sphere.indices.toSlice())
    var sparse  = MeshSimplifier.create(points.toSlice(), indices.toSlice())
    Swag.require(compact.reduce(indices.count - 6, 1))
    Swag.require(sparse.reduce(indices.count - 6, 1))
    Swag.require(compact.candidates.count == sparse.candidates.count)
    for edge, index in compact.candidates
    {
        let from = edge >> 32
        let onto = edge & 0xFFFF_FFFF
        let a    = from < Split ? from : from + Gap
        let b    = onto < Split ? onto : onto + Gap
        Swag.require(sparse.candidates[index] == ((a << 32) | b))
    }
}

// Repeated high words span workers. Exercise the parallel threshold,
// a partial final run and reused scratch after a larger sort.
#[Swag.TestTag("stress")]
#test
{
    const Counts: [4] u64 = [131071, 131072, 196609, 131075]
    var scratch: Array!{u64}
    for count in Counts
    {
        var keys, expected: Array!{u64}
        for item in count
        {
            let code = ((item % 251) * 0xB73D_5185_u64) & 0xFFFF_FFFF
            keys.add((code << 32) | item)
        }

        expected.add(keys.toSlice())
        expected.sort()
        sortMeshKeys(keys.toSlice(), ref scratch)
        Swag.require(keys.toSlice() == expected.toSlice())
    }
}

// An unused pair of coincident points forces the general reduction path
// without changing the surface. Compare the serial and parallel passes.
#[Swag.TestTag("stress")]
#test
{
    for depth in [3_u32, 6]
    {
        let sphere = icosphere(depth)
        var points: Array!{Vector3}
        points.add(sphere.positions.toSlice())
        points.add(Vector3{3, 4, 5})
        points.add(Vector3{3, 4, 5})
        var direct = MeshSimplifier.create(sphere.positions.toSlice(), sphere.indices.toSlice())
        var shared = MeshSimplifier.create(points.toSlice(), sphere.indices.toSlice())
        for _ in 2
        {
            let target = direct.triangles().count / 6 * 3
            Swag.require(direct.reduce(target, 0.5))
            Swag.require(shared.reduce(target, 0.5))
            Swag.require(direct.triangles() == shared.triangles())
            Swag.require(direct.error() == shared.error())
            Swag.require(direct.candidates.toSlice() == shared.candidates.toSlice())
        }
    }
}

// With inconsistent winding, an edge can occur twice in the same direction.
// Each source still needs both other corners of every incident triangle.
// Repeated corners must disappear before building the adjacency.
#[Swag.TestTag("stress")]
#test
{
    let sphere = icosphere(6)
    var indices: Array!{u32}
    for triangle in sphere.indices.count / 3
    {
        let a = sphere.indices[triangle * 3]
        let b = sphere.indices[triangle * 3 + 1]
        let c = sphere.indices[triangle * 3 + 2]
        if triangle % 2
        {
            indices.add([a, c, b])
        }
        else
        {
            indices.add([a, b, c])
            indices.add([a, b, a])
        }
    }

    var original = MeshSimplifier.create(sphere.positions.toSlice(), sphere.indices.toSlice())
    var changed  = MeshSimplifier.create(sphere.positions.toSlice(), indices.toSlice())
    Swag.require(changed.triangles().count == sphere.indices.count and sphere.indices.count >= 65536)
    Swag.require(original.reduce(sphere.indices.count - 6, 1))
    Swag.require(changed.reduce(sphere.indices.count - 6, 1))
    Swag.require(original.candidates.count == sphere.indices.count)
    Swag.require(changed.candidates.toSlice() == original.candidates.toSlice())
}

// A large first pass has many different costs. The scratch rows must
// follow key order even across worker boundaries and tied errors.
#[Swag.TestTag("stress")]
#test
{
    let sphere = icosphere(6)
    var mesh   = MeshSimplifier.create(sphere.positions.toSlice(), sphere.indices.toSlice())
    let count  = sphere.indices.count
    Swag.require(mesh.reduce(count - count / 8, 1))
    Swag.require(mesh.keys.count == count and count >= 131072)
    Swag.require(mesh.keys[0] >> 32 != mesh.keys.back() >> 32)
    for key, index in mesh.keys
    {
        Swag.require(mesh.edges[index] == mesh.candidates[key & 0xFFFF_FFFF])
    }
}
