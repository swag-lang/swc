#global public

using Core, Core.Math

// Reduces the triangles of an indexed mesh by collapsing edges under a quadric error, for levels
// of detail (std.prism.024).
//
// Each vertex holds the quadric of the planes of the triangles around it, weighted by their area:
// moving the vertex to a point costs the mean squared distance from that point to those planes.
// Collapsing a vertex into a neighbour merges its quadric into the neighbour's, so a vertex always
// measures its distance to every original plane it absorbed, and the error of a collapse is the
// square root of that cost at the neighbour, in position units. [[Prism.MeshSimplifier.reduce]]
// collapses the cheapest edges first, in passes of collapses that touch no common triangle, until
// the mesh holds the indices asked for or the next collapse would pass the error asked for.
//
// Only vertices strictly inside the surface move. A vertex is locked when another vertex shares its
// position (an attribute seam: texture coordinates, normals or colors differ across it), when it
// lies on a border (an edge of one triangle) or on an edge of more than two triangles: borders and
// seams keep their exact shape, so the levels of a primitive keep their outline and their texture
// charts. A collapse is refused when it would turn a triangle over or join two parts of the surface
// that only meet at the collapsed edge, so a closed, consistently oriented surface stays closed and
// oriented, and its topology does not change.
//
// Collapses only move a vertex onto one of its neighbours: the result keeps the vertices of the
// source, and its indices name them. The work is deterministic: the same mesh gives the same
// triangles. Successive calls to [[Prism.MeshSimplifier.reduce]] continue from the triangles of
// the previous one, which gives the nested levels of a chain, each with the largest error of all
// the collapses that built it.
struct MeshSimplifier
{
    positions: [..] const Vector3
    indices:   Array!{u32}               // Current triangles over the vertices of the source.
    canonical: Array!{u32}               // First vertex of each vertex's position, in position order.
    locked:    Array!{bool}              // Whether each canonical vertex may not move.
    quadrics:  Array!{SimplifyQuadric}   // Quadric of each canonical vertex.
    largest:   f64                       // Largest error of a collapse made, squared.

    // Work arrays of a pass, kept between passes.
    adjacency:  Array!{u32}       // Triangles around each canonical vertex, as runs of `firsts`.
    firsts:     Array!{u32}       // First entry of each vertex in `adjacency`, then the count of entries.
    cursors:    Array!{u32}       // Next entry of each vertex while `adjacency` is filled.
    candidates: Array!{u64}       // Each possible collapse, as `from << 32 | onto`.
    keys:       Array!{u64}       // Candidates by error, as `error bits << 32 | candidate`.
    touched:    Array!{bool}      // Vertices a collapse of the pass already involves.
    collapse:   Array!{u32}       // Vertex each vertex moves onto in the pass, itself when it stays.
    ringA:      Array!{u32}
    ringB:      Array!{u32}
}

// The quadric of a set of planes, `x^T A x + 2 b.x + c`, and the sum of their weights.
#[Swag.NoDoc]
struct SimplifyQuadric
{
    a00: f64
    a01: f64
    a02: f64
    a11: f64
    a12: f64
    a22: f64
    b0:  f64
    b1:  f64
    b2:  f64
    c:   f64
    w:   f64
}

impl SimplifyQuadric
{
    // Returns the quadric of the plane through `p0`, `p1` and `p2`, weighted by its area, or a zero
    // one for a degenerate triangle.
    func of(p0, p1, p2: Vector3)->SimplifyQuadric
    {
        var result: #returntype
        let ux = cast(f64, p1.x) - p0.x
        let uy = cast(f64, p1.y) - p0.y
        let uz = cast(f64, p1.z) - p0.z
        let vx = cast(f64, p2.x) - p0.x
        let vy = cast(f64, p2.y) - p0.y
        let vz = cast(f64, p2.z) - p0.z
        var nx = uy * vz - uz * vy
        var ny = uz * vx - ux * vz
        var nz = ux * vy - uy * vx
        let length = Math.sqrt(nx * nx + ny * ny + nz * nz)
        if length <= 0
        {
            return result
        }

        nx /= length
        ny /= length
        nz /= length
        let d    = -(nx * p0.x + ny * p0.y + nz * p0.z)
        let area = length * 0.5
        result.a00 = area * nx * nx
        result.a01 = area * nx * ny
        result.a02 = area * nx * nz
        result.a11 = area * ny * ny
        result.a12 = area * ny * nz
        result.a22 = area * nz * nz
        result.b0  = area * nx * d
        result.b1  = area * ny * d
        result.b2  = area * nz * d
        result.c   = area * d * d
        result.w   = area
        return result
    }

