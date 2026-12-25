#global namespace DebugDraw
#global internal

using Core, Core.Math

// The geometry of one shape, in the space its transform places: its edges and its faces.
struct ShapeGeometry
{
    edges:     Array!{Vector3}     // Ends of the edges, two an edge.
    triangles: Array!{Vector3}     // Corners of the faces, three a triangle.
}

// Shapes every overlay holds, numbered as the constants of [[Prism.DebugDraw.Shape]].
const BuiltinShapes = 8_u32

// Segments of the curves of the built-in shapes: full circles of their edges, and turns of their
// faces; stacks of a sphere between its poles.
const WireSegments  = 32_u32
const SolidSegments = 24_u32
const SphereStacks  = 12_u32

// Normals closer than this, as a cosine, make the edge between two faces too flat to draw.
const FlatEdgeCosine: f32 = 0.9995

private struct ShapeTable
{
    shapes: [BuiltinShapes] ShapeGeometry
}

private var g_Shapes: Swag.Once!{ShapeTable}

// Returns the geometry of the built-in shapes, built on first use from any thread.
func builtinShapes()->[..] const ShapeGeometry => g_Shapes.get(func()->ShapeTable => buildShapes()).shapes

private func buildShapes()->ShapeTable
{
    var result: #returntype
    buildBox(ref result.shapes[0])
    buildSphere(ref result.shapes[1], 1)
    buildSphere(ref result.shapes[2], 0.5)
    buildCylinder(ref result.shapes[3], true)
    buildCylinder(ref result.shapes[4], false)
    buildCone(ref result.shapes[5])
    buildDisc(ref result.shapes[6])
    buildPlane(ref result.shapes[7])
    return result
}

impl ShapeGeometry
{
    // Adds the edge from `a` to `b`.
    mtd edge(a, b: Vector3)
        where ends .edges
    {
        .edges.add(a)
        .edges.add(b)
    }

    // Adds the face `a`, `b`, `c`, unless it has no area.
    mtd triangle(a, b, c: Vector3)
        where ends .triangles
    {
        if (b - a).cross(c - a).lengthSquared() <= 1e-12
        {
            return
        }

        .triangles.add(a)
        .triangles.add(b)
        .triangles.add(c)
    }

    // Adds the edges of the arc `center + cos(t) * u + sin(t) * v`, for `t` from zero to
    // `turn` times a full circle.
    mtd arc(center, u, v: Vector3, turn: f32, segments: u32)
        where ends .edges
    {
        let step     = Math.ConstF32.TwoPi * turn / cast(f32, segments)
        var previous = center + u
        for i in 1 to segments
        {
            let angle   = step * cast(f32, i)
            let current = center + u * Math.cos(angle) + v * Math.sin(angle)
            .edge(previous, current)
            previous = current
        }
    }
}

// Returns the point at `angle` around the Y axis, `radius` from it, at `height`.
private func around(angle, radius, height: f32)->Vector3 => {Math.cos(angle) * radius, height, Math.sin(angle) * radius}

// The cube from -1 to 1 on every axis.
private func buildBox(geometry: *ShapeGeometry)
{
    var corners: [8] Vector3
    for i in 8
    {
        corners[i] = {(i & 1) ? 1.0 : -1.0, (i & 2) ? 1.0 : -1.0, (i & 4) ? 1.0 : -1.0}
    }

    // Each edge joins two corners whose indices differ by one bit.
    for i in 8
    {
        for bit in [1, 2, 4]
        {
            if not (i & bit)
            {
                geometry.edge(corners[i], corners[i | bit])
            }
        }
    }

    // Each face keeps one bit of its corners, as two triangles.
    let faces: [6, 4] u32 = [[0, 2, 6, 4], [1, 5, 7, 3], [0, 4, 5, 1], [2, 3, 7, 6], [0, 1, 3, 2], [4, 6, 7, 5]]
    for face in 6
    {
        geometry.triangle(corners[faces[face, 0]], corners[faces[face, 1]], corners[faces[face, 2]])
        geometry.triangle(corners[faces[face, 0]], corners[faces[face, 2]], corners[faces[face, 3]])
    }
}

