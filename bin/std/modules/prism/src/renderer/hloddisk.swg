#global public

using Core, Core.Math

// Fixed-width records. The index is followed by one contiguous byte range per
// primitive. Mesh numbers are relative to the start of this level, never scene IDs.
private struct HlodHeader
{
    magic:    u64 = 0x31444F4C484D5350
    nodes:    u64
    parts:    u64
    digest:   u64
    cellSize: u32
    meshes:   u32
}

private struct HlodNode
{
    origin:   WorldCell
    level:    u32
    mesh:     u32
    children: [4] u64
}

internal struct HlodPart
{
    bounds:    Bounds
    mesh:      u32
    material:  u32
    flags:     u32
    sets:      u32
    vertices:  u32
    indices:   u32
    digest:    u64
}

#assert(#sizeof(HlodHeader) == 40)
#assert(#sizeof(HlodNode) == 48)
#assert(#sizeof(HlodPart) == 56)

// Check each record count before multiplying it by the record size.
internal func checkHlodIndex(nodes, parts, limit: u64) fail
{
    if limit < #sizeof(HlodHeader) or nodes > (limit - #sizeof(HlodHeader)) / #sizeof(HlodNode) or
       parts > (limit - #sizeof(HlodHeader) - nodes * #sizeof(HlodNode)) / #sizeof(HlodPart)
    {
        fail Errors.BadParameterError{"HLOD level index exceeds the index budget"}
    }
}

internal func hlodBytes!{T}(values: [..] const T)->[..] const u8
{
    return Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T))
}

private func hlodDigest(header: HlodHeader, nodes: [..] const HlodNode, parts: [..] const HlodPart)->u64
{
    var copy = header
    copy.digest = 0
    let seed = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref copy), #sizeof(HlodHeader)))
    return Hash.xxHash64(hlodBytes(parts), Hash.xxHash64(hlodBytes(nodes), seed))
}

private func validHlodBounds(box: Bounds)->bool
{
    return Math.isFinite(box.min.x) and Math.isFinite(box.min.y) and Math.isFinite(box.min.z) and
           Math.isFinite(box.max.x) and Math.isFinite(box.max.y) and Math.isFinite(box.max.z) and
           box.min.x <= box.max.x and box.min.y <= box.max.y and box.min.z <= box.max.z
}

internal func appendHlodPart(part: *const Primitive, mesh: u32, bytes: *Array!{u8})->HlodPart fail
{
    if part.indices.count > Swag.U32.Max
    {
        fail Errors.BadParameterError{"too many HLOD indices"}
    }

    var entry = HlodPart{bounds: part.bounds(), mesh: mesh, material: part.material,
                         vertices: cast(u32, part.positions.count), indices: cast(u32, part.indices.count),
                         sets: cast(u32, part.texCoordSets.count)}
    if not validHlodBounds(entry.bounds)
    {
        fail Errors.BadParameterError{"invalid HLOD bounds"}
    }

    let start = bytes.count
    bytes.add(hlodBytes(part.positions.toSlice()))
    if part.normals.count
    {
        entry.flags |= 1
        bytes.add(hlodBytes(part.normals.toSlice()))
    }

    if part.tangents.count
    {
        entry.flags |= 2
        bytes.add(hlodBytes(part.tangents.toSlice()))
    }

    if part.colors.count
    {
        entry.flags |= 4
        bytes.add(hlodBytes(part.colors.toSlice()))
    }

    for ref set, index in part.texCoordSets where set.count
    {
        entry.flags |= 8_u32 << index
        bytes.add(hlodBytes(set.toSlice()))
    }

    bytes.add(hlodBytes(part.indices.toSlice()))
    entry.digest = Hash.xxHash64(bytes.toSlice()[start until bytes.count])
    return entry
}

internal func hlodSize(flags: u32, vertices, indices: u64)->u64
{
    var stride = 12_u64
    stride += flags & 1 ? 12 : 0
    stride += flags & 2 ? 16 : 0
    stride += flags & 4 ? 16 : 0
    stride += 8 * cast(u64, Math.countOnes(flags >> 3))

    return vertices * stride + indices * 4
}

