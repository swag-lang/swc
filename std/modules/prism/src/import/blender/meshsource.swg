#global namespace Blender

using Core, Core.Math, Core.Errors

private const MaxFaceCorners = 65536_u64

struct MeshSource
{
    positions:      AttributeData
    cornerVertices: AttributeData
    uvs:            AttributeData
    sharpFaces:     AttributeData
    colors:         ColorAttribute
    materialIndex:  AttributeData
    vertexCount, cornerCount, faceCount: u64
    faceOffsets:    u64
    legacyFlags:    AttributeData
    legacyMaterial: AttributeData
    legacyStartOffset, legacyCountOffset, legacyStride: u64
}

impl MeshSource
{
    func read(document: *const Document, mesh: Record)->MeshSource fail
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
        result.uvs            = try document.attribute(mesh, .Uv, result.cornerCount)
        result.sharpFaces     = try document.attribute(mesh, .SharpFace, result.faceCount)
        result.colors         = try document.colorAttribute(mesh, result.vertexCount, result.cornerCount)
        result.materialIndex  = try document.attribute(mesh, .MaterialIndex, result.faceCount)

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

    mtd const build(document: *const Document, vertexBudget, indexBudget, slots: u64, triangleSlots: *Array!{u32}, shapeVertices: maybe *Array!{u32}, issue: *PolygonIssue)->Primitive fail
    {
        var result: Primitive
        if not .faceCount
        {
            return result
        }

        var splitCorners = .uvs.offset != 0 or .colors.isCorner
        if not splitCorners and (.sharpFaces.offset or .legacyFlags.offset)
        {
            for face in .faceCount
            {
                if .isSharp(document, face)
                {
                    splitCorners = true
                    break
                }

                if face % 4096 == 0
                {
                    try checkImportCancellation("Blender")
                }
            }
        }

        let outputVertices = splitCorners ? .cornerCount : .vertexCount
        if .vertexCount > vertexBudget or outputVertices > vertexBudget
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

        var cutter:    PolygonCutter
        var outline:   Array!{Vector3}
        var corners:   Array!{u32}
        var uv:        Array!{Vector2}
        var smoothing: Array!{Vector3}
        smoothing.resize(.vertexCount)
        var smoothSource: Array!{u32}
        if splitCorners
        {
            result.positions.reserve(outputVertices)
            result.normals.reserve(outputVertices)
            smoothSource.reserve(outputVertices)
        }

        if .uvs.offset
        {
            uv.reserve(outputVertices)
        }

        if .colors.data.offset
        {
            result.colors.reserve(outputVertices)
        }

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

            outline.clear()
            corners.clear()
            for index in start until end
            {
                let vertex = document.reader.number(.cornerVertices.at(index), 4)
                if vertex >= .vertexCount
                {
                    fail invalidError("Blender corner refers to a vertex outside its mesh")
                }

                outline.add(sourcePositions[vertex])
                corners.add(cast(u32, vertex))
            }

            cutter.cut(outline.toSlice())
            issue.add(face, cutter.fallback)
            if cutter.triangles.count > indexBudget - result.indices.count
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

            let normal = faceNormal(outline.toSlice(), cutter.triangles.toSlice())
            let sharp  = .isSharp(document, face)
            if not sharp and not normal.isZero()
            {
                for vertex, corner in corners
                {
                    let before = outline[corner ? corner - 1 : corners.count - 1]
                    let after  = outline[corner + 1 < corners.count ? corner + 1 : 0]
                    let angle  = cornerAngle(before, outline[corner], after)
                    smoothing[vertex] += normal * angle
                }
            }

            if splitCorners
            {
                let base = cast(u32, result.positions.count)
                for corner in cutter.triangles
                {
                    result.indices.add(base + corner)
                }

                for vertex, corner in corners
                {
                    if let shapeSources = shapeVertices
                    {
                        shapeSources.add(vertex)
                    }

                    let index = start + corner
                    result.normals.add(normal)
                    smoothSource.add(sharp ? Swag.U32.Max : vertex)
                    if .uvs.offset
                    {
                        let offset = .uvs.at(index)
                        let u      = document.reader.floatAt(offset)
                        let v      = 1 - document.reader.floatAt(offset + 4)
                        if not Math.isFinite(u) or not Math.isFinite(v)
                        {
                            fail invalidError("Blender UV coordinate is not finite")
                        }

                        uv.add({u, v})
                    }

                    if .colors.data.offset
                    {
                        result.colors.add(try .colors.read(ref document.reader, vertex, index))
                    }
                }

                result.positions.add(outline.toSlice())
            }
            else
            {
                for corner in cutter.triangles
                {
                    result.indices.add(corners[corner])
                }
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

        for ref normal in smoothing
        {
            normal.normalizeOrZero()
        }

        if splitCorners
        {
            for vertex, corner in smoothSource where vertex != Swag.U32.Max
            {
                let average = smoothing[vertex]
                if not average.isZero()
                {
                    result.normals[corner] = average
                }
            }
        }
        else
        {
            result.positions = #move sourcePositions
            result.normals   = #move smoothing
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

        if .uvs.offset
        {
            result.texCoordSets.add(#move uv)
        }

        for ref normal in result.normals where normal.isZero()
        {
            deref normal = Vector3.UnitZ
        }

        return #move result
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
