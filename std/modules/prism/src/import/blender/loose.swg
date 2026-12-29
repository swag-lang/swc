#global namespace Blender

using Core, Core.Math, Core.Errors

private func edgeKey(a, b: u32)->u64 => (cast(u64, Math.min(a, b)) << 32) | Math.max(a, b)

impl MeshSource
{
    // Returns the edges and vertices of a mesh that no face uses, which Blender draws as wires and
    // dots.
    mtd const looseMarks(document: *const Document, mesh: Record, vertexBudget: u64)->Array!{MarkSet} fail
    {
        var result: #returntype
        if not .vertexCount or not document.schema.find(mesh.structure, "totedge") and
                               not document.schema.find(mesh.structure, "edges_num")
        {
            return result
        }

        if .vertexCount > vertexBudget
        {
            fail limitError("Blender mesh exceeds the output vertex limit")
        }

        // A file without positions has nothing to draw.
        if not (try document.attribute(mesh, .Position, .vertexCount)).offset and not try document.pointerIf(mesh, "mvert")
        {
            return result
        }

        let edgeCount = try document.count(mesh, "edges_num", "totedge")
        let ends      = try document.edgeVertices(mesh, edgeCount, .vertexCount)

        var isUsed: Array!{bool}
        isUsed.resize(.vertexCount)
        var faceEdges: HashTable!{u64, bool}
        for face in .faceCount
        {
            let (start, end) = .faceRange(document, face)
            if end > .cornerCount or end <= start
            {
                return result
            }

            var before = .cornerVertex(document, end - 1)
            for corner in start until end
            {
                let vertex = .cornerVertex(document, corner)
                if vertex >= .vertexCount or before >= .vertexCount
                {
                    return result
                }

                isUsed[vertex] = true
                if ends.count
                {
                    faceEdges.add(edgeKey(cast(u32, before), cast(u32, vertex)), true)
                }

                before = vertex
            }

            if face % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        var loose: Array!{u32}     // Vertices of the loose edges.
        for edge in ends.count / 2
        {
            let a = ends[edge * 2]
            let b = ends[edge * 2 + 1]
            if not faceEdges.contains(edgeKey(a, b))
            {
                loose.add(a)
                loose.add(b)
            }
        }

        var places: HashTable!{u32, u32}
        var lines, points: MarkSet
        lines.kind  = .Lines
        points.kind = .Points

        func positionOf(document: *const Document, known: AttributeData, mesh: Record, vertex, count: u64)->Vector3 fail
        {
            var result: Vector3
            if known.offset
            {
                result = document.reader.vectorAt(known.at(vertex))
            }
            else
            {
                let data = try document.attribute(mesh, .Position, count)
                if data.offset
                {
                    result = document.reader.vectorAt(data.at(vertex))
                }
                else
                {
                    let values = try document.requireBlock(try document.pointerIf(mesh, "mvert"), mesh.owner)
                    let record = try document.record(values, "MVert", vertex)
                    result = document.reader.vectorAt(try document.fieldOffset(record, try document.field(record, "co"), 12))
                }
            }

            if not result.isFinite()
            {
                fail invalidError("Blender vertex position is not finite")
            }

            return result
        }

        for vertex in loose
        {
            let place = places.add(vertex, cast(u32, lines.positions.count), updateValue: false)
            if place.value == lines.positions.count
            {
                lines.positions.add(try positionOf(document, .positions, mesh, vertex, .vertexCount))
            }

            lines.indices.add(place.value)
            isUsed[vertex] = true
        }

        for used, vertex in isUsed where not used
        {
            points.positions.add(try positionOf(document, .positions, mesh, vertex, .vertexCount))
            if vertex % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        if lines.positions.count + points.positions.count > vertexBudget
        {
            fail limitError("Blender mesh exceeds the output vertex limit")
        }

        if not lines.indices.isEmpty()
        {
            result.add(#move lines)
        }

        if not points.positions.isEmpty()
        {
            result.add(#move points)
        }

        return result
    }
}