internal impl PrimitiveFile
{
    mtd const decodeHlod(ranges: [..] [..] const u8)->Primitive fail
    {
        func take!{T}(target: *Array!{T}, bytes: [..] const u8, offset: *u64, count: u64)
        {
            target.resize(count)
            let size = count * #sizeof(T)
            Memory.copy(target.storage(), bytes.buffer + deref offset, size)
            deref offset += size
        }

        if not .vertexCount or .vertexCount > Swag.U32.Max or not .indexCount or .indexCount > Swag.U32.Max or
           ranges.count != 1 or ranges[0].count != hlodSize(.hlodFlags, .vertexCount, .indexCount) or
           Hash.xxHash64(ranges[0]) != .hlodDigest
        {
            fail Errors.InvalidFormatError{"invalid HLOD primitive payload"}
        }

        let bytes = ranges[0]
        var result: Primitive
        var offset: u64
        take(ref result.positions, bytes, ref offset, .vertexCount)
        if .hlodFlags & 1
        {
            take(ref result.normals, bytes, ref offset, .vertexCount)
        }

        if .hlodFlags & 2
        {
            take(ref result.tangents, bytes, ref offset, .vertexCount)
        }

        if .hlodFlags & 4
        {
            take(ref result.colors, bytes, ref offset, .vertexCount)
        }

        result.texCoordSets.resize(.hlodSets)
        for index in .hlodSets where .hlodFlags & (8_u32 << index)
        {
            take(ref result.texCoordSets[index], bytes, ref offset, .vertexCount)
        }

        take(ref result.indices, bytes, ref offset, .indexCount)
        for index in result.indices where index >= .vertexCount
        {
            fail Errors.InvalidFormatError{"HLOD index exceeds its vertex range"}
        }

        return result
    }
}

