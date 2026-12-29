#global #[Swag.StrictSafety]
#global namespace ThreeMf

using Core, Core.Math

// Triangles of a leaf of the tree of a [[ClipSolid]].
private const LeafTriangles = 4_u64

// Triangles compared while a scene clips its lattices. Each one of a lattice can cross many of the
// clipping mesh, and each cut makes more of them.
private const MaxClipTests = 1_u64 << 29

// Which part of a beam lattice its clipping mesh keeps.
enum ClipMode: u8
{
    None
    Inside
    Outside
}

// A triangle of a clipping mesh, with its plane.
private struct ClipTriangle
{
    corners: [3] Vector3
    normal:  Vector3     // Unit normal.
    bounds:  Bounds
}

// A node of the tree of a clipping mesh. The left child of an inner one follows it.
private struct ClipNode
{
    bounds: Bounds
    first:  u32     // First triangle of a leaf, or right child.
    count:  u32     // Triangles of a leaf, zero for an inner node.
}

// The solid that a clipping mesh encloses.
struct ClipSolid
{
    triangles:   Array!{ClipTriangle}     // In the order of the leaves.
    nodes:       Array!{ClipNode}
    isOutside:   bool     // Whether the solid is what the mesh leaves out.
    tolerance:   f32      // Distance under which two points are the same.
    tests:       u64      // Triangles compared so far.
    maxVertices: u64      // Vertices that a primitive may have.
}

// What a surface has at a point.
private struct ClipVertex
{
    position: Vector3
    normal:   Vector3
    color:    Vector4
    texCoord: Vector2
}

// A part of a triangle being cut.
private struct ClipPart
{
    corners: [3] ClipVertex
    next:    u64     // Position of the first triangle that has not cut it yet.
}

private func mix(a, b: ClipVertex, share: f32)->ClipVertex
{
    return {a.position + (b.position - a.position) * share,
            (a.normal + (b.normal - a.normal) * share).normalizedOrZero(),
            a.color * (1 - share) + b.color * share,
            a.texCoord * (1 - share) + b.texCoord * share}
}

// Reports whether a triangle is no wider than `tolerance`: the side it looks at is only rounding.
private func isThin(a, b, c: Vector3, tolerance: f32)->bool
{
    let longest = Math.max((b - a).length(), Math.max((c - b).length(), (a - c).length()))
    return (b - a).cross(c - a).length() <= tolerance * longest
}

private func overlap(a, b: Bounds)->bool
    => a.min.x <= b.max.x and
       a.max.x >= b.min.x and
       a.min.y <= b.max.y and
       a.max.y >= b.min.y and
       a.min.z <= b.max.z and
       a.max.z >= b.min.z

private func compareAlong(axis: u32, a, b: Vector3)->s32
{
    switch axis
    {
    case 0:  return a.x <=> b.x
    case 1:  return a.y <=> b.y
    default: return a.z <=> b.z
    }
}

private impl ClipVertex
{
    func read(primitive: *const Primitive, index: u32)->ClipVertex
    {
        var result: #returntype = {position: primitive.positions[index], normal: primitive.normals[index]}
        if not primitive.colors.isEmpty()
        {
            result.color = primitive.colors[index]
        }

        if not primitive.texCoordSets.isEmpty()
        {
            result.texCoord = primitive.texCoordSets[0][index]
        }

        return result
    }

    mtd const append(primitive: *Primitive, look: Look)->u32
    {
        let result = cast(u32, primitive.positions.count)
        primitive.positions.add(.position)
        primitive.normals.add(.normal)
        if look.hasColors
        {
            primitive.colors.add(.color)
        }

        if look.hasTexCoords
        {
            primitive.texCoordSets[0].add(.texCoord)
        }

        return result
    }
}

impl ClipSolid
{
    // Builds the solid of the mesh `triangles` over `positions`, which holds every vertex they name.
    func create(positions: [..] const Vector3, triangles: [..] const Triangle, mode: ClipMode, maxVertices: u64)->ClipSolid
    {
        var result: #returntype = {maxVertices: maxVertices}
        result.isOutside = mode == .Outside
        var whole: Bounds
        for triangle in triangles
        {
            var item: ClipTriangle
            for vertex, corner in triangle.vertices
            {
                item.corners[corner] = positions[vertex]
                item.bounds.add(positions[vertex])
            }

            let a = item.corners[0]
            item.normal = unitFaceNormal(a, item.corners[1], item.corners[2])
            if item.normal == Vector3.Zero
            {
                continue
            }

            whole.add(item.bounds)
            result.triangles.add(item)
        }

        result.tolerance = whole.isEmpty() ? 0 : whole.radius() * 1e-6
        if not result.triangles.isEmpty()
        {
            discard result.buildNode(0, result.triangles.count)
        }

        return result
    }

