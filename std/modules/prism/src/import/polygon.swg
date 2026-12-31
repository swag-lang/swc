#global internal

using Core, Core.Math

// Returns the key of the edge between the points `a` and `b`, the same in both directions.
func edgeKey(a, b: u32)->u64 => (cast(u64, Math.min(a, b)) << 32) | Math.max(a, b)

// Ear candidates tested against another corner before the rest of a polygon is cut as a fan, which
// bounds the time one hostile face can take.
private const MaxEarTests = 4_u64 * 1024 * 1024

// Distance from the line of an edge, in units of the polygon extent, under which a corner is on it
// when looking for crossings: the rounding of single precision corners stays below.
private const CrossingTolerance = 1e-5

// Cuts planar polygons, convex or not, into triangles that index their corners.
//
// Keep one value for a whole file: its buffers are reused from one polygon to the next.
struct PolygonCutter
{
    triangles: Array!{u32}     // Three corner indices per triangle, in the winding of the polygon.
    fallback:  PolygonFallback // Why the triangles of the last cut may not be the surface of the polygon.

    private
    {
        offsets: Array!{Vector3}     // Corners relative to the first one, scaled to the unit cube.
        points:  Array!{Vector2}     // The same projected along the polygon normal.
        active:  Array!{u32}         // Corners the ears already cut have not removed.
        edges:   Array!{u32}         // Edges by their first corner, sorted to look for crossings.
    }
}

impl PolygonCutter
{
    // Replaces `triangles` with those of the polygon `corners`.
    //
    // A polygon with fewer than three corners, or without area, gives none. One that crosses itself
    // may be cut only partway and finished as a fan. `fallback` records that the triangles are
    // not trusted: a fan, a contour that crosses or folds over itself, or a work limit reached.
    // A contour whose signed area is exactly zero gives no triangle and no fallback. Every corner
    // must be finite.
    mtd cut(corners: [..] const Vector3)
        where ends .active
        where ends .edges
        where ends .offsets
        where ends .points
        where ends .triangles
    {
        .triangles.clear()
        .fallback = .None
        if corners.count < 3
        {
            return
        }

        if not .project(corners, corners.count)
        {
            return
        }

        // The winding of a triangle settles it alone.
        let count = .points.count
        if count == 3 ? turn(.points[0], .points[1], .points[2]) > 0 : .isConvex()
        {
            let triangles = cast(u32, count) - 2
            let output    = .triangles.emplaceAddress(triangles * 3)
            for index in triangles
            {
                output[index * 3]     = 0
                output[index * 3 + 1] = index + 1
                output[index * 3 + 2] = index + 2
            }

            return
        }

        if count > 3
        {
            .active.reserve(count)
            .active.count = count
            for ref corner, index in .active
            {
                deref corner = cast(u32, index)
            }

            .clipEars()
            if .fallback == .None
            {
                .findCrossing()
            }
        }
    }

    // Replaces `triangles` with those of a polygon with holes. `corners` lists the outer contour,
    // then each hole, and `holes` gives the first corner of each hole. A hole may turn either way.
    //
    // Every hole is joined to the outer contour by a bridge before the ears are cut. Returns false,
    // with no triangle, when a hole leaves the face, crosses it or another hole, has fewer than
    // three corners or no area, or when the work limit is reached.
    mtd cutWithHoles(corners: [..] const Vector3, holes: [..] const u32)->bool
        where ends .active
        where ends .offsets
        where ends .points
        where ends .triangles
    {
        .triangles.clear()
        .fallback = .None
        if holes.count == 0
        {
            .cut(corners)
            return true
        }

        let outer = cast(u64, holes[0])
        if outer < 3 or not .project(corners, outer)
        {
            return false
        }

        .active.reserve(corners.count)
        .active.count = outer
        for ref corner, index in .active
        {
            deref corner = cast(u32, index)
        }

        var tests = 0_u64
        var merged: Array!{bool}
        merged.resize(holes.count)
        for _ in holes.count
        {
            // Bridging the holes from the right keeps each bridge clear of those still to come.
            var next  = Swag.U64.Max
            var start = 0_u64
            var reach = -Swag.F32.Max
            for first, hole in holes where not merged[hole]
            {
                let end = hole + 1 < holes.count ? cast(u64, holes[hole + 1]) : corners.count
                if end < cast(u64, first) + 3
                {
                    return false
                }

                for index in first until cast(u32, end)
                {
                    if .points[index].x > reach
                    {
                        reach = .points[index].x
                        start = index
                        next  = hole
                    }
                }
            }

            if next == Swag.U64.Max or not .bridge(holes, next, start, ref tests)
            {
                return false
            }

            merged[next] = true
        }

        .clipEars()
        return .fallback == .None
    }