// Use the same range checks and deferred descriptors for a fresh export
// and for a regional index opened in a later session.
private func hlodDescriptors(path: string, meshCount: u32, parts: [..] const HlodPart,
                             start, size, materialCount: u64)->Array!{Mesh} fail
{
    // Check the whole index before expanding it into scene descriptors.
    // Count by mesh because the file may interleave their primitive ranges.
    var counts: Array!{u64}
    counts.resize(meshCount)
    var offset = start
    for ref part in parts
    {
        let length = hlodSize(part.flags, part.vertices, part.indices)
        if part.mesh >= meshCount or not part.vertices or not part.indices or part.indices % 3 or
           part.sets > 29 or ((part.flags >> 3) >> part.sets) or length > size - offset or
           (part.material != NoMaterial and part.material >= materialCount) or not validHlodBounds(part.bounds)
        {
            fail Errors.InvalidFormatError{"invalid HLOD primitive"}
        }

        counts[part.mesh] += 1
        offset += length
    }

    if offset != size
    {
        fail Errors.InvalidFormatError{"unexpected HLOD file length"}
    }

    for count in counts where not count
    {
        fail Errors.InvalidFormatError{"empty HLOD mesh"}
    }

    var meshes: Array!{Mesh}
    meshes.resize(meshCount)
    for ref mesh, index in meshes
    {
        mesh.primitives.reserve(counts[index])
    }

    counts = {}
    offset = start
    for ref part in parts
    {
        let length = hlodSize(part.flags, part.vertices, part.indices)
        var primitive = Primitive{material: part.material}
        let file = ref primitive.deferred
        file.bounds      = part.bounds
        file.vertexCount = part.vertices
        file.indexCount  = part.indices
        file.hlod        = true
        file.hlodFlags   = part.flags
        file.hlodSets    = part.sets
        file.hlodDigest  = part.digest
        var range = GeometryRange{offset: offset, size: length}
        range.path = path
        file.ranges.add(#move range)
        meshes[part.mesh].primitives.add(#move primitive)
        offset += length
    }

    return meshes
}

// Validate a complete cooked block before writing any of its ranges. Positions
// and indices are four-byte aligned in both the cook payload and the spool.
private func indexHlodBlock(payload: [..] const u8, mesh: u32, count: u64, parts: *Array!{HlodPart}) fail
{
    var cursor: u64
    for count
    {
        var entry: HlodPart
        let geometry = try HlodCook.checkedPart(payload, ref cursor, ref entry)

        // As in a decoded export, derive bounds from the checked positions.
        entry.mesh = mesh
        entry.bounds = {}
        let positions = Swag.makeSlice(cast([*] const Vector3, geometry.buffer), entry.vertices)
        for position in positions
        {
            entry.bounds.add(position)
        }

        if not validHlodBounds(entry.bounds)
        {
            fail Errors.BadParameterError{"invalid HLOD bounds"}
        }

        parts.add(entry)
    }

    if cursor != payload.count
    {
        fail Errors.InvalidFormatError{"invalid HLOD cook pack"}
    }
}

// Consume the generated blocks on every attempt. Cache entries can disappear
// after lookup, so collect all affected indices for one repair pass.
internal func writeHlodLevel(path: string, cellSize: u32, scene: *const Scene, parents: [..] const HlodCell,
                             generated: *Array!{HlodOutput}, maxIndexBytes: u64, repair: maybe *Array!{bool} = null,
                             descriptors: maybe *Array!{Mesh} = null, spool: maybe *HlodSpool = null)->bool fail
{
    var blocks = #move deref generated
    var header = HlodHeader{nodes: parents.count, cellSize: cellSize, meshes: cast(u32, blocks.count)}
    for ref output in blocks
    {
        header.parts += output.partCount ? output.partCount : output.mesh.primitives.count
    }
    try checkHlodIndex(header.nodes, header.parts, maxIndexBytes)

    var nodes: Array!{HlodNode}
    nodes.reserve(header.nodes)
    for ref parent in parents
    {
        var node = HlodNode{origin: parent.origin, level: parent.level, mesh: cast(u32, parent.placements[0].mesh - scene.meshes.count)}
        for index in 4
        {
            node.children[index] = index < parent.children.count ? parent.children[index] : Swag.U64.Max
        }

        nodes.add(node)
    }

    let temporary = Format.toString("%.%{X016}.tmp", path, Guid64.random().value)
    var published = false
    defer
    {
        if not published
        {
            catch File.delete(temporary)
        }
    }

    var stream = try File.openWrite(temporary)
    var parts: Array!{HlodPart}
    var bytes: Array!{u8}
    parts.reserve(header.parts)
    let start = #sizeof(HlodHeader) + header.nodes * #sizeof(HlodNode) + header.parts * #sizeof(HlodPart)
    var offset = start

    for ref output, index in blocks
    {
        // Release owned geometry and cache paths as soon as the block is written.
        defer deref output = {}
        if output.partCount
        {
            // The regional index stores headers separately. Copy the checked
            // geometry directly, without rebuilding and re-encoding a mesh.
            let first = parts.count
            var owned: Array!{u8}
            var payload: [..] const u8
            if output.spoolLength
            {
                payload = try (unwrap spool).payload(output.spoolOffset, output.spoolLength, ref owned)
                try indexHlodBlock(payload, cast(u32, index), output.partCount, ref parts)
            }
            else
            {
                owned = catch HlodCook.readPayload(output.cachePath.toString(), output.key) orelse Array!{u8}{}
                payload = owned.toSlice()
                catch indexHlodBlock(payload, cast(u32, index), output.partCount, ref parts)
                {
                    if not repair
                    {
                        return false
                    }

                    parts.resize(first)
                    repair.resize(blocks.count)
                    repair[index] = true
                    continue
                }
            }

            if repair and repair.count
            {
                continue
            }

            var cursor: u64
            for ref entry in parts.toSlice()[first until parts.count]
            {
                if entry.material != NoMaterial and entry.material >= scene.materials.count
                {
                    fail Errors.BadParameterError{"missing HLOD material"}
                }

                cursor += #sizeof(HlodPart)
                let length = hlodSize(entry.flags, entry.vertices, entry.indices)
                try stream.writeAllAt(offset, payload[cursor until cursor + length])
                offset += length
                cursor += length
            }

            continue
        }

        if repair and repair.count
        {
            continue
        }

        for ref part in output.mesh.primitives
        {
            if part.material != NoMaterial and part.material >= scene.materials.count
            {
                fail Errors.BadParameterError{"missing HLOD material"}
            }

            bytes.clear()
            parts.add(try appendHlodPart(part, cast(u32, index), ref bytes))
            try stream.writeAllAt(offset, bytes.toSlice())
            offset += bytes.count
        }
    }

    if repair and repair.count
    {
        return false
    }

    if spool
    {
        spool.reset()
    }

    blocks = {}
    bytes = {}
    header.digest = hlodDigest(header, nodes.toSlice(), parts.toSlice())
    try stream.writeAllAt(0, Swag.makeSlice(cast([*] const u8, ref header), #sizeof(HlodHeader)))
    try stream.writeAll(hlodBytes(nodes.toSlice()))
    try stream.writeAll(hlodBytes(parts.toSlice()))
    nodes = {}
    try stream.flush()
    if try stream.size() != offset
    {
        fail Errors.InvalidFormatError{"unexpected HLOD file length"}
    }

    var meshes: Array!{Mesh}
    if descriptors
    {
        meshes = try hlodDescriptors(path, header.meshes, parts.toSlice(), start, offset, scene.materials.count)
    }

    stream.close()
    try File.move(path, temporary, false)
    published = true
    if descriptors
    {
        deref descriptors = #move meshes
    }

    return true
}

impl Scene
{
    // Opens a disk level produced by [[Prism.Scene.buildHlodLevel]] before renderer upload.
    //
    // Use the same base cell size and material catalog as at generation. Appends mesh
    // descriptors and returns the nodes with relocated mesh indices. Only the index is
    // read here. Keep the file unchanged while any scene or renderer references it.
    // Use [[Prism.WorldStreaming.prefetchHlod]] to request a node.
    //
    // File errors propagate. Invalid metadata, an incompatible grid, missing material
    // indices or an index larger than maxIndexBytes fail without appending meshes.
    // The loader checks each payload when it is requested.
    mtd loadHlodLevel(path: string, cellSize: u32, maxIndexBytes: u64 = 64 * 1024 * 1024)->Array!{HlodCell} fail
    {
        return try .readHlodLevel(path, cellSize, maxIndexBytes, .materials.count)
    }

    internal mtd readHlodLevel(path: string, cellSize: u32, maxIndexBytes, materialCount: u64)->Array!{HlodCell} fail
    {
        var stream = try File.openRead(path)
        let size = try stream.size()
        let limit = Math.min(size, maxIndexBytes)
        var header: HlodHeader
        if limit < #sizeof(HlodHeader) or not try stream.readValue(ref header) or header.magic != HlodHeader{}.magic or
           not cellSize or header.cellSize != cellSize or not header.nodes or not header.meshes or
           header.meshes > header.nodes or header.meshes > header.parts or
           .meshes.count + header.meshes > NoMesh or
           header.nodes > (limit - #sizeof(HlodHeader)) / #sizeof(HlodNode)
        {
            fail Errors.InvalidFormatError{"invalid HLOD level header"}
        }

        var offset = #sizeof(HlodHeader) + header.nodes * #sizeof(HlodNode)
        if header.parts > (limit - offset) / #sizeof(HlodPart)
        {
            fail Errors.InvalidFormatError{"HLOD index exceeds the file or index budget"}
        }

        offset += header.parts * #sizeof(HlodPart)
        var nodes: Array!{HlodNode}
        var parts: Array!{HlodPart}
        nodes.resize(header.nodes)
        parts.resize(header.parts)
        if not try stream.readExact(Swag.makeSlice(cast([*] u8, nodes.storage()), nodes.count * #sizeof(HlodNode))) or
           not try stream.readExact(Swag.makeSlice(cast([*] u8, parts.storage()), parts.count * #sizeof(HlodPart))) or
           header.digest != hlodDigest(header, nodes.toSlice(), parts.toSlice())
        {
            fail Errors.InvalidFormatError{"invalid HLOD level index"}
        }

        var result: Array!{HlodCell}
        result.reserve(header.nodes)
        var children: Array!{bool}
        children.resize(header.nodes * 4)
        var childCount: u64
        for node in nodes
        {
            if node.mesh >= header.meshes or not node.level or node.level > 31 or node.level != nodes[0].level
            {
                fail Errors.InvalidFormatError{"invalid HLOD node"}
            }

            let mask = (1_u32 << node.level) - 1
            if (cast #bit (u32, node.origin.x) | cast #bit (u32, node.origin.z)) & mask
            {
                fail Errors.InvalidFormatError{"misaligned HLOD node"}
            }

            var cell = HlodCell{node.origin, cast(u8, node.level)}
            for child in node.children where child != Swag.U64.Max
            {
                if child >= children.count or children[child]
                {
                    fail Errors.InvalidFormatError{"invalid HLOD child"}
                }

                children[child] = true
                childCount += 1
                cell.children.add(child)
            }

            if not cell.children.count
            {
                fail Errors.InvalidFormatError{"empty HLOD node"}
            }

            cell.placements.add(StreamCellPlacement{cast(u32, .meshes.count + node.mesh), Matrix4x4.createIdentity()})
            result.add(#move cell)
        }

        for index in childCount where not children[index]
        {
            fail Errors.InvalidFormatError{"noncontiguous HLOD child indices"}
        }

        nodes = {}
        children = {}
        var meshes = try hlodDescriptors(path, header.meshes, parts.toSlice(), offset, size, materialCount)
        if .meshes.isEmpty()
        {
            .meshes = #move meshes
            return result
        }

        for ref mesh in meshes
        {
            .meshes.add(#move deref mesh)
        }

        return result
    }
}

// A regional index ready to attach to a running world. Geometry stays on disk.
#[Swag.Opaque]
struct HlodRegion
{
    catalog:  Scene
    nodes:    Array!{HlodCell}
    cellSize: u32
}

impl HlodRegion
{
    // Reads a regional index on a loading thread. Pass it to [[Prism.WorldStreaming.mountHlod]]
    // between frames. The file must remain available until the renderer releases its catalog.
    // File and index errors follow [[Prism.Scene.loadHlodLevel]]. Material indices are checked
    // at mount time against the scene originally uploaded to the renderer.
    func open(path: string, cellSize: u32, maxIndexBytes: u64 = 64 * 1024 * 1024)->HlodRegion fail
    {
        var region = HlodRegion{cellSize: cellSize}
        region.nodes = try region.catalog.readHlodLevel(path, cellSize, maxIndexBytes, NoMaterial)
        return region
    }
}

impl WorldStreaming
{
    // Attaches a prepared region without replacing the scene or changing existing handles.
    //
    // Set the grid cell size first. Call between frames on the renderer thread.
    // Success consumes the region and returns nodes with stable renderer mesh indices.
    // Request selected nodes with [[Prism.WorldStreaming.prefetchHlod]]. Removing the last
    // user releases geometry. Mesh descriptors remain registered until the next upload.
    //
    // An empty or consumed region, a grid mismatch or an unknown material fails with
    // BadParameterError. Catalog overflow fails with OverflowError. Failure preserves
    // both the region and the running world.
    mtd mountHlod(region: *HlodRegion)->Array!{HlodCell} fail
    {
        if region.nodes.isEmpty() or region.cellSize != .cellSize
        {
            fail Errors.BadParameterError{"empty HLOD region or incompatible grid"}
        }

        let renderer = unwrap .renderer
        let world = unwrap .world
        let first = world.meshBoxes.count
        let scene = ref region.catalog
        var count = renderer.primitives.count
        for ref mesh in scene.meshes
        {
            count += mesh.primitives.count
            for ref part in mesh.primitives where part.material != NoMaterial and part.material >= renderer.defaultMaterial
            {
                fail Errors.BadParameterError{"unknown regional HLOD material"}
            }
        }

        if count >= Swag.U32.Max or first + scene.meshes.count >= Swag.U32.Max
        {
            fail Errors.OverflowError{"regional HLOD exceeds the renderer index range"}
        }

        if let images = renderer.imageStreaming
        {
            // New deferred primitives have no resident UV data at registration.
            images.texelScales.resize(count)
        }

        // A region contributes one streaming entry per primitive. Grow the
        // heavy tables once for the batch, keeping geometric growth for a
        // sequence of small mounts.
        func reserveBatch!{T}(table: *Array!{T}, added: u64)
        {
            let total = table.count + added
            if total > table.capacity
            {
                table.reserve(Math.max(total, table.capacity * 2))
            }
        }

        let added = count - renderer.primitives.count
        let streaming = renderer.ensureMeshStreaming()
        reserveBatch(ref renderer.primitives, added)
        reserveBatch(ref renderer.deformation.primitives, added)
        reserveBatch(ref streaming.meshes, added)
        reserveBatch(ref world.primitiveBoxes, added)
        reserveBatch(ref world.meshBoxes, scene.meshes.count)
        // Capture bounds before handing the region's file descriptors to
        // the renderer. No operation after validation can reject the mount.
        world.appendMeshCatalog(scene)
        renderer.appendStreamedMeshes(scene, 0, renderer.defaultMaterial, null, scene.meshes.toSlice())
        .meshRefs.resize(world.meshBoxes.count)
        var nodes = #move region.nodes
        for ref node in nodes
        {
            node.placements[0].mesh += cast(u32, first)
        }

        region.catalog.meshes.free()
        return nodes
    }
}