    mtd add(other: SimplifyQuadric)
    {
        .a00 += other.a00
        .a01 += other.a01
        .a02 += other.a02
        .a11 += other.a11
        .a12 += other.a12
        .a22 += other.a22
        .b0 += other.b0
        .b1 += other.b1
        .b2 += other.b2
        .c += other.c
        .w += other.w
    }

    // Returns the mean squared distance from `point` to the planes of the quadric.
    mtd const error(point: Vector3)->f64
    {
        if .w <= 0
        {
            return 0
        }

        let x = cast(f64, point.x)
        let y = cast(f64, point.y)
        let z = cast(f64, point.z)
        let r = x * (.a00 * x + 2 * (.a01 * y + .a02 * z + .b0)) +
                y * (.a11 * y + 2 * (.a12 * z + .b1)) +
                z * (.a22 * z + 2 * .b2) + .c
        return Math.abs(r) / .w
    }
}

impl MeshSimplifier
{
    // Prepares the simplification of the triangles `indices` over the vertices at `positions`,
    // which the simplifier reads until it is dropped. Triangles whose corners share a position
    // are left out.
    func create(positions: [..] const Vector3, indices: [..] const u32)->MeshSimplifier
    {
        var result = MeshSimplifier{positions: positions}
        result.groupPositions()
        for triangle in indices.count / 3
        {
            let a = indices[triangle * 3]
            let b = indices[triangle * 3 + 1]
            let c = indices[triangle * 3 + 2]
            if a >= positions.count or b >= positions.count or c >= positions.count
            {
                continue
            }

            let ca = result.canonical[a]
            let cb = result.canonical[b]
            let cc = result.canonical[c]
            if ca != cb and cb != cc and ca != cc
            {
                result.indices.add(a)
                result.indices.add(b)
                result.indices.add(c)
            }
        }

        result.lockBorders()
        result.quadrics.resize(positions.count)
        for triangle in result.indices.count / 3
        {
            let a       = result.indices[triangle * 3]
            let b       = result.indices[triangle * 3 + 1]
            let c       = result.indices[triangle * 3 + 2]
            let quadric = SimplifyQuadric.of(positions[a], positions[b], positions[c])
            result.quadrics[result.canonical[a]].add(quadric)
            result.quadrics[result.canonical[b]].add(quadric)
            result.quadrics[result.canonical[c]].add(quadric)
        }

        return result
    }

    // Returns the current triangles, three indices of source vertices each.
    mtd const triangles()->[..] const u32 => .indices.toSlice()

    // Returns the largest error of the collapses made so far, in position units: how far the
    // surface may have moved from the source.
    mtd const error()->f32 => cast(f32, Math.sqrt(.largest))

    // Collapses edges, cheapest first, until the mesh holds at most `targetIndexCount` indices,
    // or until no collapse is left whose error stays within `maxError` position units. Returns
    // whether it reached the target.
    mtd reduce(targetIndexCount: u64, maxError: f32)->bool
    {
        let limit = cast(f64, maxError) * maxError
        while .indices.count > targetIndexCount
        {
            if not .pass(targetIndexCount, limit)
            {
                break
            }
        }

        return .indices.count <= targetIndexCount
    }
}

private impl MeshSimplifier
{
    // Gives each vertex the first vertex of its position, and locks the positions that several
    // vertices share.
    mtd groupPositions()
    {
        let count     = .positions.count
        let positions = .positions
        var order: Array!{u32}
        order.resize(count)
        for vertex in count
        {
            order[vertex] = cast(u32, vertex)
        }

        let compare = func|positions|(a, b: u32)->s32
        {
            let order = positionOrder(positions[a], positions[b])
            if order
            {
                return order
            }

            return a < b ? -1 : (a > b ? 1 : 0)
        }

        order.sort(compare)
        .canonical.resize(count)
        .locked.resize(count)
        var start = 0_u64
        while start < count
        {
            var end   = start + 1
            let first = order[start]
            while end < count and positionOrder(positions[first], positions[order[end]]) == 0
            {
                end += 1
            }

            // The run is sorted by index: its first vertex is the smallest.
            for position in start until end
            {
                .canonical[order[position]] = first
            }

            if end - start > 1
            {
                .locked[first] = true
            }

            start = end
        }
    }

