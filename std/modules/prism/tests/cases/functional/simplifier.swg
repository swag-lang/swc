#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Requires `indices` to be a closed, consistently oriented surface over `positions` of the
// topology of a sphere, without a degenerate triangle: each directed edge once, its reverse once,
// and two for the Euler characteristic.
func requireClosedSphere(positions: [..] const Vector3, indices: [..] const u32)
{
    var directed: HashTable!{u64, u32}
    var edges:    Array!{u64}
    var used:     HashTable!{u32, bool}
    for triangle in indices.count / 3
    {
        for corner in 3_u32
        {
            let a = indices[triangle * 3 + corner]
            let b = indices[triangle * 3 + (corner + 1) % 3]
            Swag.require(a < positions.count and a != b, "a triangle is degenerate")
            let key = (cast(u64, a) << 32) | b
            Swag.require(not directed.contains(key), "an edge is held twice in the same direction")
            directed.add(key, 1)
            edges.add(key)
            used.add(a, true)
        }
    }

    for key in edges
    {
        let reverse = (key << 32) | (key >> 32)
        Swag.require(directed.contains(reverse), "an edge has one triangle: the surface is open")
    }

    let vertices  = cast(s64, used.count)
    let edgeCount = cast(s64, edges.count / 2)
    let faces     = cast(s64, indices.count / 3)
    Swag.require(vertices - edgeCount + faces == 2, "the surface changed topology")
}

// Returns how far the triangles of a simplified unit sphere, whose corners lie on it, come inside
// it: the largest distance to the sphere over points spread on each triangle.
func sphereDeviation(positions: [..] const Vector3, indices: [..] const u32)->f32
{
    const Steps = 8
    var result = 0_f32
    for triangle in indices.count / 3
    {
        let a = positions[indices[triangle * 3]]
        let b = positions[indices[triangle * 3 + 1]]
        let c = positions[indices[triangle * 3 + 2]]
        for i in 0 to Steps
        {
            for j in 0 to Steps - i
            {
                let u     = cast(f32, i) / Steps
                let v     = cast(f32, j) / Steps
                let point = a + (b - a) * u + (c - a) * v
                result = Math.max(result, 1 - point.length())
            }
        }
    }

    return result
}

// Simplifying a closed sphere in a chain of halvings keeps it closed and oriented, reaches each
// target within the error asked for, reports an error that grows with each level and bounds how
// far the surface moved, and gives the same triangles every time.
#test
{
    let sphere     = icosphere(4)
    let source     = sphere.positions.toSlice()
    var simplifier = MeshSimplifier.create(source, sphere.indices.toSlice())
    Swag.require(simplifier.triangles().count == sphere.indices.count and simplifier.error() == 0)

    var previous = sphere.indices.count
    var error    = 0_f32
    for _ in 5
    {
        let target = previous / 6 * 3
        Swag.require(simplifier.reduce(target, 0.2), "the sphere did not reach its target")
        let triangles = simplifier.triangles()
        Swag.require(triangles.count <= target and triangles.count * 4 >= target * 3)
        Swag.require(simplifier.error() >= error and simplifier.error() <= 0.2)
        requireClosedSphere(source, triangles)

        // The reported error stands for the deviation of the surface, within a factor of two.
        let deviation = sphereDeviation(source, triangles)
        Swag.require(deviation <= simplifier.error() * 2 + 1e-4, "the surface moved more than the error says")
        Swag.require(deviation * 4 >= simplifier.error(), "the error overstates the deviation")
        error    = simplifier.error()
        previous = triangles.count
    }

    var again = MeshSimplifier.create(source, sphere.indices.toSlice())
    discard again.reduce(sphere.indices.count / 2, 0.2)
    var first = MeshSimplifier.create(source, sphere.indices.toSlice())
    discard first.reduce(sphere.indices.count / 2, 0.2)
    Swag.require(again.triangles() == first.triangles(), "the simplification is not deterministic")
}

// A collapse never passes the error asked for: a sphere asked to lose everything within a small
// error stops early, with that error at most.
#test
{
    let sphere     = icosphere(3)
    var simplifier = MeshSimplifier.create(sphere.positions.toSlice(), sphere.indices.toSlice())
    Swag.require(not simplifier.reduce(0, 0.02))
    Swag.require(simplifier.error() <= 0.02 and simplifier.triangles().count < sphere.indices.count)
    requireClosedSphere(sphere.positions.toSlice(), simplifier.triangles())
}

