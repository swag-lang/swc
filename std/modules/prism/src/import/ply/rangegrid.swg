#global #[Swag.StrictSafety]
#global namespace Ply

using Core, Core.Math

private const MissingPoint = Swag.U32.Max

// Longest edge of a triangle, in steps between neighbouring points. A longer one joins two
// surfaces, one in front of the other.
private const MaxEdgeSteps = 4_f32

// Steps measured to know the usual one.
private const MaxStepsMeasured = 65536_u64

// The samples of a range scanner, row by row. A sample names the vertex it measured, or none.
struct RangeGrid
{
    columns: u64
    points:  Array!{u32}
}

impl RangeGrid
{
    mtd addMissing()
        where ends .points
    {
        .points.add(MissingPoint)
    }

    mtd const isMeasured(index: u64, positions: [..] const Vector3)->bool
        => .points[index] != MissingPoint and isFinitePoint(positions[.points[index]])

    // Returns the usual distance between two neighbours of a row or a column, zero without any.
    mtd const step(positions: [..] const Vector3)->f32
    {
        var steps: Array!{f32}
        let stride = (.points.count * 2 / MaxStepsMeasured) | 1     // Odd, to measure rows and columns.
        for sample in .points.count * 2 / stride
        {
            let index    = sample * stride / 2
            let isColumn = sample * stride % 2 == 1
            let other    = isColumn ? index + .columns : index + 1
            if other >= .points.count or
               (not isColumn and other % .columns == 0) or
               not .isMeasured(index, positions) or
               not .isMeasured(other, positions)
            {
                continue
            }

            let length = (positions[.points[other]] - positions[.points[index]]).length()
            if length > 0
            {
                steps.add(length)
            }
        }

        if steps.isEmpty()
        {
            return 0
        }

        steps.sort()
        return steps[steps.count / 2]
    }

    // Returns the vertices of the triangles between neighbouring samples. A cell with four of them
    // is cut along its shorter diagonal, one with three gives a single triangle.
    mtd const triangulate(positions: [..] const Vector3)->Array!{u32} fail
    {
        func edge(positions: [..] const Vector3, a, b: u32)->f32 => (positions[a] - positions[b]).length()

        var result: #returntype
        let maxEdge = .step(positions) * MaxEdgeSteps
        for row in 1 until .points.count / .columns
        {
            try checkImportCancellation("PLY")
            for column in 1 until .columns
            {
                // The corners turn around the cell from its first sample.
                let last  = row * .columns + column
                let cell:   [4] u64 = [last - .columns - 1, last - .columns, last, last - 1]
                var corner: [4] u32
                var count = 0_u64
                for index in cell where .isMeasured(index, positions)
                {
                    corner[count] = .points[index]
                    count         += 1
                }

                if count < 3
                {
                    continue
                }

                let isTurned = count == 4 and
                               edge(positions, corner[1], corner[3]) < edge(positions, corner[0], corner[2])
                let triangles: [2] [3] u32 = isTurned ?
                                             [[corner[0], corner[1], corner[3]], [corner[1], corner[2], corner[3]]] :
                                             [[corner[0], corner[1], corner[2]], [corner[0], corner[2], corner[3]]]
                for triangle in triangles[until count - 2]
                {
                    if edge(positions, triangle[0], triangle[1]) <= maxEdge and
                       edge(positions, triangle[1], triangle[2]) <= maxEdge and
                       edge(positions, triangle[2], triangle[0]) <= maxEdge
                    {
                        result.add(triangle)
                    }
                }
            }
        }

        return result
    }
}
