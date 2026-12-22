#global namespace Obj

using Core, Core.Math

// Wavefront OBJ indices are resolved against the source arrays as each face is read.
private struct Corner
{
    position: u32
    texCoord: u32 = Swag.U32.Max
    normal:   u32 = Swag.U32.Max
}

private struct Triangle
{
    a: u32
    b: u32
    c: u32
}

private struct MaterialEntry
{
    name:             String
    index:            u32
    maps:             Array!{MaterialMap}
    hasEmissiveColor: bool
    hasRoughness:     bool     // Whether `Pr` gives the roughness, over the one a shininess implies.
}

private struct Builder
{
    scene:            Scene
    mesh:             Mesh
    primitive:        Primitive
    texCoords:        Array!{Vector2}
    materials:        Array!{MaterialEntry}
    currentMaterial:  u32 = NoMaterial
    hasTexCoords:     bool
    hasSourceNormals: bool
    missingNormals:   bool
    outputVertices:   u64
    outputIndices:    u64
    loadedBytes:      u64
    options:          ImportOptions
}

private impl MaterialEntry
{
    mtd setMap(map: #move MaterialMap)
    {
        for ref current in .maps where current.slot == map.slot and
                                       current.height == map.height and
                                       current.metalness == map.metalness
        {
            deref current = #move map
            return
        }

        .maps.add(#move map)
    }

    // Returns the metalness map or the roughness map, or null.
    mtd const scalarMap(metalness: bool)->maybe *const MaterialMap
    {
        for map in .maps where map.slot == .MetallicRoughness and map.metalness == metalness
        {
            return map
        }

        return null
    }
}

private impl Builder
{
    // Resolve only the maps used by primitives with texture coordinates.
    mtd loadMaps(baseDirectory: string)
    {
        var textured:   Array!{bool}
        var untextured: Array!{bool}
        textured.resize(.materials.count)
        untextured.resize(.materials.count)
        for primitive in .mesh.primitives where primitive.material != NoMaterial
        {
            if not primitive.texCoords().count
            {
                untextured[primitive.material] = true
            }
            else
            {
                textured[primitive.material] = true
            }
        }

        var mappedIndices: Array!{u32}
        mappedIndices.resize(.materials.count)
        var images: MapImages
        images.options     = .options
        images.loadedBytes = .loadedBytes
        for entry, index in .materials
        {
            mappedIndices[index] = cast(u32, index)
            if not textured[index] or Swag.isCancelled()
            {
                continue
            }

            var material = .scene.materials[index]
            for map in entry.maps where not map.height and map.slot != .MetallicRoughness
            {
                let texture = images.load(ref .scene, baseDirectory, map)
                if texture.isPresent()
                {
                    material.setTexture(map.slot, texture)
                    if map.slot == .Normal
                    {
                        material.normalScale = map.normalScale
                    }
                    else if map.slot == .Opacity
                    {
                        material.alphaMode = .Blend
                    }
                    else if map.slot == .Emissive and not entry.hasEmissiveColor
                    {
                        material.emissive = {1, 1, 1}
                    }
                    else if map.slot == .SheenColor and material.sheen.color == Vector3{}
                    {
                        material.sheen = {{1, 1, 1}, DefaultSheenRoughness}
                    }
                }
            }

            // A map multiplies its factor. A factor of zero would silence it, so it counts as absent.
            let packed = images.loadMetallicRoughness(ref .scene, baseDirectory, entry.scalarMap(true), entry.scalarMap(false))
            if packed.reference.isPresent()
            {
                material.setTexture(.MetallicRoughness, packed.reference)
                if packed.hasMetalness and material.metallic == 0
                {
                    material.metallic = 1
                }

                if packed.hasRoughness and (not entry.hasRoughness or material.roughness == 0)
                {
                    material.roughness = 1
                }
            }

            if not material.textures[cast(u32, TextureSlot.Normal)].isPresent()
            {
                for map in entry.maps where map.height
                {
                    let texture = images.load(ref .scene, baseDirectory, map)
                    if texture.isPresent()
                    {
                        material.setTexture(.Normal, texture)
                        material.normalScale = map.normalScale
                    }
                }
            }

            if not material.textureMask()
            {
                continue
            }

            if untextured[index]
            {
                // Faces without UVs keep the original scalar material.
                mappedIndices[index] = cast(u32, .scene.materials.count)
                .scene.materials.add(#move material)
            }
            else
            {
                .scene.materials[index] = #move material
            }
        }

        for ref primitive in .mesh.primitives where primitive.material != NoMaterial and primitive.texCoords().count
        {
            primitive.material = mappedIndices[primitive.material]
        }
    }
}

private const MaxFaceVertices      = 256_u64
private const MaxMaterials         = 4096_u64
private const MaxMaterialNameBytes = 4096_u64

// MTL gives the strength of a sheen and no roughness for it.
private const DefaultSheenRoughness = 0.5_f32

private func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

private func unsupportedError(format: string, values: ...)->Errors.UnsupportedFormatError
    => Errors.UnsupportedFormatError{Errors.mkString(Format.toString(format, values))}

private func limitError(format: string, values: ...)->Errors.OverflowError
    => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}

private func isSpace(value: u8)->bool => value == ' ' or value == '\t' or value == '\r'

// Returns the next token and the byte after it. A comment ends the line.
func nextToken(line: string, offset: u64)->{value: string, next: u64}
{
    var start = offset
    while start < line.count and isSpace(line[start])
    {
        start += 1
    }

    if start == line.count or line[start] == '#'
    {
        return {"", line.count}
    }

    var end = start
    while end < line.count and not isSpace(line[end]) and line[end] != '#'
    {
        end += 1
    }

    return {line[start until end], end}
}

func lineRemainder(line: string, offset: u64)->string
{
    var end = offset
    while end < line.count and line[end] != '#'
    {
        end += 1
    }

    return Latin1.trim(line[offset until end])
}

private func parseFloat(token: string, lineNumber: u64, field: string)->f32 fail
{
    let parsed = catch StrConv.parseF32Invariant(token) as e
    {
        fail invalidError("OBJ line % has an invalid % value \"%\": %", lineNumber, field, token, Errors.message(e))
    }

    if parsed.eat != token.count or parsed.ovf or not Math.isFinite(parsed.value)
    {
        fail invalidError("OBJ line % has an invalid % value \"%\"", lineNumber, field, token)
    }

    return parsed.value
}

private func readFloat(line: string, offset: *u64, lineNumber: u64, field: string)->f32 fail
{
    let token = nextToken(line, deref offset)
    if token.value.count == 0
    {
        fail invalidError("OBJ line % is missing %", lineNumber, field)
    }

    deref offset = token.next
    return try parseFloat(token.value, lineNumber, field)
}

private func parseSignedIndex(token: string, lineNumber: u64)->s64 fail
{
    return catch StrConv.toS64(token) as e
    {
        fail invalidError("OBJ line % has an invalid face index \"%\": %", lineNumber, token, Errors.message(e))
    }
}

private func resolveIndex(token: string, count: u64, lineNumber: u64, kind: string)->u32 fail
{
    let index = try parseSignedIndex(token, lineNumber)
    if index == 0
    {
        fail invalidError("OBJ line % uses zero as a % index", lineNumber, kind)
    }

    let resolved = index > 0 ? index - 1 : cast(s64, count) + index
    if resolved < 0 or cast(u64, resolved) >= count
    {
        fail invalidError("OBJ line % has a % index outside the % values already read", lineNumber, kind, count)
    }

    return cast(u32, resolved)
}

private func parseCorner(token: string, positions, texCoords, normals: u64, lineNumber: u64)->Corner fail
{
    var firstSlash  = Swag.U64.Max
    var secondSlash = Swag.U64.Max
    for index in token.count where token[index] == '/'
    {
        if firstSlash == Swag.U64.Max
        {
            firstSlash = index
        }
        else if secondSlash == Swag.U64.Max
        {
            secondSlash = index
        }
        else
        {
            fail invalidError("OBJ line % has a face corner with too many separators", lineNumber)
        }
    }

    if firstSlash == Swag.U64.Max
    {
        return {try resolveIndex(token, positions, lineNumber, "vertex")}
    }

    let positionToken = token[until firstSlash]
    if positionToken.count == 0
    {
        fail invalidError("OBJ line % has a face corner without a vertex index", lineNumber)
    }

    if secondSlash == Swag.U64.Max
    {
        let texCoordToken = token[firstSlash + 1 to]
        if texCoordToken.count == 0
        {
            fail invalidError("OBJ line % has a face corner without a texture index", lineNumber)
        }

        return {try resolveIndex(positionToken, positions, lineNumber, "vertex"),
                try resolveIndex(texCoordToken, texCoords, lineNumber, "texture")}
    }

    let texCoordToken = token[firstSlash + 1 until secondSlash]
    let normalToken   = token[secondSlash + 1 to]
    if normalToken.count == 0
    {
        fail invalidError("OBJ line % has a face corner without a normal index", lineNumber)
    }

    return {try resolveIndex(positionToken, positions, lineNumber, "vertex"),
            texCoordToken.count == 0 ? Swag.U32.Max : try resolveIndex(texCoordToken, texCoords, lineNumber, "texture"),
            try resolveIndex(normalToken, normals, lineNumber, "normal")}
}

private func cross2(a, b, c: Vector2)->f32
    => (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)

private func project(position: Vector3, axis: u32)->Vector2
{
    switch axis
    {
    case 0:  return {position.y, position.z}
    case 1:  return {position.x, position.z}
    default: return {position.x, position.y}
    }
}

// Ear clipping keeps concave OBJ polygons intact and rejects self-intersecting or degenerate faces.
private func triangulate(face: [..] const Corner, positions: [..] const Vector3, lineNumber: u64)->Array!{Triangle} fail
{
    var result: Array!{Triangle}
    if face.count < 3
    {
        fail invalidError("OBJ line % has a face with fewer than three corners", lineNumber)
    }

    var normal: Vector3
    var low  = positions[face[0].position]
    var high = low
    for index in face.count
    {
        let current = positions[face[index].position]
        let next    = positions[face[(index + 1) % face.count].position]
        normal.x += (current.y - next.y) * (current.z + next.z)
        normal.y += (current.z - next.z) * (current.x + next.x)
        normal.z += (current.x - next.x) * (current.y + next.y)
        low.x    = Math.min(low.x, current.x)
        low.y    = Math.min(low.y, current.y)
        low.z    = Math.min(low.z, current.z)
        high.x   = Math.max(high.x, current.x)
        high.y   = Math.max(high.y, current.y)
        high.z   = Math.max(high.z, current.z)
    }

    let normalSize = Vector3{Math.abs(normal.x), Math.abs(normal.y), Math.abs(normal.z)}
    let axis       = normalSize.x >= normalSize.y and normalSize.x >= normalSize.z ? 0_u32 :
                     normalSize.y >= normalSize.z ? 1_u32 : 2_u32
    var points: Array!{Vector2}
    for corner in face
    {
        points.add(project(positions[corner.position], axis))
    }

    var area: f32
    for index in points.count
    {
        let current = points[index]
        let next    = points[(index + 1) % points.count]
        area += current.x * next.y - next.x * current.y
    }

    let extent = Math.max(high.x - low.x, Math.max(high.y - low.y, high.z - low.z))
    if not Math.isFinite(extent) or not Math.isFinite(area)
    {
        fail invalidError("OBJ line % polygon overflows the supported coordinate range", lineNumber)
    }

    let epsilon = Math.max(extent * extent * 0.0000001_f32, 0.00000000000000000001_f32)
    if not Math.isFinite(epsilon)
    {
        fail invalidError("OBJ line % polygon overflows the supported coordinate range", lineNumber)
    }

    if Math.abs(area) <= epsilon
    {
        fail invalidError("OBJ line % has a degenerate polygon", lineNumber)
    }

    let winding = area > 0 ? 1_f32 : -1_f32
    var active: Array!{u32}
    for index in face.count
    {
        active.add(cast(u32, index))
    }

    while active.count > 3
    {
        var foundEar: bool
        for currentSlot in active.count
        {
            let previousSlot = (currentSlot + active.count - 1) % active.count
            let nextSlot     = (currentSlot + 1) % active.count
            let previous     = active[previousSlot]
            let current      = active[currentSlot]
            let next         = active[nextSlot]
            if cross2(points[previous], points[current], points[next]) * winding <= epsilon
            {
                continue
            }

            var containsPoint: bool
            for otherSlot in active.count where otherSlot != previousSlot and otherSlot != currentSlot and otherSlot != nextSlot
            {
                let point = points[active[otherSlot]]
                if cross2(points[previous], points[current], point) * winding >= -epsilon and
                   cross2(points[current], points[next], point) * winding >= -epsilon and
                   cross2(points[next], points[previous], point) * winding >= -epsilon
                {
                    containsPoint = true
                    break
                }
            }

            if containsPoint
            {
                continue
            }

            result.add({previous, current, next})
            active.removeAt(currentSlot)
            foundEar = true
            break
        }

        if not foundEar
        {
            fail invalidError("OBJ line % has a polygon that cannot be triangulated", lineNumber)
        }
    }

    if cross2(points[active[0]], points[active[1]], points[active[2]]) * winding <= epsilon
    {
        fail invalidError("OBJ line % has a degenerate final triangle", lineNumber)
    }

    result.add({active[0], active[1], active[2]})
    return result
}

private func flushPrimitive(builder: *Builder)
{
    if builder.primitive.positions.isEmpty()
    {
        return
    }

    if builder.missingNormals
    {
        builder.primitive.normals.count = 0
    }

    if builder.hasTexCoords
    {
        builder.primitive.texCoordSets.add(#move builder.texCoords)
    }

    builder.primitive.material = builder.currentMaterial
    builder.mesh.primitives.add(#move builder.primitive)
    builder.primitive        = {material: builder.currentMaterial}
    builder.texCoords        = {}
    builder.hasTexCoords     = false
    builder.hasSourceNormals = false
    builder.missingNormals   = false
}

private func addMaterial(builder: *Builder, name: string)->u32 fail
{
    if name.count > MaxMaterialNameBytes
    {
        fail limitError("OBJ material name exceeds the limit of % bytes", MaxMaterialNameBytes)
    }

    if builder.materials.count >= MaxMaterials
    {
        fail limitError("OBJ exceeds the limit of % materials", MaxMaterials)
    }

    var material: Material
    material.name     = String.from(name)
    material.metallic = 0
    builder.scene.materials.add(#move material)
    builder.materials.add({String.from(name), cast(u32, builder.scene.materials.count - 1)})
    return cast(u32, builder.scene.materials.count - 1)
}

private func selectMaterial(builder: *Builder, name: string)->u32 fail
{
    for entry in builder.materials where entry.name == name
    {
        return entry.index
    }

    return try addMaterial(builder, name)
}

private func addFace(builder: *Builder, face: [..] const Corner, positions: [..] const Vector3, texCoords: [..] const Vector2, normals: [..] const Vector3, lineNumber: u64) fail
{
    if face.count < 3 or face.count > MaxFaceVertices
    {
        fail invalidError("OBJ line % has a face outside the supported range of 3 to % corners", lineNumber, MaxFaceVertices)
    }

    let newVertices = builder.outputVertices + face.count
    if newVertices < builder.outputVertices or
       newVertices > builder.options.maxVertices or
       newVertices > Swag.U32.Max
    {
        fail limitError("OBJ scene exceeds the limit of % output vertices", Math.min(builder.options.maxVertices, Swag.U32.Max))
    }

    let faceIndices = (face.count - 2) * 3
    let newIndices  = builder.outputIndices + faceIndices
    if newIndices < builder.outputIndices or newIndices > builder.options.maxIndices
    {
        fail limitError("OBJ scene exceeds the limit of % triangle indices", builder.options.maxIndices)
    }

    let triangles        = try triangulate(face, positions, lineNumber)
    var hasSourceNormals = true
    for corner in face where corner.normal == Swag.U32.Max
    {
        hasSourceNormals = false
        break
    }

    if not builder.primitive.positions.isEmpty() and builder.hasSourceNormals != hasSourceNormals
    {
        flushPrimitive(builder)
    }

    if builder.primitive.positions.isEmpty()
    {
        builder.hasSourceNormals = hasSourceNormals
    }

    let firstVertex = cast(u32, builder.primitive.positions.count)
    for corner in face
    {
        builder.primitive.positions.add(positions[corner.position])
        if corner.normal == Swag.U32.Max
        {
            builder.primitive.normals.add({})
            builder.missingNormals = true
        }
        else
        {
            let normal = normals[corner.normal]
            let scale  = Math.max(Math.abs(normal.x), Math.max(Math.abs(normal.y), Math.abs(normal.z)))
            if scale == 0 or not Math.isFinite(scale)
            {
                fail invalidError("OBJ line % uses a zero-length normal", lineNumber)
            }

            builder.primitive.normals.add(Vector3{normal.x / scale, normal.y / scale, normal.z / scale}.normalized())
        }

        if corner.texCoord == Swag.U32.Max
        {
            builder.texCoords.add({})
        }
        else
        {
            builder.texCoords.add(texCoords[corner.texCoord])
            builder.hasTexCoords = true
        }
    }

    for triangle in triangles
    {
        builder.primitive.indices.add(firstVertex + triangle.a)
        builder.primitive.indices.add(firstVertex + triangle.b)
        builder.primitive.indices.add(firstVertex + triangle.c)
    }

    builder.outputVertices = newVertices
    builder.outputIndices  = newIndices
}

internal func isLocalFile(path: string, allowParent = false)->bool
{
    if path.count == 0 or path[0] == '/' or path[0] == '\\'
    {
        return false
    }

    var segmentStart = 0_u64
    for index in path.count + 1
    {
        let atEnd = index == path.count
        if not atEnd and path[index] == ':'
        {
            return false
        }

        if atEnd or path[index] == '/' or path[index] == '\\'
        {
            if not allowParent and path[segmentStart until index] == ".."
            {
                return false
            }

            segmentStart = index + 1
        }
    }

    return Path.isValidPathName(path)
}

private func materialPath(uri: string, baseDirectory: maybe string)->String fail
{
    if not isLocalFile(uri)
    {
        fail unsupportedError("OBJ material library \"%\" is not a file next to the document", uri)
    }

    if not baseDirectory
    {
        fail unsupportedError("OBJ material library \"%\" has no document directory", uri)
    }

    return Path.combine(baseDirectory, uri)
}

private func parseMaterialLibrary(builder: *Builder, bytes: [..] const u8, path, relativeDirectory: string) fail
{
    if not Utf8.isValid(bytes)
    {
        fail invalidError("MTL file \"%\" is not valid UTF-8", path)
    }

    var offset = 0_u64
    if bytes.count >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
    {
        offset = 3
    }

    var lineNumber = 1_u64
    var currentMaterial: u32 = Swag.U32.Max
    while offset < bytes.count
    {
        var end = offset
        while end < bytes.count and bytes[end] != '\n'
        {
            end += 1
        }

        var lineEnd = end
        if lineEnd > offset and bytes[lineEnd - 1] == '\r'
        {
            lineEnd -= 1
        }

        let line      = cast(string, bytes[offset until lineEnd])
        let directive = nextToken(line, 0)
        var cursor    = directive.next
        switch directive.value
        {
        case "newmtl":
            let name = String.from(lineRemainder(line, cursor))
            if name.isEmpty()
            {
                fail invalidError("MTL file \"%\" line % has an empty material name", path, lineNumber)
            }

            currentMaterial = try addMaterial(builder, name)

        case "Kd", "Ks", "Ke":
            if currentMaterial == Swag.U32.Max
            {
                fail invalidError("MTL file \"%\" line % defines a color before newmtl", path, lineNumber)
            }

            let red      = try readFloat(line, ref cursor, lineNumber, directive.value)
            let green    = try readFloat(line, ref cursor, lineNumber, directive.value)
            let blue     = try readFloat(line, ref cursor, lineNumber, directive.value)
            let material = ref builder.scene.materials[currentMaterial]
            if directive.value == "Kd"
            {
                material.baseColor.x = red
                material.baseColor.y = green
                material.baseColor.z = blue
            }
            else if directive.value == "Ks"
            {
                material.specular.color = {red, green, blue}
            }
            else
            {
                material.emissive = {red, green, blue}
                builder.materials[currentMaterial].hasEmissiveColor = true
            }

        case "Ns", "Ni", "d", "Tr":
            if currentMaterial == Swag.U32.Max
            {
                fail invalidError("MTL file \"%\" line % defines a value before newmtl", path, lineNumber)
            }

            let value    = try readFloat(line, ref cursor, lineNumber, directive.value)
            let material = ref builder.scene.materials[currentMaterial]
            switch directive.value
            {
            case "Ns":
                if value < 0
                {
                    fail invalidError("MTL file \"%\" line % has a negative shininess", path, lineNumber)
                }

                if not builder.materials[currentMaterial].hasRoughness
                {
                    material.roughness = Math.sqrt(2 / (value + 2))
                }

            case "Ni":
                if value <= 0
                {
                    fail invalidError("MTL file \"%\" line % has a non-positive index of refraction", path, lineNumber)
                }

                material.ior = value

            case "d":
                material.baseColor.w = Math.clamp(value, 0, 1)
                if material.baseColor.w < 1
                {
                    material.alphaMode = .Blend
                }

            default:
                material.baseColor.w = 1 - Math.clamp(value, 0, 1)
                if material.baseColor.w < 1
                {
                    material.alphaMode = .Blend
                }
            }

        case "Pr", "Pm", "Ps", "Pc", "Pcr", "aniso", "anisor":
            if currentMaterial == Swag.U32.Max
            {
                fail invalidError("MTL file \"%\" line % defines a value before newmtl", path, lineNumber)
            }

            let value    = try readFloat(line, ref cursor, lineNumber, directive.value)
            let share    = Math.clamp(value, 0, 1)
            let material = ref builder.scene.materials[currentMaterial]
            switch directive.value
            {
            case "Pr":
                material.roughness = share
                builder.materials[currentMaterial].hasRoughness = true

            case "Pm":
                material.metallic = share

            case "Ps":
                material.sheen = {{share, share, share}, share > 0 ? DefaultSheenRoughness : 0}

            case "Pc":
                material.clearcoat.factor = share

            case "Pcr":
                material.clearcoat.roughness = share

            case "aniso":
                material.anisotropy.strength = share

            // The direction turns once from 0 to 1.
            default:
                material.anisotropy.rotation = Angle.fromDegrees(value * 360)
            }

        case "map_Kd", "map_Ks", "map_Ke", "map_d", "map_Pr", "map_Pm",
             "map_Ps", "norm", "map_Kn", "bump", "map_bump", "map_Bump":
            if currentMaterial != Swag.U32.Max
            {
                var map = MaterialMap.parse(directive.value, line, cursor, relativeDirectory)
                if not map.path.isEmpty()
                {
                    builder.materials[currentMaterial].setMap(#move map)
                }
            }

        default:
            break
        }

        if end == bytes.count
        {
            break
        }

        offset     = end + 1
        lineNumber += 1
    }
}

private func loadMaterialLibraries(builder: *Builder, bytes: [..] const u8, baseDirectory: maybe string) fail
{
    var offset = 0_u64
    if bytes.count >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
    {
        offset = 3
    }

    var lineNumber = 1_u64
    while offset < bytes.count
    {
        var end = offset
        while end < bytes.count and bytes[end] != '\n'
        {
            end += 1
        }

        var lineEnd = end
        if lineEnd > offset and bytes[lineEnd - 1] == '\r'
        {
            lineEnd -= 1
        }

        let line      = cast(string, bytes[offset until lineEnd])
        let directive = nextToken(line, 0)
        if directive.value == "mtllib"
        {
            var cursor = directive.next
            var token  = nextToken(line, cursor)
            if token.value.count == 0
            {
                fail invalidError("OBJ line % has an empty material library declaration", lineNumber)
            }

            while token.value.count > 0
            {
                var libraryName = String.from(token.value)
                libraryName.replace('\\', "/")
                let path      = try materialPath(libraryName, baseDirectory)
                let remaining = builder.options.maxInputBytes - builder.loadedBytes
                let library   = catch File.readAllBytes(path, remaining) as e
                {
                    fail invalidError("OBJ material library \"%\" could not be read: %", token.value, Errors.message(e))
                }

                builder.loadedBytes += library.count
                if builder.loadedBytes > builder.options.maxInputBytes
                {
                    fail limitError("OBJ input exceeds the limit of % bytes", builder.options.maxInputBytes)
                }

                try parseMaterialLibrary(builder, library.toSlice(), path, Path.directoryName(libraryName) orelse "")
                cursor = token.next
                token  = nextToken(line, cursor)
            }
        }

        if end == bytes.count
        {
            break
        }

        offset     = end + 1
        lineNumber += 1
    }
}

// Lines of an OBJ document read between two checks for cancellation.
private const CancellationLines = 4096_u64

private func parse(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
{
    if bytes.count > options.maxInputBytes
    {
        fail limitError("OBJ input exceeds the limit of % bytes", options.maxInputBytes)
    }

    if not Utf8.isValid(bytes)
    {
        fail invalidError("OBJ document is not valid UTF-8")
    }

    with var builder: Builder
    {
        .options     = options
        .loadedBytes = bytes.count
    }

    try loadMaterialLibraries(ref builder, bytes, baseDirectory)

    var positions: Array!{Vector3}
    var texCoords: Array!{Vector2}
    var normals:   Array!{Vector3}
    var offset = 0_u64
    if bytes.count >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
    {
        offset = 3
    }

    var lineNumber = 1_u64
    while offset < bytes.count
    {
        var end = offset
        while end < bytes.count and bytes[end] != '\n'
        {
            end += 1
        }

        var lineEnd = end
        if lineEnd > offset and bytes[lineEnd - 1] == '\r'
        {
            lineEnd -= 1
        }

        let line      = cast(string, bytes[offset until lineEnd])
        let directive = nextToken(line, 0)
        var cursor    = directive.next
        switch directive.value
        {
        case "v":
            if positions.count >= options.maxVertices or positions.count >= Swag.U32.Max
            {
                fail limitError("OBJ source exceeds the limit of % vertices", Math.min(options.maxVertices, Swag.U32.Max))
            }

            positions.add({try readFloat(line, ref cursor, lineNumber, "vertex X"),
                           try readFloat(line, ref cursor, lineNumber, "vertex Y"),
                           try readFloat(line, ref cursor, lineNumber, "vertex Z")})

        case "vt":
            if texCoords.count >= options.maxVertices
            {
                fail limitError("OBJ source exceeds the limit of % texture coordinates", options.maxVertices)
            }

            let u    = try readFloat(line, ref cursor, lineNumber, "texture U")
            let next = nextToken(line, cursor)
            let v    = next.value.count == 0 ? 0_f32 : try parseFloat(next.value, lineNumber, "texture V")

            // OBJ measures V from the bottom. Prism's texture coordinates start at the top.
            texCoords.add({u, 1 - v})

        case "vn":
            if normals.count >= options.maxVertices
            {
                fail limitError("OBJ source exceeds the limit of % normals", options.maxVertices)
            }

            normals.add({try readFloat(line, ref cursor, lineNumber, "normal X"),
                         try readFloat(line, ref cursor, lineNumber, "normal Y"),
                         try readFloat(line, ref cursor, lineNumber, "normal Z")})

        case "f":
            var face: Array!{Corner}
            var token = nextToken(line, cursor)
            while token.value.count > 0
            {
                if face.count >= MaxFaceVertices
                {
                    fail limitError("OBJ line % exceeds the limit of % face corners", lineNumber, MaxFaceVertices)
                }

                let newFaceCount = face.count + 1
                if builder.outputVertices + newFaceCount > options.maxVertices
                {
                    fail limitError("OBJ scene exceeds the limit of % output vertices", options.maxVertices)
                }

                if newFaceCount >= 3 and builder.outputIndices + (newFaceCount - 2) * 3 > options.maxIndices
                {
                    fail limitError("OBJ scene exceeds the limit of % triangle indices", options.maxIndices)
                }

                face.add(try parseCorner(token.value, positions.count, texCoords.count, normals.count, lineNumber))
                cursor = token.next
                token  = nextToken(line, cursor)
            }

            try addFace(ref builder, face.toSlice(), positions.toSlice(), texCoords.toSlice(), normals.toSlice(), lineNumber)

        case "usemtl":
            let name = lineRemainder(line, cursor)
            if name.count == 0
            {
                fail invalidError("OBJ line % has an empty material name", lineNumber)
            }

            flushPrimitive(ref builder)
            builder.currentMaterial = try selectMaterial(ref builder, name)

        case "p", "l":

            // A scene draws triangles: points and lines are skipped.
            builder.scene.skippedPrimitives += 1

        default:

            // Object/group names, smoothing groups, and other display-only directives do not
            // change the indexed triangle data this importer publishes.
            break
        }

        if end == bytes.count
        {
            break
        }

        offset     = end + 1
        lineNumber += 1
        if lineNumber % CancellationLines == 0
        {
            try checkImportCancellation("OBJ")
        }
    }

    flushPrimitive(ref builder)
    if builder.mesh.primitives.isEmpty()
    {
        fail invalidError("OBJ document contains no triangle faces")
    }

    if options.maxNodes == 0
    {
        fail limitError("OBJ scene exceeds the limit of % nodes", options.maxNodes)
    }

    try checkImportCancellation("OBJ")
    if baseDirectory
    {
        for entry in builder.materials where not entry.maps.isEmpty()
        {
            builder.loadMaps(baseDirectory)
            break
        }

        // Loading the maps stops early when cancelled, leaving the materials incomplete.
        try checkImportCancellation("OBJ")
    }

    builder.scene.meshes.add(#move builder.mesh)
    builder.scene.nodes.add(Node{mesh: 0})
    builder.scene.roots.add(0)
    var readsTangents = not builder.scene.textures.isEmpty()
    for material in builder.scene.materials where material.readsTangentFrame()
    {
        readsTangents = true
        break
    }

    if readsTangents
    {
        builder.scene.generateTangents()
        var vertices = 0_u64
        for primitive in builder.scene.meshes[0].primitives
        {
            vertices += primitive.positions.count
        }

        if vertices > options.maxVertices
        {
            fail limitError("OBJ tangents exceed the limit of % output vertices", options.maxVertices)
        }
    }

    return #move builder.scene
}

// Imports Wavefront OBJ geometry and its MTL materials.
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"Wavefront OBJ", ".obj"}

    // Text OBJ has no reliable byte signature; the registry selects it by extension.
    mtd impl matches(_: [..] const u8)->bool => false

    mtd impl load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
        => try parse(bytes, baseDirectory, options)
}
