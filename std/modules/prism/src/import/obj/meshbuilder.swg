#global namespace Obj

using Core, Core.Math

// Face corners processed between two checks for cancellation.
private const CancellationCorners = 65536_u64

// Longest list walked at one position. Beyond, a corner makes a vertex of its own, or keeps the
// normal of its face, which bounds the time a file that reuses one position can take.
private const MaxPositionEntries = 64_u32

// Smallest length of a sum of unit normals that still has a direction.
private const MinNormalSum = 1e-4_f32

// The normal that the faces of one smoothing group share at one position.
private struct SmoothNormal
{
    value: Vector3
    group: u32
    next:  u32     // Next entry at the same position, or `NoIndex`.
}

// What identifies a vertex of the primitive being built, beside its position.
private struct VertexKey
{
    normal:   u64     // A source normal, a smooth one or that of a flat face, each in its own range.
    texCoord: u32
    position: u32
    next:     u32     // Next vertex at the same position, or `NoIndex`.
}

// Turns the faces of a document into indexed triangles.
struct MeshBuilder
{
    document: *const Document

    private
    {
        cutter:         PolygonCutter
        issue:          PolygonIssue        // First face of the primitive being built cut approximately.
        outline:        Array!{Vector3}     // Positions of the corners of the face being cut.
        cornerVertices: Array!{u32}         // Vertex of each corner of that face, or `NoIndex`.
        smoothNormals:  Array!{SmoothNormal}
        smoothHeads:    Array!{u32}           // First smooth normal of each position.
        keys:           Array!{VertexKey}     // One per vertex of the primitive being built.
        keyHeads:       Array!{u32}           // First vertex of each position in that primitive.
        corners:        u64                   // Corners processed since the last check for cancellation.
        vertexCount:    u64                   // Vertices of the primitives built so far.
    }
}