// A translated planar grid keeps the same collapse order and near-zero error when all
// positions are still exactly representable. Its diagonal plane exercises the cross terms.
#test
{
    const Indices: [24] u32    = [0, 1, 4, 0, 4, 3, 1, 2, 5, 1, 5, 4, 3, 4, 7, 3, 7, 6, 4, 5, 8, 4, 8, 7]
    const Offsets: [4] Vector3 = [{}, {1_000_000, 1_000_000, 1_000_000}, {-1_000_000, -1_000_000, -1_000_000}, {2_000_000, -1_000_000, 3_000_000}]
    var reference: Array!{u32}
    for offset in Offsets
    {
        var positions: [9] Vector3
        for index in positions.count
        {
            let x = cast(f32, index % 3)
            let y = cast(f32, index / 3)
            positions[index] = offset + Vector3{x, y, x + y}
        }

        var mesh      = MeshSimplifier.create(positions, Indices)
        let reduced   = mesh.reduce(18, 1e-4)
        let triangles = mesh.triangles()
        Swag.require(reduced and triangles.count == 18 and mesh.error() <= 1e-4)
        if reference.isEmpty()
        {
            reference.add(triangles)
        }
        else
        {
            Swag.require(triangles == reference.toSlice())
        }
    }
}

// A tetrahedron cannot collapse to two coincident faces, on its own or in a larger cook.
#test
{
    let corners: [4] Vector3 = [{1, 1, 1}, {-1, -1, 1}, {-1, 1, -1}, {1, -1, -1}]
    let faces:   [12] u32    = [0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3]
    var simplifier           = MeshSimplifier.create(corners, faces)
    let reduced              = simplifier.reduce(6, 10)
    Swag.require(not reduced and simplifier.triangles() == faces)

    var sphere = icosphere(1)
    var primitive: Primitive
    primitive.positions = #move sphere.positions
    primitive.indices   = #move sphere.indices
    let first = cast(u32, primitive.positions.count)
    for corner in corners
    {
        primitive.positions.add(Vector3{3, 0, 0} + corner * 0.01)
    }

    for vertex in faces
    {
        primitive.indices.add(first + vertex)
    }

    let cooked = MeshCook.cook(ref primitive)
    Swag.require(cooked.levels.count >= 2)
    for bytes in cooked.levels
    {
        let geometry  = expect geometryOf(bytes.toSlice())
        let view      = geometry.view
        var facesKept = 0_u64
        for triangle in view.indices.count / 3
        {
            if view.vertices[view.indices[triangle * 3]].position.x > 2
            {
                facesKept += 1
            }
        }

        Swag.require(facesKept == 4)
    }
}

