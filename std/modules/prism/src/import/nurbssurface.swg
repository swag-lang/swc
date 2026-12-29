#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math

// Highest order of a NURBS surface along one direction, one more than its degree.
const MaxNurbsOrder = 16_u32

// Most steps a span between two knots is cut in.
private const MaxNurbsSteps = 32_u32

// One parametric direction of a NURBS surface.
struct NurbsAxis
{
    order:       u32
    count:       u32     // Control points along the direction. A closed surface reuses the first ones.
    knots:       Array!{f64}
    steps:       u32 = 4     // Steps each span between two distinct knots is cut in.
    first, last: f64         // Range drawn, the whole one when `last` is not above `first`.
}

// Most samples along one direction, which bounds the memory they take.
private const MaxAxisSamples = 65536_u64

// What the surface reads along one direction at one parameter.
private struct AxisSample
{
    control: u64     // Control point of the first weight, before the wrap.
    place:   f32     // Parameter, from 0 to 1 over the range drawn.
    weights: [MaxNurbsOrder] f64
    slopes:  [MaxNurbsOrder] f64     // Derivatives of the weights.
}

// A tensor product NURBS surface cut into a grid of points, rows of `columns` ones along U.
#[Swag.NoCopy]
struct NurbsSurface
{
    u, v:      NurbsAxis
    weights:   Array!{f32}         // Weight of each control point, or empty when they are all one.
    positions: Array!{Vector3}     // Points of the grid.
    normals:   Array!{Vector3}     // Unit normals of the points, along the cross product of U and V.
    columns:   u64
    rows:      u64

    private
    {
        uSamples: Array!{AxisSample}
        vSamples: Array!{AxisSample}
    }
}

private impl NurbsAxis
{
    // Returns the steps that each span is cut in. A polyline needs no point between its knots.
    mtd const spanSteps()->u32 => .order < 3 ? 1 : Math.clamp(.steps, 1, MaxNurbsSteps)

    // Returns the most samples that the range drawn can take.
    mtd const sampleBound()->u64
    {
        var result = 1_u64
        for span in cast(u64, .order) - 1 until .knots.count - .order where .knots[span] < .knots[span + 1]
        {
            result += .spanSteps()
        }

        return result
    }

    // Adds the samples of the range drawn. The knots have to be checked.
    mtd const sample(samples: *Array!{AxisSample})
    {
        let degree = cast(u64, .order) - 1
        let limit  = .knots.count - .order
        let start  = .knots[degree]
        let end    = .knots[limit]
        let first  = .last > .first ? Math.clamp(.first, start, end) : start
        let last   = .last > .first ? Math.clamp(.last, start, end) : end

        let steps = .spanSteps()
        for span in degree until limit
        {
            let low  = Math.max(.knots[span], first)
            let high = Math.min(.knots[span + 1], last)
            if low >= high
            {
                continue
            }

            for step in steps
            {
                samples.add(.sampleAt(span, low + (high - low) * step / steps, first, last))
            }

            if high == last
            {
                samples.add(.sampleAt(span, last, first, last))
                break
            }
        }
    }

    // Returns the sample at `place`, in the span that follows knot `span`, by the recurrence of Cox and
    // de Boor.
    mtd const sampleAt(span: u64, place, first, last: f64)->AxisSample
    {
        with var result: #returntype
        {
            .control    = span + 1 - me.order
            .place      = cast(f32, (place - first) / (last - first))
            .weights[0] = 1
        }

        for degree in 1_u64 until .order
        {
            var saved = 0_f64
            var slope = 0_f64
            for index in degree
            {
                let after  = .knots[span + index + 1] - place
                let before = place - .knots[span + 1 + index - degree]
                let width  = after + before
                let part   = width > 0 ? result.weights[index] / width : 0
                result.weights[index] = saved + after * part
                result.slopes[index]  = slope - part * degree
                saved                 = before * part
                slope                 = part * degree
            }

            result.weights[degree] = saved
            result.slopes[degree]  = slope
        }

        return result
    }
}

impl NurbsAxis
{
    // Reports whether the knots go with the order and the control points: finite, never decreasing,
    // not all equal, and enough for the points, of which a closed surface reads some twice.
    mtd const isValid()->bool
    {
        if .order < 2 or .order > MaxNurbsOrder or .count == 0 or .knots.count < cast(u64, .order) * 2
        {
            return false
        }

        let reach = .knots.count - .order
        if reach < .count or reach >= cast(u64, .count) + .order
        {
            return false
        }

        for knot, index in .knots
        {
            if not Math.isFinite(knot) or (index > 0 and knot < .knots[index - 1])
            {
                return false
            }
        }

        return .knots[reach] > .knots[.order - 1]
    }
}

