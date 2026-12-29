#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

const MaximumMeshElements = 8_000_000_u32
private const EditorVersionUsesMeshDescription = 28_s32
private const PackageVersionCountedMeshNames   = 1018_u32
private const AttributeWidths                  = [16_u64, 12, 8, 4, 4, 1, 0, 80]

private struct MeshDescription
{
    positions: Array!{Vector3}
    normals:   Array!{Vector3}
    colors:    Array!{Vector4}
    uv:        Array!{Array!{Vector2}}
    vertices:  Array!{u32}
    triangles: Array!{u32}
    groups:    Array!{u32}
    slotNames: Array!{String}
    repeatedSlotNames: u32
    active:    Array!{u8}
    polygons:  Array!{u32}
}

struct StaticMaterialSlot
{
    name:      String
    imported:  String
    reference: s32
}

enum MeshGeometry
{
    Editor
    OriginalFbx
    Collision
    ReferencePose
}

struct ImportedMesh
{
    mesh:           Prism.Mesh
    slots:          Array!{u32}
    materials:      Array!{StaticMaterialSlot}
    lightmapUv:     s32 = -1
    geometry:       MeshGeometry
    geometryReason: String
}

private struct MeshPart
{
    primitive: Prism.Primitive
    vertices:  HashTable!{u32, u32}
}

func readMesh(package: *const Package, objectIndex: u64)->ImportedMesh fail
{
    let object = package.exports[objectIndex]
    if package.className(object) == "SkeletalMesh"
    {
        return try readSkeletalMesh(package, object)
    }

    catch
    {
        return try readPackageMesh(package, objectIndex)
    } as error
    {
        if error is UnsupportedFormatError
        {
            try checkCancellation()
            let reason = String.from(Errors.message(error))
            if not package.path.isEmpty()
            {
                catch
                {
                    var recovered = try readMeshSource(package, object)
                    recovered.geometryReason = reason
                    return #move recovered
                }
                {
                    try checkCancellation()
                }
            }

            catch
            {
                var recovered = try readMeshCollision(package, objectIndex)
                recovered.geometryReason = reason
                return #move recovered
            }
            {
                try checkCancellation()
            }
        }

        fail error
    }
}

private func readPackageMesh(package: *const Package, objectIndex: u64)->ImportedMesh fail
{
    let source = package.exports[objectIndex]
    if package.version == 0
    {
        var settings = LightmapLayoutSettings{coordinate: -1}
        if package.renderingVersion == RenderingVersion426
        {
            catch
            {
                settings = try readLightmapLayoutSettings(package, source)
            }
            {
                // Keep the geometry usable when optional lighting metadata is malformed.
            }
        }

        let generated   = settings.generate and settings.coordinate >= 0 and settings.coordinate <= 3
        var description = try readLegacyMesh(package, source, generated)
        let lightmapUv  = description.prepareLightmapUv(settings)
        var imported    = try description.toMesh(package.name(source.nameIndex), try readStaticMaterialSlots(package, source))
        imported.lightmapUv = lightmapUv
        return #move imported
    }

    // A Nanite asset may retain a separate high resolution editor source.
    // Prefer it, but a missing virtualized payload must not hide a usable LOD.
    var reason: String
    for high in [true, false]
    {
        for payload in package.exports where payload.outer == cast(s32, objectIndex + 1) and
                                             package.className(payload) == "StaticMeshDescriptionBulkData" and
                                             (package.name(payload.nameIndex) == "HiResMeshDescription") == high
        {
            try checkCancellation()
            catch
            {
                var reader = try package.objectData(payload)
                try package.skipObjectProperties(ref reader)
                let bytes = try readEditorPayload(package, ref reader, 512 * 1024 * 1024_u64, allowEmpty: high)
                if bytes.isEmpty()
                {
                    // A reserved high-resolution editor export represents no separate source.
                    continue
                }

                var description = try readMeshDescription(bytes.toSlice(), package.version)
                var imported = try description.toMesh(package.name(source.nameIndex), try readStaticMaterialSlots(package, source))
                imported.geometryReason = #move reason
                return #move imported
            } as error
            {
                try checkCancellation()
                if reason.isEmpty()
                {
                    reason = String.from(Errors.message(error))
                }
            }
        }
    }

    if not reason.isEmpty()
    {
        fail UnsupportedFormatError{Errors.mkString(reason)}
    }

    fail UnsupportedFormatError{"This Unreal static mesh has no local editor mesh description."}
}

