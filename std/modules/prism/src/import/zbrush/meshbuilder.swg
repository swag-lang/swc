#global namespace ZBrush

using Core, Core.Math

private const CancellationVertices = 65536_u64
private const CancellationFaces    = CancellationVertices / 4

// One source vertex and the exact texture coordinate of a corner that reads it.
private struct VertexKey
{
    source, u, v: u32
}

struct MeshBuilder
{
    document: *const Document
    options:  ImportOptions

    private
    {
        primitive:      Primitive
        cutter:         PolygonCutter
        issue:          PolygonIssue     // First face cut approximately.
        uvVertices:     HashTable!{VertexKey, u32}
        hasUv:          Array!{bool}     // Whether each source vertex already owns a texture coordinate.
        seamSources:    Array!{u32}      // The source vertex of each vertex added at a UV seam.
        triangleGroups: Array!{u16}      // The source polygroup of every triangle, when present.
    }
}

impl MeshBuilder
{
    mtd build(baseDirectory: maybe string, inputBytes: u64)->Scene fail
    {
        var scene: Scene
        var loadedBytes = inputBytes
        try .addTo(ref scene, baseDirectory, ref loadedBytes)
        return scene
    }

    // Adds the mesh of the document to `scene` as one root node.
    mtd addTo(scene: *Scene, baseDirectory: maybe string, loadedBytes: *u64) fail
    {
        try .readVertices()
        for face in .document.faces.count / FaceBytes
        {
            if face % CancellationFaces == 0
            {
                try checkImportCancellation("GoZ")
            }

            try .addFace(face)
        }

        if .primitive.indices.isEmpty()
        {
            fail invalidError("GoZ mesh has no faces with an area")
        }

        try .finishNormals()
        .document.noteSculptData(scene)
        try .issue.report(scene, .options, "GoZ", .document.name)
        let material = loadMaterial(.document, scene, baseDirectory, loadedBytes, .options)
        if material.readsTangentFrame() or material.parallaxDepthUv > 0
        {
            discard .primitive.generateTangents()
            if .primitive.positions.count > .options.maxVertices
            {
                fail limitError("GoZ tangents exceed the limit of % output vertices", .options.maxVertices)
            }
        }

        try checkImportCancellation("GoZ")

        var mesh = Mesh{name: .document.name}
        try .addParts(ref mesh, scene, material)
        scene.roots.add(cast(u32, scene.nodes.count))
        scene.nodes.add(Node{name: .document.name, mesh: cast(u32, scene.meshes.count)})
        scene.meshes.add(#move mesh)
    }

    private mtd readVertices() fail
    {
        let count = .document.positions.count / VertexBytes
        if count > .options.maxVertices
        {
            fail limitError("GoZ scene exceeds the limit of % vertices", .options.maxVertices)
        }

        .primitive.positions.resize(count)
        .primitive.normals.resize(count)
        if .document.uvs.count
        {
            .hasUv.resize(count)
            .primitive.texCoordSets.resize(1)
            .primitive.texCoordSets[0].resize(count)
        }

        if .document.paint.count
        {
            .primitive.colors.resize(count)
        }

        for index in count
        {
            if index % CancellationVertices == 0
            {
                try checkImportCancellation("GoZ")
            }

            let bytes  = .document.positions
            let offset = index * VertexBytes
            let point  = Vector3{real(bytes, offset), real(bytes, offset + 4), real(bytes, offset + 8)}
            if not point.isFinite()
            {
                fail invalidError("GoZ vertex % is not finite", index)
            }

            .primitive.positions[index] = point
            if .document.paint.count
            {
                let paint = .document.paint[index * PaintBytes until (index + 1) * PaintBytes]

                // Polypaint stores BGR in sRGB. Its fourth byte is reserved.
                .primitive.colors[index] = {Shading.decodeSrgb(cast(f32, paint[2]) / 255),
                                            Shading.decodeSrgb(cast(f32, paint[1]) / 255),
                                            Shading.decodeSrgb(cast(f32, paint[0]) / 255), 1}
            }
        }
    }

    private mtd addFace(face: u64) fail
    {
        let faceBytes  = .document.faces
        let faceOffset = face * FaceBytes
        let last       = word(faceBytes, faceOffset + 12)
        let corners    = last == Swag.U32.Max ? 3_u64 : 4_u64
        let sourceSize = .document.positions.count / VertexBytes
        let hasUvs     = .document.uvs.count != 0

        var sources:   [4] u32
        var positions: [4] Vector3
        var uvs:       [4] Vector2
        for corner in corners
        {
            let source = word(faceBytes, faceOffset + corner * 4)
            if source >= sourceSize
            {
                fail invalidError("GoZ face % names vertex % outside of the mesh", face, source)
            }

            sources[corner]   = source
            positions[corner] = .primitive.positions[source]
            if hasUvs
            {
                let uvOffset = face * UvBytes + corner * 8
                let uv       = Vector2{real(.document.uvs, uvOffset), real(.document.uvs, uvOffset + 4)}
                if not uv.isFinite()
                {
                    fail invalidError("GoZ face % has a texture coordinate that is not finite", face)
                }

                uvs[corner] = uv
            }
        }

        .cutter.cut(positions[until corners])
        .issue.add(face, .cutter.fallback)
        let triangles = .cutter.triangles.toSlice()
        if not triangles.count
        {
            return
        }

        if .primitive.indices.count + triangles.count > .options.maxIndices
        {
            fail limitError("GoZ scene exceeds the limit of % triangle indices", .options.maxIndices)
        }

        var vertices = sources
        if hasUvs
        {
            for corner in corners
            {
                vertices[corner] = try .findVertex(sources[corner], uvs[corner])
            }
        }

        for index in triangles.count / 3
        {
            let a      = triangles[index * 3]
            let b      = triangles[index * 3 + 1]
            let c      = triangles[index * 3 + 2]
            let normal = faceNormal(positions[a], positions[b], positions[c])
            .primitive.normals[sources[a]] += normal
            .primitive.normals[sources[b]] += normal
            .primitive.normals[sources[c]] += normal
            .primitive.indices.add(vertices[a])
            .primitive.indices.add(vertices[b])
            .primitive.indices.add(vertices[c])
        }

        if .document.groups.count
        {
            let offset = face * GroupBytes
            let group  = Math.make16(.document.groups[offset + 1], .document.groups[offset])
            for _ in triangles.count / 3
            {
                .triangleGroups.add(group)
            }
        }
    }

    // The first UV at a position uses the source vertex. Another UV makes a seam vertex.
    private mtd findVertex(source: u32, uv: Vector2)->u32 fail
    {
        let key = VertexKey{source,
                            uv.x == 0 ? 0_u32 : cast #bit(u32, uv.x),
                            uv.y == 0 ? 0_u32 : cast #bit(u32, uv.y)}
        if let existing = .uvVertices.tryFind(key)
        {
            return existing.value
        }

        var vertex = source
        if .hasUv[source]
        {
            let limit = Math.min(.options.maxVertices, Swag.U32.Max)
            if .primitive.positions.count >= limit
            {
                fail limitError("GoZ scene exceeds the limit of % vertices", limit)
            }

            vertex = cast(u32, .primitive.positions.count)
            .primitive.positions.addBorrowed(ref .primitive.positions[source])
            .primitive.texCoordSets[0].add(uv)
            if not .primitive.colors.isEmpty()
            {
                .primitive.colors.addBorrowed(ref .primitive.colors[source])
            }

            .seamSources.add(source)
        }
        else
        {
            .hasUv[source] = true
            .primitive.texCoordSets[0][source] = uv
        }

        .uvVertices.add(key, vertex)
        return vertex
    }

    // Seam vertices share the smoothed normal of the original vertex.
    private mtd finishNormals() fail
    {
        for ref normal, index in .primitive.normals
        {
            if index % CancellationVertices == 0
            {
                try checkImportCancellation("GoZ")
            }

            deref normal = normal.isZero() ? Vector3.UnitZ : normal.normalized()
        }

        for source, index in .seamSources
        {
            if index % CancellationVertices == 0
            {
                try checkImportCancellation("GoZ")
            }

            .primitive.normals.addBorrowed(ref .primitive.normals[source])
        }
    }

    // Keep a single primitive when all triangles are in one group. Otherwise, each distinct
    // group becomes a material primitive bearing its authored ID, with the same surface.
    private mtd addParts(mesh: *Mesh, scene: *Scene, material: Material) fail
    {
        for group in .triangleGroups where group != .triangleGroups[0]
        {
            try .splitGroups(mesh, scene, material)
            return
        }

        var surface = material
        if not .triangleGroups.isEmpty()
        {
            surface.name = groupName(surface.name, .triangleGroups[0])
        }

        .primitive.material = cast(u32, scene.materials.count)
        scene.materials.add(#move surface)
        mesh.primitives.add(#move .primitive)
    }

    // Vertex normals and tangents are evaluated before partitioning, so neighboring groups stay
    // smooth at their common edges. Each part copies only the vertices its triangles need.
    private mtd const splitGroups(mesh: *Mesh, scene: *Scene, material: Material) fail
    {
        var groups:   HashTable!{u16, u32}
        var vertices: HashTable!{u64, u32}
        let hasUvs = .primitive.texCoordSets.count != 0
        var count  = 0_u64
        for group, triangle in .triangleGroups
        {
            if triangle % CancellationFaces == 0
            {
                try checkImportCancellation("GoZ")
            }

            var partIndex = cast(u32, mesh.primitives.count)
            if let existing = groups.tryFind(group)
            {
                partIndex = existing.value
            }
            else
            {
                groups.add(group, partIndex)
                var surface = material
                surface.name = groupName(surface.name, group)
                var part = Primitive{material: cast(u32, scene.materials.count)}
                if hasUvs
                {
                    part.texCoordSets.resize(1)
                }

                scene.materials.add(#move surface)
                mesh.primitives.add(#move part)
            }

            let part = ref mesh.primitives[partIndex]
            for source in .primitive.indices[triangle * 3 until (triangle + 1) * 3]
            {
                let key = Math.make64(partIndex, source)
                if let mapped = vertices.tryFind(key)
                {
                    part.indices.add(mapped.value)
                    continue
                }

                if count >= .options.maxVertices
                {
                    fail limitError("GoZ polygroups exceed the limit of % output vertices", .options.maxVertices)
                }

                let vertex = cast(u32, part.positions.count)
                vertices.add(key, vertex)
                part.indices.add(vertex)
                part.positions.add(.primitive.positions[source])
                part.normals.add(.primitive.normals[source])
                if hasUvs
                {
                    part.texCoordSets[0].add(.primitive.texCoordSets[0][source])
                }

                if not .primitive.colors.isEmpty()
                {
                    part.colors.add(.primitive.colors[source])
                }

                if not .primitive.tangents.isEmpty()
                {
                    part.tangents.add(.primitive.tangents[source])
                }

                count += 1
            }
        }
    }
}

private func groupName(material: string, group: u16)->String
    => material.count ? Format.toString("% Polygroup %", material, group) : Format.toString("Polygroup %", group)

// Unit face normal evaluated in double precision for the full input range of GoZ coordinates.
private func faceNormal(a, b, c: Vector3)->Vector3
{
    let abx    = cast(f64, b.x) - a.x
    let aby    = cast(f64, b.y) - a.y
    let abz    = cast(f64, b.z) - a.z
    let acx    = cast(f64, c.x) - a.x
    let acy    = cast(f64, c.y) - a.y
    let acz    = cast(f64, c.z) - a.z
    let x      = aby * acz - abz * acy
    let y      = abz * acx - abx * acz
    let z      = abx * acy - aby * acx
    let length = Math.sqrt(x * x + y * y + z * z)
    if length == 0
    {
        return {}
    }

    return {cast(f32, x / length), cast(f32, y / length), cast(f32, z / length)}
}
