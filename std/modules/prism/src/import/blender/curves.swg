#global namespace Blender

using Core, Core.Math, Core.Errors

const CurveObject = 2_u64

private const PolySpline   = 0_u64
private const BezierSpline = 1_u64
private const NurbsSpline  = 4_u64

private const CurveIs3d      = 1_u64 << 0
private const CurveFrontFill = 1_u64 << 1
private const CurveBackFill  = 1_u64 << 2
private const CurveFillCaps  = 1_u64 << 14

private const SplineCyclic   = 1_u64 << 0
private const SplineEndpoint = 1_u64 << 1

private const VectorHandle = 2_u64

private const TwistZUp = 0_u64

// Samples a spline segment may take: Blender allows far more than any curve needs.
private const MaxCurveResolution = 256_u64

private const MaxBevelResolution = 32_u64

// Filled splines tested against each other for holes.
private const MaxNestedOutlines = 512_u64

private struct CurveSample
{
    position: Vector3
    radius:   f32
    tilt:     f32
}

private struct CurveSpline
{
    samples:  Array!{CurveSample}
    isCyclic: bool
    material: u64

    // Directions of an open spline at its ends, zero to take them from its samples.
    entry, exit: Vector3
}

// What a curve draws: surfaces for its bevel, extrusion or fill, one per material slot, and lines
// for the splines that have no surface.
struct CurveGeometry
{
    surfaces:  Array!{Primitive}     // Indexed by material slot, some empty.
    lines:     Array!{MarkSet}       // Indexed by material slot, some empty.
}