    // Builds the node of `count` triangles from `first`, sorted along their longest side, and returns
    // its index. Halves keep the tree shallow.
    private mtd buildNode(first, count: u64)->u32
        where ends .nodes
    {
        let index = cast(u32, .nodes.count)
        var node: ClipNode
        for triangle in .triangles[first until first + count]
        {
            node.bounds.add(triangle.bounds)
        }

        if count <= LeafTriangles
        {
            node.first = cast(u32, first)
            node.count = cast(u32, count)
            .nodes.add(node)
            return index
        }

        .nodes.add(node)
        let size  = node.bounds.size()
        let axis  = size.x >= size.y and size.x >= size.z ? 0_u32 : size.y >= size.z ? 1_u32 : 2_u32
        let range = .triangles[first until first + count]
        Slice.sort(range, func|axis|(a, b) => compareAlong(axis, a.bounds.center(), b.bounds.center()))

        let half = count / 2
        discard .buildNode(first, half)

        // The nodes move as they are added.
        let right = .buildNode(first + half, count - half)
        .nodes[index].first = right
        return index
    }

    // Lists the triangles that can meet `bounds`.
    private mtd const listNear(bounds: Bounds, near: *Array!{u32})
    {
        near.clear()
        var stack: Array!{u32}
        if not .nodes.isEmpty()
        {
            stack.add(0)
        }

        while not stack.isEmpty()
        {
            let index = stack.popBack()
            let node  = ref .nodes[index]
            if not overlap(node.bounds, bounds)
            {
                continue
            }

            if node.count == 0
            {
                stack.add(node.first)
                stack.add(index + 1)
                continue
            }

            for triangle in node.first until node.first + node.count where overlap(.triangles[triangle].bounds, bounds)
            {
                near.add(triangle)
            }
        }
    }

    // Reports whether the solid holds `point`: the surface turns around it, whatever its orientation.
    private mtd const holds(point: Vector3)->bool
    {
        // No edge of a modeled part follows this direction.
        let direction = Vector3{0.3713907, 0.5570860, 0.7427814}
        let inverse   = Vector3{1 / direction.x, 1 / direction.y, 1 / direction.z}
        var turns     = 0_s32
        var stack: Array!{u32}
        if not .nodes.isEmpty()
        {
            stack.add(0)
        }

        while not stack.isEmpty()
        {
            let index = stack.popBack()
            let node  = ref .nodes[index]

            // Each component of the direction is positive.
            let near  = node.bounds.min - point
            let far   = node.bounds.max - point
            let enter = Math.max(near.x * inverse.x, Math.max(near.y * inverse.y, near.z * inverse.z))
            let leave = Math.min(far.x * inverse.x, Math.min(far.y * inverse.y, far.z * inverse.z))
            if leave < 0 or enter > leave + .tolerance
            {
                continue
            }

            if node.count == 0
            {
                stack.add(node.first)
                stack.add(index + 1)
                continue
            }

            for ref triangle in .triangles[node.first until node.first + node.count]
            {
                let facing = triangle.normal.dot(direction)
                if facing == 0 or triangle.normal.dot(triangle.corners[0] - point) / facing <= 0
                {
                    continue
                }

                // The ray meets the triangle when its three edges turn the same way around it.
                let a = triangle.corners[0] - point
                let b = triangle.corners[1] - point
                let c = triangle.corners[2] - point
                let u = direction.dot(a.cross(b))
                let v = direction.dot(b.cross(c))
                let w = direction.dot(c.cross(a))
                if (u >= 0 and v >= 0 and w >= 0) or (u < 0 and v < 0 and w < 0)
                {
                    turns += facing > 0 ? 1 : -1
                }
            }
        }

        return (turns != 0) != .isOutside
    }

