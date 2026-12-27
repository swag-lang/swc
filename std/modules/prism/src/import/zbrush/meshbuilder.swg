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
        primitive:   Primitive
        cutter:      PolygonCutter
        uvVertices:  HashTable!{VertexKey, u32}
        hasUv:       Array!{bool}     // Whether each source vertex already owns a texture coordinate.
        seamSources: Array!{u32}      // The source vertex of each vertex added at a UV seam.
    }
}

impl MeshBuilder
{
    mtd build(baseDirectory: maybe string, inputBytes: u64)->Scene fail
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
        var scene: Scene
        .addMaterial(ref scene, baseDirectory, inputBytes)
        try checkImportCancellation("GoZ")

        var mesh = Mesh{name: .document.name}
        mesh.primitives.add(#move .primitive)
        scene.nodes.add(Node{name: .document.name, mesh: 0})
        scene.meshes.add(#move mesh)
        scene.roots.add(0)
        return scene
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

    private mtd addMaterial(scene: *Scene, baseDirectory: maybe string, inputBytes: u64)
    {
        var material = Material{metallic: 0}
        if baseDirectory and .document.uvs.count
        {
            var loader  = Ply.TextureLoader{options: .options, loadedBytes: inputBytes}
            let diffuse = loadMap(ref loader, scene, baseDirectory, .document.diffuse)
            if diffuse != NoTexture
            {
                material.setTexture(.BaseColor, {texture: diffuse})
            }

            let normal = loadMap(ref loader, scene, baseDirectory, .document.normal)
            if normal != NoTexture
            {
                material.setTexture(.Normal, {texture: normal})
            }
        }

        .primitive.material = 0
        scene.materials.add(#move material)
    }
}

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

// GoZ can give the exporter machine's absolute path. Only the name of a co-located image is
// used in that case. Relative paths still pass the texture loader's containment check.
private func loadMap(loader: *Ply.TextureLoader, scene: *Scene, directory: string, bytes: [..] const u8)->u32
{
    let text = textBytes(bytes)
    if not text.count
    {
        return NoTexture
    }

    let name = Utf8.isValid(text) ? String.from(cast(string, text)) : Text.decode(text, .Windows1252)
    var path = name.toString()
    if path[0] == '/' or path[0] == '\\' or (path.count >= 2 and path[1] == ':')
    {
        for index in reversed(path.count) where path[index] == '/' or path[index] == '\\' or path[index] == ':'
        {
            path = path[index + 1 until]
            break
        }
    }

    return loader.load(scene, directory, path)
}