// A flat grid collapses toward its outline with no error. Its border keeps every vertex, and an
// attribute seam across it, a column of positions held by two vertices each, collapses only along
// itself: each triangle keeps the vertices of its own side.
#test
{
    const Side = 16_u32
    var positions: Array!{Vector3}
    for y in 0 to Side
    {
        for x in 0 to Side
        {
            positions.add(Vector3{cast(f32, x), cast(f32, y), 0})
        }
    }

    // The vertices of column 8 again, which the triangles to its right use.
    let seam = cast(u32, positions.count)
    for y in 0 to Side
    {
        positions.add(Vector3{8, cast(f32, y), 0})
    }

    let stride   = Side + 1
    let vertexAt = func|seam, stride|(x, y: u32, right: bool)->u32 => x == 8 and right ? seam + y : y * stride + x
    var indices: Array!{u32}
    for y in Side
    {
        for x in Side
        {
            let right         = x >= 8
            let a             = vertexAt(x, y, right)
            let b             = vertexAt(x + 1, y, right)
            let c             = vertexAt(x, y + 1, right)
            let d             = vertexAt(x + 1, y + 1, right)
            let quad: [6] u32 = [a, b, d, a, d, c]
            indices.add(quad)
        }
    }

    var simplifier = MeshSimplifier.create(positions.toSlice(), indices.toSlice())
    discard simplifier.reduce(0, 1e-4)
    let triangles = simplifier.triangles()
    Swag.require(simplifier.error() <= 1e-4)
    Swag.require(triangles.count * 3 < indices.count, "the flat grid kept too many triangles")

    // Every vertex of the border is still used. Each triangle lies on one side of the seam and uses
    // the seam vertices of that side.
    var used: HashTable!{u32, bool}
    var area = 0_f32
    for triangle in triangles.count / 3
    {
        let a      = positions[triangles[triangle * 3]]
        let b      = positions[triangles[triangle * 3 + 1]]
        let c      = positions[triangles[triangle * 3 + 2]]
        let normal = (b - a).cross(c - a)
        Swag.require(normal.z > 0, "a triangle turned over")
        area += normal.z * 0.5
        let left  = a.x < 8 or b.x < 8 or c.x < 8
        let right = a.x > 8 or b.x > 8 or c.x > 8
        Swag.require(not (left and right), "a triangle crosses the seam")
        for corner in 3_u32
        {
            let vertex = triangles[triangle * 3 + corner]
            Swag.require(not left or vertex < seam, "a triangle left of the seam uses a vertex of its right side")
            Swag.require(not right or positions[vertex].x != 8 or vertex >= seam, "a triangle right of the seam uses a vertex of its left side")
            used.add(vertex, true)
        }
    }

    Swag.require(Math.abs(area - Side * Side) < 1e-3, "the grid no longer covers its square")
    for y in 0 to Side
    {
        Swag.require(used.contains(vertexAt(0, y, false)) and used.contains(vertexAt(Side, y, true)))
    }

    // The seam itself got coarser, both of its sides alike.
    var seamLeft, seamRight = 0
    for y in 0 to Side
    {
        seamLeft  += used.contains(vertexAt(8, y, false)) ? 1 : 0
        seamRight += used.contains(vertexAt(8, y, true)) ? 1 : 0
    }

    Swag.require(seamLeft < Side + 1, "the seam kept every vertex")
    Swag.require(seamLeft == seamRight, "the two sides of the seam differ")

    for x in 0 to Side
    {
        Swag.require(used.contains(vertexAt(x, 0, x >= 8)) and used.contains(vertexAt(x, Side, x >= 8)))
    }
}

// A fan has just one movable vertex. A triangle joining rim vertices 1 and 4
// gives the first collapse a third common neighbour. The next candidate must
// see a clean ring, even though its predecessor was rejected.
#test
{
    const Rim = 256_u32
    var positions: Array!{Vector3}
    var indices:   Array!{u32}
    positions.add(Vector3{})
    for i in Rim
    {
        let angle = cast(f32, i) * (2 * ConstF32.Pi / Rim)
        positions.add(Vector3{Math.cos(angle), Math.sin(angle), 0})
        indices.add([0_u32, cast(u32, i + 1), cast(u32, (i + 1) % Rim + 1)])
    }

    positions.add(Vector3{2, 0, 0})
    indices.add([1_u32, 4_u32, Rim + 1])
    var simplifier = MeshSimplifier.create(positions.toSlice(), indices.toSlice())
    Swag.require(simplifier.reduce(indices.count - 6, 0))
    let reduced = simplifier.triangles()
    Swag.require(reduced.count == indices.count - 6)
    Swag.require(reduced[0] == 2 and reduced[1] == 3 and reduced[2] == 4)
}

// Stop after one collapse so the candidate keys still describe the original
// sphere. Every directed edge appears once, with ties in candidate order.
#test
{
    let sphere = icosphere(3)
    var mesh   = MeshSimplifier.create(sphere.positions.toSlice(), sphere.indices.toSlice())
    Swag.require(mesh.reduce(sphere.indices.count - 6, 1))
    Swag.require(mesh.keys.count == sphere.indices.count and mesh.keys.count > 1024)

    var seen: Array!{bool}
    seen.resize(mesh.keys.count)
    var ties = 0_u64
    for key, index in mesh.keys
    {
        let candidate = key & 0xFFFF_FFFF
        Swag.require(candidate < seen.count and not seen[candidate])
        seen[candidate] = true
        if index
        {
            let previous = mesh.keys[index - 1]
            Swag.require(previous < key)
            if previous >> 32 == key >> 32
            {
                ties += 1
            }
        }
    }

    Swag.require(ties > 0)

    // A second pass must rebuild the byte counts for a shorter candidate list.
    let remaining = mesh.triangles().count
    Swag.require(mesh.reduce(remaining - 6, 1))
    Swag.require(mesh.keys.count == remaining)
    for index in 1 until mesh.keys.count
    {
        Swag.require(mesh.keys[index - 1] < mesh.keys[index])
    }
}