    // Adds to `target` the part of the triangles of `source` that is inside of the solid. Returns
    // what it added.
    mtd clip(target: *Primitive, source: *const Primitive, look: Look)->SurfaceSize fail
        where ends target.colors
        where ends target.indices
        where ends target.normals
        where ends target.positions
        where ends target.texCoordSets
    {
        let start: #returntype = {target.positions.count, target.indices.count}
        var kept:  Array!{u32}     // Vertex of the target for each one of the source, whole triangles sharing them.
        kept.resize(source.positions.count)
        kept.fill(Swag.U32.Max)

        // A shape that touches no triangle is on one side as a whole.
        var whole: Bounds
        var near:  Array!{u32}
        for position in source.positions
        {
            whole.add(position)
        }

        .listNear(whole, ref near)
        let isApart = near.isEmpty()
        if isApart and (source.positions.isEmpty() or not .holds(source.positions[0]))
        {
            return {}
        }

        for triangle in source.triangleCount()
        {
            let indices = source.indices[triangle * 3 until triangle * 3 + 3]
            var corners: [3] ClipVertex
            var bounds:  Bounds
            for index, corner in indices
            {
                corners[corner] = ClipVertex.read(source, index)
                bounds.add(corners[corner].position)
            }

            if not isApart
            {
                .listNear(bounds, ref near)
                if try .cut(target, corners, near.toSlice(), look)
                {
                    continue
                }

                if not .holds((corners[0].position + corners[1].position + corners[2].position) / 3)
                {
                    continue
                }
            }

            for index, corner in indices
            {
                if kept[index] == Swag.U32.Max
                {
                    kept[index] = corners[corner].append(target, look)
                }

                target.indices.add(kept[index])
            }
        }

        return {target.positions.count - start.vertices, target.indices.count - start.indices}
    }

    // Cuts a triangle along those of `near` that cross it, and adds the parts inside of the solid.
    // Returns false when none crosses it.
    private mtd cut(target: *Primitive, corners: [3] ClipVertex, near: [..] const u32, look: Look)->bool fail
    {
        // Each part goes on with the triangles after the one that cut it.
        var pending: Array!{ClipPart}
        pending.add({corners, 0})
        while not pending.isEmpty()
        {
            let part = pending.popBack()
            var next = part.next
            while next < near.count
            {
                try .countTest()
                if .crosses(part.corners, ref .triangles[near[next]])
                {
                    break
                }

                next += 1
            }

            if next < near.count
            {
                .split(part.corners, ref .triangles[near[next]], next + 1, ref pending)
                continue
            }

            // Only the whole triangle starts with the first of them.
            if part.next == 0
            {
                return false
            }

            if isThin(part.corners[0].position, part.corners[1].position, part.corners[2].position, .tolerance)
            {
                continue
            }

            if .holds((part.corners[0].position + part.corners[1].position + part.corners[2].position) / 3)
            {
                if target.positions.count + 3 > .maxVertices
                {
                    fail limitError("3MF scene exceeds the limit of % output vertices", .maxVertices)
                }

                for ref vertex in part.corners
                {
                    target.indices.add(vertex.append(target, look))
                }
            }
        }

        return true
    }

    private mtd countTest() fail
    {
        .tests += 1
        if .tests > MaxClipTests
        {
            fail limitError("3MF clipping meshes cut their beam lattices into too many parts")
        }

        if .tests % (1 << 22) == 0
        {
            try checkImportCancellation("3MF")
        }
    }

    // Adds to `parts` the triangles that the plane of `other` makes of one. It leaves one corner alone,
    // or passes through one.
    private mtd const split(corners: [3] ClipVertex, other: *const ClipTriangle, next: u64, parts: *Array!{ClipPart})
    {
        var sides: [2] Array!{ClipVertex}
        for corner in 3
        {
            let from  = corners[corner]
            let ahead = corners[(corner + 1) % 3]
            let a     = other.normal.dot(from.position - other.corners[0])
            let b     = other.normal.dot(ahead.position - other.corners[0])
            if a >= -.tolerance
            {
                sides[0].add(from)
            }

            if a <= .tolerance
            {
                sides[1].add(from)
            }

            if (a > .tolerance and b < -.tolerance) or (a < -.tolerance and b > .tolerance)
            {
                let middle = mix(from, ahead, a / (a - b))
                sides[0].add(middle)
                sides[1].add(middle)
            }
        }

        for ref side in sides
        {
            for last in 2 until side.count
            {
                parts.add({[side[0], side[last - 1], side[last]], next})
            }
        }
    }

