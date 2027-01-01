#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

private const EditorVersionUsesMeshDescription = 28_s32
private const PackageVersionCountedMeshNames   = 1018_u32
private const AttributeWidths = [16_u64, 12, 8, 4, 4, 1, 0, 80]

private struct MeshDescription
{
    positions:         Array!{Vector3}
    normals:           Array!{Vector3}
    colors:            Array!{Vector4}
    uv:                Array!{Array!{Vector2}}
    vertices:          Array!{u32}
    triangles:         Array!{u32}
    groups:            Array!{u32}
    slotNames:         Array!{String}
    repeatedSlotNames: u32
    active:            Array!{u8}
    polygons:          Array!{u32}
    summary:           MeshSummary
    groupPlaces:       HashTable!{u32, u64}     // Position in `summary.groups` by group.
    cornerValues:      u64      // Values of each corner attribute read so far.
    preview:           bool
    normalOffset:      u64
    colorOffset:       u64
    uvOffsets:         Array!{u64}
    scanning:          bool     // Fills `summary` and leaves the arrays in the payload.
}

// What a renderer must know of a mesh before it reads its geometry.
private struct MeshSummary
{
    positions:  u64
    corners:    u64
    grouped:    u64     // Triangles that name their group; zero when all belong to the first.
    indices:    u64
    uv:         u32
    hasNormals: bool
    hasColors:  bool
    bounds:     Prism.Bounds
    groups:     Array!{GroupTriangles}     // In the order the triangles name them.
}

private struct GroupTriangles
{
    group:     u32
    triangles: u64
}

// How the bytes of a mesh payload are laid out.
private enum MeshForm: u8
{
    Description
    CountedDescription     // Stores the number of serialized names.
    Legacy
    Raw
}