private func readMeshDescription(bytes: [..] const u8, version: u32)->MeshDescription fail
{
    if version >= PackageVersionCountedMeshNames
    {
        catch
        {
            return try decodeMeshDescription(bytes, countedNames: true)
        }
        {
            // A re-saved package can retain a bulk payload from an earlier editor.
            try checkCancellation()
        }
    }

    return try decodeMeshDescription(bytes)
}

private func decodeMeshDescription(bytes: [..] const u8, countedNames = false)->MeshDescription fail
{
    var result: MeshDescription
    var reader   = Archive{bytes: bytes}
    let elements = try reader.count(32)
    for _ in elements
    {
        let element  = try reader.text()
        let channels = try reader.count(32)
        for channel in channels
        {
            let count = try reader.count(MaximumMeshElements)
            let bits  = try reader.read(((cast(u64, count) + 31) / 32) * 4)
            let holes = try reader.count(count)
            if channel == 0 and element == "Triangles" and holes
            {
                result.active.add(bits)
            }

            try result.readAttributes(ref reader, channel == 0 ? element.toString() : "", modern: true, countedNames: countedNames)
        }
    }

    if reader.offset != bytes.count
    {
        fail UnsupportedFormatError{"The Unreal mesh description has an unsupported layout."}
    }

    return #move result
}

