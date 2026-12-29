#global namespace Usd

using Core, Core.Math

private const CancellationPoint = 65536_u64

// How a subdivision scheme splits faces, and what moves the points it adds.
struct SubdivisionRules
{
    isTriangular:     bool     // Loop, on triangles; else each corner of a face becomes a quad.
    isLinear:         bool     // Whether points stay on the flat faces, edges and points they come from.
    smoothsTriangles: bool     // Whether Catmull-Clark evens out the triangles of the control mesh.
    dropsSharpness:   bool     // Whether the limit surface ignores what is left of the creases after the levels.
}

// How the points of a control mesh become those of its limit surface, a few levels down.
//
// The rules are those of OpenSubdiv with uniform creases: sharpness loses one per level, and its last
// fraction blends the sharp rule with the smooth one. The faces of a refined mesh follow the order of the faces of the control mesh, and their
// first corner is the control corner it comes from.
struct Subdivision
{
    mesh:    HalfEdges            // The refined faces.
    levels:  Array!{Stencils}     // From the points of one level to those of the next.
    limit:   Stencils             // From the points of the last level to the surface. Empty when they are on it.
    slopesU: Stencils             // Two tangents of the surface for each normal, over the points of the last level.
    slopesV: Stencils
    normals: Array!{u32}     // Normal of each refined corner: a point has one per side of its creases.
}

// How a point follows its neighbors.
private enum PointRule
{
    Smooth
    Crease     // Along the curve of its two sharp edges.
    Corner     // Not at all.
}

private struct Refiner
{
    rules:  SubdivisionRules
    mesh:   HalfEdges
    result: Subdivision
    ring:   CornerRing           // Corners around the point being read.
    turns:  Array!{EdgeTurn}     // Directions of the edges of the last smooth ring, alike for all of its size.
}

// The direction of an edge around a smooth point, and of the edge after it.
private struct EdgeTurn
{
    cosine, sine:         f32
    nextCosine, nextSine: f32
}

impl Subdivision
{
    // Refines `mesh` `levelCount` times, at least once. Its faces are triangles for a triangular
    // scheme.
    func create(mesh: *const HalfEdges, rules: SubdivisionRules, levelCount: u32)->Subdivision fail
    {
        var refiner = Refiner{rules: rules, mesh: deref mesh}
        for _ in levelCount
        {
            try refiner.refine()

            // Only the control mesh has triangles that are not quads already.
            refiner.rules.smoothsTriangles = false
        }

        if not rules.isLinear
        {
            if rules.dropsSharpness
            {
                for ref sharpness in refiner.mesh.edgeSharpness where deref sharpness < InfinitelySharp
                {
                    deref sharpness = 0
                }

                for ref sharpness in refiner.mesh.pointSharpness where deref sharpness < InfinitelySharp
                {
                    deref sharpness = 0
                }
            }

            try refiner.reachLimit()
        }

        refiner.result.mesh = #move refiner.mesh
        return #move refiner.result
    }

    // Returns the values on the surface of `values`, `width` numbers per control point.
    mtd const evaluate(values: [..] const f32, width: u64)->Array!{f32}
    {
        let last = .lastLevel(values, width)
        return .limit.starts.isEmpty() ? last : .limit.apply(last.toSlice(), width)
    }

    mtd const evaluateVectors(vectors: [..] const Vector3)->Array!{Vector3}
    {
        let numbers = Swag.makeSlice(cast([*] const f32, vectors.buffer), vectors.count * 3)
        let values  = .evaluate(numbers, 3)
        var result: Array!{Vector3}
        result.add(Swag.makeSlice(cast([*] const Vector3, values.storage()), values.count / 3))
        return result
    }

    // Returns the values at the points of the last level, before they reach the surface.
    private mtd const lastLevel(values: [..] const f32, width: u64)->Array!{f32}
    {
        var result: #returntype
        for ref level, index in .levels
        {
            result = level.apply(index ? result.toSlice() : values, width)
        }

        return result
    }

    // Returns the joints on the surface of the control points moved by `influences`.
    mtd const mixed(influences: *const PointInfluences)->PointInfluences
    {
        var result = deref influences
        for ref level in .levels
        {
            result = result.mixed(level)
        }

        return .limit.starts.isEmpty() ? result : result.mixed(ref .limit)
    }

