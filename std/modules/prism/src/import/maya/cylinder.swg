#global namespace Maya

using Core, Core.Math

// The final point on each ring is on +X and the preceding points advance clockwise.
private func ringCircle(sides: u32)->Array!{Vector2}
{
    var circle: Array!{Vector2}
    circle.reserve(sides)
    for side in sides
    {
        let angle = -2 * Math.ConstF64.Pi * cast(f64, side + 1) / cast(f64, sides)
        circle.add({cast(f32, Math.cos(angle)), cast(f32, Math.sin(angle))})
    }

    return circle
}

// Maya numbers the side rings from bottom to top, then the two cap centers. `caps` counts the
// concentric segments of each cap; with none, each cap is one polygon and has no center.
func fillCylinder(shape: *Shape, sides, rows, caps: u32, radius, height: f32, rotation: Matrix4x4, hasUvs: bool) fail
{
    let circle   = ringCircle(sides)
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

    if caps != 0
    {
        discard shape.positions.add(rimEdges, rotation.transformPoint({0, -height / 2, 0}))
        discard shape.positions.add(rimEdges + 1, rotation.transformPoint({0, height / 2, 0}))
    }

    try addCylinderSides(shape, sides, rows, rimEdges, hasUvs)
    if caps == 1
    {
        try addCylinderCap(shape, circle.toSlice(), 0, 0, rimEdges + rows * sides, rimEdges, 1, false, hasUvs)
        try addCylinderCap(shape, circle.toSlice(), rows * sides, rows * sides, rimEdges + (rows + 1) * sides, rimEdges + 1, 1, true, hasUvs)
    }
    else if caps == 0
    {
        addCylinderDisk(shape, circle.toSlice(), 0, false, hasUvs)
        addCylinderDisk(shape, circle.toSlice(), rows * sides, true, hasUvs)
    }
    else
    {
        // Each cap goes inward from its rim in rings of quads, then closes around its center.
        for top in [false, true]
        {
            // Ring edges are numbered like the points they start from on the rims.
            var ring   = top ? rows * sides : 0
            var around = ring
            let y      = top ? height / 2 : -height / 2
            let center = top ? rimEdges + 1 : rimEdges
            for segment in 1 until caps
            {
                try checkImportCancellation("Maya polygon generator")
                let scale = cast(f32, caps - segment) / cast(f32, caps)
                let inner = cast(u32, shape.positions.count)
                for side in sides
                {
                    let point = circle[side] * (radius * scale)
                    discard shape.positions.add(inner + side, rotation.transformPoint({point.x, y, point.y}))
                }

                let innerAround = cast(u32, shape.edges.count)
                addCapRing(shape, circle.toSlice(), ring, inner, around, cast(f32, caps - segment + 1) / cast(f32, caps), scale, top, hasUvs)
                ring   = inner
                around = innerAround
            }

            let spoke = cast(u32, shape.edges.count)
            try addCylinderCap(shape, circle.toSlice(), ring, around, spoke, center, 1_f32 / cast(f32, caps), top, hasUvs)
        }
    }
}

private func capUv(direction: Vector2, scale: f32, top: bool)->Vector2
    => Vector2{0.5, top ? 0.84375 : 0.15625} + Vector2{direction.x, top ? -direction.y : direction.y} * (0.15625 * scale)

// A cap made of the one polygon that its rim bounds.
private func addCylinderDisk(shape: *Shape, circle: [..] const Vector2, ring: u32, top, hasUvs: bool)
{
    let sides = cast(u32, circle.count)
    var edges: Array!{s32}
    var uv:    Array!{Vector2}
    for corner in sides
    {
        // The bottom cap walks the rim backwards, so that it faces down.
        let side = top ? corner : sides - 1 - corner
        edges.add(top ? cast(s32, ring + side) : reversedCylinderEdge(ring + side))
        uv.add(capUv(circle[top ? side : (side + 1) % sides], 1, top))
    }

    addCylinderFace(shape, edges.toSlice(), uv.toSlice(), hasUvs)
}

