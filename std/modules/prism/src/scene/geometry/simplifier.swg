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
// Borders keep their exact shape: a vertex on a border (an edge of one triangle) or on an edge of
// more than two triangles never moves, so the levels of a primitive keep their outline. Attribute
// seams, where two vertices share a position because texture coordinates, normals or colors differ
// across it, keep their place on the surface: a seam vertex moves only along its seam, onto the
// next vertex of the same seam, both of its vertices at once, each onto the vertex of its own side,
// so every triangle keeps the attributes of its side and texture charts keep their outline. A
// position held by more than two vertices, where seams meet, never moves. A collapse is refused when
// it would turn a triangle over or join two parts of the surface that only meet at the collapsed
// edge, so a closed, consistently oriented surface stays closed and oriented, and its topology does
// not change. A cook that needs fewer triangles than that allows relaxes these rules
// ([[MeshSimplifier.relax]]).
//
// Collapses only move a vertex onto one of its neighbours: the result keeps the vertices of the
// source, and its indices name them. The work is deterministic: the same mesh gives the same
// triangles. Successive calls to [[Prism.MeshSimplifier.reduce]] continue from the triangles of
// the previous one, which gives the nested levels of a chain, each with the largest error of all
// the collapses that built it.
struct MeshSimplifier
{
    positions: [..] const Vector3
    indices:   Array!{u32}      // Current triangles over the vertices of the source.
    canonical: Array!{u32}      // First vertex of each vertex's position, in position order.
    wedges:    Array!{u32}      // The other vertex of a position two vertices hold, `NoWedge` otherwise.
    locked:    Array!{bool}     // Whether each canonical vertex may not move.
    pinned:    Array!{bool}     // Those the caller locked, which stay locked once relaxed; empty for none.
    internal preserveOutline: bool
    relaxed:   bool     // Whether borders move and pieces of the surface can vanish ([[relax]]).
    quadrics:  Array!{SimplifyQuadric}     // Quadric of each canonical vertex.
    largest:   f64      // Largest error of a collapse made, squared.

    // A reference point of the accepted surface for building and evaluating quadrics.
    private quadricOrigin: Vector3

    // Set once while grouping. Unique positions can use vertex IDs
    // directly throughout every subsequent reduction.
    private sharedPositions: bool

    // Work arrays of a pass, kept between passes.
    adjacency:  Array!{u32}      // Triangles around each canonical vertex, as runs of `firsts`.
    firsts:     Array!{u32}      // First entry of each vertex in `adjacency`, then the count of entries.
    cursors:    Array!{u32}      // Next entry of each vertex while `adjacency` is filled.
    candidates: Array!{u64}      // Each possible collapse, as `from << 32 | onto`.
    keys:       Array!{u64}      // Candidates by error, as `error bits << 32 | candidate`.
    touched:    Array!{bool}     // Vertices a collapse of the pass already involves.
    collapse:   Array!{u32}      // Vertex each vertex moves onto in the pass, itself when it stays.
    edges:      Array!{u64}      // Edges between vertices, as `low << 32 | high`, then the edges of one triangle both ways.
    seamFirsts: Array!{u32}      // First entry of each vertex in `seamEnds`, then the count of entries.
    seamEnds:   Array!{u32}      // Vertices each vertex shares an edge of one triangle with: its seam or border neighbours.
    ringA:      Array!{u32}      // Neighbours of the vertex being collapsed.
    ringB:      Array!{u32}      // Edge counts during border detection, then membership marks for the source ring.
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
    func of(p0, p1, p2: Vector3)->SimplifyQuadric => of(p0, p1, p2, {})

    // Sets the plane offset in the same frame used to evaluate a collapse.
    private func of(p0, p1, p2, origin: Vector3)->SimplifyQuadric
    {
        var result: #returntype
        let ux     = cast(f64, p1.x) - p0.x
        let uy     = cast(f64, p1.y) - p0.y
        let uz     = cast(f64, p1.z) - p0.z
        let vx     = cast(f64, p2.x) - p0.x
        let vy     = cast(f64, p2.y) - p0.y
        let vz     = cast(f64, p2.z) - p0.z
        var nx     = uy * vz - uz * vy
        var ny     = uz * vx - ux * vz
        var nz     = ux * vy - uy * vx
        let length = Math.sqrt(nx * nx + ny * ny + nz * nz)
        if length <= 0
        {
            return result
        }

        nx /= length
        ny /= length
        nz /= length
        let x    = cast(f64, p0.x) - origin.x
        let y    = cast(f64, p0.y) - origin.y
        let z    = cast(f64, p0.z) - origin.z
        let d    = -(nx * x + ny * y + nz * z)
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
        .b0  += other.b0
        .b1  += other.b1
        .b2  += other.b2
        .c   += other.c
        .w   += other.w
    }

    // Returns the mean squared distance from `point` to the planes of the quadric.
    mtd const error(point: Vector3)->f64 => .error(point, {})

    private mtd const error(point, origin: Vector3)->f64
    {
        if .w <= 0
        {
            return 0
        }

        let x = cast(f64, point.x) - origin.x
        let y = cast(f64, point.y) - origin.y
        let z = cast(f64, point.z) - origin.z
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
        where result from positions
    {
        var result = withPositions(positions)
        result.initTriangles(indices, [])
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
            let changed = .sharedPositions
                          ? .pass!{true}(targetIndexCount, limit)
                          : .pass!{false}(targetIndexCount, limit)
            if not changed
            {
                break
            }
        }

        return .indices.count <= targetIndexCount
    }
}

internal impl MeshSimplifier
{
    // Part of the cache key for cooks that use this simplifier.
    const CookVersion = 5_u32

    // Weight of the plane that holds a border in place against that of a face, per squared length.
    const BorderWeight = 10.0_f64

    // Most triangles a piece of the surface has on average, and fewest pieces, for the surface to
    // count as an aggregate of small pieces ([[isAggregate]]).
    const PieceTriangles = 128_u64
    const MinPieces      = 8_u64