impl NurbsSurface
{
    // Prepares a grid of `maxPoints` points at most, and returns whether the surface fits in it. Both
    // directions have to be valid.
    mtd prepare(maxPoints: u64)->bool
        where ends .uSamples
        where ends .vSamples
    {
        let across = .u.sampleBound()
        let along  = .v.sampleBound()
        if Math.max(across, along) > MaxAxisSamples or across * along > maxPoints
        {
            return false
        }

        .u.sample(ref .uSamples)
        .v.sample(ref .vSamples)
        .columns = .uSamples.count
        .rows    = .vSamples.count
        return true
    }

    // Places the grid prepared over `controls`, row after row along U, whatever it was over before.
    //
    // A point the weights send to infinity makes the result not finite, which the caller refuses.
    mtd place(controls: [..] const Vector3, format: string) fail
        where ends .normals
        where ends .positions
    {
        Swag.assert(controls.count == cast(u64, .u.count) * .v.count)
        .positions.clear()
        .normals.clear()
        .positions.reserve(.columns * .rows)
        .normals.reserve(.columns * .rows)
        for ref row in .vSamples
        {
            try checkImportCancellation(format)
            for ref column in .uSamples
            {
                // Sums of the point, of its derivatives along U and V, and of the weight of each.
                var point, alongU, alongV: [4] f64
                for j in cast(u64, .v.order)
                {
                    let line = (row.control + j) % .v.count * .u.count
                    for i in cast(u64, .u.order)
                    {
                        let control = line + (column.control + i) % .u.count
                        let source  = controls[control]
                        let weight  = .weights.isEmpty() ? 1 : cast(f64, .weights[control])
                        let numbers = [cast(f64, source.x) * weight, cast(f64, source.y) * weight, cast(f64, source.z) * weight, weight]
                        for axis in 4
                        {
                            point[axis]  += numbers[axis] * column.weights[i] * row.weights[j]
                            alongU[axis] += numbers[axis] * column.slopes[i] * row.weights[j]
                            alongV[axis] += numbers[axis] * column.weights[i] * row.slopes[j]
                        }
                    }
                }

                // The quotient rule, up to a factor that is the same on both sides of the product.
                func derivative(point, along: [4] f64)->[3] f64
                {
                    return [along[0] - point[0] / point[3] * along[3],
                            along[1] - point[1] / point[3] * along[3],
                            along[2] - point[2] / point[3] * along[3]]
                }

                .positions.add({cast(f32, point[0] / point[3]), cast(f32, point[1] / point[3]), cast(f32, point[2] / point[3])})
                .normals.add(crossDirection(derivative(point, alongU), derivative(point, alongV)))
            }
        }

        // Faces around a point that is not finite have no direction, and the caller refuses the result.
        for position in .positions
        {
            if not position.isFinite()
            {
                return
            }
        }

        .completeNormals()
    }

    // Returns the values at the points of the grid of an attribute with `width` numbers per control
    // point, weighted like the positions.
    mtd const evaluate(values: [..] const f32, width: u64)->Array!{f32}
    {
        var result: #returntype
        result.resize(.columns * .rows * width)
        var target = 0_u64
        for ref row in .vSamples
        {
            for ref column in .uSamples
            {
                var total: f64
                for j in cast(u64, .v.order)
                {
                    let line = (row.control + j) % .v.count * .u.count
                    for i in cast(u64, .u.order)
                    {
                        let control = line + (column.control + i) % .u.count
                        let share   = column.weights[i] * row.weights[j] * (.weights.isEmpty() ? 1 : .weights[control])
                        total += share
                        for part in width
                        {
                            result[target + part] += cast(f32, share * values[control * width + part])
                        }
                    }
                }

                for part in width
                {
                    result[target + part] = total != 0 ? result[target + part] / cast(f32, total) : 0
                }

                target += width
            }
        }

        return result
    }