    // Splices hole `hole`, from its corner `start`, into the contour held by `active`.
    private mtd bridge(holes: [..] const u32, hole, start: u64, tests: *u64)->bool
    {
        let first = cast(u64, holes[hole])
        let end   = hole + 1 < holes.count ? cast(u64, holes[hole + 1]) : .points.count
        let count = end - first
        var area  = 0_f64
        for index in first until end
        {
            let a = .points[index]
            let b = .points[index + 1 == end ? first : index + 1]
            area += cast(f64, a.x) * b.y - cast(f64, b.x) * a.y
        }

        if area == 0
        {
            return false
        }

        // The hole runs against the outer contour, so that both keep the face on their left.
        let step = area > 0 ? count - 1 : 1_u64
        var loop: Array!{u32}
        for index in count + 1
        {
            loop.add(cast(u32, first + (start - first + index * step) % count))
        }

        // The nearest corner of the contour that sees the start of the hole.
        let from = .points[start]
        var best = Swag.U64.Max
        var near = Swag.F64.Max
        let size = .active.count
        for index in size
        {
            let target   = .points[.active[index]]
            let dx       = cast(f64, target.x) - from.x
            let dy       = cast(f64, target.y) - from.y
            let distance = dx * dx + dy * dy
            if distance >= near
            {
                continue
            }

            deref tests += .points.count
            if deref tests > MaxEarTests
            {
                return false
            }

            if not opensToward(.points[.active[(index + size - 1) % size]], target, .points[.active[(index + 1) % size]], from) or
               not opensToward(.points[loop[count - 1]], from, .points[loop[1]], target) or
               .crossesContours(holes, from, target)
            {
                continue
            }

            best = index
            near = distance
        }

        if best == Swag.U64.Max
        {
            return false
        }

        var joined: Array!{u32}
        joined.reserve(size + count + 2)
        joined.add(.active[0 until best + 1])
        joined.add(loop.toSlice())
        joined.add(.active[best until size])
        .active = #move joined
        return true
    }

    // Reports whether the segment from `a` to `b` touches the contour or a hole anywhere but at
    // its own two ends.
    private mtd const crossesContours(holes: [..] const u32, a, b: Vector2)->bool
    {
        let size = .active.count
        for index in size
        {
            if touches(a, b, .points[.active[index]], .points[.active[(index + 1) % size]])
            {
                return true
            }
        }

        for first, hole in holes
        {
            let end = hole + 1 < holes.count ? cast(u64, holes[hole + 1]) : .points.count
            for index in cast(u64, first) until end
            {
                if touches(a, b, .points[index], .points[index + 1 == end ? cast(u64, first) : index + 1])
                {
                    return true
                }
            }
        }

        return false
    }

    private mtd addTriangle(a, b, c: u32)
    {
        .triangles.add(a)
        .triangles.add(b)
        .triangles.add(c)
    }

    // Projects the corners so that the polygon turns counter-clockwise. Returns whether it has an area.
    private mtd project(corners: [..] const Vector3, outline: u64)->bool
    {
        // Offsets keep the precision of a small polygon far from the origin, and their scale keeps
        // the products of a large one finite.
        let count  = corners.count
        let origin = corners[0]
        var extent = 0_f32
        .offsets.reserve(count)
        .offsets.count = count
        for ref offset, index in .offsets
        {
            // Whole vectors would go through a temporary, which costs more than the subtraction.
            let corner = ref corners[index]
            offset.x = corner.x - origin.x
            offset.y = corner.y - origin.y
            offset.z = corner.z - origin.z
            extent   = Math.max(extent, Math.max(Math.abs(offset.x), Math.max(Math.abs(offset.y), Math.abs(offset.z))))
        }

        if extent == 0 or not Math.isFinite(extent)
        {
            return false
        }

        for ref offset in .offsets
        {
            deref offset /= extent
        }

        var normal: Vector3
        for index in 1 until outline - 1
        {
            normal += .offsets[index].cross(.offsets[index + 1])
        }

        let size = Vector3{Math.abs(normal.x), Math.abs(normal.y), Math.abs(normal.z)}
        if Math.max(size.x, Math.max(size.y, size.z)) == 0
        {
            return false
        }

        .points.reserve(count)
        .points.count = count

        // Drop the axis along which the normal is longest, and keep the winding.
        let dropped = size.x >= size.y and size.x >= size.z ? 0_u64 : size.y >= size.z ? 1_u64 : 2_u64
        let isAhead = (dropped == 0 ? normal.x : dropped == 1 ? normal.y : normal.z) > 0
        let across  = (dropped + (isAhead ? 1_u64 : 2_u64)) % 3
        let up      = (dropped + (isAhead ? 2_u64 : 1_u64)) % 3
        let offsets = cast([*] const f32, .offsets.storage())
        for ref point, index in .points
        {
            point.x = offsets[index * 3 + across]
            point.y = offsets[index * 3 + up]
        }

        return true
    }