    // Locks the vertices of the edges that one triangle, or more than two, holds.
    mtd lockBorders()
    {
        var edges: Array!{u64}
        for triangle in .indices.count / 3
        {
            for corner in 3
            {
                let a = .canonical[.indices[triangle * 3 + corner]]
                let b = .canonical[.indices[triangle * 3 + (corner + 1) % 3]]
                edges.add((cast(u64, Math.min(a, b)) << 32) | Math.max(a, b))
            }
        }

        Slice.sort(edges.toSlice())
        var start = 0_u64
        while start < edges.count
        {
            var end = start + 1
            while end < edges.count and edges[end] == edges[start]
            {
                end += 1
            }

            if end - start != 2
            {
                let low  = cast(u32, edges[start] & 0xFFFF_FFFF)
                let high = cast(u32, edges[start] >> 32)
                .locked[low]  = true
                .locked[high] = true
            }

            start = end
        }
    }

    // Lists the triangles around each canonical vertex.
    mtd buildAdjacency()
    {
        let count = .positions.count
        .firsts.clear()
        .firsts.resize(count + 1)
        for index in .indices
        {
            .firsts[.canonical[index] + 1] += 1
        }

        for vertex in count
        {
            .firsts[vertex + 1] += .firsts[vertex]
        }

        .adjacency.resize(.indices.count)
        .cursors.resize(count)
        for vertex in count
        {
            .cursors[vertex] = .firsts[vertex]
        }

        for triangle in .indices.count / 3
        {
            for corner in 3
            {
                let vertex = .canonical[.indices[triangle * 3 + corner]]
                .adjacency[.cursors[vertex]] = cast(u32, triangle)
                .cursors[vertex] += 1
            }
        }
    }

    // Returns the triangles around canonical vertex `vertex`.
    mtd const around(vertex: u32)->[..] const u32 => .adjacency.toSlice()[.firsts[vertex] until .firsts[vertex + 1]]

    // Fills `ring` with the canonical vertices that share a triangle with canonical vertex
    // `vertex`, each once.
    mtd const ringOf(vertex: u32, ring: *Array!{u32})
    {
        ring.clear()
        for triangle in .around(vertex)
        {
            for corner in 3
            {
                let other = .canonical[.indices[triangle * 3 + corner]]
                if other != vertex and not ring.contains(other)
                {
                    ring.add(other)
                }
            }
        }
    }

    // Reports whether collapsing canonical vertex `from` onto canonical vertex `onto` keeps the
    // surface a surface: the vertices both see are exactly the far corners of the triangles of
    // their edge.
    mtd keepsTopology(from, onto: u32)->bool
    {
        .ringOf(from, ref .ringA)
        .ringOf(onto, ref .ringB)
        var common = 0_u32
        for vertex in .ringA where .ringB.contains(vertex)
        {
            common += 1
        }

        var shared = 0_u32
        for triangle in .around(from)
        {
            for corner in 3 where .canonical[.indices[triangle * 3 + corner]] == onto
            {
                shared += 1
            }
        }

        return shared == 2 and common == 2
    }

    // Reports whether moving canonical vertex `from` to the position of `onto` turns over, or
    // flattens, a triangle around it that does not hold `onto`.
    mtd const flips(from, onto: u32)->bool
    {
        let target = .positions[onto]
        for triangle in .around(from)
        {
            var corners: [3] Vector3
            var moved:   [3] Vector3
            var holds = false
            for corner in 3
            {
                let vertex = .indices[triangle * 3 + corner]
                let common = .canonical[vertex]
                holds = holds or common == onto
                corners[corner] = .positions[vertex]
                moved[corner]   = common == from ? target : corners[corner]
            }

            if holds
            {
                continue
            }

            let before = (corners[1] - corners[0]).cross(corners[2] - corners[0])
            let after  = (moved[1] - moved[0]).cross(moved[2] - moved[0])
            if before.dot(after) <= 0.01 * before.length() * after.length()
            {
                return true
            }
        }

        return false
    }

