#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math, Core.Errors

const MaxFaceCorners = 65536_u64

private func mix(hash: u64, value: u32)->u64 => (hash ^ value) * #wrap 0x100000001B3_u64
private func mix(hash: u64, value: f32)->u64 => mix(hash, cast #bit(u32, value))
private func mix(hash: u64, value: Vector3)->u64 => mix(mix(mix(hash, value.x), value.y), value.z)

struct MeshSource
{
    positions:      AttributeData
    cornerVertices: AttributeData
    uvSets:         Array!{UvSet}
    sharpFaces:     AttributeData
    sharpEdges:     AttributeData
    cornerEdges:    AttributeData
    customNormals:  CustomNormals
    edgeCount:      u64
    autoSmoothCos:  f32 = -2     // Blender before 4.1 also splits edges beyond its Auto Smooth angle.
    colors:         ColorAttribute
    materialIndex:  AttributeData
    vertexCount, cornerCount, faceCount: u64
    faceOffsets:    u64
    legacyFlags:    AttributeData
    legacyMaterial: AttributeData
    legacyStartOffset, legacyCountOffset, legacyStride: u64
    legacyEdgeFlags:  AttributeData
    legacyEdgeStride: u64

    // Faces of a file older than 2.63, which stores each with its three or four corners.
    triangleStarts:   Array!{u32}     // First corner of each face, then the corner count.
    triangleCorners:  Array!{u32}
    triangleMaterial: Array!{u32}
    triangleSharp:    Array!{bool}

    // Values that subdivision computed, which replace those of the file. The faces are then those of
    // the arrays above.
    positionValues: Array!{Vector3}
    uvValues:       Array!{Array!{Vector2}}     // Per corner, with V as the file stores it.
    colorValues:    Array!{Vector4}             // Per corner or per vertex, as `colors.isCorner` tells.
}

impl MeshSource
{
    func read(document: *const Document, mesh: Record, scene: *Scene)->MeshSource fail
        where ends scene.ignoredExtensions
    {
        var result: MeshSource
        result.vertexCount = try document.count(mesh, "verts_num", "totvert")
        let hasPolygons = document.schema.find(mesh.structure, "faces_num") != null or
                          document.schema.find(mesh.structure, "totpoly") != null
        if not hasPolygons or not try document.count(mesh, "faces_num", "totpoly")
        {
            if try document.numberIf(mesh, "totface")
            {
                try result.readTriangleFaces(document, mesh, scene)
                return result
            }
        }

        if not hasPolygons
        {
            return result
        }

        result.faceCount   = try document.count(mesh, "faces_num", "totpoly")
        result.cornerCount = try document.count(mesh, "corners_num", "totloop")
        if not result.faceCount
        {
            return result
        }

        if result.vertexCount < 3 or result.faceCount > result.cornerCount / 3
        {
            fail invalidError("Blender mesh has inconsistent face, vertex, or corner counts")
        }

        func readAttribute(document: *const Document, mesh: Record, kind: AttributeKind, count: u64, oldPointer, oldType, oldField: string, stride: u64)->AttributeData fail
        {
            let data = try document.attribute(mesh, kind, count)
            if data.offset
            {
                return data
            }

            let pointer = try document.pointer(mesh, try document.field(mesh, oldPointer))
            let block   = try document.requireBlock(pointer, mesh.owner)
            let first   = try document.record(block, oldType)
            discard try document.record(block, oldType, count - 1)
            let legacyOffset = try document.fieldOffset(first, try document.field(first, oldField), stride)
            return {legacyOffset, document.schema.structures[first.structure].size}
        }

        result.positions      = try readAttribute(document, mesh, .Position, result.vertexCount, "mvert", "MVert", "co", 12)
        result.cornerVertices = try readAttribute(document, mesh, .CornerVertex, result.cornerCount, "mloop", "MLoop", "v", 4)
        result.uvSets         = try document.uvSets(mesh, result.cornerCount, scene)
        result.sharpFaces     = try document.attribute(mesh, .SharpFace, result.faceCount)
        result.colors         = try document.colorAttribute(mesh, result.vertexCount, result.cornerCount)
        result.materialIndex  = try document.attribute(mesh, .MaterialIndex, result.faceCount)
        try result.readEdges(document, mesh)

        var offsetAddress: u64
        if let field = document.schema.find(mesh.structure, "face_offset_indices")
        {
            offsetAddress = try document.pointer(mesh, deref field)
        }
        else if let field = document.schema.find(mesh.structure, "poly_offset_indices")
        {
            offsetAddress = try document.pointer(mesh, deref field)
        }

        if offsetAddress
        {
            let block = try document.requireBlock(offsetAddress, mesh.owner)
            if result.faceCount + 1 > block.size / 4
            {
                fail invalidError("Blender face offset table is truncated")
            }

            result.faceOffsets = block.offset
            return result
        }

        let address = try document.pointer(mesh, try document.field(mesh, "mpoly"))
        let block   = try document.requireBlock(address, mesh.owner)
        let first   = try document.record(block, "MPoly")
        discard try document.record(block, "MPoly", result.faceCount - 1)
        result.legacyStartOffset = try document.fieldOffset(first, try document.field(first, "loopstart"), 4)
        result.legacyCountOffset = try document.fieldOffset(first, try document.field(first, "totloop"), 4)
        result.legacyStride      = document.schema.structures[first.structure].size
        result.legacyFlags       = {try document.fieldOffset(first, try document.field(first, "flag"), 1),
                                    result.legacyStride}
        result.legacyMaterial = {try document.fieldOffset(first, try document.field(first, "mat_nr"), 2),
                                 result.legacyStride}
        return result
    }

    // Files older than 2.63 store triangles and quads in place of polygons.
    private mtd readTriangleFaces(document: *const Document, mesh: Record, scene: *Scene) fail
    {
        let faces = try document.count(mesh, "totface", "totface")
        let block = try document.requireBlock(try document.pointer(mesh, try document.field(mesh, "mface")), mesh.owner)
        let first = try document.record(block, "MFace")
        discard try document.record(block, "MFace", faces - 1)
        let stride = document.schema.structures[first.structure].size
        var at: [4] u64
        for name, index in ["v1", "v2", "v3", "v4"]
        {
            at[index] = try document.fieldOffset(first, try document.field(first, name), 4)
        }

        // A byte before 2.5, two since.
        let materialField = try document.field(first, "mat_nr")
        let materialSize  = materialField.size == 1 ? 1_u64 : 2_u64
        let material      = try document.fieldOffset(first, materialField, materialSize)
        let flags    = try document.fieldOffset(first, try document.field(first, "flag"), 1)

        // A texture-face layer holds the four UVs of each face.
        var layer: UvSet
        var layerStride, layerOffset: u64
        for name in ["mtface", "tface"]
        {
            let address = try document.pointerIf(mesh, name)
            if not address
            {
                continue
            }

            let values = try document.requireBlock(address, mesh.owner)
            let record = try document.record(values, name == "mtface" ? "MTFace" : "TFace")
            discard try document.record(values, name == "mtface" ? "MTFace" : "TFace", faces - 1)
            layerStride = document.schema.structures[record.structure].size
            layerOffset = try document.fieldOffset(record, try document.field(record, "uv"), 32)
            layer.name  = String.from("UVMap")
            break
        }

        .vertexCount = try document.count(mesh, "totvert", "totvert")
        let vertices = try document.requireBlock(try document.pointer(mesh, try document.field(mesh, "mvert")), mesh.owner)
        let vertex   = try document.record(vertices, "MVert")
        discard try document.record(vertices, "MVert", .vertexCount - 1)
        .positions = {try document.fieldOffset(vertex, try document.field(vertex, "co"), 12),
                      document.schema.structures[vertex.structure].size}

        for face in faces
        {
            var corners: [4] u32
            for index in 4
            {
                corners[index] = cast(u32, document.reader.number(at[index] + face * stride, 4))
            }

            // A quad cannot end on vertex 0, which marks a triangle.
            let count = corners[3] ? 4_u32 : 3_u32
            .triangleStarts.add(cast(u32, .triangleCorners.count))
            for index in count
            {
                .triangleCorners.add(corners[index])
                if layerStride
                {
                    layer.corners.add(layerOffset + face * layerStride + index * 8)
                }
            }

            .triangleMaterial.add(cast(u32, document.reader.number(material + face * stride, materialSize)))
            .triangleSharp.add(document.reader.number(flags + face * stride, 1) & 1 == 0)
            if face % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        .faceCount   = faces
        .cornerCount = .triangleCorners.count
        .triangleStarts.add(cast(u32, .cornerCount))
        if layerStride
        {
            .uvSets.add(#move layer)
        }

        if try document.pointerIf(mesh, "mcol")
        {
            scene.noteIgnored("Blender vertex colors of legacy face layers")
        }

        if (try document.numberIf(mesh, "flag")) & (1 << 5)
        {
            scene.noteIgnored("Blender Auto Smooth of legacy meshes")
        }
    }

    // The vertex that corner `corner` uses.
    mtd const cornerVertex(document: *const Document, corner: u64)->u64
    {
        if not .triangleStarts.isEmpty()
        {
            return .triangleCorners[corner]
        }

        return document.reader.number(.cornerVertices.at(corner), 4)
    }

    // The edges a file marks sharp, the edge of every corner, and the normals it authors.
    private mtd readEdges(document: *const Document, mesh: Record) fail
    {
        .edgeCount     = try document.count(mesh, "edges_num", "totedge")
        .sharpEdges    = try document.attribute(mesh, .SharpEdge, .edgeCount)
        .cornerEdges   = try document.attribute(mesh, .CornerEdge, .cornerCount)
        .customNormals = try document.customNormals(mesh, .vertexCount, .faceCount, .cornerCount)
        if not .cornerEdges.offset
        {
            let address = try document.pointerIf(mesh, "mloop")
            if address
            {
                let block  = try document.requireBlock(address, mesh.owner)
                let first  = try document.record(block, "MLoop")
                discard try document.record(block, "MLoop", .cornerCount - 1)
                let offset = try document.fieldOffset(first, try document.field(first, "e"), 4)
                .cornerEdges = {offset, document.schema.structures[first.structure].size}
            }
        }

        // Blender before 3.6 keeps sharp edges in the flags of its edge records.
        if not .sharpEdges.offset and .edgeCount
        {
            let address = try document.pointerIf(mesh, "medge")
            if address
            {
                let block  = try document.requireBlock(address, mesh.owner)
                let first  = try document.record(block, "MEdge")
                discard try document.record(block, "MEdge", .edgeCount - 1)
                let offset = try document.fieldOffset(first, try document.field(first, "flag"), 2)
                .legacyEdgeStride = document.schema.structures[first.structure].size
                .legacyEdgeFlags  = {offset, .legacyEdgeStride}
            }
        }

        if document.versionOf(mesh) >= 401
        {
            return
        }

        // Without Auto Smooth, these versions ignore sharp edges and edited normals.
        let flags = try document.numberIf(mesh, "flag")
        if not (flags & (1 << 5))
        {
            .sharpEdges      = {}
            .legacyEdgeFlags = {}
            .customNormals   = {}
        }
        else if not .customNormals.values.offset
        {
            .autoSmoothCos = Math.cos(try document.floatIf(mesh, "smoothresh", Math.ConstF32.Pi))
        }
    }

    mtd const build(document: *const Document, vertexBudget, indexBudget, slots: u64, triangleSlots: *Array!{u32}, shapeVertices: maybe *Array!{u32}, issue: *PolygonIssue)->Primitive fail
        where ends shapeVertices.buffer
        where ends triangleSlots.buffer
    {
        var result: Primitive
        if not .faceCount
        {
            return result
        }

        if .vertexCount > vertexBudget
        {
            fail limitError("Blender mesh exceeds the output vertex limit")
        }

        var sourcePositions: Array!{Vector3}
        sourcePositions.reserve(.vertexCount)
        for index in .vertexCount
        {
            let position = .positionValues.isEmpty() ? document.reader.vectorAt(.positions.at(index)) : .positionValues[index]
            if not position.isFinite()
            {
                fail invalidError("Blender vertex position is not finite")
            }

            sourcePositions.add(position)
            if index % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        var topology: CornerTopology
        var triangles: Array!{u32}     // Corner indices of the output triangles.
        try .readFaces(document, sourcePositions.toSlice(), indexBudget, slots, triangleSlots, ref topology, ref triangles, issue)

        var smoothing: Array!{Vector3}
        smoothing.resize(.vertexCount)
        var anySharp = false
        for face, index in topology.faceNormals
        {
            if topology.faceSharp[index]
            {
                anySharp = true
                continue
            }

            if face.isZero()
            {
                continue
            }

            let start = topology.faceStarts[index]
            let end   = topology.faceStarts[index + 1]
            for corner in start until end
            {
                let vertex = topology.cornerVertices[corner]
                let before = sourcePositions[topology.cornerVertices[corner == start ? end - 1 : corner - 1]]
                let after  = sourcePositions[topology.cornerVertices[corner + 1 == end ? start : corner + 1]]
                smoothing[vertex] += face * cornerAngle(before, sourcePositions[vertex], after)
            }
        }

        for ref normal in smoothing
        {
            normal.normalizeOrZero()
        }

        try .readSharpness(document, ref topology, ref anySharp)

        var normals: Array!{Vector3}     // One per corner, empty when vertices share theirs.
        if .customNormals.values.offset and .customNormals.free
        {
            normals = try .freeNormals(document, ref topology)
        }
        else if anySharp and topology.cornerEdges.count
        {
            normals = try cornerNormals(ref topology, sourcePositions.toSlice())
        }
        else if anySharp
        {
            normals.resize(.cornerCount)
            for face in .faceCount
            {
                for corner in topology.faceStarts[face] until topology.faceStarts[face + 1]
                {
                    let smooth = smoothing[topology.cornerVertices[corner]]
                    normals[corner] = topology.faceSharp[face] or smooth.isZero() ? topology.faceNormals[face] : smooth
                }
            }
        }

        if normals.isEmpty() and not .uvSets.count and not .colors.isCorner
        {
            result.positions = #move sourcePositions
            result.normals   = #move smoothing
            for corner in triangles
            {
                result.indices.add(topology.cornerVertices[corner])
            }

            if let sources = shapeVertices
            {
                // Each output vertex is its own source vertex.
                sources.reserve(.vertexCount)
                for vertex in .vertexCount
                {
                    sources.add(cast(u32, vertex))
                }
            }

            if .hasColors()
            {
                for vertex in .vertexCount
                {
                    result.colors.add(try .color(document, vertex, 0))
                }
            }
        }
        else
        {
            try .weldCorners(document, ref topology, sourcePositions.toSlice(), smoothing.toSlice(), normals.toSlice(),
                             triangles.toSlice(), vertexBudget, ref result, shapeVertices)
        }

        for ref normal in result.normals where normal.isZero()
        {
            deref normal = Vector3.UnitZ
        }

        return #move result
    }

    // Reads the faces and their corners, cuts them into triangles and measures their normals.
    private mtd const readFaces(document: *const Document, positions: [..] const Vector3, indexBudget, slots: u64,
                                triangleSlots: *Array!{u32}, topology: *CornerTopology, triangles: *Array!{u32}, issue: *PolygonIssue) fail
    {
        var cutter:  PolygonCutter
        var outline: Array!{Vector3}
        topology.faceStarts.reserve(.faceCount + 1)
        topology.faceNormals.reserve(.faceCount)
        topology.faceSharp.reserve(.faceCount)
        topology.cornerVertices.reserve(.cornerCount)
        var previousEnd = 0_u64
        for face in .faceCount
        {
            let (start, end) = .faceRange(document, face)

            if start != previousEnd or end < start or end > .cornerCount or end - start < 3
            {
                fail invalidError("Blender face has an invalid corner range")
            }

            previousEnd = end
            if end - start > MaxFaceCorners
            {
                fail UnsupportedFormatError{"Blender face exceeds the supported number of corners"}
            }

            topology.faceStarts.add(cast(u32, start))
            outline.clear()
            for index in start until end
            {
                let vertex = .cornerVertex(document, index)
                if vertex >= .vertexCount
                {
                    fail invalidError("Blender corner refers to a vertex outside its mesh")
                }

                outline.add(positions[vertex])
                topology.cornerVertices.add(cast(u32, vertex))
            }

            cutter.cut(outline.toSlice())
            issue.add(face, cutter.fallback)
            if cutter.triangles.count > indexBudget - triangles.count
            {
                fail limitError("Blender mesh exceeds the triangle index limit")
            }

            if slots > 1
            {
                let slot  = .faceMaterial(document, face)
                let valid = slot < slots ? cast(u32, slot) : 0_u32
                for _ in cutter.triangles.count / 3
                {
                    triangleSlots.add(valid)
                }
            }

            topology.faceNormals.add(faceNormal(outline.toSlice(), cutter.triangles.toSlice()))
            topology.faceSharp.add(.isSharp(document, face))
            for corner in cutter.triangles
            {
                triangles.add(cast(u32, start) + corner)
            }

            if face % 256 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        if previousEnd != .cornerCount
        {
            fail invalidError("Blender face ranges do not cover the mesh corners")
        }

        topology.faceStarts.add(cast(u32, previousEnd))
    }

    // Reads the sharp edges and normal offsets, when the file has any that need corner fans.
    private mtd const readSharpness(document: *const Document, topology: *CornerTopology, anySharp: *bool) fail
    {
        let edgeFlags = .sharpEdges.offset ? .sharpEdges : .legacyEdgeFlags
        let adjusts   = .customNormals.values.offset != 0 and not .customNormals.free
        var sharpEdge = false
        if edgeFlags.offset
        {
            for edge in .edgeCount
            {
                let value = .sharpEdges.offset ? document.reader.number(edgeFlags.at(edge), 1)
                            : document.reader.number(edgeFlags.at(edge), 2) & (1 << 9)
                if value
                {
                    sharpEdge = true
                    break
                }
            }
        }

        if sharpEdge or adjusts or .autoSmoothCos > -1
        {
            deref anySharp = true
        }

        if not deref anySharp or not .cornerEdges.offset
        {
            return
        }

        topology.minSharpCos = .autoSmoothCos
        topology.cornerEdges.resize(.cornerCount)
        for corner in .cornerCount
        {
            let edge = document.reader.number(.cornerEdges.at(corner), 4)
            if edge >= .edgeCount
            {
                fail invalidError("Blender corner refers to an edge outside its mesh")
            }

            topology.cornerEdges[corner] = cast(u32, edge)
        }

        topology.edgeSharp.resize(.edgeCount)
        for edge in .edgeCount where edgeFlags.offset
        {
            topology.edgeSharp[edge] = .sharpEdges.offset
                                       ? document.reader.number(edgeFlags.at(edge), 1) != 0
                                       : (document.reader.number(edgeFlags.at(edge), 2) & (1 << 9)) != 0
        }

        if adjusts
        {
            topology.offsets.resize(.cornerCount * 2)
            for corner in .cornerCount
            {
                let offset = .customNormals.values.at(corner)
                for axis in 2_u32
                {
                    let stored = cast(u16, document.reader.number(offset + axis * 2, 2))
                    topology.offsets[corner * 2 + axis] = cast #bit(s16, stored)
                }
            }
        }
    }

    // Spreads normals that the file stores directly, on vertices, faces or corners.
    private mtd const freeNormals(document: *const Document, topology: *const CornerTopology)->Array!{Vector3} fail
    {
        var result: #returntype
        result.resize(.cornerCount)
        var face = 0_u64
        for corner in .cornerCount
        {
            while corner >= topology.faceStarts[face + 1]
            {
                face += 1
            }

            var element = corner
            switch .customNormals.domain
            {
            case .Point: element = topology.cornerVertices[corner]
            case .Face:  element = face
            case .Corner: element = corner
            default:      unreachable
            }

            let normal = document.reader.vectorAt(.customNormals.values.at(element))
            if not normal.isFinite()
            {
                fail invalidError("Blender custom normal is not finite")
            }

            result[corner] = normal.normalizedOrZero()
            if corner % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        return result
    }

    // Emits one vertex for the corners of a source vertex that share every attribute.
    private mtd const weldCorners(document: *const Document, topology: *const CornerTopology,
                                  positions, smoothing, normals: [..] const Vector3, triangles: [..] const u32,
                                  vertexBudget: u64, result: *Primitive, shapeVertices: maybe *Array!{u32}) fail
    {
        var uvs: Array!{Array!{Vector2}}
        uvs.resize(.uvSets.count)
        var heads:  HashTable!{u64, u32}
        var chain:  Array!{u32}     // Next output vertex with the same hash.
        var source: Array!{u32}     // Source vertex of each output vertex.
        var output: Array!{u32}     // Output vertex of each corner.
        output.resize(.cornerCount)
        var coords: Array!{Vector2}
        coords.resize(.uvSets.count)
        for corner in .cornerCount
        {
            let vertex = topology.cornerVertices[corner]
            let normal = normals.count ? normals[corner] : smoothing[vertex]
            var hash = mix(0, vertex)
            hash = mix(hash, normal)
            for set, index in .uvSets
            {
                var stored: Vector2
                if .uvValues.isEmpty()
                {
                    let offset = set.corners.isEmpty() ? set.data.at(corner) : set.corners[corner]
                    stored = {document.reader.floatAt(offset), document.reader.floatAt(offset + 4)}
                }
                else
                {
                    stored = .uvValues[index][corner]
                }

                let u = stored.x
                let v = 1 - stored.y
                if not Math.isFinite(u) or not Math.isFinite(v)
                {
                    fail invalidError("Blender UV coordinate is not finite")
                }

                coords[index] = {u, v}
                hash = mix(mix(hash, u), v)
            }

            var color: Vector4
            if .hasColors()
            {
                color = try .color(document, vertex, corner)
                hash  = mix(mix(mix(mix(hash, color.x), color.y), color.z), color.w)
            }

            let head = heads.tryFind(hash)
            var found = head ? head.value : Swag.U32.Max
            while found != Swag.U32.Max
            {
                var same = source[found] == vertex and result.normals[found] == normal
                same = same and (not .hasColors() or result.colors[found] == color)
                for index in coords.count where same
                {
                    same = uvs[index][found] == coords[index]
                }

                if same
                {
                    break
                }

                found = chain[found]
            }

            if found == Swag.U32.Max
            {
                if result.positions.count >= vertexBudget
                {
                    fail limitError("Blender mesh exceeds the output vertex limit")
                }

                found = cast(u32, result.positions.count)
                chain.add(head ? head.value : Swag.U32.Max)
                heads.add(hash, found)
                source.add(vertex)
                result.positions.add(positions[vertex])
                result.normals.add(normal)
                for index in coords.count
                {
                    uvs[index].add(coords[index])
                }

                if .hasColors()
                {
                    result.colors.add(color)
                }

                if let sources = shapeVertices
                {
                    sources.add(vertex)
                }
            }

            output[corner] = found
            if corner % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        for corner in triangles
        {
            result.indices.add(output[corner])
        }

        for ref set in uvs
        {
            result.texCoordSets.add(#move set)
        }
    }

    mtd const hasColors()->bool => .colors.data.offset != 0 or not .colorValues.isEmpty()

    mtd const color(document: *const Document, vertex, corner: u64)->Vector4 fail
    {
        if not .colorValues.isEmpty()
        {
            return .colorValues[.colors.isCorner ? corner : vertex]
        }

        return try .colors.read(ref document.reader, vertex, corner)
    }

    // The corners of face `face`, from the first until the one past the last.
    mtd const faceRange(document: *const Document, face: u64)->(u64, u64)
    {
        if not .triangleStarts.isEmpty()
        {
            return (.triangleStarts[face], .triangleStarts[face + 1])
        }

        if .faceOffsets
        {
            return (document.reader.number(.faceOffsets + face * 4, 4), document.reader.number(.faceOffsets + (face + 1) * 4, 4))
        }

        let start = document.reader.number(.legacyStartOffset + face * .legacyStride, 4)
        return (start, start + document.reader.number(.legacyCountOffset + face * .legacyStride, 4))
    }

    private mtd const faceMaterial(document: *const Document, face: u64)->u64
    {
        if not .triangleStarts.isEmpty()
        {
            return .triangleMaterial[face]
        }

        if .materialIndex.offset
        {
            return document.reader.number(.materialIndex.at(face), 4)
        }

        return .legacyMaterial.offset ? document.reader.number(.legacyMaterial.at(face), 2) : 0
    }

    private mtd const isSharp(document: *const Document, face: u64)->bool
    {
        if not .triangleStarts.isEmpty()
        {
            return .triangleSharp[face]
        }

        if .sharpFaces.offset
        {
            return document.reader.number(.sharpFaces.at(face), 1) != 0
        }

        // Older files store ME_SMOOTH as the lowest bit of MPoly.flag.
        return .legacyFlags.offset != 0 and document.reader.number(.legacyFlags.at(face), 1) & 1 == 0
    }
}
