#global namespace Blender

using Core, Core.Math, Core.Errors

private const MaxFaceCorners = 65536_u64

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
}

impl MeshSource
{
    func read(document: *const Document, mesh: Record, scene: *Scene)->MeshSource fail
    {
        var result: MeshSource
        result.vertexCount = try document.count(mesh, "verts_num", "totvert")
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

<<<<<<< HEAD
    mtd const build(document: *const Document, vertexBudget, indexBudget, slots: u64, triangleSlots: *Array!{u32}, shapeVertices: maybe *Array!{u32}, issue: *PolygonIssue)->Primitive fail
=======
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

        if document.version >= 401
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

    mtd const build(document: *const Document, vertexBudget, indexBudget, slots: u64, triangleSlots: *Array!{u32}, shapeVertices: maybe *Array!{u32})->Primitive fail
>>>>>>> 13d1fbd5fb (Preserve Blender split normals and named UV sets)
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
            let position = document.reader.vectorAt(.positions.at(index))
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
        try .readFaces(document, sourcePositions.toSlice(), indexBudget, slots, triangleSlots, ref topology, ref triangles)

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

            if .colors.data.offset
            {
                for vertex in .vertexCount
                {
                    result.colors.add(try .colors.read(ref document.reader, vertex, 0))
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
                                triangleSlots: *Array!{u32}, topology: *CornerTopology, triangles: *Array!{u32}) fail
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
            var start, end: u64
            if .faceOffsets
            {
                start = document.reader.number(.faceOffsets + face * 4, 4)
                end   = document.reader.number(.faceOffsets + (face + 1) * 4, 4)
            }
            else
            {
                start = document.reader.number(.legacyStartOffset + face * .legacyStride, 4)
                end   = start + document.reader.number(.legacyCountOffset + face * .legacyStride, 4)
            }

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
                let vertex = document.reader.number(.cornerVertices.at(index), 4)
                if vertex >= .vertexCount
                {
                    fail invalidError("Blender corner refers to a vertex outside its mesh")
                }

                outline.add(positions[vertex])
                topology.cornerVertices.add(cast(u32, vertex))
            }

            cutter.cut(outline.toSlice())
<<<<<<< HEAD
            issue.add(face, cutter.fallback)
            if cutter.triangles.count > indexBudget - result.indices.count
=======
            if cutter.triangles.count > indexBudget - triangles.count
>>>>>>> 13d1fbd5fb (Preserve Blender split normals and named UV sets)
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
                for axis in 2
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
                let offset = set.data.at(corner)
                let u      = document.reader.floatAt(offset)
                let v      = 1 - document.reader.floatAt(offset + 4)
                if not Math.isFinite(u) or not Math.isFinite(v)
                {
                    fail invalidError("Blender UV coordinate is not finite")
                }

                coords[index] = {u, v}
                hash = mix(mix(hash, u), v)
            }

            var color: Vector4
            if .colors.data.offset
            {
                color = try .colors.read(ref document.reader, vertex, corner)
                hash  = mix(mix(mix(mix(hash, color.x), color.y), color.z), color.w)
            }

            let head = heads.tryFind(hash)
            var found = head ? head.value : Swag.U32.Max
            while found != Swag.U32.Max
            {
                var same = source[found] == vertex and result.normals[found] == normal
                same = same and (not .colors.data.offset or result.colors[found] == color)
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

                if .colors.data.offset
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

    private mtd const faceMaterial(document: *const Document, face: u64)->u64
    {
        if .materialIndex.offset
        {
            return document.reader.number(.materialIndex.at(face), 4)
        }

        return .legacyMaterial.offset ? document.reader.number(.legacyMaterial.at(face), 2) : 0
    }

    private mtd const isSharp(document: *const Document, face: u64)->bool
    {
        if .sharpFaces.offset
        {
            return document.reader.number(.sharpFaces.at(face), 1) != 0
        }

        // Older files store ME_SMOOTH as the lowest bit of MPoly.flag.
        return .legacyFlags.offset != 0 and document.reader.number(.legacyFlags.at(face), 1) & 1 == 0
    }
}