    // Makes one pass of collapses that touch no common triangle, cheapest first, until the mesh
    // would reach `target` indices or the next collapse costs more than `limit`, a squared error.
    // Returns whether it collapsed anything.
    mtd pass(target: u64, limit: f64)->bool
    {
        .buildAdjacency()

        // Each edge from a free vertex, toward the vertex of that triangle it would move onto.
        .candidates.clear()
        for triangle in .indices.count / 3
        {
            for corner in 3
            {
                let a = .indices[triangle * 3 + corner]
                let b = .indices[triangle * 3 + (corner + 1) % 3]
                if not .locked[.canonical[a]]
                {
                    .candidates.add((cast(u64, a) << 32) | b)
                }

                if not .locked[.canonical[b]]
                {
                    .candidates.add((cast(u64, b) << 32) | a)
                }
            }
        }

        Slice.sort(.candidates.toSlice())
        .keys.clear()
        for candidate, index in .candidates
        {
            if index and .candidates[index - 1] == candidate
            {
                continue
            }

            let from  = cast(u32, candidate >> 32)
            let onto  = cast(u32, candidate & 0xFFFF_FFFF)
            let error = .quadrics[from].error(.positions[onto])
            if error <= limit
            {
                let bits = cast #bit (u32, cast(f32, error))
                .keys.add((cast(u64, bits) << 32) | index)
            }
        }

        Slice.sort(.keys.toSlice())
        let count = .positions.count
        .touched.clear()
        .touched.resize(count)
        .collapse.resize(count)
        for vertex in count
        {
            .collapse[vertex] = cast(u32, vertex)
        }

        // A collapse of a vertex inside the surface removes the two triangles of its edge.
        let removable = (.indices.count - target + 2) / 3
        var removed   = 0_u64
        var collapsed = false
        for key in .keys
        {
            let candidate = .candidates[key & 0xFFFF_FFFF]
            let from      = cast(u32, candidate >> 32)
            let vertex    = cast(u32, candidate & 0xFFFF_FFFF)
            let onto      = .canonical[vertex]
            if .touched[from] or .touched[onto] or not .keepsTopology(from, onto) or .flips(from, onto)
            {
                continue
            }

            // The triangles around the vertex stay as they are for the rest of the pass, so that
            // each check above sees the triangles the collapses produce.
            .collapse[from] = vertex
            .touched[from]  = true
            for neighbour in .ringA
            {
                .touched[neighbour] = true
            }

            .largest = Math.max(.largest, .quadrics[from].error(.positions[vertex]))
            .quadrics[onto].add(.quadrics[from])
            collapsed = true
            removed += 2
            if removed >= removable
            {
                break
            }
        }

        if not collapsed
        {
            return false
        }

        var kept = 0_u64
        for triangle in .indices.count / 3
        {
            let a  = .collapse[.indices[triangle * 3]]
            let b  = .collapse[.indices[triangle * 3 + 1]]
            let c  = .collapse[.indices[triangle * 3 + 2]]
            let ca = .canonical[a]
            let cb = .canonical[b]
            let cc = .canonical[c]
            if ca == cb or cb == cc or ca == cc
            {
                continue
            }

            .indices[kept]     = a
            .indices[kept + 1] = b
            .indices[kept + 2] = c
            kept += 3
        }

        .indices.resize(kept)
        return true
    }
}

// Orders two positions by the bits of their coordinates: zero when they are the same position.
private func positionOrder(a, b: Vector3)->s32
{
    let left:  [3] u32 = [cast #bit (u32, a.x), cast #bit (u32, a.y), cast #bit (u32, a.z)]
    let right: [3] u32 = [cast #bit (u32, b.x), cast #bit (u32, b.y), cast #bit (u32, b.z)]
    for axis in 3
    {
        if left[axis] != right[axis]
        {
            return left[axis] < right[axis] ? -1 : 1
        }
    }

    return 0
}