// Two closed tetrahedra meet along edge 0-1. Only that edge belongs to four
// faces. Its two ends must be locked even though neither is on an open border.
#test
{
    let points: [6] Vector3 = [{0, 0, 0}, {0, 0, 1}, {1, 0, 0}, {0, 1, 0}, {-1, 0, 0}, {0, -1, 0}]
    let faces:  [24] u32    = [0, 1, 2, 0, 3, 1, 1, 3, 2, 2, 3, 0,
                               0, 1, 4, 0, 5, 1, 1, 5, 4, 4, 5, 0]
    let mesh = MeshSimplifier.create(points, faces)
    for locked, vertex in mesh.locked
    {
        Swag.require(locked == (vertex < 2))
    }
}

// Morton codes repeat when triangle centers share a cell. Check the original
// item order on ties on both sides of the radix threshold, reusing scratch.
#test
{
    const Counts: [4] u64 = [1023, 1024, 8193, 1025]
    var scratch: Array!{u64}
    for count in Counts
    {
        var keys, expected: Array!{u64}
        for item in count
        {
            let code = ((item % 257) * 0x9E37_79B9_u64) & 0x3FFF_FFFF
            keys.add((code << 32) | item)
        }

        expected.add(keys.toSlice())
        expected.sort()
        sortMeshKeys(keys.toSlice(), ref scratch)
        for key, index in keys
        {
            Swag.require(key == expected[index])
        }
    }
}

// A page group of unique positions must keep the same locks, collapses
// and errors as the general position grouping path.
#test
{
    let sphere  = icosphere(3)
    let points  = sphere.positions.toSlice()
    let indices = sphere.indices.toSlice()
    var locks: Array!{bool}
    locks.resize(points.count)
    for vertex in points.count
    {
        locks[vertex] = vertex % 23 == 0
    }

    var reference = MeshSimplifier.withPositions(points)
    reference.initTriangles(indices, locks.toSlice())
    var group = MeshSimplifier.createUnique(points, indices, locks.toSlice())
    for _ in 2
    {
        let target = reference.triangles().count / 6 * 3
        Swag.require(reference.reduce(target, 0.5))
        Swag.require(group.reduce(target, 0.5))
        Swag.require(group.triangles() == reference.triangles())
        Swag.require(group.error() == reference.error())
    }
}

// Row offsets must include unused positions and the empty row of a seam
// copy. Both copies contribute triangles in source order to vertex zero.
#test
{
    const Points: [7] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}, {2, 2, 2},
                                 {0, 0, 0}, {0, 0, 1}, {3, 3, 3}]
    const Input:      [12] u32 = [4, 2, 1, 1, 2, 5, 0, 5, 2, 4, 0, 1]
    const Firsts:     [8] u32  = [0, 2, 4, 7, 7, 7, 9, 9]
    const Neighbours: [9] u32  = [0, 2, 0, 1, 0, 1, 2, 1, 2]
    let mesh = MeshSimplifier.create(Points, Input)
    Swag.require(mesh.firsts.toSlice() == Firsts[0 to])
    Swag.require(mesh.adjacency.toSlice() == Neighbours[0 to])
}

// Moving the center onto rim vertex one would turn over or flatten the
// triangle on edge 2-3. Vertex two is safe, regardless of corner order.
#test
{
    for variant in 2
    {
        let inset = variant ? 1_f32 : 0.25_f32
        let points: [6] Vector3 = [{0, 0, 0}, {2, 0, 0}, {inset, inset, 0},
                                   {0, 2, 0}, {-2, 0, 0}, {0, -2, 0}]
        for rotation in 3
        {
            var indices: Array!{u32}
            for edge in 5
            {
                let triangle: [3] u32 = [0, cast(u32, edge + 1), cast(u32, (edge + 1) % 5 + 1)]
                for corner in 3
                {
                    indices.add(triangle[(corner + rotation) % 3])
                }
            }

            var mesh = MeshSimplifier.create(points, indices.toSlice())
            Swag.require(mesh.reduce(9, 0))
            Swag.require(mesh.triangles().count == 9)
            for triangle in 3
            {
                Swag.require(mesh.triangles()[triangle * 3 + (3 - rotation) % 3] == 2)
            }
        }
    }
}