    // Returns the unit normals of the surface of the control points `points`, one per normal of
    // `normals`, toward the side where faces turn counterclockwise.
    mtd const evaluateNormals(points: [..] const Vector3)->Array!{Vector3}
    {
        const Parallel = 1e-6_f32
        let numbers = Swag.makeSlice(cast([*] const f32, points.buffer), points.count * 3)
        let last    = .lastLevel(numbers, 3)
        let placed  = Swag.makeSlice(cast([*] const Vector3, last.storage()), last.count / 3)
        let slopesU = .slopesU.applyVectors(placed)
        let slopesV = .slopesV.applyVectors(placed)
        var result: Array!{Vector3}
        var isFlat: Array!{bool}
        result.reserve(slopesU.count)
        for slope, index in slopesU
        {
            let normal = slope.cross(slopesV[index])
            let least  = slope.length() * slopesV[index].length() * Parallel
            isFlat.add(not (normal.length() > least))

            // A small face has a short normal: only its length relative to the tangents tells it is flat.
            result.add(isFlat.back() ? {} : normal / normal.length())
        }

        // Where the tangents tell nothing, average the faces around.
        for normal, corner in .normals where isFlat[normal]
        {
            let index  = cast(u32, corner)
            let center = placed[.mesh.points[index]]
            let after  = placed[.mesh.points[.mesh.next(index)]] - center
            let before = placed[.mesh.points[.mesh.previous(index)]] - center
            result[normal] += after.cross(before)
        }

        for ref normal, index in result where isFlat[index]
        {
            deref normal = normal.normalizedOrZero()
        }

        return result
    }
}