    // Reports whether `other` passes through the inside of a triangle.
    private mtd const crosses(corners: [3] ClipVertex, other: *const ClipTriangle)->bool
    {
        var points: [2] Vector3
        var count = 0_u32
        for corner in 3
        {
            let from  = corners[corner].position
            let ahead = corners[(corner + 1) % 3].position
            let a     = other.normal.dot(from - other.corners[0])
            let b     = other.normal.dot(ahead - other.corners[0])
            if Math.abs(a) <= .tolerance and count < 2
            {
                points[count] = from
                count         += 1
            }
            else if ((a > .tolerance and b < -.tolerance) or (a < -.tolerance and b > .tolerance)) and count < 2
            {
                points[count] = from + (ahead - from) * (a / (a - b))
                count         += 1
            }
        }

        // An edge that lies in the plane cuts nothing.
        var above = false
        var below = false
        for ref corner in corners
        {
            let distance = other.normal.dot(corner.position - other.corners[0])
            above = above or distance > .tolerance
            below = below or distance < -.tolerance
        }

        if count < 2 or not above or not below
        {
            return false
        }

        // Keep the part of the segment within the three edges of the other triangle.
        var start = 0_f32
        var end   = 1_f32
        for corner in 3
        {
            let from   = other.corners[corner]
            let edge   = other.corners[(corner + 1) % 3] - from
            let inward = unitVector(other.normal.cross(edge))
            let a      = inward.dot(points[0] - from)
            let b      = inward.dot(points[1] - from)
            if a < 0 and b < 0
            {
                return false
            }

            if a < 0
            {
                start = Math.max(start, a / (a - b))
            }
            else if b < 0
            {
                end = Math.min(end, a / (a - b))
            }
        }

        return (end - start) * (points[1] - points[0]).length() > .tolerance
    }

    // Adds to `target` the part of the clipping mesh inside of the convex solid that `planes` bound: it
    // closes a shape cut open. `ends` holds what the shape has at both ends of its axis. Returns what it
    // added.
    mtd close(target: *Primitive, planes: [..] const ClipPlane, bounds: Bounds, ends: ClipAxis, look: Look)->SurfaceSize fail
        where ends target.colors
        where ends target.indices
        where ends target.normals
        where ends target.positions
        where ends target.texCoordSets
    {
        let start: #returntype = {target.positions.count, target.indices.count}
        var near:  Array!{u32}
        .listNear(bounds, ref near)
        .tests += near.count
        if .tests > MaxClipTests
        {
            fail limitError("3MF clipping meshes cut their beam lattices into too many parts")
        }

        for candidate in near
        {
            let triangle = ref .triangles[candidate]
            var polygon: Array!{Vector3}
            var next:    Array!{Vector3}
            polygon.add(triangle.corners)
            for plane in planes
            {
                next.clear()
                for from, index in polygon
                {
                    let ahead = polygon[(index + 1) % polygon.count]
                    let a     = plane.normal.dot(from - plane.point)
                    let b     = plane.normal.dot(ahead - plane.point)
                    if a <= 0
                    {
                        next.add(from)
                    }

                    if (a < 0 and b > 0) or (a > 0 and b < 0)
                    {
                        next.add(from + (ahead - from) * (a / (a - b)))
                    }
                }

                polygon = next
                if polygon.count < 3
                {
                    break
                }
            }

            if polygon.count < 3
            {
                continue
            }

            let normal = .isOutside ? -triangle.normal : triangle.normal
            let first  = cast(u32, target.positions.count)
            for point in polygon
            {
                discard ends.at(point, normal).append(target, look)
            }

            for last in 2 until cast(u32, polygon.count) where not isThin(polygon[0], polygon[last - 1], polygon[last], .tolerance)
            {
                target.indices.add(.isOutside ? [first, first + last, first + last - 1] : [first, first + last - 1, first + last])
            }
        }

        return {target.positions.count - start.vertices, target.indices.count - start.indices}
    }
}

// A plane that bounds a convex solid.
struct ClipPlane
{
    point:  Vector3
    normal: Vector3     // Points out of the solid.
}

// The colors and texture coordinates of a shape, from one end of its axis to the other.
struct ClipAxis
{
    origin:    Vector3
    direction: Vector3     // Zero for a ball. Its product with the offset from the origin goes from 0 to 1.
    colors:    [2] Vector4
    texCoords: [2] Vector2
}

private impl ClipAxis
{
    mtd const at(point, normal: Vector3)->ClipVertex
    {
        let share = Math.saturate((point - .origin).dot(.direction))
        return {point, normal, .colors[0] * (1 - share) + .colors[1] * share, .texCoords[0] * (1 - share) + .texCoords[1] * share}
    }
}