private impl MeshDescription
{
    mtd prepareLightmapUv(settings: LightmapLayoutSettings)->s32
    {
        let coordinate = settings.coordinate
        if coordinate < 0 or coordinate > 3
        {
            return -1
        }

        let channel  = cast(u32, coordinate)
        let channels = cast(u32, .uv.count)
        if not settings.generate or settings.destination < 0
        {
            return channel < channels ? coordinate : -1
        }

        // The editor appends a missing destination channel after the source channels.
        let destination = Math.min(cast(u32, settings.destination), channels)
        if destination != channel
        {
            return channel < channels ? coordinate : -1
        }

        if not channels or settings.source < 0
        {
            return -1
        }

        let source = cast(u32, settings.source) < channels ? cast(u32, settings.source) : 0
        let layout = singleChartTriangleOrder(.triangles.toSlice(), .polygons.toSlice())
        var packed = repackSingleLightmapChart({
            positions: .positions.toSlice(), vertices: .vertices.toSlice(),
            triangles: layout.toSlice(), coordinates: .uv[source].toSlice()},
                                               settings)
        if packed.isEmpty()
        {
            if settings.lods != 1 or settings.savedDensity <= 0
            {
                return -1
            }

            let ordered = lightmapPolygonTriangles(.triangles.toSlice(), .polygons.toSlice())
            var input   = LightmapChartInput{positions: .positions.toSlice(), vertices: .vertices.toSlice(), triangles: ordered.toSlice(),
                                             coordinates: .uv[source].toSlice()}
            packed = repackLightmapIslands(input, .normals.toSlice(), settings)
            input.triangles = .triangles.toSlice()
            if not verifyLightmapDensity(input, .groups.toSlice(), packed.toSlice(), settings)
            {
                return -1
            }
        }

        if packed.isEmpty()
        {
            return -1
        }

        if channel == channels
        {
            .uv.add(#move packed)
        }
        else
        {
            .uv[channel] = #move packed
        }

        return coordinate
    }

    mtd readAttributes(reader: *Archive, element: string, modern: bool, countedNames = false) fail
    {
        discard try reader.count(MaximumMeshElements)     // Owning element count.
        let attributes = try reader.count(256)
        for _ in attributes
        {
            let name   = try reader.text()
            let kind   = try reader.count(7)
            let extent = modern ? try reader.count(64) : 1
            if extent == 0
            {
                fail UnsupportedFormatError{"Variable-length Unreal mesh attributes are unsupported."}
            }

            discard try reader.count(MaximumMeshElements)
            let channels = try reader.count(64)
            for channel in channels
            {
                if modern and (try reader.count(64)) != extent
                {
                    fail InvalidFormatError{"Unreal mesh attribute extent does not match its channels."}
                }

                if kind == 6
                {
                    let materialNames = channel == 0 and element == "PolygonGroups" and name == "ImportedMaterialSlotName"
                    let strings = try reader.count(MaximumMeshElements)
                    // New payloads store a separate serialized count and can represent a uniform array once.
                    let stored = countedNames ? try reader.count(strings) : strings
                    for _ in stored
                    {
                        var text = try reader.text()
                        if materialNames
                        {
                            .slotNames.add(#move text)
                        }
                    }

                    if materialNames and stored == 1 and strings > 1
                    {
                        .repeatedSlotNames = strings
                    }

                    continue
                }

                let stride = try reader.count(128)
                let size   = try reader.count(MaximumMeshElements * 3)
                if stride != AttributeWidths[kind]
                {
                    fail InvalidFormatError{"Invalid Unreal mesh attribute stride."}
                }

                var source = Archive{bytes: try reader.read(cast(u64, stride) * size)}
                if element == "VertexInstances" and
                   name == "TextureCoordinate" and
                   kind == 2 and
                   extent == 1
                {
                    var coordinates: Array!{Vector2}
                    coordinates.reserve(size)
                    for _ in size
                    {
                        let u = try source.float32()
                        let v = try source.float32()
                        if not Math.isFinite(u) or not Math.isFinite(v)
                        {
                            fail InvalidFormatError{"An Unreal mesh has non-finite texture coordinates."}
                        }

                        coordinates.add({u, v})
                    }

                    .uv.add(#move coordinates)
                }
                else if channel == 0
                {
                    if element == "Vertices" and
                       (name == "Position " or name == "Position") and
                       kind == 1 and
                       extent == 1
                    {
                        for _ in size
                        {
                            .positions.add(try readMeshVector(ref source))
                        }
                    }
                    else if element == "VertexInstances" and name == "Normal" and kind == 1 and extent == 1
                    {
                        for _ in size
                        {
                            .normals.add(try readMeshVector(ref source))
                        }
                    }
                    else if element == "VertexInstances" and name == "Color" and kind == 0 and extent == 1
                    {
                        for i in size
                        {
                            let color = Vector4{try source.float32(), try source.float32(), try source.float32(), try source.float32()}
                            if not Math.isFinite(color.x) or
                               not Math.isFinite(color.y) or
                               not Math.isFinite(color.z) or
                               not Math.isFinite(color.w)
                            {
                                fail InvalidFormatError{"An Unreal mesh has a non-finite vertex attribute."}
                            }

                            if .colors.isEmpty()
                            {
                                if color == (Vector4{1, 1, 1, 1})
                                {
                                    continue
                                }

                                .colors.reserve(size)
                                .colors.resize(i)
                                for ref prior in .colors
                                {
                                    deref prior = {1, 1, 1, 1}
                                }
                            }

                            .colors.add(color)
                        }
                    }
                    else if element == "VertexInstances" and
                            name == "VertexIndex" and
                            kind == 4 and
                            extent == 1
                    {
                        for _ in size
                        {
                            .vertices.add(try source.number!{u32}())
                        }
                    }
                    else if element == "Triangles" and
                            name == "VertexInstanceIndex" and
                            kind == 4 and
                            extent == 3
                    {
                        for _ in size
                        {
                            .triangles.add(try source.number!{u32}())
                        }
                    }
                    else if element == "Triangles" and
                            name == "PolygonGroupIndex" and
                            kind == 4 and
                            extent == 1
                    {
                        for _ in size
                        {
                            .groups.add(try source.number!{u32}())
                        }
                    }
                }
            }

            if kind == 6
            {
                discard try reader.text()     // Default name.
            }
            else
            {
                try reader.skip(kind == 5 ? 4 : AttributeWidths[kind])
            }

            try reader.skip(4)     // Attribute flags.
        }
    }

    mtd const toMesh(name: string, materials: #move Array!{StaticMaterialSlot})->ImportedMesh fail
    {
        let count = .triangles.count / 3
        if .vertices.isEmpty() or
           .positions.isEmpty() or
           not count or
           .triangles.count % 3 or
           (not .normals.isEmpty() and .normals.count != .vertices.count) or
           (not .colors.isEmpty() and .colors.count != .vertices.count) or
           (not .groups.isEmpty() and .groups.count != count)
        {
            fail InvalidFormatError{"Incomplete Unreal static mesh geometry."}
        }

        for coordinates in .uv where coordinates.count != .vertices.count
        {
            fail InvalidFormatError{"Incomplete Unreal static mesh texture coordinates."}
        }

        var parts:   Array!{MeshPart}
        var indices: HashTable!{u32, u32}
        var result:  ImportedMesh
        result.mesh.name = String.from(name)
        result.materials = #move materials
        for triangle in count
        {
            if triangle % 16384 == 0
            {
                try checkCancellation()
            }

            if not .active.isEmpty()
            {
                let byte = triangle / 8
                if byte >= .active.count or not (.active[byte] & (1_u8 << (triangle % 8)))
                {
                    continue
                }
            }

            let group = .groups.isEmpty() ? 0_u32 : .groups[triangle]
            let slot  = .materialSlot(group, result.materials.toSlice())
            if not indices.contains(slot)
            {
                if parts.count >= 4096
                {
                    fail InvalidFormatError{"The Unreal mesh has too many material groups."}
                }

                indices[slot] = cast(u32, parts.count)
                parts.add({})
                parts.backPtr().primitive.texCoordSets.resize(.uv.count)
                result.slots.add(slot)
            }

            let part = ref parts[indices[slot]]
            for index in .triangles.toSlice()[triangle * 3 until (triangle + 1) * 3]
            {
                if index >= .vertices.count or .vertices[index] >= .positions.count
                {
                    fail InvalidFormatError{"An Unreal triangle references an invalid vertex."}
                }

                if not part.vertices.contains(index)
                {
                    part.vertices[index] = cast(u32, part.primitive.positions.count)
                    part.primitive.positions.add(prismMeshVector(.positions[.vertices[index]], 0.01))
                    if not .normals.isEmpty()
                    {
                        part.primitive.normals.add(prismMeshVector(.normals[index], 1))
                    }

                    if not .colors.isEmpty()
                    {
                        part.primitive.colors.add(.colors[index])
                    }

                    for coordinates, channel in .uv
                    {
                        part.primitive.texCoordSets[channel].add(coordinates[index])
                    }
                }

                part.primitive.indices.add(part.vertices[index])
            }
        }

        if parts.isEmpty()
        {
            fail InvalidFormatError{"The Unreal static mesh has no drawable triangles."}
        }

        for ref part in parts
        {
            result.mesh.primitives.add(#move part.primitive)
        }

        return #move result
    }

    mtd const materialSlot(group: u32, slots: [..] const StaticMaterialSlot)->u32
    {
        if group < .slotNames.count or group < .repeatedSlotNames
        {
            let index = .repeatedSlotNames ? 0_u32 : group
            let name = .slotNames[index].toString()
            for ref slot, index in slots where not slot.imported.isEmpty() and slot.imported == name
            {
                return cast(u32, index)
            }

            for ref slot, index in slots where not slot.name.isEmpty() and slot.name == name
            {
                return cast(u32, index)
            }
        }

        return group
    }
}

func readStaticMaterialSlots(package: *const Package, object: ObjectExport)->Array!{StaticMaterialSlot} fail
{
    var result: #returntype
    var root = try package.objectData(object)
    try package.beginObjectProperties(ref root)
    var property = Property{}
    while try package.readProperty(ref root, ref property)
    {
        if package.name(property.nameIndex) != "StaticMaterials"
        {
            continue
        }

        var values = Archive{bytes: property.data}
        let count  = try package.beginStructArray(ref values, 4096)
        for _ in count
        {
            var slot: StaticMaterialSlot
            while try package.readProperty(ref values, ref property)
            {
                var value = Archive{bytes: property.data}
                switch package.name(property.nameIndex)
                {
                case "MaterialInterface":        slot.reference = try value.number!{s32}()
                case "MaterialSlotName":         slot.name = try package.readNumberedName(ref value)
                case "ImportedMaterialSlotName": slot.imported = try package.readNumberedName(ref value)
                default: break
                }
            }

            result.add(#move slot)
        }

        break
    }

    return #move result
}

func readMeshVector(reader: *Archive)->Vector3 fail
{
    let x = try reader.float32()
    let y = try reader.float32()
    let z = try reader.float32()
    if not Math.isFinite(x) or not Math.isFinite(y) or not Math.isFinite(z)
    {
        fail InvalidFormatError{"An Unreal mesh has a non-finite vertex attribute."}
    }

    return {x, y, z}
}

func prismMeshVector(value: Vector3, scale: f32)->Vector3
{
    // Unreal is Z-up in centimeters. Prism is Y-up and uses meters here.
    return {value.x * scale, value.z * scale, value.y * scale}
}

private func readLegacyMesh(package: *const Package, object: ObjectExport, lightmapLayout: bool)->MeshDescription fail
{
    var reader = try package.objectData(object)
    try package.skipObjectProperties(ref reader)
    try reader.skip(2)     // Strip flags.
    if try reader.number!{u32}()
    {
        fail UnsupportedFormatError{"The Unreal preview reads editor geometry from uncooked meshes."}
    }

    try reader.skip(8)     // Body setup and navigation collision.
    discard try reader.text()
    try reader.skip(20)     // Deprecated source CRC and lighting GUID.
    let sockets = try reader.count(16384)
    try reader.skip(cast(u64, sockets) * 4)
    let rawMesh = package.editorVersion >= 0 and package.editorVersion < EditorVersionUsesMeshDescription
    if not rawMesh and not (try reader.number!{u32}())
    {
        fail UnsupportedFormatError{"This legacy Unreal mesh has no LOD 0 source mesh."}
    }

    let bytes = try readLegacyPayload(package, ref reader, 512 * 1024 * 1024_u64)
    if rawMesh
    {
        return try readRawMesh(bytes.toSlice())
    }

    return try readLegacyDescription(bytes.toSlice(), lightmapLayout)
}

// The UE4 RawMesh stores triangle corners in order with separate position indices and vertex attributes.
private func readRawMesh(bytes: [..] const u8)->MeshDescription fail
{
    var reader = Archive{bytes: bytes}
    var result: MeshDescription
    if (try reader.number!{u32}()) != 1 or (try reader.number!{u32}()) != 0
    {
        fail UnsupportedFormatError{"Unsupported Unreal raw mesh version."}
    }

    let faces = try reader.count(MaximumMeshElements / 3)
    result.groups.reserve(faces)
    for _ in faces
    {
        result.groups.add(try reader.count(4095))
    }

    let smoothing = try reader.count(MaximumMeshElements / 3)
    try reader.skip(cast(u64, smoothing) * 4)     // Face smoothing masks.
    let positions = try reader.count(MaximumMeshElements)
    result.positions.reserve(positions)
    for _ in positions
    {
        result.positions.add(try readMeshVector(ref reader))
    }

    let corners = try reader.count(MaximumMeshElements)
    let triangles = corners / 3
    if not triangles or corners % 3 or not positions or
       (faces and triangles != faces) or (smoothing and triangles != smoothing)
    {
        fail InvalidFormatError{"Invalid Unreal raw mesh face or vertex count."}
    }

    result.vertices.reserve(corners)
    result.triangles.reserve(corners)
    for i in corners
    {
        result.vertices.add(try reader.count(positions - 1))
        result.triangles.add(i)
    }

    for _ in 2
    {
        try reader.skip(cast(u64, try rawMeshArrayCount(ref reader, corners)) * 12)     // Tangents X and Y.
    }

    let normals = try rawMeshArrayCount(ref reader, corners)
    result.normals.reserve(normals)
    for _ in normals
    {
        result.normals.add(try readMeshVector(ref reader))
    }

    for _ in 8
    {
        let count = try rawMeshArrayCount(ref reader, corners)
        if count
        {
            var coordinates: Array!{Vector2}
            coordinates.reserve(count)
            for _ in count
            {
                let uv = Vector2{try reader.float32(), try reader.float32()}
                if not Math.isFinite(uv.x) or not Math.isFinite(uv.y)
                {
                    fail InvalidFormatError{"Non-finite Unreal raw mesh coordinates."}
                }

                coordinates.add(uv)
            }

            result.uv.add(#move coordinates)
        }
    }

    let colors = try rawMeshArrayCount(ref reader, corners)
    let samples = try reader.read(cast(u64, colors) * 4)
    if colors and not Slice.allOf(samples, func(sample) { return sample == 255 })
    {
        result.colors.reserve(colors)
        for i in colors
        {
            let at    = i * 4
            let color = Pixel.Color{r: samples[at + 2], g: samples[at + 1], b: samples[at], a: samples[at + 3]}
            result.colors.add(color.toLinear())
        }
    }

    try reader.skip(cast(u64, try reader.count(4096)) * 4)     // Original import indices, before material compaction.
    if reader.offset != bytes.count
    {
        fail InvalidFormatError{"Unexpected trailing data in an Unreal raw mesh."}
    }

    return #move result
}

private func rawMeshArrayCount(reader: *Archive, expected: u32)->u32 fail
{
    let count = try reader.count(expected)
    if count and count != expected
    {
        fail InvalidFormatError{"An Unreal raw mesh attribute does not match its saved vertex or face count."}
    }

    return count
}

private func readLegacyDescription(bytes: [..] const u8, lightmapLayout: bool)->MeshDescription fail
{
    var reader = Archive{bytes: bytes}
    var result: MeshDescription
    discard try readLegacyElementCount(ref reader)     // Vertices.
    let instanceCount = try readLegacyElementCount(ref reader)
    for _ in instanceCount
    {
        result.vertices.add(try reader.number!{u32}())
    }

    // Edges are skipped. The sparse array stores an endpoint pair only for each live slot.
    let edgeCount = try readLegacyElementCount(ref reader, allowSparse: true)
    try reader.skip(cast(u64, edgeCount) * 8)
    var groups: Array!{u32}
    let polygons = try readLegacyElementCount(ref reader)
    for _ in polygons
    {
        let triangles = try reader.count(MaximumMeshElements)
        try reader.skip(cast(u64, triangles) * 4)
        groups.add(try reader.number!{u32}())
    }

    discard try readLegacyElementCount(ref reader)     // Polygon groups.
    try result.readAttributes(ref reader, "Vertices", modern: false)
    try result.readAttributes(ref reader, "VertexInstances", modern: false)
    for _ in 2
    {
        try result.readAttributes(ref reader, "", modern: false)
    }

    try result.readAttributes(ref reader, "PolygonGroups", modern: false)

    let triangles = try readLegacyElementCount(ref reader)
    for _ in triangles
    {
        for _ in 3
        {
            result.triangles.add(try reader.number!{u32}())
        }

        let polygon = try reader.number!{u32}()
        if polygon >= groups.count
        {
            fail InvalidFormatError{"An Unreal triangle references an invalid polygon."}
        }

        result.groups.add(groups[polygon])
        if lightmapLayout
        {
            result.polygons.add(polygon)
        }
    }

    return #move result
}

private func readLegacyElementCount(reader: *Archive, allowSparse: bool = false)->u32 fail
{
    let count = try reader.count(MaximumMeshElements)
    let bits  = try reader.read(((cast(u64, count) + 31) / 32) * 4)
    var live  = count
    for index in count where not (bits[index / 8] & (1_u8 << (index % 8)))
    {
        if not allowSparse
        {
            fail UnsupportedFormatError{"Sparse legacy Unreal mesh descriptions are unsupported."}
        }

        live -= 1
    }

    return live
}