// The quads between the ring from point `outer` and the one from point `inner`.
private func addCapRing(shape: *Shape, circle: [..] const Vector2, outer, inner, outerEdges: u32, outerScale, innerScale: f32, top, hasUvs: bool)
{
    let sides = cast(u32, circle.count)
    let first = cast(u32, shape.edges.count)
    for side in sides
    {
        let next = (side + 1) % sides
        discard shape.edges.add(first + side, {inner + side, inner + next, true})
        discard shape.edges.add(first + sides + side, {outer + side, inner + side, true})
    }

    for side in sides
    {
        let next = (side + 1) % sides
        let a    = top ? side : next
        let b    = top ? next : side

        // The rim and the inner edge run from each side to the next one.
        let rim   = top ? cast(s32, outerEdges + side) : reversedCylinderEdge(outerEdges + side)
        let back  = top ? reversedCylinderEdge(first + side) : cast(s32, first + side)
        let edges = [rim, cast(s32, first + sides + b), back, reversedCylinderEdge(first + sides + a)]
        let uv    = [capUv(circle[a], outerScale, top), capUv(circle[b], outerScale, top),
                     capUv(circle[b], innerScale, top), capUv(circle[a], innerScale, top)]
        addCylinderFace(shape, edges, uv, hasUvs)
    }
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

private func addCylinderCap(shape: *Shape, circle: [..] const Vector2, ring, ringEdges, firstSpoke, center: u32, scale: f32, top, hasUvs: bool) fail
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
        let rim  = top ? cast(s32, ringEdges + side) : reversedCylinderEdge(ringEdges + side)
        let uvA  = capUv(circle[a], scale, top)
        let uvB  = capUv(circle[b], scale, top)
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

// Latitude rings from the bottom pole up, then the two poles, numbered like the cylinder.
func fillSphere(shape: *Shape, sides, rows: u32, radius: f32, rotation: Matrix4x4) fail
{
    let circle = ringCircle(sides)
    let rings  = rows - 1
    let south  = rings * sides
    let north  = south + 1
    for ring in rings
    {
        try checkImportCancellation("Maya polygon generator")
        let latitude = Math.ConstF64.Pi * (cast(f64, ring + 1) / cast(f64, rows) - 0.5)
        let reach    = radius * cast(f32, Math.cos(latitude))
        let height   = radius * cast(f32, Math.sin(latitude))
        for side in sides
        {
            let point = circle[side] * reach
            discard shape.positions.add(ring * sides + side, rotation.transformPoint({point.x, height, point.y}))
        }
    }

    discard shape.positions.add(south, rotation.transformPoint({0, -radius, 0}))
    discard shape.positions.add(north, rotation.transformPoint({0, radius, 0}))

    // Ring edges, then the edges up from each ring, then the spokes of the poles.
    let upward = rings * sides
    let bottom = upward + (rings - 1) * sides
    let top    = bottom + sides
    for ring in rings
    {
        for side in sides
        {
            let start = ring * sides + side
            discard shape.edges.add(start, {start, ring * sides + (side + 1) % sides, true})
            if ring + 1 < rings
            {
                discard shape.edges.add(upward + start, {start, start + sides, true})
            }
        }
    }

    for side in sides
    {
        discard shape.edges.add(bottom + side, {side, south, true})
        discard shape.edges.add(top + side, {(rings - 1) * sides + side, north, true})
    }

    for ring in rings - 1
    {
        for side in sides
        {
            let point = ring * sides + side
            let next  = ring * sides + (side + 1) % sides
            addCylinderFace(shape, [cast(s32, point), cast(s32, upward + next),
                                    reversedCylinderEdge(point + sides), reversedCylinderEdge(upward + point)], [], false)
        }
    }

    for side in sides
    {
        let next = (side + 1) % sides
        addCylinderFace(shape, [reversedCylinderEdge(side), cast(s32, bottom + side), reversedCylinderEdge(bottom + next)], [], false)
    }

    for side in sides
    {
        let next = (side + 1) % sides
        addCylinderFace(shape, [cast(s32, (rings - 1) * sides + side), cast(s32, top + next), reversedCylinderEdge(top + side)], [], false)
    }
}