// Two different positions share the first slot of a 16-slot table.
// Each must find its own first vertex across collisions and repeats.
#test
{
    let zero: [3] u32 = [0, 0, 0]
    let slot          = Hash.hash32(zero) & 15
    var other         = 0_f32
    for number in 1 until 1024
    {
        let value         = cast(f32, number)
        let bits: [3] u32 = [0, cast #bit (u32, value), 0]
        if (Hash.hash32(bits) & 15) == slot
        {
            other = value
            break
        }
    }

    Swag.require(other > 0)
    let negative = cast #bit (f32, 0x8000_0000_u32)
    let points: [6] Vector3 = [{}, {0, other, 0}, {negative, 0, 0},
                               {0, other, 0}, {}, {0, other, 0}]
    const Exact:  [6] u32 = [0, 1, 2, 1, 0, 1]
    const Merged: [6] u32 = [0, 1, 0, 1, 0, 1]
    let mesh = MeshSimplifier.withPositions(points)
    Swag.require(mesh.canonical.toSlice() == Exact[0 to])
    Swag.require(mesh.wedges[0] == 4 and mesh.wedges[4] == 0)
    Swag.require(mesh.locked[1] and not mesh.locked[0])
    let pages = canonicalMeshPositions!{true}(points)
    Swag.require(pages.toSlice() == Merged[0 to])
}

// Alternate the attribute copy used by each strip. Every interior row is
// a seam, and each side must keep exactly its two horizontal neighbours.
#test
{
    const Side   = 12_u32
    const Stride = Side + 1
    const Plane  = Stride * Stride
    var points: Array!{Vector3}
    for _ in 2
    {
        for y in Stride
        {
            for x in Stride
            {
                points.add(Vector3{cast(f32, x), cast(f32, y), 0})
            }
        }
    }

    var indices: Array!{u32}
    for y in Side
    {
        for x in Side
        {
            let a = (y % 2) * Plane + y * Stride + x
            let b = a + Stride
            indices.add([a, a + 1, b + 1, a, b + 1, b])
        }
    }

    var mesh = MeshSimplifier.create(points.toSlice(), indices.toSlice())
    Swag.require(mesh.reduce(indices.count - 6, 0))
    for copy in 2
    {
        for y in 1_u32 until Side
        {
            for x in 1_u32 until Side
            {
                let vertex = copy * Plane + y * Stride + x
                let start  = mesh.seamFirsts[vertex]
                Swag.require(mesh.seamFirsts[vertex + 1] == start + 2)
                Swag.require(mesh.seamEnds[start] == vertex - 1)
                Swag.require(mesh.seamEnds[start + 1] == vertex + 1)
            }
        }
    }

    Swag.require(mesh.reduce(indices.count / 2, 0))
    Swag.require(mesh.error() == 0)
}

// Invalid, degenerate and trailing corners are skipped in both paths.
// A caller lock must still apply to the same position.
#test
{
    const Points: [6] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0},
                                 {0, 0, 1}, {2, 2, 2}, {2, 2, 2}]
    const Faces: [12] u32 = [0, 2, 1, 0, 1, 3, 1, 2, 3, 2, 0, 3]
    const Input: [20] u32 = [0, 2, 1, 0, 1, 3, 2, 2, 3, 1, 2, 3, 9, 2, 0, 2, 0, 3, 0, 1]
    const Locks: [4] bool = [false, true, false, false]
    for count in [4_u64, 6]
    {
        var mesh = MeshSimplifier.withPositions(Points[0 until count])
        mesh.initTriangles(Input, Locks)
        Swag.require(mesh.triangles() == Faces[0 to])
        Swag.require(mesh.locked.toSlice()[0 until 4] == Locks[0 to])
        Swag.require(mesh.quadrics[0].w > 0)
    }
}