// The sphere of radius one around the origin, whole or, for a `part` of one half, its top half,
// open at its base.
private func buildSphere(geometry: *ShapeGeometry, part: f32)
{
    if part >= 1
    {
        geometry.arc({}, {1, 0, 0}, {0, 1, 0}, 1, WireSegments)
        geometry.arc({}, {0, 1, 0}, {0, 0, 1}, 1, WireSegments)
        geometry.arc({}, {0, 0, 1}, {1, 0, 0}, 1, WireSegments)
    }
    else
    {
        geometry.arc({}, {1, 0, 0}, {0, 0, 1}, 1, WireSegments)
        geometry.arc({}, {1, 0, 0}, {0, 1, 0}, 0.5, WireSegments / 2)
        geometry.arc({}, {0, 0, 1}, {0, 1, 0}, 0.5, WireSegments / 2)
    }

    let stacks = part >= 1 ? SphereStacks : SphereStacks / 2
    let polar  = Math.ConstF32.Pi * part / cast(f32, stacks)
    let turn   = Math.ConstF32.TwoPi / cast(f32, SolidSegments)
    for i in stacks
    {
        let top    = polar * cast(f32, i)
        let bottom = polar * cast(f32, i + 1)
        for j in SolidSegments
        {
            let left  = turn * cast(f32, j)
            let right = turn * cast(f32, j + 1)
            let a     = around(left, Math.sin(top), Math.cos(top))
            let b     = around(right, Math.sin(top), Math.cos(top))
            let c     = around(right, Math.sin(bottom), Math.cos(bottom))
            let d     = around(left, Math.sin(bottom), Math.cos(bottom))
            geometry.triangle(a, b, c)
            geometry.triangle(a, c, d)
        }
    }
}

// The cylinder of radius one around the Y axis, from -1 to 1, with its caps when `capped`.
//
// Without its caps it is the side of a capsule: its edges are the four lines along its side,
// since the half spheres at its ends draw their rims.
private func buildCylinder(geometry: *ShapeGeometry, capped: bool)
{
    if capped
    {
        geometry.arc({0, -1, 0}, {1, 0, 0}, {0, 0, 1}, 1, WireSegments)
        geometry.arc({0, 1, 0}, {1, 0, 0}, {0, 0, 1}, 1, WireSegments)
    }

    for i in 4
    {
        let angle = Math.ConstF32.TwoPi * cast(f32, i) / 4
        geometry.edge(around(angle, 1, -1), around(angle, 1, 1))
    }

    let turn = Math.ConstF32.TwoPi / cast(f32, SolidSegments)
    for j in SolidSegments
    {
        let left  = turn * cast(f32, j)
        let right = turn * cast(f32, j + 1)
        geometry.triangle(around(left, 1, 1), around(right, 1, 1), around(right, 1, -1))
        geometry.triangle(around(left, 1, 1), around(right, 1, -1), around(left, 1, -1))
        if capped
        {
            geometry.triangle({0, 1, 0}, around(right, 1, 1), around(left, 1, 1))
            geometry.triangle({0, -1, 0}, around(left, 1, -1), around(right, 1, -1))
        }
    }
}

// The cone around the Y axis, its base of radius one at zero and its apex at one.
private func buildCone(geometry: *ShapeGeometry)
{
    geometry.arc({}, {1, 0, 0}, {0, 0, 1}, 1, WireSegments)
    for i in 4
    {
        geometry.edge(around(Math.ConstF32.TwoPi * cast(f32, i) / 4, 1, 0), {0, 1, 0})
    }

    let turn = Math.ConstF32.TwoPi / cast(f32, SolidSegments)
    for j in SolidSegments
    {
        let left  = around(turn * cast(f32, j), 1, 0)
        let right = around(turn * cast(f32, j + 1), 1, 0)
        geometry.triangle({0, 1, 0}, right, left)
        geometry.triangle({}, left, right)
    }
}

// The disc of radius one around the origin, facing Y.
private func buildDisc(geometry: *ShapeGeometry)
{
    geometry.arc({}, {1, 0, 0}, {0, 0, 1}, 1, WireSegments)
    let turn = Math.ConstF32.TwoPi / cast(f32, SolidSegments)
    for j in SolidSegments
    {
        geometry.triangle({}, around(turn * cast(f32, j + 1), 1, 0), around(turn * cast(f32, j), 1, 0))
    }
}

