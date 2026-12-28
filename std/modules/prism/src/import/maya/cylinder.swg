#global namespace Maya

using Core, Core.Math

// Maya numbers the side rings from bottom to top, then the two cap centers. The
// final point on each ring is on +X and the preceding points advance clockwise.
func fillCylinder(shape: *Shape, sides, rows: u32, radius, height: f32, rotation: Matrix4x4, hasUvs: bool) fail
{
    var circle: Array!{Vector2}
    circle.reserve(sides)
    for side in sides
    {
        let angle = -2 * Math.ConstF64.Pi * cast(f64, side + 1) / cast(f64, sides)
        circle.add({cast(f32, Math.cos(angle)), cast(f32, Math.sin(angle))})
    }

    let rimEdges = sides * (rows + 1)
    for row in rows + 1
    {
        try checkImportCancellation("Maya polygon generator")
        let y    = height * (cast(f32, row) / cast(f32, rows) - 0.5)
        let ring = row * sides
        let soft = row != 0 and row != rows
        for side in sides
        {
            let point = circle[side] * radius
            let start = ring + side
            let next  = ring + (side + 1) % sides
            discard shape.positions.add(start, rotation.transformPoint({point.x, y, point.y}))
            discard shape.edges.add(start, {start, next, soft})
            if row < rows
            {
                discard shape.edges.add(rimEdges + start, {start, start + sides, true})
            }
        }
    }

    discard shape.positions.add(rimEdges, rotation.transformPoint({0, -height / 2, 0}))
    discard shape.positions.add(rimEdges + 1, rotation.transformPoint({0, height / 2, 0}))
    try addCylinderSides(shape, sides, rows, rimEdges, hasUvs)
    try addCylinderCap(shape, circle.toSlice(), 0, rimEdges + rows * sides, rimEdges, false, hasUvs)
    try addCylinderCap(shape, circle.toSlice(), rows * sides, rimEdges + (rows + 1) * sides, rimEdges + 1, true, hasUvs)
}

private func addCylinderSides(shape: *Shape, sides, rows, firstVertical: u32, hasUvs: bool) fail
{
    for row in rows
    {
        try checkImportCancellation("Maya polygon generator")
        let ring = row * sides
        let v0   = 0.3125 + 0.375 * cast(f32, row) / cast(f32, rows)
        let v1   = 0.3125 + 0.375 * cast(f32, row + 1) / cast(f32, rows)
        for side in sides
        {
            let point = ring + side
            let next  = ring + (side + 1) % sides
            let edges = [cast(s32, point), cast(s32, firstVertical + next),
                         reversedCylinderEdge(point + sides), reversedCylinderEdge(firstVertical + point)]

            // The final side has a distinct texture coordinate at the seam.
            let u0 = 0.375 + 0.25 * cast(f32, side) / cast(f32, sides)
            let u1 = 0.375 + 0.25 * cast(f32, side + 1) / cast(f32, sides)
            let uv = [Vector2{u0, v0}, {u1, v0}, {u1, v1}, {u0, v1}]
            addCylinderFace(shape, edges, uv, hasUvs)
        }
    }
}

private func addCylinderCap(shape: *Shape, circle: [..] const Vector2, ring, firstSpoke, center: u32, top, hasUvs: bool) fail
{
    try checkImportCancellation("Maya polygon generator")
    let sides = cast(u32, circle.count)
    for side in sides
    {
        discard shape.edges.add(firstSpoke + side, {ring + side, center, true})
    }

    let uvCenter = Vector2{0.5, top ? 0.84375 : 0.15625}
    for side in sides
    {
        let next = (side + 1) % sides
        let a    = top ? side : next
        let b    = top ? next : side
        let rim  = top ? cast(s32, ring + side) : reversedCylinderEdge(ring + side)
        let uvA  = uvCenter + Vector2{circle[a].x, top ? -circle[a].y : circle[a].y} * 0.15625
        let uvB  = uvCenter + Vector2{circle[b].x, top ? -circle[b].y : circle[b].y} * 0.15625
        addCylinderFace(shape,
                        [rim, cast(s32, firstSpoke + b), reversedCylinderEdge(firstSpoke + a)],
                        [uvA, uvB, uvCenter],
                        hasUvs)
    }
}

private func reversedCylinderEdge(index: u32)->s32 => -1 - cast(s32, index)

private func addCylinderFace(shape: *Shape, edges: [..] const s32, coords: [..] const Vector2, hasUvs: bool)
{
    var face: Face
    face.edges.add(edges)
    if hasUvs
    {
        for coord in coords
        {
            let uv = cast(u32, shape.uv.count)
            discard shape.uv.add(uv, {coord.x, 1 - coord.y})
            face.uv.add(uv)
        }
    }

    discard shape.faces.add(shape.faceCount, #move face)
    shape.faceCount += 1
}