private impl Refiner
{
    // Replaces the mesh with the next level.
    //
    // Its points are the centers of the faces, for the schemes that have some, those of the edges,
    // then the ones of this level.
    mtd refine() fail
    {
        let mesh      = ref .mesh
        let inputs    = mesh.pointCount
        let centers   = .rules.isTriangular ? 0_u64 : mesh.faceCount()
        let edgeCount = mesh.edgeCorners.count
        var level     = Stencils.create(inputs, centers + edgeCount + inputs)
        for face in centers
        {
            let first  = mesh.faceStarts[face]
            let last   = mesh.faceStarts[face + 1]
            let weight = 1 / cast(f32, last - first)
            for corner in first until last
            {
                level.add(mesh.points[corner], weight)
            }

            level.endRow()
        }

        try checkImportCancellation("USD")
        for corner in mesh.edgeCorners
        {
            .addEdgePoint(ref level, corner)
        }

        for point in inputs
        {
            if point % CancellationPoint == 0
            {
                try checkImportCancellation("USD")
            }

            .addPoint(ref level, point)
        }

        .result.levels.add(#move level)
        .mesh = .rules.isTriangular ? .splitTriangles() : .splitQuads()
    }

    mtd addEdgePoint(level: *Stencils, corner: u32)
    {
        let mesh = ref .mesh
        let from = mesh.points[corner]
        let goal = mesh.points[mesh.next(corner)]
        let twin = mesh.twins[corner]
        let hard = .rules.isLinear ? 1_f32 : Math.min(mesh.sharpnessAt(corner), 1_f32)
        let soft = 1 - hard
        if soft == 0
        {
            level.add(from, 0.5)
            level.add(goal, 0.5)
            level.endRow()
            return
        }

        if .rules.isTriangular
        {
            level.add(from, hard * 0.5 + soft * 0.375)
            level.add(goal, hard * 0.5 + soft * 0.375)
            level.add(mesh.points[mesh.previous(corner)], soft * 0.125)
            level.add(mesh.points[mesh.previous(twin)], soft * 0.125)
            level.endRow()
            return
        }

        // Weight of the center of a triangle under the `smooth` rule, after OpenSubdiv.
        const TriangleWeight = 0.470_f32

        func weightOf(refiner: *const Refiner, face: u32)->f32
        {
            let sides = refiner.mesh.faceStarts[face + 1] - refiner.mesh.faceStarts[face]
            return refiner.rules.smoothsTriangles and sides == 3 ? TriangleWeight : 0.25
        }

        let left   = mesh.faces[corner]
        let right  = mesh.faces[twin]
        let center = (weightOf(me, left) + weightOf(me, right)) * 0.5
        let end    = (1 - 2 * center) * 0.5
        level.add(from, hard * 0.5 + soft * end)
        level.add(goal, hard * 0.5 + soft * end)
        level.add(mesh.pointCount + left, soft * center)
        level.add(mesh.pointCount + right, soft * center)
        level.endRow()
    }

    mtd addPoint(level: *Stencils, point: u64)
    {
        let mesh = ref .mesh
        if .rules.isLinear or
           mesh.firstCorners[point] == NoCorner or
           mesh.pointSharpness[point] >= InfinitelySharp
        {
            level.add(point, 1)
            level.endRow()
            return
        }

        mesh.readRing(point, ref .ring)
        let rule = .ruleAt(point, 0)
        let next = .ruleAt(point, 1)
        if rule == next
        {
            .addMask(level, point, rule, 0, 1)
            level.endRow()
            return
        }

        // What is no longer sharp at the next level blends the two rules, by the average of the
        // sharpness left.
        var total = 0_f32
        var count = 0_f32

        func note(total, count: *f32, sharpness: f32)
        {
            if sharpness > 0 and sharpness <= 1
            {
                deref total += sharpness
                deref count += 1
            }
        }

        note(ref total, ref count, mesh.pointSharpness[point])
        for corner in .ring.corners
        {
            note(ref total, ref count, mesh.sharpnessAt(corner))
        }

        let weight = count > 0 ? total / count : 1_f32
        .addMask(level, point, rule, 0, weight)
        if weight < 1
        {
            .addMask(level, point, next, 1, 1 - weight)
        }

        level.endRow()
    }

    // Returns the rule of `point`, whose ring is read, counting what is sharper than `threshold`.
    mtd const ruleAt(point: u64, threshold: f32)->PointRule
    {
        if not .ring.isWhole or .mesh.pointSharpness[point] > threshold
        {
            return .Corner
        }

        var sharp = .ring.isClosed ? 0_u32 : 1_u32
        for corner in .ring.corners where .mesh.sharpnessAt(corner) > threshold
        {
            sharp += 1
        }

        if sharp < 2
        {
            return .Smooth
        }

        return sharp == 2 ? .Crease : .Corner
    }

    // Adds the terms of the next level of `point` under `rule`, times `scale`.
    mtd const addMask(level: *Stencils, point: u64, rule: PointRule, threshold, scale: f32)
    {
        let mesh  = ref .mesh
        let count = cast(f32, .ring.corners.count)
        switch rule
        {
        case .Corner:
            level.add(point, scale)

        case .Crease:
            level.add(point, scale * 0.75)
            .addCreaseEnds(level, threshold, scale * 0.125)

        case .Smooth:
            if .rules.isTriangular
            {
                let weight = loopWeight(count)
                level.add(point, scale * (1 - count * weight))
                for corner in .ring.corners
                {
                    level.add(mesh.points[mesh.next(corner)], scale * weight)
                }

                break
            }

            let weight = scale / (count * count)
            level.add(point, scale * (count - 2) / count)
            for corner in .ring.corners
            {
                level.add(mesh.points[mesh.next(corner)], weight)
                level.add(mesh.pointCount + mesh.faces[corner], weight)
            }
        }
    }

    // Adds the other ends of the edges around the point of the ring sharper than `threshold`.
    mtd const addCreaseEnds(level: *Stencils, threshold, weight: f32)
    {
        let mesh = ref .mesh
        for corner in .ring.corners where mesh.sharpnessAt(corner) > threshold
        {
            level.add(mesh.points[mesh.next(corner)], weight)
        }

        if not .ring.isClosed
        {
            level.add(mesh.points[mesh.previous(.ring.corners.back())], weight)
        }
    }

    // Returns the edge that the half of the edge of `corner` on the side of its point becomes.
    mtd const halfEdge(corner: u32, isFar: bool)->u32
    {
        let edge    = .mesh.edges[corner]
        let isFirst = .mesh.points[corner] == .mesh.points[.mesh.edgeCorners[edge]]
        return edge * 2 + (isFirst == isFar ? 1 : 0)
    }

    // Starts the next level, with the sharpness that its points and edges keep. `inner` is the
    // number of edges inside the faces.
    mtd const startLevel(centers, cornerCount, inner: u64)->HalfEdges
    {
        func worn(sharpness: f32)->f32
        {
            return sharpness >= InfinitelySharp ? sharpness : Math.max(sharpness - 1, 0_f32)
        }

        var result: #returntype
        let mesh  = ref .mesh
        let added = centers + mesh.edgeCorners.count
        let outer = mesh.edgeCorners.count * 2
        result.pointCount = added + mesh.pointCount
        result.points.resize(cornerCount)
        result.faces.resize(cornerCount)
        result.edges.resize(cornerCount)
        result.twins.resize(cornerCount)
        result.edgeCorners.resize(outer + inner)
        result.edgeSharpness.resize(outer + inner)
        for sharpness, edge in mesh.edgeSharpness
        {
            result.edgeSharpness[edge * 2]     = worn(sharpness)
            result.edgeSharpness[edge * 2 + 1] = worn(sharpness)
        }

        result.pointSharpness.resize(result.pointCount)
        for sharpness, point in mesh.pointSharpness
        {
            result.pointSharpness[added + point] = worn(sharpness)
        }

        return result
    }

    // Fills in the corner of each edge and of each point of a level.
    func endLevel(level: *HalfEdges, sides: u32)
    {
        for edge, corner in level.edges
        {
            level.edgeCorners[edge] = cast(u32, corner)
            level.faces[corner]     = cast(u32, corner) / sides
        }

        let faceCount = cast(u32, level.points.count) / sides
        level.faceStarts.reserve(faceCount + 1)
        for face in faceCount + 1
        {
            level.faceStarts.add(face * sides)
        }

        level.linkPoints()
    }

    // Makes a quad of each corner: its point, the middle of its edge, the center of the face, and
    // the middle of the edge before.
    mtd const splitQuads()->HalfEdges
    {
        let mesh        = ref .mesh
        let faceCount   = cast(u32, mesh.faceCount())
        let edgeCount   = cast(u32, mesh.edgeCorners.count)
        let cornerCount = cast(u32, mesh.points.count)
        var result      = .startLevel(faceCount, mesh.points.count * 4, cornerCount)
        for corner in cornerCount
        {
            let first    = corner * 4
            let before   = mesh.previous(corner)
            let twin     = mesh.twins[corner]
            let twinBack = mesh.twins[before]
            result.points[first]     = faceCount + edgeCount + mesh.points[corner]
            result.points[first + 1] = faceCount + mesh.edges[corner]
            result.points[first + 2] = mesh.faces[corner]
            result.points[first + 3] = faceCount + mesh.edges[before]
            result.edges[first]      = .halfEdge(corner, false)
            result.edges[first + 1]  = edgeCount * 2 + corner
            result.edges[first + 2]  = edgeCount * 2 + before
            result.edges[first + 3]  = .halfEdge(before, true)
            result.twins[first]      = twin == NoCorner ? NoCorner : mesh.next(twin) * 4 + 3
            result.twins[first + 1]  = mesh.next(corner) * 4 + 2
            result.twins[first + 2]  = before * 4 + 1
            result.twins[first + 3]  = twinBack == NoCorner ? NoCorner : twinBack * 4
        }

        Refiner.endLevel(ref result, 4)
        return result
    }

    // Makes four triangles of each: one per corner, then the one between the middles of the edges.
    mtd const splitTriangles()->HalfEdges
    {
        let mesh        = ref .mesh
        let edgeCount   = cast(u32, mesh.edgeCorners.count)
        let cornerCount = cast(u32, mesh.points.count)
        var result      = .startLevel(0, mesh.points.count * 4, cornerCount)

        // Returns the first corner of the triangle that `corner` becomes.
        func childOf(corner: u32)->u32 => (corner / 3 * 4 + corner % 3) * 3

        for corner in cornerCount
        {
            let first    = childOf(corner)
            let middle   = (corner / 3 * 4 + 3) * 3
            let side     = corner % 3
            let before   = mesh.previous(corner)
            let twin     = mesh.twins[corner]
            let twinBack = mesh.twins[before]
            result.points[first]     = edgeCount + mesh.points[corner]
            result.points[first + 1] = mesh.edges[corner]
            result.points[first + 2] = mesh.edges[before]
            result.edges[first]      = .halfEdge(corner, false)
            result.edges[first + 1]  = edgeCount * 2 + corner
            result.edges[first + 2]  = .halfEdge(before, true)
            result.twins[first]      = twin == NoCorner ? NoCorner : childOf(mesh.next(twin)) + 2
            result.twins[first + 1]  = middle + before % 3
            result.twins[first + 2]  = twinBack == NoCorner ? NoCorner : childOf(twinBack)

            // The side of the middle triangle from this edge to the next cuts the next corner.
            result.points[middle + side] = mesh.edges[corner]
            result.edges[middle + side]  = edgeCount * 2 + mesh.next(corner)
            result.twins[middle + side]  = childOf(mesh.next(corner)) + 1
        }

        Refiner.endLevel(ref result, 3)
        return result
    }

    // Writes where the points of the last level end on the surface, and its tangents there.
    mtd reachLimit() fail
    {
        let mesh        = ref .mesh
        let count       = mesh.pointCount
        with let result = ref .result
        {
            .limit   = Stencils.create(count, count)
            .slopesU = Stencils.create(count, count)
            .slopesV = Stencils.create(count, count)
            .normals.resize(mesh.points.count)
            .normals.fill(NoCorner)
        }

        for point in count
        {
            if point % CancellationPoint == 0
            {
                try checkImportCancellation("USD")
            }

            if mesh.firstCorners[point] == NoCorner
            {
                .result.limit.add(point, 1)
                .result.limit.endRow()
                continue
            }

            mesh.readRing(point, ref .ring)
            let rule = .ruleAt(point, 0)
            .addLimit(point, rule)
            .addNormals(point, rule)
        }

        for ref normal in .result.normals where deref normal == NoCorner
        {
            deref normal = cast(u32, .result.slopesU.rowCount())
            .result.slopesU.endRow()
            .result.slopesV.endRow()
        }
    }

    mtd addLimit(point: u64, rule: PointRule)
    {
        let mesh  = ref .mesh
        let limit = ref .result.limit
        let count = cast(f32, .ring.corners.count)
        switch rule
        {
        case .Corner:
            limit.add(point, 1)

        case .Crease:
            limit.add(point, 2.0 / 3)
            .addCreaseEnds(limit, 0, 1.0 / 6)

        case .Smooth:
            if .rules.isTriangular
            {
                let weight = 1 / (count + 3 / (8 * loopWeight(count)))
                limit.add(point, 1 - count * weight)
                for corner in .ring.corners
                {
                    limit.add(mesh.points[mesh.next(corner)], weight)
                }

                break
            }

            let weight = 1 / (count * (count + 5))
            limit.add(point, count / (count + 5))
            for corner in .ring.corners
            {
                let side = mesh.next(corner)
                limit.add(mesh.points[side], weight * 4)
                limit.add(mesh.points[mesh.next(side)], weight)
            }
        }

        limit.endRow()
    }

    // Adds the normals of `point`: one, or one for each side of the sharp edges it is on. The
    // corners it leaves out, where the mesh is no surface, have one each.
    mtd addNormals(point: u64, rule: PointRule)
    {
        let count = .ring.corners.count
        if not .ring.isWhole
        {
            return
        }

        if rule == .Smooth
        {
            .addSmoothSlopes()
            .endNormal(0, count)
            return
        }

        var first = 0_u64
        while first < count and .mesh.sharpnessAt(.ring.corners[first]) == 0
        {
            first += 1
        }

        // A sharp point on no sharp edge is the tip of a cone.
        if first == count
        {
            .endNormal(0, count)
            return
        }

        // Go once around, from a sharp edge to the next.
        var start = first
        while start < first + count
        {
            var stop = start + 1
            while stop < first + count and .mesh.sharpnessAt(.ring.corners[stop % count]) == 0
            {
                stop += 1
            }

            if rule == .Crease
            {
                .addCreaseSlopes(start, stop - start)
            }
            else if stop == start + 1
            {
                let corner = .ring.corners[start % count]
                .addSlope(ref .result.slopesU, .mesh.next(corner), point, 1)
                .addSlope(ref .result.slopesV, .mesh.previous(corner), point, 1)
            }

            .endNormal(start, stop - start)
            start = stop
        }
    }

    // Ends the slopes of the normal shared by `count` corners of the ring from `first`.
    mtd endNormal(first, count: u64)
    {
        let normal = cast(u32, .result.slopesU.rowCount())
        .result.slopesU.endRow()
        .result.slopesV.endRow()
        for index in count
        {
            .result.normals[.ring.corners[(first + index) % .ring.corners.count]] = normal
        }
    }

    // Adds the vector from the point `origin` to the one of `corner`, times `scale`.
    mtd const addSlope(slope: *Stencils, corner: u32, origin: u64, scale: f32)
    {
        slope.add(.mesh.points[corner], scale)
        slope.add(origin, -scale)
    }

    // Adds the tangents of a smooth point: the eigenvectors of the rule turn with the neighbors.
    mtd addSmoothSlopes()
    {
        let mesh  = ref .mesh
        let count = cast(f32, .ring.corners.count)
        let step  = Math.ConstF32.TwoPi / count
        let turn  = Math.cos(step)
        let reach = 1 + turn + Math.cos(step * 0.5) * Math.sqrt(2 * (9 + turn))
        if .turns.count != .ring.corners.count
        {
            .turns.clear()
            for index in .ring.corners.count
            {
                let angle = step * cast(f32, index)
                .turns.add(EdgeTurn{Math.cos(angle), Math.sin(angle), Math.cos(angle + step), Math.sin(angle + step)})
            }
        }

        for corner, index in .ring.corners
        {
            let angles = .turns[index]
            let side   = mesh.next(corner)
            let scale  = .rules.isTriangular ? 1_f32 : reach
            .result.slopesU.add(mesh.points[side], scale * angles.cosine)
            .result.slopesV.add(mesh.points[side], scale * angles.sine)
            if not .rules.isTriangular
            {
                let opposite = mesh.points[mesh.next(side)]
                .result.slopesU.add(opposite, angles.cosine + angles.nextCosine)
                .result.slopesV.add(opposite, angles.sine + angles.nextSine)
            }
        }
    }

    // Adds the tangents of one side of a crease, `count` faces of the ring from `first`: along the
    // crease, and across it.
    mtd addCreaseSlopes(first, count: u64)
    {
        let mesh    = ref .mesh
        let corners = .ring.corners.toSlice()
        let across  = ref .result.slopesV
        let opening = corners[first % corners.count]
        let closing = corners[(first + count - 1) % corners.count]
        let center  = mesh.points[opening]
        let begin   = mesh.points[mesh.next(opening)]
        let finish  = mesh.points[mesh.previous(closing)]
        .result.slopesU.add(begin, 1)
        .result.slopesU.add(finish, -1)
        if count == 1
        {
            if .rules.isTriangular
            {
                across.add(begin, 1)
                across.add(finish, 1)
                across.add(center, -2)
                return
            }

            .addSlope(across, mesh.next(mesh.next(opening)), center, 1)
            return
        }

        let step   = Math.ConstF32.Pi / cast(f32, count)
        let cosine = Math.cos(step)
        let sine   = Math.sin(step)
        var ends:   f32
        var middle: f32
        var inner  = 4_f32
        if not .rules.isTriangular
        {
            let ratio = (cosine + 1) / sine
            middle = 4 * ratio * (cosine - 1)
            ends   = -ratio * (1 + 2 * cosine)
        }
        else if count == 2
        {
            middle = -1
            inner  = 1
        }
        else if count == 3
        {
            middle = -2
            ends   = -1
            inner  = 2 / sine
        }
        else
        {
            ends  = -sine
            inner = 2 - 2 * cosine
        }

        across.add(center, middle)
        across.add(begin, ends)
        across.add(finish, ends)
        for index in count
        {
            let corner = corners[(first + index) % corners.count]
            let side   = mesh.next(corner)
            let angle  = step * cast(f32, index)
            if index != 0
            {
                across.add(mesh.points[side], inner * Math.sin(angle))
            }

            if not .rules.isTriangular
            {
                across.add(mesh.points[mesh.next(side)], Math.sin(angle) + Math.sin(angle + step))
            }
        }
    }
}

// Returns the weight of each of `count` neighbors in the smooth rule of Loop.
private func loopWeight(count: f32)->f32
{
    let term = 0.375 + 0.25 * Math.cos(Math.ConstF32.TwoPi / count)
    return (0.625 - term * term) / count
}
