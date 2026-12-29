#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math, Core.Errors

// Blender's vertex and face instancing place each child of a mesh once per element. The placement
// is reconstructed from the stored mesh, so it follows the transforms of the mesh object and of
// its children. A mesh that only Blender can evaluate, particle instances and Geometry Nodes need
// Blender's Object > Apply > Make Instances Real before saving.

const InstancesOnVertices = 1_u64 << 4
const InstancesRotated    = 1_u64 << 5
const InstancesOnFaces    = 1_u64 << 9
const InstancesScaled     = 1_u64 << 10

// Where one element of a duplicator places a child: the child keeps its own transform relative
// to `center`, and `frame` applies between that transform and its content. Both use the
// row-vector order of the scene.
struct DuplicatePlacement
{
    center: Vector3
    frame:  Matrix4x4
}

// The elements of a duplicator mesh in its own coordinates.
struct DuplicatorMesh
{
    positions: Array!{Vector3}
    normals:   Array!{Vector3}     // Vertex normals, angle weighted as Blender's.
    faces:     Array!{u32}         // Vertex indices of every face, one face after another.
    starts:    Array!{u32}         // The first entry of each face in `faces`, and the total.
}

impl Document
{
    mtd const duplicatorMesh(mesh: Record, limit: u64, scene: *Scene)->DuplicatorMesh fail
        where ends scene.ignoredExtensions
    {
        var result: DuplicatorMesh
        let count = try .count(mesh, "verts_num", "totvert")
        if count > limit
        {
            fail limitError("Blender duplicator exceeds the output vertex limit")
        }

        if not count
        {
            return result
        }

        var source: MeshSource
        var points = try .attribute(mesh, .Position, count)
        if try .count(mesh, "faces_num", "totpoly")
        {
            source = try MeshSource.read(me, mesh, scene)
            points = source.positions
        }
        else if not points.offset
        {
            let block = try .requireBlock(try .pointerIf(mesh, "mvert"), mesh.owner)
            let first = try .record(block, "MVert")
            discard try .record(block, "MVert", count - 1)
            points = {try .fieldOffset(first, try .field(first, "co"), 12), .schema.structures[first.structure].size}
        }

        result.positions.reserve(count)
        for index in count
        {
            let point = .reader.vectorAt(points.at(index))
            if not point.isFinite()
            {
                fail invalidError("Blender vertex position is not finite")
            }

            result.positions.add(point)
            if index % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        result.normals.resize(count)
        var outline: Array!{Vector3}
        var corners: Array!{u32}
        var previous = 0_u64
        for face in source.faceCount
        {
            var start, end: u64
            if not source.triangleStarts.isEmpty()
            {
                start = source.triangleStarts[face]
                end   = source.triangleStarts[face + 1]
            }
            else if source.faceOffsets
            {
                start = .reader.number(source.faceOffsets + face * 4, 4)
                end   = .reader.number(source.faceOffsets + (face + 1) * 4, 4)
            }
            else
            {
                start = .reader.number(source.legacyStartOffset + face * source.legacyStride, 4)
                end   = start + .reader.number(source.legacyCountOffset + face * source.legacyStride, 4)
            }

            if start != previous or end > source.cornerCount or end < start + 3 or end - start > MaxFaceCorners
            {
                fail invalidError("Blender face has an invalid corner range")
            }

            previous = end
            result.starts.add(cast(u32, result.faces.count))
            outline.clear()
            corners.clear()
            for index in start until end
            {
                let vertex = source.cornerVertex(me, index)
                if vertex >= count
                {
                    fail invalidError("Blender corner refers to a vertex outside its mesh")
                }

                result.faces.add(cast(u32, vertex))
                corners.add(cast(u32, vertex))
                outline.add(result.positions[vertex])
            }

            let normal = areaVector(outline.toSlice()).normalized()
            for vertex, corner in corners
            {
                let before = outline[(corner + outline.count - 1) % outline.count]
                let after  = outline[(corner + 1) % outline.count]
                result.normals[vertex] += normal * cornerAngle(before, outline[corner], after)
            }

            if face % 256 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        result.starts.add(cast(u32, result.faces.count))
        for ref normal, index in result.normals
        {
            // A vertex without a face points away from the origin of the mesh.
            if normal.isZero()
            {
                deref normal = result.positions[index]
            }

            if not normal.isZero()
            {
                deref normal = normal.normalized()
            }
        }

        return result
    }
}

// Twice the area vector of a polygon, which also measures a non planar one.
private func areaVector(outline: [..] const Vector3)->Vector3
{
    var x, y, z: f64
    for a, index in outline
    {
        let b = outline[(index + 1) % outline.count]
        x += (cast(f64, a.y) - b.y) * (cast(f64, a.z) + b.z)
        y += (cast(f64, a.z) - b.z) * (cast(f64, a.x) + b.x)
        z += (cast(f64, a.x) - b.x) * (cast(f64, a.y) + b.y)
    }

    return {cast(f32, x), cast(f32, y), cast(f32, z)}
}

private func matrixFromAxes(x, y, z: Vector3)->Matrix4x4
{
    var result = Matrix4x4.createIdentity()
    for axis, row in [x, y, z]
    {
        result.m[row, 0] = axis.x
        result.m[row, 1] = axis.y
        result.m[row, 2] = axis.z
    }

    return result
}

private func product(a, b: [4] f64)->[4] f64
    => [a[0] * b[0] - a[1] * b[1] - a[2] * b[2] - a[3] * b[3],
        a[0] * b[1] + a[1] * b[0] + a[2] * b[3] - a[3] * b[2],
        a[0] * b[2] - a[1] * b[3] + a[2] * b[0] + a[3] * b[1],
        a[0] * b[3] + a[1] * b[2] - a[2] * b[1] + a[3] * b[0]]

private func axesOf(q: [4] f64)->Matrix4x4
{
    let w = q[0]
    let x = q[1]
    let y = q[2]
    let z = q[3]
    return matrixFromAxes({cast(f32, 1 - 2 * (y * y + z * z)), cast(f32, 2 * (x * y + w * z)), cast(f32, 2 * (x * z - w * y))},
                          {cast(f32, 2 * (x * y - w * z)), cast(f32, 1 - 2 * (x * x + z * z)), cast(f32, 2 * (y * z + w * x))},
                          {cast(f32, 2 * (x * z + w * y)), cast(f32, 2 * (y * z - w * x)), cast(f32, 1 - 2 * (x * x + y * y))})
}

// Blender's `vec_to_quat`: turns the tracked axis of a child along `normal`, then rolls it
// toward the up axis. `track` counts X, Y, Z and their negations.
func trackRotation(normal: Vector3, track, up: u64)->Matrix4x4
{
    if normal.isZero() or track > 5 or up > 2
    {
        return Matrix4x4.createIdentity()
    }

    // Blender passes the negated normal and negates it again for a positive track axis.
    var axis = track
    var direction: [3] f64 = [normal.x, normal.y, normal.z]
    if axis > 2
    {
        direction = [-direction[0], -direction[1], -direction[2]]
        axis      -= 3
    }

    let x = direction[0]
    let y = direction[1]
    let z = direction[2]
    var side: [3] f64
    var cosine: f64
    switch axis
    {
    case 0:
        side   = [0, -z, y]
        cosine = x
        if Math.abs(y) + Math.abs(z) < 1e-4
        {
            side[1] = 1
        }

    case 1:
        side   = [z, 0, -x]
        cosine = y
        if Math.abs(x) + Math.abs(z) < 1e-4
        {
            side[2] = 1
        }

    default:
        side   = [-y, x, 0]
        cosine = z
        if Math.abs(x) + Math.abs(y) < 1e-4
        {
            side[0] = 1
        }
    }

    let length = Math.sqrt(x * x + y * y + z * z)
    let across = Math.sqrt(side[0] * side[0] + side[1] * side[1] + side[2] * side[2])
    let half   = Math.acos(Math.clamp(cosine / length, -1, 1)) / 2
    let turn   = Math.sin(half) / across
    var result: [4] f64 = [Math.cos(half), side[0] * turn, side[1] * turn, side[2] * turn]
    if axis != up
    {
        // The image of the Z axis tells how far to roll around the tracked direction.
        let rolled = axesOf(result)
        let a = cast(f64, rolled.m[2, 0])
        let b = cast(f64, rolled.m[2, 1])
        let c = cast(f64, rolled.m[2, 2])
        var angle: f64
        switch axis
        {
        case 0:  angle = up == 1 ? 0.5 * Math.atan2(c, b) : -0.5 * Math.atan2(b, c)
        case 1:  angle = up == 0 ? -0.5 * Math.atan2(c, a) : 0.5 * Math.atan2(a, c)
        default: angle = up == 0 ? 0.5 * Math.atan2(-b, -a) : -0.5 * Math.atan2(-a, -b)
        }

        let scale = Math.sin(angle) / length
        result = product([Math.cos(angle), x * scale, y * scale, z * scale], result)
    }

    return axesOf(result)
}

impl DuplicatorMesh
{
    mtd const vertexPlacement(index: u64, rotated: bool, track, up: u64)->DuplicatePlacement
        => {.positions[index], rotated ? trackRotation(.normals[index], track, up) : Matrix4x4.createIdentity()}

    // A face places the child at its center, turned to its normal and first edge, and scaled by
    // the root of its area. Blender applies the parent inverse of the child before that frame.
    mtd const facePlacement(face: u64, scaled: bool, factor: f32, parentInverse: Matrix4x4)->DuplicatePlacement
    {
        var outline: Array!{Vector3}
        var center: Vector3
        for index in .starts[face] until .starts[face + 1]
        {
            outline.add(.positions[.faces[index]])
            center += outline.back()
        }

        center = center * (1 / cast(f32, outline.count))
        let area   = areaVector(outline.toSlice())
        let normal = area.isZero() ? Vector3.UnitZ : area.normalized()
        var edge   = outline[1] - outline[0]
        edge = edge - normal * edge.dot(normal)
        if edge.isZero()
        {
            edge = Math.abs(normal.x) < 0.9 ? Vector3.UnitX : Vector3.UnitY
            edge = edge - normal * edge.dot(normal)
        }

        edge = edge.normalized()
        let size = scaled ? Math.sqrt(area.length() / 2) * factor : 1_f32
        let frame = matrixFromAxes(edge * size, normal.cross(edge) * size, normal * size)

        var inverse = parentInverse
        for column in 4
        {
            inverse.m[3, column] = column == 3 ? 1_f32 : 0_f32
        }

        return {center, frame.multiplied(inverse)}
    }
}