    // Reports whether every corner turns the same way and the outline goes around only once.
    private mtd const isConvex()->bool
    {
        let count = .points.count
        for index in 1 until count - 1
        {
            if turn(.points[0], .points[index], .points[index + 1]) <= 0
            {
                return false
            }
        }

        for index in 1 until count
        {
            let next = index + 1 < count ? index + 1 : 0
            if turn(.points[index], .points[next], .points[next + 1 < count ? next + 1 : 0]) <= 0
            {
                return false
            }
        }

        return true
    }

    // Fans the corners left in `active`.
    private mtd addFan()
    {
        for index in 1 until .active.count - 1
        {
            .addTriangle(.active[0], .active[index], .active[index + 1])
        }
    }

    // Cuts the ears of the contour that `active` lists.
    private mtd clipEars()
    {
        var tests = 0_u64
        var slot  = 0_u64
        while .active.count > 3
        {
            var flat  = Swag.U64.Max
            var ear   = Swag.U64.Max
            let count = .active.count
            for step in count
            {
                let candidate = (slot + step) % count
                let previous  = .points[.active[(candidate + count - 1) % count]]
                let current   = .points[.active[candidate]]
                let next      = .points[.active[(candidate + 1) % count]]
                let area      = turn(previous, current, next)
                if area == 0
                {
                    flat = candidate
                }
                else if area > 0
                {
                    tests += count
                    if tests > MaxEarTests
                    {
                        .fallback = .EarTestLimit
                        .addFan()
                        return
                    }

                    if not .holdsCorner(previous, current, next)
                    {
                        ear = candidate
                        break
                    }
                }
            }

            if ear == Swag.U64.Max and flat == Swag.U64.Max
            {
                .fallback = .NoEar
                .addFan()
                return
            }

            // A corner in line with its neighbours is dropped only when no ear is left to use it.
            if ear != Swag.U64.Max
            {
                .addTriangle(.active[(ear + count - 1) % count], .active[ear], .active[(ear + 1) % count])
            }

            // Moving on from the corner removed spreads the triangles around the outline.
            let removed = ear != Swag.U64.Max ? ear : flat
            .active.removeAtOrdered(removed)
            slot = removed
        }

        let a = .points[.active[0]]
        let b = .points[.active[1]]
        let c = .points[.active[2]]
        if turn(a, b, c) > 0
        {
            .addTriangle(.active[0], .active[1], .active[2])
        }
        else if side(a, b, c) < 0 and side(b, c, a) < 0 and side(c, a, b) < 0
        {
            // Ears never turn the last triangle of a simple outline over.
            .fallback = .SelfIntersecting
        }
    }

    // Records two edges that cross inside both, which ear clipping does not always run into.
    // Edges that only touch, as those of a bridge to a hole, do not count.
    private mtd findCrossing()
    {
        let count = .points.count
        .edges.reserve(count)
        .edges.count = count
        for ref edge, index in .edges
        {
            deref edge = cast(u32, index)
        }

        // Only edges whose spans overlap along x can cross.
        let points = .points.toSlice()
        .edges.sort(func|points|(a, b: u32)->s32
        {
            let next = func(index: u32, count: u64)->u64 => index + 1 < count ? index + 1 : 0
            return Math.min(points[a].x, points[next(a, points.count)].x) <=> Math.min(points[b].x, points[next(b, points.count)].x)
        })

        var tests = 0_u64
        for first, rank in .edges
        {
            let a     = .points[first]
            let b     = .points[first + 1 < count ? first + 1 : 0]
            let right = Math.max(a.x, b.x)
            for after in rank + 1 until count
            {
                let second = .edges[after]
                let c      = .points[second]
                let d      = .points[second + 1 < count ? second + 1 : 0]
                if Math.min(c.x, d.x) > right
                {
                    break
                }

                tests += 1
                if tests > MaxEarTests
                {
                    .fallback = .EarTestLimit
                    return
                }

                if side(a, b, c) * side(a, b, d) < 0 and side(c, d, a) * side(c, d, b) < 0
                {
                    .fallback = .SelfIntersecting
                    return
                }
            }
        }
    }

