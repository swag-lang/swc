#global #[Swag.StrictSafety]
#global namespace Maya

using Core, Core.Math, Core.Errors

// Steps each knot span of a NURBS surface and of a curve is cut in.
private const SurfaceSteps = 4_u32
private const CurveSteps   = 8_u32

enum NurbsKind
{
    None
    Curve
    Surface
}

// The control data of a `nurbsCurve` or `nurbsSurface` shape, as `setAttr -type` writes it.
struct NurbsData
{
    kind:     NurbsKind
    degrees:  [2] u32
    knots:    [2] Array!{f32}
    counts:   [2] u32               // Control points along U and V.
    points:   Array!{Vector3}       // Along V first, as the file orders them.
    rational: bool                  // Some control point weighs other than one.
    trimmed:  bool
}

impl NurbsData
{
    // Reads `degree spans form rational dimension knots points` for a curve, and `degreeU degreeV
    // formU formV rational knotsU knotsV points` for a surface.
    mtd readAscii(reader: *Reader) fail
        where ends .knots
        where ends .points
    {
        var dimension = 3_u32
        var rational  = false
        if .kind == .Curve
        {
            .degrees[0] = try readSize(reader)
            discard try reader.integer()
            discard try reader.integer()
            rational  = try reader.boolean()
            dimension = try readSize(reader)
            if dimension != 2 and dimension != 3
            {
                fail InvalidFormatError{"Maya NURBS curve needs two or three coordinates per point"}
            }

            try readKnots(reader, ref .knots[0])
        }
        else
        {
            .degrees[0] = try readSize(reader)
            .degrees[1] = try readSize(reader)
            discard try reader.integer()
            discard try reader.integer()
            rational = try reader.boolean()
            try readKnots(reader, ref .knots[0])
            try readKnots(reader, ref .knots[1])
            if reader.token.text == "TRIM" or reader.token.text == "NOTRIM"
            {
                .trimmed = (try reader.take()) == "TRIM"
            }
        }

        let count = try readSize(reader)
        if count > reader.text.count / dimension
        {
            fail InvalidFormatError{"Maya NURBS control points exceed the input size"}
        }

        .points.clear()
        for _ in count
        {
            var point: Vector3
            point.x = try reader.number()
            point.y = try reader.number()
            point.z = dimension == 3 ? try reader.number() : 0
            if rational
            {
                .rational = (try reader.number()) != 1 or .rational
            }

            .points.add(point)
        }

        // A trimmed surface continues with its boundaries, which the import does not read.
        try reader.skipArguments()
        if .kind == .Curve
        {
            .counts = [count, 1]
            return
        }

        let across = cast(s64, .knots[0].count) - .degrees[0] + 1
        let along  = cast(s64, .knots[1].count) - .degrees[1] + 1
        if across < 1 or along < 1 or across * along != count
        {
            fail InvalidFormatError{"Maya NURBS surface knots do not go with its control points"}
        }

        .counts = [cast(u32, across), cast(u32, along)]
    }
}

private func readSize(reader: *Reader)->u32 fail
{
    let value = try reader.integer()
    if value < 0 or cast(u64, value) > reader.text.count
    {
        fail InvalidFormatError{"Maya NURBS size is outside the input bounds"}
    }

    return cast(u32, value)
}

private func readKnots(reader: *Reader, knots: *Array!{f32}) fail
{
    let count = try readSize(reader)
    knots.clear()
    for _ in count
    {
        knots.add(try reader.number())
    }
}

// Maya leaves out the first and the last knot, which the common evaluation repeats.
private func fillAxis(axis: *NurbsAxis, data: *const NurbsData, index: u32, steps: u32)->bool
{
    let knots = ref data.knots[index]
    if knots.isEmpty()
    {
        return false
    }

    axis.order = data.degrees[index] + 1
    axis.count = data.counts[index]
    axis.steps = steps
    axis.knots.add(knots[0])
    for knot in knots
    {
        axis.knots.add(knot)
    }

    axis.knots.add(knots.back())
    return axis.isValid()
}