    // Cookers can use the canonical positions to decide whether to weld
    // identical attributes before supplying the triangles.
    func withPositions(positions: [..] const Vector3)->MeshSimplifier
    {
        var result = MeshSimplifier{positions: positions}
        result.groupPositions()
        return result
    }

    // The caller has already established that every position is distinct.
    func createUnique(positions: [..] const Vector3, indices: [..] const u32, locked: [..] const bool)->MeshSimplifier
        where result from positions
    {
        var result = MeshSimplifier{positions: positions}
        result.canonical.resize(positions.count)
        result.wedges.resize(positions.count)
        result.locked.resize(positions.count)
        for vertex in positions.count
        {
            result.canonical[vertex] = cast(u32, vertex)
            result.wedges[vertex]    = NoWedge
        }

        result.initTriangles(indices, locked)
        return result
    }

    // Reports whether the current triangles are many small separate pieces, as leaves and grass are.
    // A surface of few pieces, as a tile of terrain, has to keep its border: a neighbour may meet it.
    // A piece that touches locked positions and has no border of its own goes on in what the caller
    // locked it for: it is cut out of a larger surface, and is not a leaf.
    mtd const isAggregate()->bool
    {
        var parents: Array!{u32}
        parents.resize(.positions.count)
        for ref parent, vertex in parents
        {
            deref parent = cast(u32, vertex)
        }

        // Each triangle joins at most two pairs of the pieces its corners belong to.
        var used:   Array!{bool}
        var pieces: u64
        used.resize(.positions.count)
        for triangle in .indices.count / 3
        {
            var root = MeshSimplifier.NoWedge
            for corner in 3_u64
            {
                var at = .positionAt(.indices[triangle * 3 + corner])
                if not used[at]
                {
                    used[at] = true
                    pieces   += 1
                }

                at = pieceOf(parents.toSlice(), at)
                if root == MeshSimplifier.NoWedge
                {
                    root = at
                }
                else if at != root
                {
                    parents[at] = root
                    pieces      -= 1
                }
            }
        }

        if pieces < MinPieces or .indices.count / 3 > pieces * PieceTriangles
        {
            return false
        }

        if .pinned.isEmpty()
        {
            return true
        }

        var fragments: Array!{bool}
        fragments.resize(.positions.count)
        for held, vertex in .pinned where held and used[vertex]
        {
            fragments[pieceOf(parents.toSlice(), cast(u32, vertex))] = true
        }

        for edge in .ownBorder()
        {
            fragments[pieceOf(parents.toSlice(), cast(u32, edge >> 32))] = false
        }

        for fragment in fragments where fragment
        {
            pieces -= 1
        }

        return pieces >= MinPieces and .indices.count / 3 <= pieces * PieceTriangles
    }

    // Reports whether half the triangles or more have an open edge, as a frond of many leaflets on
    // one stem does. A tile of a surface only opens along its outline.
    mtd const isMostlyBorder()->bool => .ownBorder().count * 6 >= .indices.count

    private mtd const positionAt(vertex: u32)->u32 => .canonical.isEmpty() ? vertex : .canonical[vertex]

    private func pieceOf(parents: [..] u32, vertex: u32)->u32
    {
        var at = vertex
        while parents[at] != at
        {
            parents[at] = parents[parents[at]]
            at = parents[at]
        }

        return at
    }

    // Lists the edges of one triangle, as `low << 32 | high`, apart from those between two positions
    // the caller locked: a triangle the simplifier does not hold may be on their other side.
    private mtd const ownBorder()->Array!{u64}
    {
        var edges: Array!{u64}
        edges.reserve(.indices.count)
        for triangle in .indices.count / 3
        {
            for corner in 3_u64
            {
                let p = .positionAt(.indices[triangle * 3 + corner])
                let q = .positionAt(.indices[triangle * 3 + (corner + 1) % 3])
                edges.add((cast(u64, Math.min(p, q)) << 32) | Math.max(p, q))
            }
        }

        Slice.sort(edges.toSlice())
        var open = 0_u64
        for edge, at in edges
        {
            let before = at > 0 and edges[at - 1] == edge
            let after  = at + 1 < edges.count and edges[at + 1] == edge
            if before or after or (not .pinned.isEmpty() and .pinned[edge >> 32] and .pinned[edge & 0xFFFF_FFFF])
            {
                continue
            }

            edges[open] = edge
            open        += 1
        }

        edges.resize(open)
        return edges
    }

    // Lets the next reductions move borders and seams and join or drop pieces of the surface, for
    // what [[Prism.MeshSimplifier.reduce]] cannot reduce further: leaves and grass are many small
    // pieces that are all border. A plane through each border, square to its triangle, makes such a
    // move cost the distance it moves the border: a piece vanishes only once its size is within the
    // error. The positions the caller locked never move.
    mtd relax()
    {
        if .relaxed
        {
            return
        }

        .relaxed = true
        if .sharedPositions
        {
            .releaseBorders!{true}()
        }
        else
        {
            .releaseBorders!{false}()
        }
    }

    // Also locks every position marked by the caller, including its attribute wedges.
    mtd initTriangles(indices: [..] const u32, locked: [..] const bool)
    {
        if .sharedPositions
        {
            .prepareTriangles!{true}(indices, locked)
        }
        else
        {
            .prepareTriangles!{false}(indices, locked)
        }
    }
}