impl MeshBuilder
{
    // Adds one mesh and one node per named mesh with a triangle, a point or a line to `scene`.
    mtd build(scene: *Scene) fail
    {
        if .document.needsSmoothing
        {
            try .accumulateNormals()
        }

        // Group the faces by part, in file order within each.
        let parts = ref .document.parts
        let faces = ref .document.faces
        var starts: Array!{u32}
        starts.resize(parts.count + 1)
        for face in faces
        {
            starts[face.part + 1] += 1
        }

        for index in parts.count
        {
            starts[index + 1] += starts[index]
        }

        var order: Array!{u32}
        var slots = starts
        order.resize(faces.count)
        for face, index in faces
        {
            order[slots[face.part]] = cast(u32, index)
            slots[face.part]        += 1
        }

        .keyHeads.resize(.document.positions.count)
        .keyHeads.fill(NoIndex)
        var meshes: Array!{Mesh}
        meshes.resize(.document.meshNames.count)
        for part, index in parts where starts[index] != starts[index + 1]
        {
            .issue = {}
            var primitive = try .buildPrimitive(part, order[starts[index] until starts[index + 1]])
            try .issue.report(scene, .document.options, "OBJ", .document.meshNames[part.mesh])
            if not primitive.indices.isEmpty()
            {
                meshes[part.mesh].primitives.add(#move primitive)
            }
        }

        for marks in .document.marks
        {
            let part = ref parts[marks.part]
            meshes[part.mesh].marks.add(try .buildMarks(marks, part.material))
        }

        for ref mesh, index in meshes where not mesh.primitives.isEmpty() or not mesh.marks.isEmpty()
        {
            mesh.name = .document.meshNames[index]
            scene.roots.add(cast(u32, scene.nodes.count))
            scene.nodes.add(Node{name: mesh.name, mesh: cast(u32, scene.meshes.count)})
            scene.meshes.add(#move deref mesh)
        }
    }

    // Gathers the positions that `marks` reads, each once.
    private mtd buildMarks(marks: PartMarks, material: u32)->MarkSet fail
    {
        try checkImportCancellation("OBJ")
        let document = .document
        var sources:     Array!{u32}
        with var result: #returntype
        {
            .kind     = marks.kind
            .material = material
            .indices.reserve(marks.vertices.count)
        }

        for position in marks.vertices
        {
            if .keyHeads[position] == NoIndex
            {
                .keyHeads[position] = cast(u32, sources.count)
                sources.add(position)
                result.positions.add(document.positions[position])
                if not document.colors.isEmpty()
                {
                    result.colors.add(document.colors[position])
                }
            }

            result.indices.add(.keyHeads[position])
        }

        for position in sources
        {
            .keyHeads[position] = NoIndex
        }

        return result
    }

    private mtd buildPrimitive(part: Part, faces: [..] const u32)->Primitive fail
    {
        with var result: #returntype
        {
            .material = part.material
            if part.hasTexCoords
            {
                .texCoordSets.add({})
            }
        }

        // The triangles are known from the faces: growth would keep up to as much again in the scene.
        var indexCount = 0_u64
        for index in faces
        {
            indexCount += 3 * (Math.max(.document.faces[index].cornerCount, 2) - 2)
        }

        result.indices.reserve(indexCount)
        for index in faces
        {
            let face = .document.faces[index]
            try .checkCancellation(face.cornerCount)
            try .addFace(ref result, part, face, index)
        }

        for key in .keys
        {
            .keyHeads[key.position] = NoIndex
        }

        .vertexCount += result.positions.count
        .keys.clear()

        // White is what a primitive without colors shows.
        var isColored = false
        for color in result.colors where deref color != (Vector4{1, 1, 1, 1})
        {
            isColored = true
            break
        }

        if not isColored
        {
            result.colors = {}
        }

        return result
    }

    private mtd checkCancellation(cornerCount: u32) fail
    {
        .corners += cornerCount
        if .corners >= CancellationCorners
        {
            .corners = 0
            try checkImportCancellation("OBJ")
        }
    }

    private mtd addFace(primitive: *Primitive, part: Part, face: Face, faceIndex: u32) fail
    {
        let corners = .document.corners[face.firstCorner until face.firstCorner + face.cornerCount]
        let normal  = .faceNormal(corners)
        if normal.isZero()
        {
            return
        }

        .outline.clear()
        for corner in corners
        {
            .outline.add(.document.positions[corner.position])
        }

        .cutter.cut(.outline.toSlice())
        if let report = .document.options.onPolygonFallback where .cutter.fallback != .None
        {
            try report(faceIndex, .cutter.fallback)
        }

        .issue.add(faceIndex, .cutter.fallback)

        .cornerVertices.resize(corners.count)
        .cornerVertices.fill(NoIndex)
        for index in .cutter.triangles
        {
            if .cornerVertices[index] == NoIndex
            {
                .cornerVertices[index] = try .addVertex(primitive, part, face, faceIndex, corners[index], normal)
            }

            primitive.indices.add(.cornerVertices[index])
        }
    }

    // Returns the vertex of a corner, one that an earlier face made when it holds the same values.
    private mtd addVertex(primitive: *Primitive,
                          part: Part,
                          face: Face,
                          faceIndex: u32,
                          corner: Corner,
                          faceNormal: Vector3)->u32 fail
    {
        let document = .document
        var key      = VertexKey{texCoord: corner.texCoord, position: corner.position}
        var normal   = faceNormal
        if part.hasNormals
        {
            let smooth = corner.normal == NoIndex ? .smoothNormal(corner.position, face.smoothing) : NoIndex
            if corner.normal != NoIndex
            {
                key.normal = corner.normal
                normal     = document.normals[corner.normal]
            }
            else if smooth != NoIndex
            {
                key.normal = (1_u64 << 32) | smooth
                normal     = .smoothNormals[smooth].value
            }
            else
            {
                key.normal = (2_u64 << 32) | faceIndex
            }
        }

        let head  = .keyHeads[corner.position]
        var index = head
        for _ in MaxPositionEntries
        {
            if index == NoIndex
            {
                break
            }

            let other = ref .keys[index]
            if other.normal == key.normal and other.texCoord == key.texCoord
            {
                return index
            }

            index = other.next
        }

        let limit = Math.min(document.options.maxVertices, NoIndex)
        if .vertexCount + primitive.positions.count >= limit
        {
            fail limitError("OBJ scene exceeds the limit of % output vertices", limit)
        }

        index    = cast(u32, primitive.positions.count)
        key.next = head
        .keys.add(key)
        .keyHeads[corner.position] = index
        primitive.positions.add(document.positions[corner.position])
        if part.hasNormals
        {
            primitive.normals.add(normal)
        }

        if part.hasTexCoords
        {
            primitive.texCoordSets[0].add(corner.texCoord == NoIndex ? {} : document.texCoords[corner.texCoord])
        }

        if not document.colors.isEmpty()
        {
            primitive.colors.add(document.colors[corner.position])
        }

        return index
    }

    // Returns the entry of a smoothing group at a position, or `NoIndex` when the face is flat or
    // the faces around cancel out.
    private mtd const smoothNormal(position, group: u32)->u32
    {
        if group == 0
        {
            return NoIndex
        }

        var index = .smoothHeads[position]
        while index != NoIndex and .smoothNormals[index].group != group
        {
            index = .smoothNormals[index].next
        }

        return index != NoIndex and not .smoothNormals[index].value.isZero() ? index : NoIndex
    }

    // Sums the face normals of each smoothing group around each position, weighted by the angle of
    // the face there, so the way a surface is cut into faces does not bend its normals.
    private mtd accumulateNormals() fail
    {
        .smoothHeads.resize(.document.positions.count)
        .smoothHeads.fill(NoIndex)
        for face in .document.faces where face.smoothing != 0
        {
            try .checkCancellation(face.cornerCount)
            let corners = .document.corners[face.firstCorner until face.firstCorner + face.cornerCount]
            let normal  = .faceNormal(corners)
            if normal.isZero()
            {
                continue
            }

            for corner, index in corners
            {
                let previous = corners[index == 0 ? corners.count - 1 : index - 1]
                let next     = corners[index + 1 == corners.count ? 0 : index + 1]
                .addNormal(corner.position, face.smoothing, normal * .cornerAngle(previous, corner, next))
            }
        }

        for ref entry in .smoothNormals
        {
            entry.value = entry.value.length() < MinNormalSum ? {} : entry.value.normalized()
        }
    }

    private mtd addNormal(position, group: u32, value: Vector3)
    {
        let head  = .smoothHeads[position]
        var index = head
        for _ in MaxPositionEntries
        {
            if index == NoIndex
            {
                .smoothHeads[position] = cast(u32, .smoothNormals.count)
                .smoothNormals.add({value, group, head})
                return
            }

            let entry = ref .smoothNormals[index]
            if entry.group == group
            {
                entry.value += value
                return
            }

            index = entry.next
        }
    }

    // Returns the unit normal of a face, or zero for one without area. The products are 64-bit, so
    // that no finite position overflows them and a tiny face keeps its direction.
    private mtd const faceNormal(corners: [..] const Corner)->Vector3
    {
        let positions = ref .document.positions
        let origin    = positions[corners[0].position]
        var x, y, z: f64
        var previous  = offsetFrom(origin, positions[corners[1].position])
        for index in 2 until corners.count
        {
            let current = offsetFrom(origin, positions[corners[index].position])
            x        += previous.y * current.z - previous.z * current.y
            y        += previous.z * current.x - previous.x * current.z
            z        += previous.x * current.y - previous.y * current.x
            previous = current
        }

        let length = Math.sqrt(x * x + y * y + z * z)
        if length == 0
        {
            return {}
        }

        return {cast(f32, x / length), cast(f32, y / length), cast(f32, z / length)}
    }

    // Returns the angle of a face at `corner`, in radians.
    private mtd const cornerAngle(previous, corner, next: Corner)->f32
    {
        let positions = ref .document.positions
        let origin    = positions[corner.position]
        let a         = offsetFrom(origin, positions[previous.position])
        let b         = offsetFrom(origin, positions[next.position])
        let lengths   = Math.sqrt(a.x * a.x + a.y * a.y + a.z * a.z) * Math.sqrt(b.x * b.x + b.y * b.y + b.z * b.z)
        if lengths == 0
        {
            return 0
        }

        return cast(f32, Math.acos(Math.clamp((a.x * b.x + a.y * b.y + a.z * b.z) / lengths, -1, 1)))
    }
}

#[Swag.Inline]
private func offsetFrom(origin, position: Vector3)->struct {x: f64, y: f64, z: f64}
{
    return {cast(f64, position.x) - origin.x, cast(f64, position.y) - origin.y, cast(f64, position.z) - origin.z}
}