// Count only retained faces, using canonical IDs for split positions and
// face numbers in the compacted index buffer. Vertex 3 is never referenced.
#test
{
    const Points: [6] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0},
                                 {5, 5, 5}, {0, 0, 1}, {0, 0, 0}]
    const Input:    [17] u32 = [0, 1, 5, 5, 1, 2, 4, 7, 2, 0, 2, 4, 1, 4, 5, 2, 0]
    const Offsets:  [7] u32  = [0, 3, 5, 7, 7, 9, 9]
    const Adjacent: [9] u32  = [0, 1, 2, 0, 2, 0, 1, 1, 2]
    let rejected = MeshSimplifier.create(Points, Input[0 until 5])
    Swag.require(rejected.triangles().count == 0 and rejected.adjacency.isEmpty())
    Swag.require(rejected.firsts.count == Points.count + 1)
    for offset in rejected.firsts
    {
        Swag.require(offset == 0)
    }

    let mesh = MeshSimplifier.create(Points, Input)
    Swag.require(mesh.triangles().count == 9)
    Swag.require(mesh.firsts.toSlice() == Offsets[0 to])
    Swag.require(mesh.adjacency.toSlice() == Adjacent[0 to])
}

// Copies of a vertex that no triangle uses, as welding leaves them, hold no side of a seam: a grid
// simplifies as it does without them, whichever copy its triangles use and however many there are.
// A caller's lock on an unused copy still holds the position.
#test
{
    const Side = 12_u32
    let stride = Side + 1
    let plane  = stride * stride
    var single: Array!{Vector3}
    for index in plane
    {
        single.add(Vector3{cast(f32, index % stride), cast(f32, index / stride), 0})
    }

    var faces: Array!{u32}
    for y in Side
    {
        for x in Side
        {
            let a = y * stride + x
            let b = a + stride
            faces.add([a, a + 1, b + 1, a, b + 1, b])
        }
    }

    var control = MeshSimplifier.create(single.toSlice(), faces.toSlice())
    discard control.reduce(0, 1e-4)
    Swag.require(control.triangles().count * 2 < faces.count)

    for copies in [2_u32, 3, 4]
    {
        for used in copies
        {
            var points: Array!{Vector3}
            for _ in copies
            {
                points.add(single.toSlice())
            }

            var indices: Array!{u32}
            for index in faces
            {
                indices.add(used * plane + index)
            }

            var mesh = MeshSimplifier.create(points.toSlice(), indices.toSlice())
            discard mesh.reduce(0, 1e-4)
            let triangles = mesh.triangles()
            Swag.require(triangles.count == control.triangles().count, "an unused copy kept triangles")
            for index, at in triangles
            {
                Swag.require(index == used * plane + control.triangles()[at])
            }
        }
    }

    // Vertex 5 * stride + 5 is inside the grid. Its unused copy carries the lock.
    var points: Array!{Vector3}
    points.add(single.toSlice())
    points.add(single.toSlice())
    let inside = 5 * stride + 5
    var locks: Array!{bool}
    locks.resize(points.count)
    locks[plane + inside] = true
    var mesh = MeshSimplifier.withPositions(points.toSlice())
    mesh.initTriangles(faces.toSlice(), locks.toSlice())
    discard mesh.reduce(0, 1e-4)
    var kept = false
    for index in mesh.triangles()
    {
        kept = kept or index == inside
    }

    Swag.require(kept, "a locked position moved")
}