impl Document
{
    // Samples every spline of the curve `curve`, as its resolution asks.
    private mtd const curveSplines(curve: Record, limit: u64, scene: *Scene)->Array!{CurveSpline} fail
    {
        var result: #returntype
        let list = try .field(curve, "nurb")
        var link = try .first(curve, "nurb")
        var seen: HashTable!{u64, bool}
        var total = 0_u64
        while link
        {
            if seen.contains(link)
            {
                fail invalidError("Blender spline list contains a cycle")
            }

            seen.add(link, true)
            let spline = try .record(try .requireBlock(link, curve.owner), "Nurb")
            link = try .pointerIf(spline, "next")
            let type   = try .numberIf(spline, "type")
            let flags  = try .numberIf(spline, "flagu")
            let count  = try .count(spline, "pntsu", "pntsu")
            let across = try .numberIf(spline, "pntsv")
            if not count or (try .numberIf(spline, "hide"))
            {
                continue
            }

            if across > 1
            {
                scene.noteIgnored("Blender surface splines (convert them to meshes before saving)")
                continue
            }

            let resolution = Math.clamp(try .numberIf(spline, "resolu"), 1_u64, MaxCurveResolution)
            var sampled = CurveSpline{isCyclic: (flags & SplineCyclic) != 0, material: try .numberIf(spline, "mat_nr")}
            switch type
            {
            case BezierSpline:
                try .sampleBezier(spline, count, resolution, limit - total, ref sampled)

            case PolySpline, NurbsSpline:
                try .samplePoints(spline, count, type == NurbsSpline, flags, resolution, limit - total, ref sampled)

            default:
                scene.noteIgnored("Blender curve splines of this type")
                continue
            }

            for sample in sampled.samples
            {
                if not sample.position.isFinite() or not Math.isFinite(sample.radius) or not Math.isFinite(sample.tilt)
                {
                    fail invalidError("Blender curve sample is not finite")
                }
            }

            total += sampled.samples.count
            result.add(#move sampled)
            try checkImportCancellation("Blender")
        }

        return result
    }

    private mtd const sampleBezier(spline: Record, count, resolution, limit: u64, result: *CurveSpline) fail
    {
        let block = try .requireBlock(try .pointerIf(spline, "bezt"), spline.owner)
        let first = try .record(block, "BezTriple")
        discard try .record(block, "BezTriple", count - 1)
        let stride = .schema.structures[first.structure].size
        let vec    = try .fieldOffset(first, try .field(first, "vec"), 36)
        let radius = try .fieldOffset(first, try .field(first, "radius"), 4)
        let tilt   = try .fieldOffset(first, try .field(first, "alfa"), 4)
        let right  = try .fieldOffset(first, try .field(first, "h2"), 1)
        let left   = try .fieldOffset(first, try .field(first, "h1"), 1)

        func knot(reader: *const ByteReader, at: u64)->Vector3 fail
        {
            let result = reader.vectorAt(at)
            if not result.isFinite()
            {
                fail invalidError("Blender curve point is not finite")
            }

            return result
        }

        let segments = result.isCyclic ? count : count - 1
        for segment in segments
        {
            let from = segment * stride
            let goal = (segment + 1) % count * stride
            let p0   = try knot(ref .reader, vec + from + 12)
            let p1   = try knot(ref .reader, vec + from + 24)
            let p2   = try knot(ref .reader, vec + goal)
            let p3   = try knot(ref .reader, vec + goal + 12)

            // A straight segment between two vector handles needs no samples of its own.
            let isStraight = .reader.bytes[right + from] == VectorHandle and .reader.bytes[left + goal] == VectorHandle
            let steps      = isStraight ? 1_u64 : resolution
            if result.samples.count + steps + 1 > limit
            {
                fail limitError("Blender curve exceeds the output vertex limit")
            }

            for step in steps
            {
                let t = step / cast(f32, steps)
                let u = 1 - t
                result.samples.add({p0 * (u * u * u) + p1 * (3 * u * u * t) + p2 * (3 * u * t * t) + p3 * (t * t * t),
                                    .reader.floatAt(radius + from) * u + .reader.floatAt(radius + goal) * t,
                                    .reader.floatAt(tilt + from) * u + .reader.floatAt(tilt + goal) * t})
            }
        }

        if not result.isCyclic and count > 1
        {
            // The ends follow their handles, where the handle is not on its point.
            let tail = (count - 2) * stride
            let last = tail + stride
            result.entry = (try knot(ref .reader, vec + 24) - try knot(ref .reader, vec + 12)).normalizedOrZero()
            result.exit  = (try knot(ref .reader, vec + last + 12) - try knot(ref .reader, vec + last)).normalizedOrZero()
            result.samples.add({try knot(ref .reader, vec + last + 12), .reader.floatAt(radius + last), .reader.floatAt(tilt + last)})
        }
    }

    private mtd const samplePoints(spline: Record, count: u64, isNurbs: bool, flags, resolution, limit: u64, result: *CurveSpline) fail
    {
        let block = try .requireBlock(try .pointerIf(spline, "bp"), spline.owner)
        let first = try .record(block, "BPoint")
        discard try .record(block, "BPoint", count - 1)
        let stride = .schema.structures[first.structure].size
        let vec    = try .fieldOffset(first, try .field(first, "vec"), 16)
        let radius = try .fieldOffset(first, try .field(first, "radius"), 4)
        let tilt   = try .fieldOffset(first, try .field(first, "alfa"), 4)
        if count > limit
        {
            fail limitError("Blender curve exceeds the output vertex limit")
        }

        var points: Array!{CurveSample}
        var weights: Array!{f32}
        for index in count
        {
            let at       = vec + index * stride
            let position = .reader.vectorAt(at)
            let weight   = .reader.floatAt(at + 12)
            if not position.isFinite() or not Math.isFinite(weight)
            {
                fail invalidError("Blender curve point is not finite")
            }

            points.add({position, .reader.floatAt(radius + index * stride), .reader.floatAt(tilt + index * stride)})
            weights.add(weight > 0 ? weight : 1)
        }

        let order = Math.min(try .numberIf(spline, "orderu"), count, 6_u64)
        if not isNurbs or order < 2 or count < 2
        {
            result.samples = #move points
            return
        }

        // A cyclic spline wraps its first points after its last ones.
        let total = result.isCyclic ? count + order - 1 : count
        var knots: Array!{f32}
        var value = 0_f32
        for index in total + order
        {
            if not result.isCyclic and (flags & SplineEndpoint)
            {
                knots.add(value)
                if index + 1 >= order and index + 1 <= total
                {
                    value += 1
                }
            }
            else
            {
                knots.add(cast(f32, index))
            }
        }

        let start    = knots[order - 1]
        let span     = knots[total] - start
        let segments = result.isCyclic ? count : count - order + 1
        let steps    = segments * resolution
        if steps + 1 > limit
        {
            fail limitError("Blender curve exceeds the output vertex limit")
        }

        let samples = result.isCyclic ? steps : steps + 1
        var at = order - 1     // The span that holds the sample, which only moves forward.
        for sample in samples
        {
            let t = cast(f32, start + span * sample / steps)

            // The span that holds `t`, and Cox-de Boor's basis functions over it.
            while at + 1 < total and t >= knots[at + 1]
            {
                at += 1
            }

            var basis: [6] f32
            var left, right: [6] f32
            basis[0] = 1
            for degree in 1 until order
            {
                left[degree]  = t - knots[at + 1 - degree]
                right[degree] = knots[at + degree] - t
                var saved = 0_f32
                for index in degree
                {
                    let width = right[index + 1] + left[degree - index]
                    let part  = width != 0 ? basis[index] / width : 0
                    basis[index] = saved + right[index + 1] * part
                    saved        = left[degree - index] * part
                }

                basis[degree] = saved
            }

            var position: Vector3
            var sum, thickness, angle: f32
            for index in order
            {
                let point  = (at + 1 - order + index) % count
                let weight = basis[index] * weights[point]
                position  += points[point].position * weight
                thickness += points[point].radius * weight
                angle     += points[point].tilt * weight
                sum       += weight
            }

            if sum != 0
            {
                result.samples.add({position / sum, thickness / sum, angle / sum})
            }

            if sample % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }
    }

    // Returns the points of the path that the first spline of `curve` makes.
    mtd const curvePath(curve: Record, scene: *Scene)->(Array!{Vector3}, bool) fail
    {
        var path: Array!{Vector3}
        let splines = try .curveSplines(curve, 65536 * 4, scene)
        if splines.isEmpty()
        {
            return (#move path, false)
        }

        for sample in splines[0].samples
        {
            path.add(sample.position)
        }

        return (#move path, splines[0].isCyclic)
    }

    // Tessellates the curve `curve` within `vertexBudget` vertices.
    mtd const curveGeometry(curve: Record, slots, vertexBudget, indexBudget: u64, scene: *Scene)->CurveGeometry fail
    {
        var result: CurveGeometry
        let splines = try .curveSplines(curve, vertexBudget, scene)
        let flags   = try .numberIf(curve, "flag")
        var depth   = try .floatIf(curve, "ext2", 0)
        var extrude = try .floatIf(curve, "ext1", 0)
        if not Math.isFinite(depth) or not Math.isFinite(extrude)
        {
            fail invalidError("Blender curve bevel is not finite")
        }

        depth   = Math.max(depth, 0_f32)
        extrude = Math.max(extrude, 0_f32)
        let bevelMode = try .numberIf(curve, "bevel_mode")
        var hasObject = false
        if bevelMode == 1 and (try .pointerIf(curve, "bevobj"))
        {
            scene.noteIgnored("Blender curve bevel objects (convert the curve to a mesh before saving)")
            hasObject = true
        }
        else if bevelMode == 2
        {
            scene.noteIgnored("Blender curve bevel profiles (convert the curve to a mesh before saving)")
        }

        if try .pointerIf(curve, "taperobj")
        {
            scene.noteIgnored("Blender curve taper objects (convert the curve to a mesh before saving)")
        }

        // The stored width is one more than the offset of the interface.
        if try .floatIf(curve, "width", 1) != 1
        {
            scene.noteIgnored("Blender curve offsets")
        }

        if try .floatIf(curve, "bevfac1", 0) != 0 or try .floatIf(curve, "bevfac2", 1) != 1
        {
            scene.noteIgnored("Blender partial curve bevels")
        }

        if try .pointerIf(curve, "key")
        {
            scene.noteIgnored("Blender curve shape keys")
        }

        let fill = flags & (CurveFrontFill | CurveBackFill)
        let is3d = (flags & CurveIs3d) != 0
        // A curve in three dimensions stores the halves its bevel leaves out; a flat one, those it fills.
        if is3d and depth > 0 and fill
        {
            scene.noteIgnored("Blender partial curve fill modes")
        }

        // The cross section, in the plane across the curve: the first axis is its side, the second its binormal.
        var profile: Array!{Vector2}
        var profileCloses = false
        if depth > 0 and not hasObject
        {
            let count = 4 + 2 * Math.min(try .numberIf(curve, "bevresol"), MaxBevelResolution)
            profileCloses = true
            for index in count
            {
                let angle = Math.ConstF32.Pi * 2 * (index + 1) / count
                var point = Vector2{cast(f32, Math.cos(angle) * depth), cast(f32, Math.sin(angle) * depth)}
                if extrude > 0
                {
                    // Extrusion cuts the circle at its sides and moves the halves apart.
                    let isSide = Math.abs(point.y) <= depth * 1e-5
                    if isSide
                    {
                        let side = point.x > 0 ? 1_f32 : -1_f32
                        profile.add({point.x, -extrude * side})
                        profile.add({point.x, extrude * side})
                        continue
                    }

                    point.y += point.y > 0 ? extrude : -extrude
                }

                profile.add(point)
            }
        }
        else if extrude > 0 and not hasObject and is3d
        {
            profile.add({0, -extrude})
            profile.add({0, extrude})
        }

        result.surfaces.resize(Math.max(slots, 1_u64))
        result.lines.resize(Math.max(slots, 1_u64))
        var vertices = 0_u64
        var indices  = 0_u64
        var flat: Array!{u64}     // Splines that a two-dimensional curve fills.
        for ref spline, at in splines
        {
            let slot = spline.material < result.surfaces.count ? spline.material : 0
            if spline.samples.count < 2
            {
                continue
            }

            if profile.isEmpty()
            {
                if not is3d and spline.isCyclic and fill and not hasObject and spline.samples.count >= 3
                {
                    flat.add(at)
                    continue
                }

                let lines  = ref result.lines[slot]
                let origin = cast(u32, lines.positions.count)
                lines.kind = .Lines
                for sample, index in spline.samples
                {
                    lines.positions.add(sample.position)
                    if index
                    {
                        lines.indices.add(origin + cast(u32, index - 1))
                        lines.indices.add(origin + cast(u32, index))
                    }
                }

                if spline.isCyclic
                {
                    lines.indices.add(origin + cast(u32, spline.samples.count - 1))
                    lines.indices.add(origin)
                }

                vertices += spline.samples.count
                continue
            }

            let added = spline.samples.count * profile.count + 2 * profile.count
            if added > vertexBudget - Math.min(vertices, vertexBudget) or
               spline.samples.count * profile.count * 6 > indexBudget - Math.min(indices, indexBudget)
            {
                fail limitError("Blender curve exceeds the output vertex limit")
            }

            let twist = is3d ? try .numberIf(curve, "twist_mode") : TwistZUp
            sweep(ref result.surfaces[slot], spline, profile.toSlice(), profileCloses, twist == TwistZUp,
                  (flags & CurveFillCaps) != 0 and depth > 0)
            vertices += added
            indices  += spline.samples.count * profile.count * 6
            try checkImportCancellation("Blender")
        }

        if not flat.isEmpty()
        {
            try fillOutlines(ref result, splines.toSlice(), flat.toSlice(), extrude, vertexBudget - Math.min(vertices, vertexBudget), scene)
        }

        return result
    }
}

private func tangentAt(samples: [..] const CurveSample, index: u64, isCyclic: bool)->Vector3
{
    let count = samples.count
    let here  = samples[index].position
    var before, after: Vector3
    if index or isCyclic
    {
        before = (here - samples[(index + count - 1) % count].position).normalizedOrZero()
    }

    if index + 1 < count or isCyclic
    {
        after = (samples[(index + 1) % count].position - here).normalizedOrZero()
    }

    let result = (before + after).normalizedOrZero()
    return result.isZero() ? (after.isZero() ? before : after) : result
}

// The binormal that keeps as close to the Z axis as `tangent` allows.
private func upright(tangent: Vector3)->Vector3
{
    var result = Vector3.UnitZ - tangent * tangent.z
    if result.length() < 1e-4
    {
        result = Vector3.UnitY - tangent * tangent.y
    }

    return result.normalizedOrZero()
}

// Turns `vector` by the smallest rotation that brings `from` to `goal`.
private func transport(vector, from, goal: Vector3)->Vector3
{
    let axis   = from.cross(goal)
    let sine   = axis.length()
    let cosine = from.dot(goal)
    if sine < 1e-6
    {
        return vector
    }

    let unit = axis / sine
    return vector * cosine + unit.cross(vector) * sine + unit * (unit.dot(vector) * (1 - cosine))
}

// Extrudes `profile` along `spline`.
private func sweep(result: *Primitive, spline: *const CurveSpline, profile: [..] const Vector2, profileCloses, isUpright, hasCaps: bool)
{
    let samples = spline.samples.toSlice()
    let count   = samples.count
    let around  = profile.count
    var tangents, binormals: Array!{Vector3}
    for index in count
    {
        var tangent = tangentAt(samples, index, spline.isCyclic)
        if not spline.isCyclic and not index and not spline.entry.isZero()
        {
            tangent = spline.entry
        }
        else if not spline.isCyclic and index + 1 == count and not spline.exit.isZero()
        {
            tangent = spline.exit
        }

        tangents.add(tangent)
        if isUpright or not index
        {
            binormals.add(upright(tangents[index]))
        }
        else
        {
            binormals.add(transport(binormals[index - 1], tangents[index - 1], tangents[index]).normalizedOrZero())
        }
    }

    // The frames carried around a loop miss the first one by an angle, spread over the loop.
    var miss = 0_f32
    if spline.isCyclic and not isUpright
    {
        let carried = transport(binormals[count - 1], tangents[count - 1], tangents[0])
        miss = Math.atan2(carried.cross(binormals[0]).dot(tangents[0]), carried.dot(binormals[0]))
    }

    let origin = cast(u32, result.positions.count)
    var rings: Array!{Vector3}
    for sample, index in samples
    {
        let tangent = tangents[index]
        let turn    = sample.tilt + miss * index / count
        var binormal = binormals[index]
        if turn != 0
        {
            binormal = binormal * Math.cos(turn) + tangent.cross(binormal) * Math.sin(turn)
        }

        let side = binormal.cross(tangent)
        for point in profile
        {
            rings.add(sample.position + (side * point.x + binormal * point.y) * sample.radius)
        }
    }

    for position in rings
    {
        result.positions.add(position)
        result.normals.add({})
    }

    let segments = spline.isCyclic ? count : count - 1
    let edges    = profileCloses ? around : around - 1
    for segment in segments
    {
        for edge in edges
        {
            let a = origin + cast(u32, segment * around + (edge + 1) % around)
            let b = origin + cast(u32, (segment + 1) % count * around + (edge + 1) % around)
            let c = origin + cast(u32, (segment + 1) % count * around + edge)
            let d = origin + cast(u32, segment * around + edge)
            for triangle in [[a, b, c], [a, c, d]]
            {
                let origin0 = result.positions[triangle[0]]
                let normal  = (result.positions[triangle[1]] - origin0).cross(result.positions[triangle[2]] - origin0)
                for vertex in triangle
                {
                    result.indices.add(vertex)
                    result.normals[vertex] += normal
                }
            }
        }
    }

    for index in origin until result.normals.count
    {
        result.normals[index] = result.normals[index].normalizedOrZero()
    }

    if not hasCaps or spline.isCyclic
    {
        return
    }

    // Caps have their own vertices, so that their edges stay sharp.
    for end in 2
    {
        let ring    = end ? (count - 1) * around : 0
        let normal  = tangents[end ? count - 1 : 0] * (end ? 1_f32 : -1_f32)
        let first   = cast(u32, result.positions.count)
        var outline: Array!{Vector3}
        for point in around
        {
            outline.add(rings[ring + point])
            result.positions.add(rings[ring + point])
            result.normals.add(normal)
        }

        var cutter: PolygonCutter
        cutter.cut(outline.toSlice())
        for triangle in cutter.triangles.count / 3
        {
            let a = cutter.triangles[triangle * 3]
            var b = cutter.triangles[triangle * 3 + 1]
            var c = cutter.triangles[triangle * 3 + 2]
            if (outline[b] - outline[a]).cross(outline[c] - outline[a]).dot(normal) < 0
            {
                let swapped = b
                b = c
                c = swapped
            }

            result.indices.add(first + a)
            result.indices.add(first + b)
            result.indices.add(first + c)
        }
    }
}

// Whether `point` is inside `outline`, seen along Z.
private func holds(outline: [..] const CurveSample, point: Vector3)->bool
{
    var result = false
    var from   = outline[outline.count - 1].position
    for sample in outline
    {
        let goal = sample.position
        if (from.y > point.y) != (goal.y > point.y) and
           point.x < (goal.x - from.x) * (point.y - from.y) / (goal.y - from.y) + from.x
        {
            result = not result
        }

        from = goal
    }

    return result
}

// Fills the closed splines `flat` of a two-dimensional curve, thickened by `extrude`.
private func fillOutlines(result: *CurveGeometry, splines: [..] const CurveSpline, flat: [..] const u64, extrude: f32,
                          vertexBudget: u64, scene: *Scene) fail
{
    // A spline inside another is a hole of it, which needs a cut that the import does not make.
    var hasHoles = flat.count > MaxNestedOutlines
    for first in flat where not hasHoles
    {
        for second in flat where first != second
        {
            if holds(splines[first].samples.toSlice(), splines[second].samples[0].position)
            {
                hasHoles = true
            }
        }

        try checkImportCancellation("Blender")
    }

    if hasHoles
    {
        scene.noteIgnored("Blender filled curves with holes (convert them to meshes before saving)")
    }

    var vertices = 0_u64
    for at in flat
    {
        let spline = ref splines[at]
        let slot   = spline.material < result.surfaces.count ? spline.material : 0
        let count  = spline.samples.count
        let added  = count * (extrude > 0 ? 6 : 1)
        if added > vertexBudget - Math.min(vertices, vertexBudget)
        {
            fail limitError("Blender curve exceeds the output vertex limit")
        }

        vertices += added
        if hasHoles
        {
            let lines  = ref result.lines[slot]
            let origin = cast(u32, lines.positions.count)
            lines.kind = .Lines
            for sample, index in spline.samples
            {
                lines.positions.add(sample.position)
                lines.indices.add(origin + cast(u32, index))
                lines.indices.add(origin + cast(u32, (index + 1) % count))
            }

            continue
        }

        if count > MaxFaceCorners
        {
            fail limitError("Blender curve outline exceeds the supported number of points")
        }

        var outline: Array!{Vector3}
        var area = 0_f32
        for sample, index in spline.samples
        {
            outline.add(sample.position)
            let next = spline.samples[(index + 1) % count].position
            area += sample.position.x * next.y - next.x * sample.position.y
        }

        var cutter: PolygonCutter
        cutter.cut(outline.toSlice())
        let surface = ref result.surfaces[slot]
        for level in extrude > 0 ? 2_u64 : 1_u64
        {
            let height = extrude > 0 ? (level ? -extrude : extrude) : 0_f32
            let normal = Vector3{0, 0, level ? -1_f32 : 1_f32}
            let first  = cast(u32, surface.positions.count)
            for point in outline
            {
                surface.positions.add(point + Vector3{0, 0, height})
                surface.normals.add(normal)
            }

            for triangle in cutter.triangles.count / 3
            {
                let a = cutter.triangles[triangle * 3]
                var b = cutter.triangles[triangle * 3 + 1]
                var c = cutter.triangles[triangle * 3 + 2]
                if (outline[b] - outline[a]).cross(outline[c] - outline[a]).z * normal.z < 0
                {
                    let swapped = b
                    b = c
                    c = swapped
                }

                surface.indices.add(first + a)
                surface.indices.add(first + b)
                surface.indices.add(first + c)
            }
        }

        if extrude <= 0
        {
            continue
        }

        for index in count
        {
            // Sides face away from the outline, whichever way it turns.
            var from = outline[index]
            var goal = outline[(index + 1) % count]
            if area < 0
            {
                let swapped = from
                from = goal
                goal = swapped
            }

            let along  = goal - from
            let normal = Vector3{along.y, -along.x, 0}.normalizedOrZero()
            let first  = cast(u32, surface.positions.count)
            let up     = Vector3{0, 0, extrude}
            for corner in [from - up, goal - up, goal + up, from + up]
            {
                surface.positions.add(corner)
                surface.normals.add(normal)
            }

            for corner in [0_u32, 1, 2, 0, 2, 3]
            {
                surface.indices.add(first + corner)
            }
        }
    }
}