    // Reports whether the triangle holds another corner. Corners placed on one of its own do not
    // count: an outline that reaches a hole through a bridge visits the same place twice.
    private mtd const holdsCorner(a, b, c: Vector2)->bool
    {
        for index in .active
        {
            let point = .points[index]
            if turn(a, b, point) >= 0 and
               turn(b, c, point) >= 0 and
               turn(c, a, point) >= 0 and
               point != a and
               point != b and
               point != c
            {
                return true
            }
        }

        return false
    }
}

// The first face of a mesh, in file order, that could not be cut into triangles exactly.
struct PolygonIssue
{
    face:   u64 = Swag.U64.Max     // Index of the face in its source mesh.
    reason: PolygonFallback
}

impl PolygonIssue
{
    // Records what `PolygonCutter.fallback` says about `face`.
    mtd add(face: u64, reason: PolygonFallback)
    {
        if reason != .None and face < .face
        {
            .face   = face
            .reason = reason
        }
    }

    // Rejects the import of `mesh`, read as `format`, when it is strict.
    mtd const check(options: ImportOptions, format, mesh: string) fail
    {
        if .reason != .None and options.rejectPolygonFallback
        {
            var why = ""
            switch .reason
            {
            case .EarTestLimit:     why = "the work limit is reached"
            case .NoEar:            why = "the contour has no usable ear"
            case .SelfIntersecting: why = "the contour crosses itself"
            case .None:             break
            }

            fail Errors.InvalidFormatError{Errors.mkString(Format.toString("% mesh '%' face % cannot be triangulated exactly: %", format, mesh, .face, why))}
        }
    }

    // Lists the mesh in the features of `scene` that were not reproduced.
    mtd const note(scene: *Scene, format, mesh: string)
        where ends scene.ignoredExtensions
    {
        if .reason == .None
        {
            return
        }

        let feature = mesh.count ? Format.toString("approximate triangulation of % mesh '%'", format, mesh) :
                                   Format.toString("approximate triangulation of % polygons", format)
        scene.noteIgnored(feature.toString())
    }

    // Does what [[check]] and [[note]] do.
    mtd const report(scene: *Scene, options: ImportOptions, format, mesh: string) fail
        where ends scene.ignoredExtensions
    {
        try .check(options, format, mesh)
        .note(scene, format, mesh)
    }
}

// Reports whether the direction from `corner` to `target` enters the side of a contour that lies
// on the left of its two edges at `corner`.
private func opensToward(previous, corner, next, target: Vector2)->bool
{
    let leaving  = turn(corner, next, target) > 0
    let arriving = turn(previous, corner, target) > 0
    return turn(previous, corner, next) > 0 ? leaving and arriving : leaving or arriving
}

// Reports whether the segments `a`-`b` and `c`-`d` meet anywhere but at a shared end.
private func touches(a, b, c, d: Vector2)->bool
{
    let first  = turn(a, b, c)
    let second = turn(a, b, d)
    let third  = turn(c, d, a)
    let fourth = turn(c, d, b)
    if ((first > 0 and second < 0) or (first < 0 and second > 0)) and
       ((third > 0 and fourth < 0) or (third < 0 and fourth > 0))
    {
        return true
    }

    // A corner of the other segment in the middle of this one blocks it too.
    func within(p, q, point: Vector2)->bool
        => point != p and
           point != q and
           (point.x - p.x) * (point.x - q.x) <= 0 and
           (point.y - p.y) * (point.y - q.y) <= 0

    return (first == 0 and within(a, b, c)) or
           (second == 0 and within(a, b, d)) or
           (third == 0 and within(c, d, a)) or
           (fourth == 0 and within(c, d, b))
}

// Returns twice the signed area of a triangle, positive when it turns counter-clockwise. A sliver
// within the rounding of its corners counts as flat.
private func turn(a, b, c: Vector2)->f64
{
    let left   = (cast(f64, b.x) - a.x) * (cast(f64, c.y) - a.y)
    let right  = (cast(f64, b.y) - a.y) * (cast(f64, c.x) - a.x)
    let result = left - right
    return Math.abs(result) <= 1e-12 ? 0 : result
}

// Returns the side of the line `a` `b` on which `c` lies: 1 to the left, -1 to the right, and 0 when
// it is too close to tell.
private func side(a, b, c: Vector2)->s32
{
    let area   = turn(a, b, c)
    let x      = cast(f64, b.x) - a.x
    let y      = cast(f64, b.y) - a.y
    let margin = CrossingTolerance * CrossingTolerance * (x * x + y * y)
    return area * area <= margin ? 0 : area > 0 ? 1 : -1
}