// Bands of a grid that use two identical copies of each vertex cook to the levels of the grid with
// one copy. Copies that differ in a texture coordinate still keep each triangle on its side.
#test
{
    func bands(copies: u32, split: bool)->Primitive
    {
        const Side = 24_u32
        let stride = Side + 1
        var result:    #returntype
        var texCoords: Array!{Vector2}
        for copy in copies
        {
            for index in stride * stride
            {
                let x = cast(f32, index % stride)
                let y = cast(f32, index / stride)
                result.positions.add(Vector3{x, y, 0})
                result.normals.add(Vector3.UnitZ)
                texCoords.add(Vector2{x + (split ? copy * 100_f32 : 0), y})
            }
        }

        result.texCoordSets.add(#move texCoords)
        for y in Side
        {
            for x in Side
            {
                let a = (y / 4 % copies) * stride * stride + y * stride + x
                let b = a + stride
                result.indices.add([a, a + 1, b + 1, a, b + 1, b])
            }
        }

        return result
    }

    let one    = bands(1, false)
    let two    = bands(2, false)
    let seam   = bands(2, true)
    let single = MeshCook.cook(ref one)
    let welded = MeshCook.cook(ref two)
    let split  = MeshCook.cook(ref seam)
    Swag.require(single.levels.count >= 2 and
                 welded.levels.count == single.levels.count and
                 split.levels.count >= 2)
    for bytes, level in single.levels
    {
        let expected = expect geometryOf(bytes.toSlice())
        let actual   = expect geometryOf(welded.levels[level].toSlice())
        Swag.require(actual.view.indices.count == expected.view.indices.count, "identical copies kept triangles")
    }

    for bytes in split.levels
    {
        let geometry = expect geometryOf(bytes.toSlice())
        let view     = geometry.view
        for triangle in view.indices.count / 3
        {
            let first = view.vertices[view.indices[triangle * 3]].texCoord.x >= 50
            for corner in 3_u32
            {
                Swag.require((view.vertices[view.indices[triangle * 3 + corner]].texCoord.x >= 50) == first, "a triangle crosses the seam")
            }
        }
    }
}

// A crown of separate leaves, each two triangles and four seam-free corners, is all border: it does
// not reduce until it is relaxed. It then reduces leaf by leaf, for an error of about the size of a
// leaf, and a corner that the caller locked stays.
#test
{
    const Leaves = 1024_u32
    const Size   = 0.01_f32
    var positions: Array!{Vector3}
    var indices:   Array!{u32}
    var locked:    Array!{bool}
    for leaf in Leaves
    {
        let first  = cast(u32, positions.count)
        let corner = Vector3{cast(f32, leaf % 32), cast(f32, leaf / 32), cast(f32, leaf % 7)} * 0.05
        positions.add(corner)
        positions.add(corner + {Size, 0, 0})
        positions.add(corner + {Size, Size, 0})
        positions.add(corner + {0, Size, 0})
        indices.add([first, first + 1, first + 2, first, first + 2, first + 3])
    }

    locked.resize(positions.count)
    locked[400] = true
    let target     = indices.count / 24 * 3
    var simplifier = MeshSimplifier.createUnique(positions.toSlice(), indices.toSlice(), locked.toSlice())
    Swag.require(not simplifier.reduce(target, 1) and simplifier.triangles().count == indices.count)
    Swag.require(simplifier.isAggregate())

    simplifier.relax()
    discard simplifier.reduce(target, Size / 10)
    Swag.require(simplifier.triangles().count == indices.count, "a leaf vanishes for less than its size")
    Swag.require(simplifier.reduce(target, 1), "the leaves do not reduce")
    Swag.require(simplifier.error() > Size / 4 and simplifier.error() < Size * 2)
    Swag.require(simplifier.triangles().count >= target / 2, "the reduction goes far past its target")

    // Down to nothing but what holds the locked corner.
    discard simplifier.reduce(0, 1)
    for index in simplifier.triangles()
    {
        Swag.require(index / 4 == 100)
    }
}

// Two halves of a strip share the positions of a seam with other coordinates. Relaxed, a position
// of the seam moves whole, and each triangle keeps the vertices of its own half.
#test
{
    const Rows = 16_u32
    var positions: Array!{Vector3}
    var indices:   Array!{u32}
    for side in 2_u32
    {
        for row in Rows + 1
        {
            positions.add({cast(f32, side), cast(f32, row), 0})
            positions.add({cast(f32, side) + 1, cast(f32, row), 0})
        }
    }

    for side in 2_u32
    {
        for row in Rows
        {
            let at = side * (Rows + 1) * 2 + row * 2
            indices.add([at, at + 1, at + 3, at, at + 3, at + 2])
        }
    }

    var simplifier = MeshSimplifier.create(positions.toSlice(), indices.toSlice())
    Swag.require(not simplifier.isAggregate(), "a strip in one piece counts as many")
    simplifier.relax()
    discard simplifier.reduce(12, 0.001)
    let triangles = simplifier.triangles()
    Swag.require(triangles.count and triangles.count <= 24, "a flat strip keeps the vertices along its border")
    var area = 0.0_f32
    for triangle in triangles.count / 3
    {
        let a = triangles[triangle * 3]
        let b = triangles[triangle * 3 + 1]
        let c = triangles[triangle * 3 + 2]
        let half = (Rows + 1) * 2
        Swag.require(a / half == b / half and b / half == c / half, "a triangle takes a vertex of the other half")
        area += (positions[b] - positions[a]).cross(positions[c] - positions[a]).length() / 2
    }

    Swag.require(Math.abs(area - 2 * Rows) < 0.001, "the strip loses surface")
}