    // Appends the control points that point `index` of the grid mixes, and the share of each, which
    // add up to the total that `evaluate` divides by.
    mtd const sharesOf(index: u64, controls: *Array!{u32}, shares: *Array!{f32})
        where ends controls
        where ends shares
    {
        let row    = ref .vSamples[index / .columns]
        let column = ref .uSamples[index % .columns]
        for j in cast(u64, .v.order)
        {
            let line = (row.control + j) % .v.count * .u.count
            for i in cast(u64, .u.order)
            {
                let control = line + (column.control + i) % .u.count
                controls.add(cast(u32, control))
                shares.add(cast(f32, column.weights[i] * row.weights[j] * (.weights.isEmpty() ? 1 : .weights[control])))
            }
        }
    }

    // Returns the coordinates of point `index` of the grid, from 0 to 1 along U and V.
    mtd const coordinates(index: u64)->Vector2 => {.uSamples[index % .columns].place, .vSamples[index / .columns].place}

    // Appends the faces of the grid, turning counter-clockwise around the normals: the point of each
    // corner, and the end of each face in `corners`. A quad with a side of no length, as around a
    // pole, is a triangle, and one that has two is left out.
    mtd const addFaces(corners, ends: *Array!{u32})
        where ends corners
        where ends ends
    {
        corners.reserve(corners.count + (.columns - 1) * (.rows - 1) * 4)
        for row in .rows - 1
        {
            for column in .columns - 1
            {
                let low   = row * .columns + column
                let quad  = [low, low + 1, low + .columns + 1, low + .columns]
                let first = corners.count
                for point, corner in quad where .positions[point] != .positions[quad[(corner + 1) % 4]]
                {
                    corners.add(cast(u32, point))
                }

                if corners.count - first < 3
                {
                    corners.resize(first)
                    continue
                }

                ends.add(cast(u32, corners.count))
            }
        }
    }
}

// Returns the unit vector across `a` and `b`, or zero when they have no length or the same
// direction.
private func crossDirection(a, b: [3] f64)->Vector3
{
    let x      = a[1] * b[2] - a[2] * b[1]
    let y      = a[2] * b[0] - a[0] * b[2]
    let z      = a[0] * b[1] - a[1] * b[0]
    let square = x * x + y * y + z * z
    let sides  = (a[0] * a[0] + a[1] * a[1] + a[2] * a[2]) * (b[0] * b[0] + b[1] * b[1] + b[2] * b[2])

    // A damaged surface gives directions that are no numbers, which fail this comparison too.
    if not (square > sides * 1e-12)
    {
        return {}
    }

    let length = Math.sqrt(square)
    return {cast(f32, x / length), cast(f32, y / length), cast(f32, z / length)}
}

private impl NurbsSurface
{
    // Gives a normal to the points where a derivative vanishes: the direction of the faces around the
    // point, and around the whole side of the grid when it is one point, as at the pole of a sphere.
    mtd completeNormals()
    {
        // Returns the area vector of the faces around the point at `column` and `row`.
        func around(surface: *const NurbsSurface, column, row: u64)->Vector3
        {
            var result: #returntype
            for y in Math.max(row, 1) - 1 until Math.min(row + 1, surface.rows - 1)
            {
                for x in Math.max(column, 1) - 1 until Math.min(column + 1, surface.columns - 1)
                {
                    let low    = y * surface.columns + x
                    let origin = surface.positions[low]
                    let across = surface.positions[low + surface.columns + 1] - origin
                    result += (surface.positions[low + 1] - origin).cross(across)
                    result += across.cross(surface.positions[low + surface.columns] - origin)
                }
            }

            return result
        }

        // Shares one normal over the `count` points from `first`, each `stride` after the last, when
        // they are at one place and one of them has none.
        func sharePole(surface: *NurbsSurface, first, stride, count: u64)
        {
            var isDegenerate: bool
            var total:        Vector3
            for index in count
            {
                let point = first + index * stride
                if surface.positions[point] != surface.positions[first]
                {
                    return
                }

                isDegenerate = isDegenerate or surface.normals[point].isZero()
                total        += around(surface, point % surface.columns, point / surface.columns)
            }

            let normal = total.normalizedOrZero()
            if not isDegenerate or normal.isZero()
            {
                return
            }

            for index in count
            {
                surface.normals[first + index * stride] = normal
            }
        }

        sharePole(me, 0, 1, .columns)
        sharePole(me, (.rows - 1) * .columns, 1, .columns)
        sharePole(me, 0, .columns, .rows)
        sharePole(me, .columns - 1, .columns, .rows)
        for ref normal, index in .normals where normal.isZero()
        {
            deref normal = around(me, index % .columns, index / .columns).normalizedOrZero()
        }
    }
}