// The square from -1 to 1 on X and Z, facing Y.
private func buildPlane(geometry: *ShapeGeometry)
{
    let corners: [4] Vector3 = [{-1, 0, -1}, {1, 0, -1}, {1, 0, 1}, {-1, 0, 1}]
    for i in 4
    {
        geometry.edge(corners[i], corners[(i + 1) % 4])
    }

    geometry.triangle(corners[0], corners[2], corners[1])
    geometry.triangle(corners[0], corners[3], corners[2])
}

// Builds the geometry of a mesh from its triangles, `indices` three a face into `positions`.
//
// The edges are those of the outline and the creases: corners at the same position are merged
// first, and an edge between two faces that lie in one plane is left out, so that a box made of
// twelve triangles draws twelve edges. Faces with an index out of range or no area are skipped.
func buildMesh(geometry: *ShapeGeometry, positions: [..] const Vector3, indices: [..] const u32)
    where ends geometry.edges
    where ends geometry.triangles
{
    // Merges the corners at one position into one vertex.
    var merged: Array!{u32}
    merged.resize(positions.count)
    var byPosition: HashTable!{u64, u32}     // First vertex of a position key, plus one.
    var sameKey:    Array!{u32}     // Next vertex of the same key, plus one.
    var vertices:   Array!{u32}     // Position index of each merged vertex.
    for position, i in positions
    {
        let key   = positionKey(position)
        let entry = byPosition.findOrAdd(key)
        var found = entry.value
        while found
        {
            let other = positions[vertices[found - 1]]
            if other.x == position.x and other.y == position.y and other.z == position.z
            {
                break
            }

            found = sameKey[found - 1]
        }

        if found
        {
            merged[i] = found - 1
            continue
        }

        vertices.add(cast(u32, i))
        sameKey.add(entry.value)
        entry.value = cast(u32, vertices.count)
        merged[i]   = cast(u32, vertices.count - 1)
    }

    // An edge holds its two merged ends, the normal of its first face, and whether it is drawn.
    struct MeshEdge
    {
        a, b:   u32
        normal: Vector3
        faces:  u32
        crease: bool
    }

    var edges:  Array!{MeshEdge}
    var byEnds: HashTable!{u64, u32}     // Edge of a pair of merged ends, plus one.
    for face in indices.count / 3
    {
        let i0 = indices[face * 3]
        let i1 = indices[face * 3 + 1]
        let i2 = indices[face * 3 + 2]
        if i0 >= positions.count or i1 >= positions.count or i2 >= positions.count
        {
            continue
        }

        let p0     = positions[i0]
        let p1     = positions[i1]
        let p2     = positions[i2]
        let normal = (p1 - p0).cross(p2 - p0)
        if normal.lengthSquared() <= 1e-24
        {
            continue
        }

        geometry.triangle(p0, p1, p2)
        let unit:    Vector3 = normal * (1 / normal.length())
        let corners: [3] u32 = [merged[i0], merged[i1], merged[i2]]
        for side in 3
        {
            let a = Math.min(corners[side], corners[(side + 1) % 3])
            let b = Math.max(corners[side], corners[(side + 1) % 3])
            if a == b
            {
                continue
            }

            let entry = byEnds.findOrAdd((cast(u64, a) << 32) | b)
            if not entry.value
            {
                edges.add(MeshEdge{a: a, b: b, normal: unit, faces: 1})
                entry.value = cast(u32, edges.count)
                continue
            }

            let edge = ref edges[entry.value - 1]
            edge.faces += 1
            if Math.abs(edge.normal.dot(unit)) < FlatEdgeCosine
            {
                edge.crease = true
            }
        }
    }

    // Edges of one face are outline, of more than two a seam: both are drawn with the creases.
    for edge in edges
    {
        if edge.faces != 2 or edge.crease
        {
            geometry.edge(positions[vertices[edge.a]], positions[vertices[edge.b]])
        }
    }
}

// Returns a key of the bits of `position`, equal for equal positions; zero is one bit pattern.
private func positionKey(position: Vector3)->u64
{
    func bits(value: f32)->u64 => cast(u64, value == 0 ? 0 : cast #bit (u32, value))
    return (bits(position.x) * #wrap 0x9E3779B97F4A7C15) ^
           (bits(position.y) * #wrap 0xC2B2AE3D27D4EB4F) ^
           bits(position.z)
}