// What builds a mesh again from its payload.
private struct MeshSource
{
    payload:  PayloadLocation
    form:     MeshForm
    lightmap: LightmapLayoutSettings = {coordinate: -1}
    painted:  bool     // Builds the coordinates that the editor generates, which place the paint of a component.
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

// Returns about how many bytes [[readMesh]] needs to read a mesh: its decoded size when it is
// decoded whole, and little when its geometry is only scanned.
func meshWorkspace(package: *const Package, objectIndex: u64)->u64
{
    const ScanBytes = 4 * 1024 * 1024_u64
    let object = package.exports[objectIndex]
    if package.className(object) == "SkeletalMesh"
    {
        return package.bytes().count
    }

    if package.version
    {
        return ScanBytes
    }

    catch
    {
        return (try locateLegacyMesh(package, object)).payload.rawSize * 2
    }
    {
        return package.bytes().count
    }
}

func readMesh(package: *const Package, objectIndex: u64, painted = false)->ImportedMesh fail
{
    let object = package.exports[objectIndex]
    if package.className(object) == "SkeletalMesh"
    {
        return try readSkeletalMesh(package, object)
    }

    catch
    {
        return try readPackageMesh(package, objectIndex, painted)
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

private func readPackageMesh(package: *const Package, objectIndex: u64, painted: bool)->ImportedMesh fail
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

        var stored = try locateLegacyMesh(package, source)
        stored.lightmap = settings
        let payload     = try readPayload(package, stored.payload)
        var description = try readLegacyForm(payload.toSlice(), stored.form, settings)
        let lightmapUv  = description.prepareLightmapUv(settings)
        try description.summarize()
        var imported = try description.toMesh(package.name(source.nameIndex), try readStaticMaterialSlots(package, source), stored)
        imported.lightmapUv = lightmapUv
        return #move imported
    }

    // A Nanite asset may retain a separate high resolution editor source.
    // Prefer it, but a missing virtualized payload must not hide a usable LOD.
    let layout = painted ? try readLightmapLayoutSettings(package, source) : LightmapLayoutSettings{coordinate: -1}
    var reason: String
    let stored = catch readStoredBounds(package, source) orelse Prism.Bounds{}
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
                let payload = try locateEditorPayload(package, ref reader, allowEmpty: high)
                if not payload.rawSize
                {
                    // A reserved high-resolution editor export represents no separate source.
                    continue
                }

                var archive = Archive{bytes: package.bytes(), offset: payload.offset}
                var place   = MeshSource{payload: payload, lightmap: layout, painted: painted}
                let bytes   = try archive.read(payload.size)

                // The stored box holds the mesh built from the ordinary source.
                let bounds      = high ? Prism.Bounds{} : stored
                var description = try readMeshDescription(bytes, package.version, ref place, scanning: staysInPackage(payload), bounds: bounds)
                if painted and not description.scanning
                {
                    description.generateCoordinates(layout)
                    try description.summarize()
                }

                var imported = try description.toMesh(package.name(source.nameIndex), try readStaticMaterialSlots(package, source), place)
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

// Returns whether the geometry is left where the package stores it. A small mesh is worth reading
// at once, and a package opened from memory has no file to read later.
private func staysInPackage(payload: PayloadLocation)->bool => not payload.path.isEmpty() and payload.rawSize > 1024 * 1024

private func readMeshDescription(bytes: [..] const u8, version: u32, source: *MeshSource, scanning: bool, bounds: Prism.Bounds)->MeshDescription fail
{
    if version >= PackageVersionCountedMeshNames
    {
        catch
        {
            source.form = .CountedDescription
            return try decodeMeshDescription(bytes, source.payload.rawSize, countedNames: true, scanning: scanning, bounds: bounds)
        }
        {
            // A re-saved package can retain a bulk payload from an earlier editor.
            try checkCancellation()
        }
    }

    source.form = .Description
    return try decodeMeshDescription(bytes, source.payload.rawSize, countedNames: false, scanning: scanning, bounds: bounds)
}

// A scan reads the positions only for their box, so it leaves them when `bounds` already holds it.
private func decodeMeshDescription(bytes: [..] const u8, rawSize: u64, countedNames, scanning: bool, bounds: Prism.Bounds = {}, cancelled: maybe *const Swag.AtomicFlag = null, preview = false)->MeshDescription fail
{
    var result   = MeshDescription{scanning: scanning, preview: preview, summary: {bounds: bounds}}
    var reader   = try PayloadReader.open(bytes, rawSize)
    reader.cancelled = cancelled
    let elements = try reader.count(32)
    for _ in elements
    {
        let element  = try reader.text()
        let channels = try reader.count(32)
        for channel in channels
        {
            let count = try reader.number!{u32}()
            let bits  = try reader.read(((cast(u64, count) + 31) / 32) * 4)
            var live: Array!{u8}
            if channel == 0 and element == "Triangles"
            {
                live.add(bits)
            }

            if try reader.count(count)
            {
                result.active = #move live
            }

            try result.readAttributes(ref reader, channel == 0 ? element.toString() : "", modern: true, countedNames: countedNames)
        }
    }

    if reader.offset != reader.size
    {
        fail UnsupportedFormatError{"The Unreal mesh description has an unsupported layout."}
    }

    if preview
    {
        if result.cornerValues != 0 and result.cornerValues != result.vertices.count or
           result.triangles.count % 3 != 0 or (result.groups.count and result.groups.count != result.triangles.count / 3)
        {
            fail InvalidFormatError{"Incomplete Unreal mesh preview attributes."}
        }
    }
    else if not scanning
    {
        try result.summarize()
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

    // Adds the coordinates that the build of the editor generates for a mesh, without the evidence
    // that a baked light map needs. A layout that cannot be built again keeps the source coordinates.
    mtd generateCoordinates(settings: LightmapLayoutSettings)
    {
        if .uv.isEmpty()
        {
            return
        }

        var triangles: Array!{u32}
        for triangle in .triangles.count / 3 where .isActive(triangle)
        {
            triangles.add(.triangles.toSlice()[triangle * 3 until triangle * 3 + 3])
        }

        let source = settings.source >= 0 and cast(u64, settings.source) < .uv.count ? cast(u32, settings.source) : 0_u32
        let input  = LightmapChartInput{positions: .positions.toSlice(), vertices: .vertices.toSlice(), triangles: triangles.toSlice(),
                                        coordinates: .uv[source].toSlice()}
        var packed = repackLightmapIslands(input, .normals.toSlice(), settings)
        if packed.isEmpty()
        {
            packed = .uv[source]
        }

        let channel = cast(u64, settings.destination)
        if channel < .uv.count
        {
            .uv[channel] = #move packed
        }
        else
        {
            .uv.add(#move packed)
        }
    }

    mtd readAttributes(reader: *PayloadReader, element: string, modern: bool, countedNames = false) fail
    {
        try reader.skip(4)     // Owning element count.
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

            try reader.skip(4)     // Element count of the attribute.
            let channels = try reader.count(64)
            for channel in channels
            {
                if modern and (try reader.count(64)) != extent
                {
                    fail InvalidFormatError{"Unreal mesh attribute extent does not match its channels."}
                }

                if kind == 6
                {
                    let materialNames = channel == 0 and
                                        element == "PolygonGroups" and
                                        name == "ImportedMaterialSlotName"
                    let strings = try reader.number!{u32}()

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
                let size   = cast(u64, try reader.number!{u32}())
                if stride != AttributeWidths[kind]
                {
                    fail InvalidFormatError{"Invalid Unreal mesh attribute stride."}
                }

                if size > (reader.size - reader.offset) / stride
                {
                    fail InvalidFormatError{"Truncated Unreal mesh attribute."}
                }

                let end = reader.offset + stride * size
                if channel == 0 or name == "TextureCoordinate"
                {
                    try .readValues(reader, element, name, kind, extent, size)
                }

                // Scans and unknown attributes leave values unread.
                reader.offset = end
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

    // Reads the values of one attribute that Prism draws. A scan reads only what describes the mesh.
    mtd readValues(reader: *PayloadReader, element, name: string, kind, extent: u32, size: u64) fail
    {
        switch element
        {
        case "Vertices":
            if (name == "Position " or name == "Position") and kind == 1 and extent == 1
            {
                .summary.positions = size
                if .scanning
                {
                    if .summary.bounds.isEmpty()
                    {
                        try .scanPositions(reader, size)
                    }

                    return
                }

                try reader.array(ref .positions, size)
                try requireFinite(.positions.toSlice())
            }

        case "VertexInstances":
            if extent != 1
            {
                return
            }

            if name == "VertexIndex" and kind == 4
            {
                .summary.corners = size
                if not .scanning
                {
                    try reader.array(ref .vertices, size)
                }
            }
            else if name == "TextureCoordinate" and kind == 2
            {
                .summary.uv += 1
                try .noteCornerValues(size)
                if .preview
                {
                    if not size
                    {
                        fail InvalidFormatError{"Missing Unreal mesh coordinates."}
                    }
                    .uvOffsets.add(reader.offset)
                }
                else if not .scanning
                {
                    var coordinates: Array!{Vector2}
                    try reader.array(ref coordinates, size)
                    for value in coordinates where not Math.isFinite(value.x) or not Math.isFinite(value.y)
                    {
                        fail InvalidFormatError{"An Unreal mesh has non-finite texture coordinates."}
                    }

                    .uv.add(#move coordinates)
                }
            }
            else if name == "Normal" and kind == 1
            {
                .summary.hasNormals = size != 0
                try .noteCornerValues(size)
                if .preview and size
                {
                    .normalOffset = reader.offset
                }
                else if not .scanning
                {
                    try reader.array(ref .normals, size)
                    try requireFinite(.normals.toSlice())
                }
            }
            else if name == "Color" and kind == 0
            {
                try .noteCornerValues(size)
                try .readColors(reader, size)
            }

        case "Triangles":
            if name == "VertexInstanceIndex" and kind == 4 and extent == 3
            {
                .summary.indices = size
                if not .scanning
                {
                    try reader.array(ref .triangles, size)
                }
            }
            else if name == "PolygonGroupIndex" and kind == 4 and extent == 1
            {
                .summary.grouped = size
                if .scanning
                {
                    try .scanGroups(reader, size)
                    return
                }

                try reader.array(ref .groups, size)
            }

        default:
            break
        }
    }

    // Every value per corner must have the same count, whatever the order of the attributes.
    mtd noteCornerValues(size: u64) fail
    {
        if .cornerValues and size and .cornerValues != size
        {
            fail InvalidFormatError{"Unreal mesh corner attributes have different counts."}
        }

        .cornerValues = Math.max(.cornerValues, size)
    }

    mtd scanPositions(reader: *PayloadReader, size: u64) fail
    {
        const Step = PayloadReader.ReadBytes / #sizeof(Vector3)
        var done = 0_u64
        while done < size
        {
            try checkCancellation()
            let count  = Math.min(Step, size - done)
            let bytes  = try reader.read(count * #sizeof(Vector3))
            let values = Swag.makeSlice(cast([*] const Vector3, bytes.buffer), count)
            try requireFinite(values)
            for value in values
            {
                .summary.bounds.add(prismMeshVector(value, 0.01))
            }

            done += count
        }
    }

    // Counts the triangles of each group. Most meshes give one group to long runs of triangles, whose
    // blocks are stored alike.
    mtd scanGroups(reader: *PayloadReader, size: u64) fail
    {
        let start    = reader.offset
        let end      = start + size * #sizeof(u32)
        let step     = reader.scanBytes() / #sizeof(u32)
        var done     = 0_u64
        var runStart = 0_u64
        var group    = 0_u32
        while done < size
        {
            try checkCancellation()
            let count  = Math.min(step, size - done)
            let bytes  = try reader.read(count * #sizeof(u32))
            let values = Swag.makeSlice(cast([*] const u32, bytes.buffer), count)
            for value, index in values where value != group
            {
                .addTriangles(group, runStart, done + index)
                group    = value
                runStart = done + index
            }

            // A value cut by the end of the last known block is read again.
            done += count
            done = Math.max(done, (reader.repeatedUntil(start + runStart * #sizeof(u32), end) - start) / #sizeof(u32))
            reader.offset = start + done * #sizeof(u32)
        }

        .addTriangles(group, runStart, size)
    }

    // Colors that are white everywhere are no colors.
    mtd readColors(reader: *PayloadReader, size: u64) fail
    {
        let start = reader.offset
        let end   = start + size * #sizeof(Vector4)
        let step  = reader.scanBytes() / #sizeof(Vector4)
        var done  = 0_u64
        var part  = Math.min(4096_u64, step)     // Painted meshes show a color early.
        while done < size and not .summary.hasColors
        {
            try checkCancellation()
            let count = Math.min(part, size - done)
            let bytes = try reader.read(count * #sizeof(Vector4))
            part = Math.min(part * 8, step)
            for value in Swag.makeSlice(cast([*] const Vector4, bytes.buffer), count) where deref value != (Vector4{1, 1, 1, 1})
            {
                .summary.hasColors = true
                break
            }

            done += count
            done = Math.max(done, (reader.repeatedUntil(start, end) - start) / #sizeof(Vector4))
            reader.offset = start + done * #sizeof(Vector4)
        }

        if .scanning or not .summary.hasColors
        {
            return
        }

        if .preview
        {
            .colorOffset = start
            return
        }

        reader.offset = start
        try reader.array(ref .colors, size)
        for value in .colors where not Math.isFinite(value.x) or
                                   not Math.isFinite(value.y) or
                                   not Math.isFinite(value.z) or
                                   not Math.isFinite(value.w)
        {
            fail InvalidFormatError{"An Unreal mesh has a non-finite vertex attribute."}
        }
    }

    // Describes the arrays read whole, as a scan describes those it leaves in the payload.
    mtd summarize() fail
    {
        .summary.positions  = .positions.count
        .summary.corners    = .vertices.count
        .summary.indices    = .triangles.count
        .summary.uv         = cast(u32, .uv.count)
        .summary.grouped    = .groups.count
        .summary.hasNormals = not .normals.isEmpty()
        .summary.hasColors  = not .colors.isEmpty()
        if (.summary.hasNormals and .normals.count != .vertices.count) or
           (.summary.hasColors and .colors.count != .vertices.count)
        {
            fail InvalidFormatError{"Incomplete Unreal static mesh geometry."}
        }

        for ref coordinates in .uv where coordinates.count != .vertices.count
        {
            fail InvalidFormatError{"Incomplete Unreal static mesh texture coordinates."}
        }

        .cornerValues   = .vertices.count
        .summary.bounds = {}
        for value in .positions
        {
            .summary.bounds.add(prismMeshVector(value, 0.01))
        }
    }

    mtd const isActive(triangle: u64)->bool
    {
        let byte = triangle / 8
        return .active.isEmpty() or (byte < .active.count and (.active[byte] & (1_u8 << (triangle % 8))) != 0)
    }

    // Counts the active triangles from `first` until `end` in `group`.
    mtd addTriangles(group: u32, first, end: u64)
    {
        let count = .activeTriangles(first, end)
        if not count
        {
            return
        }

        if let known = .groupPlaces.tryFind(group)
        {
            .summary.groups[known.value].triangles += count
            return
        }

        .groupPlaces[group] = .summary.groups.count
        .summary.groups.add({group: group, triangles: count})
    }

    mtd const activeTriangles(first, end: u64)->u64
    {
        if .active.isEmpty()
        {
            return end - first
        }

        var result = 0_u64
        var at     = first
        while at < end
        {
            if at % 8 == 0 and at + 8 <= end and at / 8 < .active.count
            {
                result += Math.countOnes(.active[at / 8])
                at     += 8
                continue
            }

            result += .isActive(at) ? 1 : 0
            at     += 1
        }

        return result
    }

    mtd countGroups() fail
    {
        let count = .summary.indices / 3
        if .summary.positions == 0 or
           .summary.corners == 0 or
           not count or
           .summary.indices % 3 or
           (.cornerValues and .cornerValues != .summary.corners) or
           (.summary.grouped and .summary.grouped != count)
        {
            fail InvalidFormatError{"Incomplete Unreal static mesh geometry."}
        }

        if not .summary.grouped
        {
            .addTriangles(0, 0, count)
        }
        else if not .scanning
        {
            var first = 0_u64
            for triangle in 1 until count where .groups[triangle] != .groups[first]
            {
                .addTriangles(.groups[first], first, triangle)
                first = triangle
            }

            .addTriangles(.groups[first], first, count)
        }

        if .summary.groups.isEmpty()
        {
            fail InvalidFormatError{"The Unreal static mesh has no drawable triangles."}
        }
    }

    // Returns one primitive per material slot, left in the package when `source` can be read later.
    mtd toMesh(name: string, materials: #move Array!{StaticMaterialSlot}, source: MeshSource)->ImportedMesh fail
    {
        try .countGroups()
        var result: ImportedMesh
        result.mesh.name = String.from(name)
        result.materials = #move materials

        struct SlotPart
        {
            groups:    Array!{u32}
            triangles: u64
        }

        var parts:  Array!{SlotPart}
        var places: HashTable!{u32, u32}
        for entry in .summary.groups
        {
            let slot = .materialSlot(entry.group, result.materials.toSlice())
            if not places.contains(slot)
            {
                places[slot] = cast(u32, parts.count)
                parts.add({})
                result.slots.add(slot)
            }

            let part = ref parts[places[slot]]
            part.groups.add(entry.group)
            part.triangles += entry.triangles
        }

        for ref part in parts
        {
            // A mesh of one slot draws every triangle.
            let groups = part.groups.toSlice()[until parts.count == 1 ? 0 : part.groups.count]
            if staysInPackage(source.payload)
            {
                result.mesh.primitives.add({deferred: try source.describe(ref .summary, groups, part.triangles)})
            }
            else
            {
                result.mesh.primitives.add(try .part(groups))
            }
        }

        return #move result
    }

    // Builds the triangles of `groups`, or all of them when it is empty.
    // The preview welds corners by spatial cell before allocating the output streams.
    mtd const part(groups: [..] const u32, side = 0_u32, bounds: Prism.Bounds = {}, cancelled: maybe *const Swag.AtomicFlag = null, selected: maybe *Array!{u64} = null)->Prism.Primitive fail
    {
        const None = Swag.U32.Max
        var result: Prism.Primitive
        result.texCoordSets.resize(.uv.count)

        // The vertices already made for each position, as chains: a position has few of them.
        var first, next: Array!{u32}
        let cells = cast(u64, side) * side * side
        var faces: HashTable!{u64, bool}
        first.resize(side ? cells : .positions.count)
        for ref link in first
        {
            deref link = None
        }

        var lastGroup = 0_u32
        var wanted    = groups.count == 0
        for triangle in .triangles.count / 3
        {
            if triangle % 16384 == 0
            {
                try checkPayloadCancellation(cancelled)
            }

            if not .isActive(triangle)
            {
                continue
            }

            if groups.count
            {
                let group = .groups.isEmpty() ? 0_u32 : .groups[triangle]
                if group != lastGroup or not triangle
                {
                    lastGroup = group
                    wanted    = Slice.contains(groups, group)
                }

                if not wanted
                {
                    continue
                }
            }

            var corners: [3] u32
            for corner, lane in .triangles.toSlice()[triangle * 3 until (triangle + 1) * 3]
            {
                if corner >= .vertices.count or .vertices[corner] >= .positions.count
                {
                    fail InvalidFormatError{"An Unreal triangle references an invalid vertex."}
                }

                // Corners with the same attributes share a vertex.
                let position = .vertices[corner]
                let point    = prismMeshVector(.positions[position], 0.01)
                let key      = side ? previewCell(point, bounds, side) : position
                var vertex   = first[key]
                while not side and vertex != None and not .isCorner(ref result, vertex, corner)
                {
                    vertex = next[vertex]
                }

                if vertex == None
                {
                    vertex = cast(u32, next.count)
                    next.add(first[key])
                    first[key] = vertex
                    result.positions.add(point)
                    if selected
                    {
                        selected.add((cast(u64, corner) << 32) | vertex)
                    }

                    if not .normals.isEmpty()
                    {
                        result.normals.add(prismMeshVector(.normals[corner], 1))
                    }

                    if not .colors.isEmpty()
                    {
                        result.colors.add(.colors[corner])
                    }

                    for ref coordinates, channel in .uv
                    {
                        result.texCoordSets[channel].add(coordinates[corner])
                    }
                }

                corners[lane] = vertex
            }

            if side
            {
                let a = corners[0]
                let b = corners[1]
                let c = corners[2]
                if a == b or b == c or a == c
                {
                    continue
                }

                // Preserve opposite winding. Collapse cyclic permutations of the same face.
                let start = a < b and a < c ? 0_u32 : (b < c ? 1_u32 : 2_u32)
                let face = (cast(u64, corners[start]) << 32) | (cast(u64, corners[(start + 1) % 3]) << 16) | corners[(start + 2) % 3]
                if faces.tryFind(face)
                {
                    continue
                }

                if faces.count == 4 * cells
                {
                    fail UnsupportedFormatError{"Too many distinct faces for the mesh preview."}
                }

                faces.add(face, true)
            }

            result.indices.add(corners)
        }

        if side and result.indices.isEmpty()
        {
            fail UnsupportedFormatError{"No triangle survives the mesh preview."}
        }

        return #move result
    }

    mtd const isCorner(primitive: *const Prism.Primitive, vertex, corner: u32)->bool
    {
        if (not .normals.isEmpty() and primitive.normals[vertex] != prismMeshVector(.normals[corner], 1)) or
           (not .colors.isEmpty() and primitive.colors[vertex] != .colors[corner])
        {
            return false
        }

        for ref coordinates, channel in .uv where primitive.texCoordSets[channel][vertex] != coordinates[corner]
        {
            return false
        }

        return true
    }

    mtd const materialSlot(group: u32, slots: [..] const StaticMaterialSlot)->u32
    {
        if group < .slotNames.count or group < .repeatedSlotNames
        {
            let index = .repeatedSlotNames ? 0_u32 : group
            let name  = .slotNames[index].toString()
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

private func previewCell(point: Vector3, bounds: Prism.Bounds, side: u32)->u32
{
    func axis(value, low, high: f32, count: u32)->u32
    {
        if high <= low
        {
            return 0
        }

        let unit = (cast(f64, value) - low) / (cast(f64, high) - low)
        return cast(u32, Math.clamp(unit * count, 0.0, cast(f64, count - 1)))
    }

    let x = axis(point.x, bounds.min.x, bounds.max.x, side)
    let y = axis(point.y, bounds.min.y, bounds.max.y, side)
    let z = axis(point.z, bounds.min.z, bounds.max.z, side)
    return (z * side + y) * side + x
}

private impl MeshSource
{
    // Change it with the geometry a decode builds.
    const Version = 2_u64

    // Describes the triangles of `groups` where the package stores them.
    mtd const describe(summary: *const MeshSummary, groups: [..] const u32, triangles: u64)->Prism.PrimitiveFile fail
    {
        var parameters: Array!{u8}
        parameters.addLittleEndian(cast(u32, .form))
        parameters.addLittleEndian(cast(u32, .payload.storage))
        parameters.addLittleEndian(.payload.rawSize)
        parameters.add(Swag.makeSlice(cast([*] const u8, ref .lightmap), #sizeof(LightmapLayoutSettings)))
        parameters.addLittleEndian(cast(u32, .painted))
        parameters.addLittleEndian(cast(u32, groups.count))
        parameters.add(Swag.makeSlice(cast([*] const u8, groups.buffer), groups.count * 4))

        // The build adds its coordinates after the others when the source has none in their place.
        let sets = summary.uv + (.painted and cast(u32, .lightmap.destination) >= summary.uv ? 1_u32 : 0_u32)

        // The arrays of the description, which the decode holds beside the primitive it builds.
        let corner  = 4_u64 + (summary.hasNormals ? 12 : 0) + (summary.hasColors ? 16 : 0) + sets * 8
        var working = summary.corners * corner + summary.indices * 4 + summary.indices / 3 * 4 + summary.positions * 20
        if .form == .Legacy or .form == .Raw
        {
            working += .payload.rawSize
        }
        else
        {
            // A read can straddle two compressed block windows.
            working += 2 * PayloadReader.ReadBytes
        }

        // Seams and hard edges split a quarter of the positions of a dense mesh or fewer. The
        // exact count would need every corner, and only sizes the memory of the cook.
        let share    = cast(u64, cast(f64, summary.positions) * triangles * 3 / summary.indices)
        let vertices = Math.min(share + share / 4 + 1024, triangles * 3)
        var ranges: Array!{Prism.GeometryRange}
        ranges.add({path: .payload.path, offset: .payload.offset, size: .payload.size})
        var previewWorking = 0_u64
        if not .painted and (.form == .Description or .form == .CountedDescription)
        {
            // The preview reads only the attributes of the surviving corners, in source order.
            previewWorking = working - summary.corners * (corner - 4)
        }

        let decoder = Prism.PrimitiveDecoder.create!{MeshPrimitiveDecoder}(Version, parameters.toSlice(), working, previewWorking)
        return try Prism.PrimitiveFile.external(decoder,
                                                #move ranges,
                                                {texCoordSets: Math.min(sets, Prism.PrimitiveDecoder.MaxTexCoordSets), hasNormals: summary.hasNormals, hasColors: summary.hasColors},
                                                summary.bounds,
                                                vertices,
                                                triangles * 3)
    }
}

// Builds one material slot of a mesh when Prism reads its payload.
private struct MeshPrimitiveDecoder {}

impl Prism.IPrimitiveDecoder for MeshPrimitiveDecoder
{
    mtd impl decodePrimitive(ranges: [..] const ([..] const u8), parameters: [..] const u8)->Prism.Primitive fail
    {
        return try decodeMeshPart(ranges, parameters, {}, 0)
    }
}

impl Prism.ICancellablePrimitiveDecoder for MeshPrimitiveDecoder
{
    mtd impl decodeUntilCancelled(ranges: [..] const ([..] const u8), parameters: [..] const u8, cancelled: *const Swag.AtomicFlag)->Prism.Primitive fail
    {
        return try decodeMeshPart(ranges, parameters, {}, 0, cancelled)
    }
}

impl Prism.IPrimitivePreviewDecoder for MeshPrimitiveDecoder
{
    mtd impl decodePrimitivePreview(source, parameters: [..] const u8, bounds: Prism.Bounds, side: u32, cancelled: maybe *const Swag.AtomicFlag)->Prism.Primitive fail
    {
        if side < 2 or side > Swag.U16.Max or cast(u64, side) * side * side > Swag.U16.Max or
           bounds.isEmpty() or not bounds.min.isFinite() or not bounds.max.isFinite()
        {
            fail InvalidFormatError{"Invalid mesh preview grid."}
        }

        return try decodeMeshPart([source], parameters, bounds, side, cancelled)
    }
}

private func decodeMeshPart(ranges: [..] const ([..] const u8), parameters: [..] const u8, bounds: Prism.Bounds, side: u32, cancelled: maybe *const Swag.AtomicFlag = null)->Prism.Primitive fail
{
    var reader  = Archive{bytes: parameters}
    let form    = try reader.count(cast(u32, MeshForm.Raw))
    let storage = try reader.count(cast(u32, PayloadStorage.ZLib))
    let rawSize = try reader.number!{u64}()
    var lightmap: LightmapLayoutSettings
    Memory.copy(ref lightmap, (try reader.read(#sizeof(LightmapLayoutSettings))).buffer, #sizeof(LightmapLayoutSettings))
    let painted = (try reader.number!{u32}()) != 0
    var groups: Array!{u32}
    let count = try reader.number!{u32}()
    for _ in count
    {
        groups.add(try reader.number!{u32}())
    }

    if ranges.count != 1
    {
        fail InvalidFormatError{"An Unreal mesh is stored in one range."}
    }

    var description: MeshDescription
    let kind = cast #bit(MeshForm, cast(u8, form))
    if kind == .Description or kind == .CountedDescription
    {
        description = try decodeMeshDescription(ranges[0], rawSize, countedNames: kind == .CountedDescription, scanning: false, cancelled: cancelled,
                                                preview: side != 0 and not painted)
        if painted
        {
            description.generateCoordinates(lightmap)
        }
        else if side
        {
            var selected: Array!{u64}
            var result = try description.part(groups.toSlice(), side, bounds, cancelled, ref selected)
            Slice.sort(selected.toSlice())
            var payload = try PayloadReader.open(ranges[0], rawSize)
            payload.cancelled = cancelled
            if description.normalOffset
            {
                try gatherCorners(ref payload, description.normalOffset, selected.toSlice(), ref result.normals)
                try requireFinite(result.normals.toSlice())
                for ref normal in result.normals
                {
                    deref normal = prismMeshVector(deref normal, 1)
                }
            }

            if description.colorOffset
            {
                try gatherCorners(ref payload, description.colorOffset, selected.toSlice(), ref result.colors)
                for color in result.colors where not Math.isFinite(color.x) or not Math.isFinite(color.y) or
                                                 not Math.isFinite(color.z) or not Math.isFinite(color.w)
                {
                    fail InvalidFormatError{"An Unreal mesh has a non-finite vertex attribute."}
                }
            }

            result.texCoordSets.resize(Math.min(description.uvOffsets.count, Prism.PrimitiveDecoder.MaxTexCoordSets))
            for ref coordinates, channel in result.texCoordSets
            {
                try gatherCorners(ref payload, description.uvOffsets[channel], selected.toSlice(), coordinates)
                for value in coordinates where not Math.isFinite(value.x) or not Math.isFinite(value.y)
                {
                    fail InvalidFormatError{"An Unreal mesh has non-finite texture coordinates."}
                }
            }

            return #move result
        }
    }
    else
    {
        scope
        {
            let bytes = try decodePayload(ranges[0], cast #bit(PayloadStorage, cast(u8, storage)), rawSize)
            description = try readLegacyForm(bytes.toSlice(), kind, lightmap)
        }

        discard description.prepareLightmapUv(lightmap)
        try description.summarize()
    }

    if description.uv.count > Prism.PrimitiveDecoder.MaxTexCoordSets
    {
        description.uv.resize(Prism.PrimitiveDecoder.MaxTexCoordSets)
    }

    return try description.part(groups.toSlice(), side, bounds, cancelled)
}

// The high word identifies a source corner and the low word its preview vertex.
// Sorted reads visit compressed blocks in order and never keep a whole attribute array.
private func gatherCorners!{T}(reader: *PayloadReader, start: u64, selected: [..] const u64, target: *Array!{T}) fail
{
    target.resizeUninitialized(selected.count)
    for entry, index in selected
    {
        if index % 1024 == 0
        {
            try checkPayloadCancellation(reader.cancelled)
        }

        reader.offset = start + (entry >> 32) * #sizeof(T)
        let bytes = try reader.read(#sizeof(T))
        Memory.copy(ref target[entry & 0xFFFF_FFFF], bytes.buffer, #sizeof(T))
    }
}

private func requireFinite(values: [..] const Vector3) fail
{
    for value in values where not value.isFinite()
    {
        fail InvalidFormatError{"An Unreal mesh has a non-finite vertex attribute."}
    }
}

// Returns the box that the editor stored when it built a mesh, in the space and unit of Prism.
//
// Empty when there is none, or when the build scaled the source geometry that a decode reads.
private func readStoredBounds(package: *const Package, object: ObjectExport)->Prism.Bounds fail
{
    if (try readLightmapLayoutSettings(package, object)).buildScale != Vector3.One
    {
        return {}
    }

    var root = try package.objectData(object)
    try package.beginObjectProperties(ref root)
    var property: Property
    while try package.readProperty(ref root, ref property)
    {
        if package.name(property.nameIndex) != "ExtendedBounds"
        {
            continue
        }

        var fields = Archive{bytes: property.data}
        var origin, extent: Vector3
        while try package.readProperty(ref fields, ref property)
        {
            var value = Archive{bytes: property.data}
            switch package.name(property.nameIndex)
            {
            case "Origin":    origin = try readVector(ref value)
            case "BoxExtent": extent = try readVector(ref value)
            default:          break
            }
        }

        if extent.x < 0 or extent.y < 0 or extent.z < 0 or extent == Vector3.Zero
        {
            return {}
        }

        var result: Prism.Bounds
        result.add(prismMeshVector(origin - extent, 0.01))
        result.add(prismMeshVector(origin + extent, 0.01))
        return result
    }

    return {}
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
        let count  = try package.beginStructArray(ref values)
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

private func locateLegacyMesh(package: *const Package, object: ObjectExport)->MeshSource fail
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
    let sockets = try reader.elements()
    try reader.skip(cast(u64, sockets) * 4)
    let rawMesh = package.editorVersion >= 0 and package.editorVersion < EditorVersionUsesMeshDescription
    if not rawMesh and not (try reader.number!{u32}())
    {
        fail UnsupportedFormatError{"This legacy Unreal mesh has no LOD 0 source mesh."}
    }

    return {payload: try locateLegacyPayload(package, ref reader), form: rawMesh ? .Raw : .Legacy}
}

private func readLegacyForm(bytes: [..] const u8, form: MeshForm, settings: LightmapLayoutSettings)->MeshDescription fail
{
    if form == .Raw
    {
        return try readRawMesh(bytes)
    }

    let layout = settings.generate and settings.coordinate >= 0 and settings.coordinate <= 3
    return try readLegacyDescription(bytes, layout)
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

    let faces = try reader.count(cast(u32, Math.min(bytes.count / 4, Swag.U32.Max)))
    result.groups.reserve(faces)
    for _ in faces
    {
        result.groups.add(try reader.number!{u32}())
    }

    let smoothing = try reader.count(cast(u32, Math.min(bytes.count / 4, Swag.U32.Max)))
    try reader.skip(cast(u64, smoothing) * 4)     // Face smoothing masks.
    let positions = try reader.count(cast(u32, Math.min(bytes.count / 4, Swag.U32.Max)))
    result.positions.reserve(positions)
    for _ in positions
    {
        result.positions.add(try readMeshVector(ref reader))
    }

    let corners   = try reader.count(cast(u32, Math.min(bytes.count / 4, Swag.U32.Max)))
    let triangles = corners / 3
    if not triangles or
       corners % 3 or
       not positions or
       (faces and triangles != faces) or
       (smoothing and triangles != smoothing)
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

    let colors  = try rawMeshArrayCount(ref reader, corners)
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

    try reader.skip(cast(u64, try reader.elements()) * 4)     // Original import indices, before material compaction.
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
    var reader = PayloadReader.plain(bytes)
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
        let triangles = try reader.number!{u32}()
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

private func readLegacyElementCount(reader: *PayloadReader, allowSparse: bool = false)->u32 fail
{
    let count = try reader.number!{u32}()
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