private impl MeshSimplifier
{
    mtd prepareTriangles!{Shared: bool}(indices: [..] const u32, locked: [..] const bool)
    {
        let positions = .positions

        // Count each accepted corner while its canonical ID is available.
        .firsts.resize(positions.count + 1)
        .indices.resize(indices.count)
        var kept = 0_u64
        for triangle in indices.count / 3
        {
            let a = indices[triangle * 3]
            let b = indices[triangle * 3 + 1]
            let c = indices[triangle * 3 + 2]
            if a >= positions.count or b >= positions.count or c >= positions.count
            {
                continue
            }

            let ca = .representative!{Shared}(a)
            let cb = .representative!{Shared}(b)
            let cc = .representative!{Shared}(c)
            if ca != cb and cb != cc and ca != cc
            {
                .indices[kept]     = a
                .indices[kept + 1] = b
                .indices[kept + 2] = c
                kept += 3
                .firsts[ca + 1]    += 1
                .firsts[cb + 1]    += 1
                .firsts[cc + 1]    += 1
            }
        }

        .indices.resize(kept)
        #static if Shared
        {
            .pairUsedWedges()
        }

        .lockBorders!{Shared}()
        for fixed, vertex in locked where fixed
        {
            if .pinned.isEmpty()
            {
                .pinned.resize(positions.count)
            }

            .pinned[.canonical[vertex]] = true
            .locked[.canonical[vertex]] = true
        }

        .quadrics.resize(positions.count)
        if kept
        {
            .quadricOrigin = positions[.indices[0]]
        }

        for triangle in .indices.count / 3
        {
            let a       = .indices[triangle * 3]
            let b       = .indices[triangle * 3 + 1]
            let c       = .indices[triangle * 3 + 2]
            let quadric = SimplifyQuadric.of(positions[a], positions[b], positions[c], .quadricOrigin)
            .quadrics[.representative!{Shared}(a)].add(quadric)
            .quadrics[.representative!{Shared}(b)].add(quadric)
            .quadrics[.representative!{Shared}(c)].add(quadric)
        }
    }
}