impl Document
{
    // Turns the NURBS surfaces into polygons, which materials and instances then treat as any
    // mesh, and samples the curves.
    mtd tessellate(options: ImportOptions) fail
        where ends .shapes
    {
        var total: u64
        for ref shape in .shapes where shape.nurbs.kind != .None and not shape.intermediate
        {
            try checkImportCancellation("Maya")
            let data = ref shape.nurbs
            if data.points.isEmpty()
            {
                continue
            }

            if data.rational
            {
                .rationalNurbs = true
                continue
            }

            var surface: NurbsSurface
            var controls: Array!{Vector3}
            if data.kind == .Curve
            {
                // A curve is the first row of a surface that sweeps it over no distance.
                if not fillAxis(ref surface.u, data, 0, CurveSteps)
                {
                    fail InvalidFormatError{"Maya NURBS curve knots do not go with its control points"}
                }

                surface.v.order = 2
                surface.v.count = 2
                surface.v.steps = 1
                surface.v.knots.add([0_f64, 0, 1, 1])
                controls.add(data.points.toSlice())
                controls.add(data.points.toSlice())
            }
            else
            {
                if not fillAxis(ref surface.u, data, 0, SurfaceSteps) or not fillAxis(ref surface.v, data, 1, SurfaceSteps)
                {
                    fail InvalidFormatError{"Maya NURBS surface knots do not go with its degrees"}
                }

                for v in cast(u64, data.counts[1])
                {
                    for u in cast(u64, data.counts[0])
                    {
                        controls.add(data.points[u * data.counts[1] + v])
                    }
                }

                .trimmedNurbs = .trimmedNurbs or data.trimmed
            }

            if not surface.prepare(Math.min(options.maxVertices - total, options.maxIndices / 6))
            {
                fail limitError("Maya NURBS shapes need more points than the limits allow")
            }

            try surface.place(controls.toSlice(), "Maya")
            for position in surface.positions where not position.isFinite()
            {
                fail InvalidFormatError{"Maya NURBS shape reaches a place that is not finite"}
            }

            total += surface.positions.count
            if data.kind == .Curve
            {
                shape.curve.clear()
                shape.curve.add(surface.positions[0 until surface.columns])
            }
            else
            {
                addSurface(shape, ref surface)
            }
        }
    }
}

private func addSurface(shape: *Shape, surface: *NurbsSurface)
{
    shape.positions.clear()
    shape.edges.clear()
    shape.uv.clear()
    shape.moreUv.clear()
    shape.normals.clear()
    shape.faces.clear()
    shape.faceCount = 0
    for position, index in surface.positions
    {
        let at = cast(u32, index)
        let uv = surface.coordinates(index)
        discard shape.positions.add(at, position)
        discard shape.uv.add(at, {uv.x, 1 - uv.y})
    }

    var corners, ends: Array!{u32}
    surface.addFaces(ref corners, ref ends)
    var edges: HashTable!{u64, u32}
    var first = 0_u32
    for end in ends
    {
        var face: Face
        for corner in first until end
        {
            let start = corners[shape.flipped ? end - 1 - (corner - first) : corner]
            let other = corner + 1 == end ? first : corner + 1
            let stop  = corners[shape.flipped ? end - 1 - (other - first) : other]
            let key   = Math.make64(Math.min(start, stop), Math.max(start, stop))
            var edge: u32
            if let known = edges.tryFind(key)
            {
                edge = known.value
            }
            else
            {
                edge = cast(u32, edges.count)
                discard edges.add(key, edge)
                discard shape.edges.add(edge, {start, stop, true})
            }

            face.edges.add(shape.edges[edge].start == start ? cast(s32, edge) : -1 - cast(s32, edge))
            face.uv.add(start)
        }

        discard shape.faces.add(shape.faceCount, #move face)
        shape.faceCount += 1
        first = end
    }
}