// Page ownership merges signed zeros. The simplifier compares the exact
// coordinate bits, including the sign of zero.
private func positionBits!{MERGE_ZERO: bool}(point: Vector3)->[3] u32
{
    return [MERGE_ZERO and point.x == 0 ? 0 : cast #bit (u32, point.x),
            MERGE_ZERO and point.y == 0 ? 0 : cast #bit (u32, point.y),
            MERGE_ZERO and point.z == 0 ? 0 : cast #bit (u32, point.z)]
}

// Store only the first vertex plus one. Its original coordinates supply
// the full key on collisions. Keep at least half the slots free.
internal func canonicalMeshPositions!{MERGE_ZERO: bool}(positions: [..] const Vector3)->Array!{u32}
{
    var capacity = 1_u64
    while capacity < positions.count * 2
    {
        capacity *= 2
    }

    var groups: Array!{u32}
    groups.resize(capacity)
    var result: #returntype
    result.resize(positions.count)
    for point, vertex in positions
    {
        let bits = positionBits!{MERGE_ZERO}(point)
        var slot = cast(u64, Hash.hash32(bits)) & (capacity - 1)
        while groups[slot]
        {
            let previous = positions[groups[slot] - 1]
            if bits == positionBits!{MERGE_ZERO}(previous)
            {
                break
            }

            slot = (slot + 1) & (capacity - 1)
        }

        if not groups[slot]
        {
            groups[slot] = cast(u32, vertex + 1)
        }

        result[vertex] = groups[slot] - 1
    }

    return result
}

// Find the first key in a bucket without breaking runs with equal hashes.
private func firstPositionKey(keys: [..] const u64, key: u64)->u64
{
    var first = 0_u64
    var end   = keys.count
    while first < end
    {
        let middle = first + (end - first) / 2
        if keys[middle] < key
        {
            first = middle + 1
        }
        else
        {
            end = middle
        }
    }

    return first
}

// Keep the lowest original vertex even when different positions have the same hash.
private func writeCanonicalRange(positions: [..] const Vector3, keys: [..] const u64, output: [*] u32)
{
    var start = 0_u64
    var collision: Array!{u32}
    while start < keys.count
    {
        let hash = keys[start] >> 32
        var end  = start + 1
        while end < keys.count and keys[end] >> 32 == hash
        {
            end += 1
        }

        // Ordinary positions have one vertex. A short equal-hash run is usually a UV seam.
        if end - start <= 16
        {
            for i in start until end
            {
                let vertex = cast(u32, keys[i] & 0xFFFF_FFFF)
                output[vertex] = vertex
                if i == start
                {
                    continue
                }

                let bits = positionBits!{true}(positions[vertex])
                for j in start until i
                {
                    let previous = cast(u32, keys[j] & 0xFFFF_FFFF)
                    if positionBits!{true}(positions[previous]) == bits
                    {
                        output[vertex] = previous
                        break
                    }
                }
            }
        }
        else
        {
            // Sort an unusually large collision by the full key to bound the work.
            collision.clear()
            for i in start until end
            {
                collision.add(cast(u32, keys[i] & 0xFFFF_FFFF))
            }

            collision.sort(func|positions|(a, b: u32)->s32
            {
                let left  = positionBits!{true}(positions[a])
                let right = positionBits!{true}(positions[b])
                for axis in 3 where left[axis] != right[axis]
                {
                    return left[axis] <=> right[axis]
                }

                return a <=> b
            })

            var first = collision[0]
            var bits  = positionBits!{true}(positions[first])
            for vertex in collision
            {
                let key = positionBits!{true}(positions[vertex])
                if key != bits
                {
                    first = vertex
                    bits  = key
                }

                output[vertex] = first
            }
        }

        start = end
    }
}

// For large hierarchy inputs, sort position hashes in parallel, then give each
// job disjoint hash ranges. The stable sort keeps source order on equal keys.
internal func canonicalLargePagePositions(positions: [..] const Vector3)->Array!{u32}
{
    const MinParallelPositions = 262144_u64
    if positions.count < MinParallelPositions or Swag.workerCount() < 2
    {
        return canonicalMeshPositions!{true}(positions)
    }

    var keys: Array!{u64}
    keys.resizeUninitialized(positions.count)
    let target = keys.storage()
    const Run = 4096_u64
    parallel for |positions, target| run in (positions.count + Run - 1) / Run
    {
        let start = run * Run
        let end   = Math.min(start + Run, positions.count)
        for vertex in start until end
        {
            let hash = Hash.hash32(positionBits!{true}(positions[vertex]))
            target[vertex] = (cast(u64, hash) << 32) | vertex
        }
    }

    var scratch: Array!{u64}
    sortMeshKeys(keys.toSlice(), ref scratch)
    scratch.free()
    var result: #returntype
    result.resizeUninitialized(positions.count)
    let output = result.storage()
    let sorted = keys.toSlice()
    const Buckets     = 32_u64
    const BucketShift = 59
    parallel for |positions, sorted, output| bucket in Buckets
    {
        let start = firstPositionKey(sorted, bucket << BucketShift)
        let end   = bucket + 1 == Buckets ? sorted.count : firstPositionKey(sorted, (bucket + 1) << BucketShift)
        writeCanonicalRange(positions, sorted[start until end], output)
    }

    return result
}

private impl MeshSimplifier
{
    // Marks a vertex whose position no other vertex holds.
    const NoWedge = Swag.U32.Max

    #[Swag.Inline]
    mtd const representative!{Shared: bool}(vertex: u32)->u32 => Shared ? .canonical[vertex] : vertex

    // Groups positions by their exact coordinate bits. Visiting vertices in index order
    // keeps the lowest index as the representative, including when a group has many wedges.
    mtd groupPositions()
    {
        let count = .positions.count
        .canonical = canonicalMeshPositions!{false}(.positions)
        .wedges.resize(count)
        .locked.resize(count)
        for first, vertex in .canonical
        {
            .wedges[vertex] = NoWedge
            if first == vertex
            {
                continue
            }

            .sharedPositions = true
            .addWedge(first, cast(u32, vertex))
        }
    }

    // Adds vertex `vertex` to the position of canonical vertex `first`: a second vertex pairs with
    // the first, and a third locks the position.
    mtd addWedge(first, vertex: u32)
    {
        if .locked[first]
        {
            return
        }

        if .wedges[first] == NoWedge
        {
            .wedges[first]  = vertex
            .wedges[vertex] = first
        }
        else
        {
            .wedges[.wedges[first]] = NoWedge
            .wedges[first] = NoWedge
            .locked[first] = true
        }
    }

    // Pairs the wedges again among the vertices the accepted triangles use. Welding identical
    // vertices, or a source with unused ones, leaves copies that hold no side of a seam. The first
    // used vertex of a position becomes its canonical one, and takes its count of triangles.
    mtd pairUsedWedges()
    {
        let count = .positions.count
        var used: Array!{bool}
        used.resize(count)
        for index in .indices
        {
            used[index] = true
        }

        var firstUsed: Array!{u32}
        firstUsed.resize(count)
        for vertex in count
        {
            firstUsed[vertex] = NoWedge
            .wedges[vertex]   = NoWedge
            .locked[vertex]   = false
        }

        for vertex in count where used[vertex]
        {
            let group = .canonical[vertex]
            let first = firstUsed[group]
            if first == NoWedge
            {
                firstUsed[group] = cast(u32, vertex)
                if group != vertex
                {
                    .firsts[vertex + 1] = .firsts[group + 1]
                    .firsts[group + 1]  = 0
                }

                continue
            }

            .addWedge(first, cast(u32, vertex))
        }

        for ref canonical in .canonical
        {
            let first = firstUsed[deref canonical]
            if first != NoWedge
            {
                deref canonical = first
            }
        }
    }

    // Count each undirected edge at its lower endpoint. The first collapse pass
    // uses this same adjacency. Borders and non-manifold edges lock both ends.
    mtd lockBorders!{Shared: bool}()
    {
        .fillAdjacency!{Shared}()
        for vertex in .positions.count
        {
            .ringA.clear()
            for triangle in .around(cast(u32, vertex))
            {
                for corner in 3
                {
                    let other = .representative!{Shared}(.indices[triangle * 3 + corner])
                    if other <= vertex
                    {
                        continue
                    }

                    if not .ringB[other]
                    {
                        .ringA.add(other)
                    }

                    .ringB[other] += 1
                }
            }

            for other in .ringA
            {
                if .ringB[other] != 2
                {
                    .locked[vertex] = true
                    .locked[other]  = true
                }

                .ringB[other] = 0
            }
        }
    }

    // Unlocks what the caller did not lock, and holds the borders of the current triangles with
    // planes instead.
    mtd releaseBorders!{Shared: bool}()
    {
        for ref fixed, vertex in .locked
        {
            deref fixed = not .pinned.isEmpty() and .pinned[vertex]
        }

        var edges: Array!{u64}
        edges.reserve(.indices.count)
        for triangle in .indices.count / 3
        {
            for corner in 3_u64
            {
                let a = .representative!{Shared}(.indices[triangle * 3 + corner])
                let b = .representative!{Shared}(.indices[triangle * 3 + (corner + 1) % 3])
                edges.add((cast(u64, Math.min(a, b)) << 32) | Math.max(a, b))
            }
        }

        var sorted: Array!{u64}
        sorted.add(edges.toSlice())
        Slice.sort(sorted.toSlice())
        for edge, at in edges
        {
            let first = firstPositionKey(sorted.toSlice(), edge)
            if first + 1 < sorted.count and sorted[first + 1] == edge
            {
                continue
            }

            let triangle = at / 3
            let a        = cast(u32, edge >> 32)
            let b        = cast(u32, edge & 0xFFFF_FFFF)
            let p        = .positions[.indices[triangle * 3]]
            let normal   = (.positions[.indices[triangle * 3 + 1]] - p).cross(.positions[.indices[triangle * 3 + 2]] - p)
            let along    = .positions[b] - .positions[a]
            let size     = normal.length()
            if size == 0
            {
                continue
            }

            // A triangle of the plane through the border, whose area weighs it.
            let square  = normal * (cast(f32, 2 * BorderWeight) * along.length() / size)
            let quadric = SimplifyQuadric.of(.positions[a], .positions[b], .positions[a] + square, .quadricOrigin)
            .quadrics[a].add(quadric)
            .quadrics[b].add(quadric)
        }
    }

    // Lists the neighbours of `from` in `ringA`, and returns how many triangles its collapse onto
    // `onto` removes.
    mtd sharedTriangles!{Shared: bool}(from, onto: u32)->u32
    {
        .ringA.clear()
        var shared = 0_u32
        for triangle in .around(from)
        {
            for corner in 3
            {
                let vertex = .representative!{Shared}(.indices[triangle * 3 + corner])
                shared += vertex == onto ? 1 : 0
                if vertex != from and not .ringB[vertex]
                {
                    .ringB[vertex] = 1
                    .ringA.add(vertex)
                }
            }
        }

        for vertex in .ringA
        {
            .ringB[vertex] = 0
        }

        return shared
    }

    // Moves every vertex at the position `from` onto the one its own triangles hold at the position
    // `onto`, so that each keeps the attributes of its side. Returns false, and moves nothing, when
    // one has no such vertex: it would take the attributes of another side.
    mtd collapseAll(from, onto: u32)->bool
    {
        for triangle in .around(from)
        {
            var moved  = NoWedge
            var target = NoWedge
            for corner in 3
            {
                let index = .indices[triangle * 3 + corner]
                if .canonical[index] == from
                {
                    moved = index
                }
                else if .canonical[index] == onto
                {
                    target = index
                }
            }

            if target != NoWedge
            {
                .collapse[moved] = target
            }
        }

        var complete = true
        for triangle in .around(from)
        {
            for corner in 3
            {
                let index = .indices[triangle * 3 + corner]
                complete = complete and (.canonical[index] != from or .collapse[index] != index)
            }
        }

        if complete
        {
            return true
        }

        for triangle in .around(from)
        {
            for corner in 3
            {
                let index = .indices[triangle * 3 + corner]
                if .canonical[index] == from
                {
                    .collapse[index] = index
                }
            }
        }

        return false
    }

    // Lists the triangles around each canonical vertex.
    mtd buildAdjacency!{Shared: bool}()
    {
        let count = .positions.count
        .firsts.clear()
        .firsts.resize(count + 1)
        for index in .indices
        {
            let vertex = .representative!{Shared}(index)
            .firsts[vertex + 1] += 1
        }

        .fillAdjacency!{Shared}()
    }

    // Convert the per-vertex counts in firsts[1..] to runs in triangle order.
    mtd fillAdjacency!{Shared: bool}()
    {
        let count = .positions.count
        .ringB.resize(count)
        .cursors.resize(count)
        var start = 0_u32
        for vertex in count
        {
            .cursors[vertex]    = start
            start += .firsts[vertex + 1]
            .firsts[vertex + 1] = start
        }

        .adjacency.resize(.indices.count)
        for index, offset in .indices
        {
            let vertex = .representative!{Shared}(index)
            .adjacency[.cursors[vertex]] = cast(u32, offset / 3)
            .cursors[vertex] += 1
        }
    }

    // Count the edges of one side of a seam. Both sides share the same
    // adjacency row, but their neighbours must remain distinct.
    mtd collectSeamEdges(vertex: u32)
    {
        .ringA.clear()
        for triangle in .around(.canonical[vertex])
        {
            let start = cast(u64, triangle) * 3
            for corner in 3_u32 where .indices[start + corner] == vertex
            {
                for step in 2_u32
                {
                    let other = .indices[start + (corner + step + 1) % 3]
                    if other < vertex and .movableSeamVertex(other)
                    {
                        continue
                    }

                    if not .ringB[other]
                    {
                        .ringA.add(other)
                    }

                    .ringB[other] += 1
                }
            }
        }

        for other in .ringA
        {
            if .ringB[other] == 1
            {
                .edges.add((cast(u64, Math.min(vertex, other)) << 32) | Math.max(vertex, other))
            }

            .ringB[other] = 0
        }
    }

    // Sort only single-triangle edges to preserve the order of seam targets.
    mtd buildSeams()
    {
        let count   = .positions.count
        var hasSeam = false
        for vertex in count where .movableSeamVertex(cast(u32, vertex))
        {
            if not hasSeam
            {
                .edges.clear()
                hasSeam = true
            }

            .collectSeamEdges(cast(u32, vertex))
        }

        if not hasSeam
        {
            return
        }

        Slice.sort(.edges.toSlice())
        let single = .edges.count
        .seamFirsts.clear()
        .seamFirsts.resize(count + 1)
        for edge in single
        {
            let low  = cast(u32, .edges[edge] >> 32)
            let high = cast(u32, .edges[edge] & 0xFFFF_FFFF)
            .seamFirsts[low + 1]  += 1
            .seamFirsts[high + 1] += 1
        }

        .cursors.resize(count)
        var start = 0_u32
        for vertex in count
        {
            .cursors[vertex]        = start
            start += .seamFirsts[vertex + 1]
            .seamFirsts[vertex + 1] = start
        }

        .seamEnds.resize(single * 2)
        for edge in single
        {
            let low  = cast(u32, .edges[edge] >> 32)
            let high = cast(u32, .edges[edge] & 0xFFFF_FFFF)
            .seamEnds[.cursors[low]]  = high
            .cursors[low]             += 1
            .seamEnds[.cursors[high]] = low
            .cursors[high]            += 1
        }
    }

    // Only the two vertices of an unlocked shared position query the seam edges.
    #[Swag.Inline]
    mtd const movableSeamVertex(vertex: u32)->bool => .wedges[vertex] != NoWedge and not .locked[.canonical[vertex]]

    // Returns the vertex that vertex `vertex` of a seam moves onto when its position collapses onto
    // canonical vertex `onto`: its neighbour along the seam at that position. `NoWedge` when the
    // vertex is not inside a seam, or `onto` is not next to it along the seam.
    mtd const seamTarget(vertex, onto: u32)->u32
    {
        let ends = .seamEnds.toSlice()[.seamFirsts[vertex] until .seamFirsts[vertex + 1]]
        if ends.count != 2
        {
            return NoWedge
        }

        for end in ends where .canonical[end] == onto
        {
            return end
        }

        return NoWedge
    }

    // Reports whether canonical vertex `from` may move onto the position of vertex `vertex`: it is
    // inside the surface, or both of its vertices lie along a seam that leads to that position.
    mtd const canMove(from, vertex: u32)->bool
    {
        if .locked[from]
        {
            return false
        }

        let other = .wedges[from]
        if .relaxed or other == NoWedge
        {
            return true
        }

        let onto = .canonical[vertex]
        return .seamTarget(from, onto) != NoWedge and .seamTarget(other, onto) != NoWedge
    }

    // Returns the triangles around canonical vertex `vertex`.
    mtd const around(vertex: u32)->[..] const u32 => .adjacency.toSlice()[.firsts[vertex] until .firsts[vertex + 1]]

    // A collapse needs exactly two incident triangles and two distinct common
    // neighbours. Mark the source ring by vertex so a wide fan takes linear time.
    // Keep its list for the touched vertices of a successful collapse.
    mtd keepsTopology!{Shared: bool}(from, onto: u32)->bool
    {
        .ringA.clear()
        var shared = 0_u32
        for triangle in .around(from)
        {
            for corner in 3
            {
                let index  = .indices[triangle * 3 + corner]
                let vertex = .representative!{Shared}(index)
                if vertex == onto
                {
                    shared += 1
                }

                if vertex != from and not .ringB[vertex]
                {
                    .ringB[vertex] = 1
                    .ringA.add(vertex)
                }
            }
        }

        var common         = 0_u32
        var targetLinkEdge = false
        for triangle in .around(onto)
        {
            var neighbours = 0_u32
            for corner in 3
            {
                let index  = .indices[triangle * 3 + corner]
                let vertex = .representative!{Shared}(index)
                if vertex != onto and .ringB[vertex]
                {
                    neighbours += 1
                    if .ringB[vertex] == 1
                    {
                        .ringB[vertex] = 2
                        common         += 1
                    }
                }
            }

            targetLinkEdge = targetLinkEdge or neighbours == 2
        }

        // The surviving faces would coincide if both vertex links contain the edge
        // between their two common neighbours.
        var valid = shared == 2 and common == 2
        if valid and targetLinkEdge
        {
            for triangle in .around(from)
            {
                var neighbours = 0_u32
                for corner in 3
                {
                    let vertex = .representative!{Shared}(.indices[triangle * 3 + corner])
                    if .ringB[vertex] == 2
                    {
                        neighbours += 1
                    }
                }

                if neighbours == 2
                {
                    valid = false
                    break
                }
            }
        }

        for vertex in .ringA
        {
            .ringB[vertex] = 0
        }

        return valid
    }

    // Reports whether moving canonical vertex `from` to the position of `onto` turns over, or
    // flattens, a triangle around it that does not hold `onto`.
    mtd const flips!{Shared: bool}(from, onto: u32)->bool
    {
        let target = .positions[onto]
        for triangle in .around(from)
        {
            let a  = .indices[triangle * 3]
            let b  = .indices[triangle * 3 + 1]
            let c  = .indices[triangle * 3 + 2]
            let ca = .representative!{Shared}(a)
            let cb = .representative!{Shared}(b)
            let cc = .representative!{Shared}(c)
            if ca == onto or cb == onto or cc == onto
            {
                continue
            }

            // Preserve the original corner order for both cross products.
            let p      = .positions[a]
            let q      = .positions[b]
            let r      = .positions[c]
            let x      = ca == from ? target : p
            let y      = cb == from ? target : q
            let z      = cc == from ? target : r
            let before = (q - p).cross(r - p)
            let after  = (y - x).cross(z - x)
            if before.dot(after) <= 0.01 * before.length() * after.length()
            {
                return true
            }
        }

        return false
    }

    // Emits each possible directed collapse once, in source then target order. Every edge
    // incident to a source appears in its adjacency, including both sides of a seam.
    mtd buildCandidates!{Shared: bool}()
    {
        let count = .positions.count
        if .indices.count >= 65536
        {
            .parallelCandidates()
            return
        }

        .candidates.clear()
        .collapse.resize(count)
        for vertex in count
        {
            .collapse[vertex] = NoWedge
        }

        for from in count where not .locked[from]
        {
            let triangles = .around(cast(u32, from))
            if not triangles.count
            {
                continue
            }

            let start = .candidates.count
            for triangle in triangles
            {
                for corner in 3_u32
                {
                    let onto = .indices[cast(u64, triangle) * 3 + corner]
                    if .representative!{Shared}(onto) == from or .collapse[onto] == from
                    {
                        continue
                    }

                    .collapse[onto] = cast(u32, from)
                    if not Shared or .canMove(cast(u32, from), onto)
                    {
                        .candidates.add((from << 32) | onto)
                    }
                }
            }

            // Sort just this vertex's neighbours to keep the tie order of equal-cost collapses.
            Slice.sort(.candidates.toSlice()[start until .candidates.count])
        }
    }

    // Each incident triangle contributes at most two targets. The edge
    // buffer has room for both u32 indices in one u64 per adjacency entry.
    mtd parallelCandidates()
    {
        const Run = 1024_u64
        let count = .positions.count
        let runs  = (count + Run - 1) / Run
        .edges.resize(.indices.count)
        let targets = cast([*] u32, .edges.storage())
        let sizes   = .cursors.storage()
        let mesh    = me
        var offsets: Array!{u64}
        offsets.resize(runs)
        let starts = offsets.storage()
        parallel for |mesh, targets, sizes, count, starts| run in runs
        {
            var subtotal = 0_u64
            let first    = run * Run
            for from in first until Math.min(first + Run, count)
            {
                sizes[from] = 0
                if mesh.locked[from]
                {
                    continue
                }

                let row = targets + cast(u64, mesh.firsts[from]) * 2
                var end = 0_u64

                // Locked rows were skipped. An unlocked position without a
                // wedge has only one vertex, so every other corner is eligible.
                let single    = mesh.wedges[from] == NoWedge
                let triangles = mesh.around(cast(u32, from))
                if single
                {
                    // Degenerate faces were removed. Exactly one corner is
                    // the source, and sorting below makes target order immaterial.
                    for triangle in triangles
                    {
                        let first = cast(u64, triangle) * 3
                        let a     = mesh.indices[first]
                        let b     = mesh.indices[first + 1]
                        let c     = mesh.indices[first + 2]
                        row[end]     = a == from ? c : a
                        row[end + 1] = b == from ? c : b
                        end          += 2
                    }
                }
                else
                {
                    for triangle in triangles
                    {
                        for corner in 3_u32
                        {
                            let onto = mesh.indices[cast(u64, triangle) * 3 + corner]
                            if mesh.canonical[onto] != from and mesh.canMove(cast(u32, from), onto)
                            {
                                row[end] = onto
                                end      += 1
                            }
                        }
                    }
                }

                if not end
                {
                    continue
                }

                Slice.sort(Swag.makeSlice(row, end))
                var kept = 1_u32
                for index in 1 until end where row[index] != row[kept - 1]
                {
                    row[kept] = row[index]
                    kept      += 1
                }

                sizes[from] = kept
                subtotal    += kept
            }

            starts[run] = subtotal
        }

        // Assign each run a disjoint output range in source order.
        // Equal errors must keep their original tie break.
        var total = 0_u64
        for run in runs
        {
            let size = starts[run]
            starts[run] = total
            total       += size
        }

        .candidates.resize(total)
        let output = .candidates.storage()
        parallel for |mesh, targets, sizes, count, starts, output| run in runs
        {
            let first = run * Run
            var at    = starts[run]
            for from in first until Math.min(first + Run, count) where sizes[from]
            {
                let row = targets + cast(u64, mesh.firsts[from]) * 2
                for index in sizes[from]
                {
                    output[at] = (from << 32) | row[index]
                    at         += 1
                }
            }
        }
    }

    // The change of oriented area measures the projected silhouette lost
    // by moving an open boundary. Interior edges cancel around the vertex.
    mtd const outlineChange(from, onto: u32)->f64
    {
        var rim: Vector3
        for triangle in .around(from)
        {
            for corner in 3_u32
            {
                let first = triangle * 3
                let id    = .indices[first + corner]
                if (.sharedPositions ? .canonical[id] : id) == from
                {
                    rim += .positions[.indices[first + (corner + 1) % 3]] - .positions[.indices[first + (corner + 2) % 3]]
                    break
                }
            }
        }

        let edge   = .positions[onto] - .positions[from]
        let target = .sharedPositions ? .canonical[onto] : onto
        if .around(from).count == 1 and .around(target).count == 1
        {
            // Collapsing the tip of an isolated sliver erases its entire
            // span even if its area is small.
            return cast(f64, Math.max(edge.lengthSquared(), rim.lengthSquared()))
        }

        return cast(f64, edge.cross(rim).length()) * 0.5
    }

    // Keep eligible keys in candidate order within the assigned range.
    mtd const writeKeys(first, end: u64, limit: f64, output: [*] u64)->u64
    {
        var kept = 0_u64
        for index in first until end
        {
            let candidate = .candidates[index]
            let from      = cast(u32, candidate >> 32)
            let onto      = cast(u32, candidate & 0xFFFF_FFFF)
            var error     = .quadrics[from].error(.positions[onto], .quadricOrigin)
            if .preserveOutline and error <= limit
            {
                error = Math.max(error, .outlineChange(from, onto))
            }

            if error <= limit
            {
                let bits = cast #bit (u32, cast(f32, error))
                output[kept] = (cast(u64, bits) << 32) | index
                kept         += 1
            }
        }

        return kept
    }

    mtd buildKeys(limit: f64)
    {
        const Run = 8192_u64
        let count = .candidates.count
        .keys.resize(count)
        let output = .keys.storage()
        if count < 8 * Run
        {
            let kept = .writeKeys(0, count, limit, output)
            .keys.resize(kept)
            return
        }

        // Adjacency no longer needs its cursors. Record one survivor count
        // per independent run, then close gaps in order to preserve ties.
        let runs = (count + Run - 1) / Run
        .cursors.growResize(runs)
        let sizes = .cursors.storage()
        let mesh  = me
        parallel for |mesh, output, sizes, count, limit| run in runs
        {
            let first = run * Run
            sizes[run] = cast(u32, mesh.writeKeys(first, Math.min(first + Run, count), limit, output + first))
        }

        var kept = 0_u64
        for run in runs
        {
            let first = run * Run
            if kept != first and sizes[run]
            {
                Memory.copyOverlapping(output + kept, output + first, sizes[run] * #sizeof(u64))
            }

            kept += sizes[run]
        }

        .keys.resize(kept)
    }

    // Consume either preordered pairs or the candidate IDs in the sorted keys.
    mtd selectCollapses!{Shared: bool, Ordered: bool}(removable: u64, ordered: [..] const u64)->bool
    {
        var removed   = 0_u64
        var collapsed = false
        for index in .keys.count
        {
            let candidate = Ordered ? ordered[index] : .candidates[.keys[index] & 0xFFFF_FFFF]
            let from      = cast(u32, candidate >> 32)
            let vertex    = cast(u32, candidate & 0xFFFF_FFFF)
            let onto      = .representative!{Shared}(vertex)
            if .touched[from] or .touched[onto]
            {
                continue
            }

            var lost = 2_u64
            if .relaxed
            {
                lost = .sharedTriangles!{Shared}(from, onto)
            }
            else if not .keepsTopology!{Shared}(from, onto)
            {
                continue
            }

            if .flips!{Shared}(from, onto)
            {
                continue
            }

            // A seam moves both of its vertices, each along its own side. The triangles around
            // the position stay as they are for the rest of the pass, so that each check above
            // sees the triangles the collapses produce.
            let other = Shared ? .wedges[from] : NoWedge
            if Shared and .relaxed
            {
                if not .collapseAll(from, onto)
                {
                    continue
                }
            }
            else if other == NoWedge
            {
                .collapse[from] = vertex
            }
            else
            {
                .collapse[from]  = .seamTarget(from, onto)
                .collapse[other] = .seamTarget(other, onto)
            }

            .touched[from] = true
            for neighbour in .ringA
            {
                .touched[neighbour] = true
            }

            .largest = Math.max(.largest, .quadrics[from].error(.positions[vertex], .quadricOrigin))
            .quadrics[onto].add(.quadrics[from])
            collapsed = true
            removed   += lost
            if removed >= removable
            {
                break
            }
        }

        return collapsed
    }

    // Makes one pass of collapses that touch no common triangle, cheapest first, until the mesh
    // would reach `target` indices or the next collapse costs more than `limit`, a squared error.
    // Returns whether it collapsed anything.
    mtd pass!{Shared: bool}(target: u64, limit: f64)->bool
    {
        if .firsts.isEmpty()
        {
            .buildAdjacency!{Shared}()
        }

        #static if Shared
        {
            if not .relaxed
            {
                .buildSeams()
            }
        }

        .buildCandidates!{Shared}()
        .buildKeys(limit)
        if .keys.isEmpty()
        {
            return false
        }

        sortMeshKeys(.keys.toSlice(), ref .edges)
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

        // Gather in parallel into the idle radix scratch. Short passes
        // may stop after just a few keys. Equal costs already preserve
        // the original candidate order, so neither case needs a copy.
        let tied = .keys[0] >> 32 == .keys.back() >> 32
        var ordered: [..] const u64 = []
        if tied and .keys.count == .candidates.count
        {
            ordered = .candidates.toSlice()
        }
        else if not tied and .keys.count >= 131072 and removable >= .indices.count / 24
        {
            .edges.growResize(.keys.count)
            let sorted = .keys.toSlice()
            let pairs  = .candidates.toSlice()
            let output = .edges.storage()
            const Run = 4096_u64
            parallel for |sorted, pairs, output| run in (sorted.count + Run - 1) / Run
            {
                let start = run * Run
                for index in start until Math.min(start + Run, sorted.count)
                {
                    output[index] = pairs[sorted[index] & 0xFFFF_FFFF]
                }
            }

            ordered = .edges.toSlice()[0 until sorted.count]
        }

        let collapsed = ordered.count
                        ? .selectCollapses!{Shared, true}(removable, ordered)
                        : .selectCollapses!{Shared, false}(removable, [])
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
            let ca = .representative!{Shared}(a)
            let cb = .representative!{Shared}(b)
            let cc = .representative!{Shared}(c)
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
        .firsts.clear()
        return true
    }
}

// The low word is the original item index, already in increasing order.
// Four stable passes on the high word (error or Morton code) preserve
// that tie break and leave the sorted result in the original slice.
internal func sortMeshKeys(keys: [..] u64, scratch: *Array!{u64})
    where ends scratch
{
    if Slice.isSorted(keys)
    {
        return
    }

    if keys.count < 1024
    {
        Slice.sort(keys)
        return
    }

    scratch.resize(keys.count)
    var source = keys
    var output = scratch.toSlice()

    if keys.count >= 131072
    {
        parallelMeshSort(source, output)
        return
    }

    // A scatter only permutes keys, so one scan can count all four bytes.
    var counts: [4, 256] u64
    for key in source
    {
        counts[0, (key >> 32) & 255] += 1
        counts[1, (key >> 40) & 255] += 1
        counts[2, (key >> 48) & 255] += 1
        counts[3, key >> 56]         += 1
    }

    for digit in 4
    {
        let shift   = 32 + digit * 8
        var offsets = counts[digit]
        var start   = 0_u64
        for ref offset in offsets
        {
            let count = deref offset
            deref offset = start
            start        += count
        }

        for key in source
        {
            let bucket = (key >> shift) & 255
            output[offsets[bucket]] = key
            offsets[bucket]         += 1
        }

        swap(ref source, ref output)
    }
}

// Each run gets a separate range within each bucket, in input order.
// Recount after every scatter because keys move between runs.
private func parallelMeshSort(keys, scratch: [..] u64)
{
    const Run = 32768_u64
    let count  = keys.count
    let runs   = (count + Run - 1) / Run
    var table: Array!{u64}
    var source = keys.buffer
    var output = scratch.buffer
    for digit in 4
    {
        let shift = 32 + digit * 8
        table.clear()
        table.resize(runs * 256)
        let rows = table.storage()
        parallel for |source, count, shift, rows| run in runs
        {
            let row   = rows + run * 256
            let first = run * Run
            for index in first until Math.min(first + Run, count)
            {
                row[(source[index] >> shift) & 255] += 1
            }
        }

        var start = 0_u64
        for bucket in 256_u32
        {
            for run in runs
            {
                let slot = run * 256 + bucket
                let size = rows[slot]
                rows[slot] = start
                start      += size
            }
        }

        parallel for |source, output, count, shift, rows| run in runs
        {
            let row   = rows + run * 256
            let first = run * Run
            for index in first until Math.min(first + Run, count)
            {
                let key    = source[index]
                let bucket = (key >> shift) & 255
                output[row[bucket]] = key
                row[bucket]         += 1
            }
        }

        swap(ref source, ref output)
    }
}
