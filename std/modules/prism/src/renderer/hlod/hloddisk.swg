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
    bounds:   Bounds
    mesh:     u32
    material: u32
    flags:    u32
    sets:     u32
    vertices: u32
    indices:  u32
    digest:   u64
}

#assert(#sizeof(HlodHeader) == 40)
#assert(#sizeof(HlodNode) == 48)
#assert(#sizeof(HlodPart) == 56)

// Check each record count before multiplying it by the record size.
internal func checkHlodIndex(nodes, parts, limit: u64) fail
{
    if limit < #sizeof(HlodHeader) or
       nodes > (limit - #sizeof(HlodHeader)) / #sizeof(HlodNode) or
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
    return Math.isFinite(box.min.x) and
           Math.isFinite(box.min.y) and
           Math.isFinite(box.min.z) and
           Math.isFinite(box.max.x) and
           Math.isFinite(box.max.y) and
           Math.isFinite(box.max.z) and
           box.min.x <= box.max.x and
           box.min.y <= box.max.y and
           box.min.z <= box.max.z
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
    mtd const decodeHlod(ranges: [..] const ([..] const u8))->Primitive fail
    {
        func take!{T}(target: *Array!{T}, bytes: [..] const u8, offset: *u64, count: u64)
        {
            target.resize(count)
            let size = count * #sizeof(T)
            Memory.copy(target.storage(), bytes.buffer + deref offset, size)
            deref offset += size
        }

        if not .vertexCount or
           .vertexCount > Swag.U32.Max or
           not .indexCount or
           .indexCount > Swag.U32.Max or
           ranges.count != 1 or
           ranges[0].count != hlodSize(.hlodFlags, .vertexCount, .indexCount) or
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
private func hlodDescriptors(path: string, meshCount: u32, parts: [..] const HlodPart, start, size, materialCount: u64)->Array!{Mesh} fail
{
    // Check the whole index before expanding it into scene descriptors.
    // Count by mesh because the file may interleave their primitive ranges.
    var counts: Array!{u64}
    counts.resize(meshCount)
    var offset = start
    for ref part in parts
    {
        let length = hlodSize(part.flags, part.vertices, part.indices)
        if part.mesh >= meshCount or
           not part.vertices or
           not part.indices or
           part.indices % 3 or
           part.sets > 29 or
           ((part.flags >> 3) >> part.sets) or
           length > size - offset or
           (part.material != NoMaterial and part.material >= materialCount) or
           not validHlodBounds(part.bounds)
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
        let length    = hlodSize(part.flags, part.vertices, part.indices)
        var primitive = Primitive{material: part.material}
        let file      = ref primitive.deferred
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
        entry.mesh   = mesh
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
internal func writeHlodLevel(path: string, cellSize: u32, scene: *const Scene, parents: [..] const HlodCell, generated: *Array!{HlodOutput}, maxIndexBytes: u64, repair: maybe *Array!{bool} = null, descriptors: maybe *Array!{Mesh} = null, spool: maybe *HlodSpool = null)->bool fail
{
    // The descriptors name the file, which is read long after the current directory may have changed.
    let location = try Path.absolute(path)
    var blocks   = #move deref generated
    var header   = HlodHeader{nodes: parents.count, cellSize: cellSize, meshes: cast(u32, blocks.count)}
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

    let temporary = Format.toString("%.%{X016}.tmp", location, Guid64.random().value)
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
    let start  = #sizeof(HlodHeader) + header.nodes * #sizeof(HlodNode) + header.parts * #sizeof(HlodPart)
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
            var owned:   Array!{u8}
            var payload: [..] const u8
            if output.spoolLength
            {
                payload = try (unwrap spool).payload(output.spoolOffset, output.spoolLength, ref owned)
                try indexHlodBlock(payload, cast(u32, index), output.partCount, ref parts)
            }
            else
            {
                owned   = catch HlodCook.readPayload(output.cachePath.toString(), output.key) orelse Array!{u8}{}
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
    bytes  = {}
    let nodeSlice = nodes.toSlice()
    let partSlice = parts.toSlice()
    header.digest = hlodDigest(header, nodeSlice, partSlice)
    try stream.writeAllAt(0, Swag.makeSlice(cast([*] const u8, ref header), #sizeof(HlodHeader)))
    try stream.writeAll(hlodBytes(nodeSlice))
    try stream.writeAll(hlodBytes(partSlice))
    nodes = {}
    try stream.flush()
    if try stream.size() != offset
    {
        fail Errors.InvalidFormatError{"unexpected HLOD file length"}
    }

    var meshes: Array!{Mesh}
    if descriptors
    {
        meshes = try hlodDescriptors(location, header.meshes, parts.toSlice(), start, offset, scene.materials.count)
    }

    stream.close()
    try File.move(location, temporary, false)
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
        where ends .meshes
    {
        return try .readHlodLevel(path, cellSize, maxIndexBytes, .materials.count)
    }

    internal mtd readHlodLevel(path: string, cellSize: u32, maxIndexBytes, materialCount: u64)->Array!{HlodCell} fail
        where ends .meshes
    {
        // The descriptors name the file, which is read long after the current directory may have changed.
        let location = try Path.absolute(path)
        var stream   = try File.openRead(location)
        let size     = try stream.size()
        let limit    = Math.min(size, maxIndexBytes)
        var header: HlodHeader
        if limit < #sizeof(HlodHeader) or
           not try stream.readValue(ref header) or
           header.magic != HlodHeader{}.magic or
           not cellSize or
           header.cellSize != cellSize or
           not header.nodes or
           not header.meshes or
           header.meshes > header.nodes or
           header.meshes > header.parts or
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
            if node.mesh >= header.meshes or
               not node.level or
               node.level > 31 or
               node.level != nodes[0].level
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
                childCount      += 1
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

        nodes    = {}
        children = {}
        var meshes = try hlodDescriptors(location, header.meshes, parts.toSlice(), offset, size, materialCount)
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

// Per-call limits for [[Prism.WorldStreaming.mountHlodStep]].
struct HlodMountBudget
{
    public
    {
        maxPrimitives:   u32 = 256      // Primitive descriptors. One larger mesh can advance alone.
        maxNodes:        u32 = 512      // Node placements to resolve after registering the meshes.
        maxMicroseconds: u64 = 1000     // Soft elapsed time limit. Zero disables the clock.
    }
}

// A regional index ready to attach to a running world. Geometry stays on disk.
#[Swag.NoCopy, Swag.Opaque]
struct HlodRegion
{
    catalog:           Scene
    nodes:             Array!{HlodCell}
    cellSize:          u32
    requiredMaterials: u32
    owner:             u64
    remainingParts:    u64
    meshIds:           Array!{u32}
    nextNode:          u64
}

impl HlodRegion
{
    // Reads a regional index on a loading thread. Pass it to [[Prism.WorldStreaming.mountHlod]]
    // or [[Prism.WorldStreaming.mountHlodStep]] between frames. The file must remain available
    // until the renderer releases its catalog. File and index errors follow [[Prism.Scene.loadHlodLevel]].
    func open(path: string, cellSize: u32, maxIndexBytes: u64 = 64 * 1024 * 1024)->HlodRegion fail
    {
        var region = HlodRegion{cellSize: cellSize}
        region.nodes = try region.catalog.readHlodLevel(path, cellSize, maxIndexBytes, NoMaterial)
        region.meshIds.reserve(region.catalog.meshes.count)
        for ref mesh in region.catalog.meshes
        {
            region.remainingParts += mesh.primitives.count
            for ref part in mesh.primitives where part.material != NoMaterial
            {
                region.requiredMaterials = Math.max(region.requiredMaterials, part.material + 1)
            }
        }

        return region
    }

    // Returns the number of unregistered mesh descriptors.
    mtd const remainingMeshes()->u64 => .catalog.meshes.count - .meshIds.count

    // Returns the number of unregistered primitive descriptors.
    mtd const remainingPrimitives()->u64 => .remainingParts

    // Returns the number of nodes still needing renderer mesh indices.
    mtd const remainingNodes()->u64 => .nodes.count - .nextNode
}

impl WorldStreaming
{
    // Reserves space for additional HLOD meshes and primitives during loading. This can
    // relocate existing tables. It adds no meshes, instances or geometry requests.
    // Fails with BadParameterError for empty counts or fewer primitives than meshes,
    // or OverflowError if the resulting catalog would exhaust the renderer index range.
    mtd reserveHlod(meshes, primitives: u32) fail
    {
        if not meshes or primitives < meshes
        {
            fail Errors.BadParameterError{"expected at least one primitive per HLOD mesh"}
        }

        try .reserveHlodTables(meshes, primitives)
    }

    private mtd reserveHlodTables(meshes, primitives: u64) fail
    {
        let renderer = unwrap .renderer
        let world    = unwrap .world
        if renderer.primitives.count + primitives >= Swag.U32.Max or world.meshBoxes.count + meshes >= Swag.U32.Max
        {
            fail Errors.OverflowError{"regional HLOD exceeds the renderer index range"}
        }

        func reserveBatch!{T}(table: *Array!{T}, added: u64)
        {
            let total = table.count + added
            if total > table.capacity
            {
                table.reserve(Math.max(total, table.capacity * 2))
            }
        }

        let streaming = renderer.ensureMeshStreaming()
        reserveBatch(ref renderer.primitives, primitives)
        reserveBatch(ref renderer.deformation.primitives, primitives)
        reserveBatch(ref renderer.meshFirst, meshes)
        reserveBatch(ref streaming.meshes, primitives)

        // An entirely resident scene may have no lookup table yet. Its meshes
        // must remain usable between a reservation and the first mount.
        reserveBatch(ref streaming.byPrimitive, renderer.primitives.count - streaming.byPrimitive.count + primitives)
        if streaming.byPrimitive.count < renderer.primitives.count
        {
            streaming.start(renderer.primitives.count, false, streaming.meshes.count)
        }

        reserveBatch(ref world.primitiveBoxes, primitives)
        reserveBatch(ref world.meshBoxes, meshes)
        reserveBatch(ref world.meshFirst, meshes)
        reserveBatch(ref world.targetFirst, meshes)
        reserveBatch(ref renderer.cellMeshRefs, meshes)
        if renderer.rayScene.uploaded
        {
            reserveBatch(ref renderer.rayScene.primitives, primitives)
            reserveBatch(ref renderer.rayScene.deformation, primitives)
            reserveBatch(ref renderer.rayScene.emission, primitives)
            reserveBatch(ref renderer.rayScene.errors, primitives)
            reserveBatch(ref renderer.rayScene.spans, primitives)
        }

        if let images = renderer.imageStreaming
        {
            reserveBatch(ref images.texelScales, primitives)
        }
    }

    private mtd appendHlodBatch(scene: *Scene, added: u64)
    {
        let renderer = unwrap .renderer
        let world    = unwrap .world
        if let images = renderer.imageStreaming
        {
            images.texelScales.resize(renderer.primitives.count + added)
        }

        // Capture bounds before transferring the deferred ranges to the renderer.
        world.appendMeshCatalog(scene)
        renderer.appendStreamedMeshes(scene, 0, renderer.defaultMaterial, null, scene.meshes.toSlice())
        renderer.resizeCellAssetRefs()
    }

    // Attaches a prepared region immediately, completing any steps already taken on this
    // controller. See [[Prism.WorldStreaming.mountHlodStep]] for lifetime and errors.
    mtd mountHlod(region: *HlodRegion)->Array!{HlodCell} fail
        where ends region.meshIds
    {
        return try .mountHlodStep(region, {Swag.U32.Max, Swag.U32.Max, 0})
    }

    // Advances a region between frames on the renderer thread. An empty result means
    // more work remains. Repeat on the same controller until the complete node array is
    // returned, then request selected nodes with [[Prism.WorldStreaming.prefetchHlod]].
    // Regions may be interleaved. Dropping a partial region leaves registered descriptors
    // dormant until the next upload. A completed region is consumed.
    //
    // The timer is checked after batches of up to 64 primitives or 128 nodes. A mesh is
    // indivisible. Table growth can exceed the time limit. Use [[Prism.WorldStreaming.reserveHlod]]
    // during loading to reserve the expected cumulative catalog capacity.
    //
    // Fails before advancing with BadParameterError for zero count limits, an empty or
    // consumed region, a different controller, grid mismatch or unknown material, or
    // OverflowError for catalog overflow.
    mtd mountHlodStep(region: *HlodRegion, budget: HlodMountBudget = {})->Array!{HlodCell} fail
        where ends region.meshIds
    {
        if not budget.maxPrimitives or
           not budget.maxNodes or
           region.nodes.isEmpty() or
           region.cellSize != .cellSize or
           (region.owner and region.owner != .mountId)
        {
            fail Errors.BadParameterError{"invalid HLOD budget, region, controller or grid"}
        }

        let renderer = unwrap .renderer
        if region.requiredMaterials > renderer.defaultMaterial
        {
            fail Errors.BadParameterError{"unknown regional HLOD material"}
        }

        var watch: Time.Stopwatch
        if budget.maxMicroseconds
        {
            watch.start()
        }

        let world = unwrap .world
        if region.remainingParts
        {
            try .reserveHlodTables(region.remainingMeshes(), region.remainingParts)
            region.owner = .mountId
        }

        // Keep the immediate path free of intermediate scenes.
        if not budget.maxMicroseconds and
           region.meshIds.isEmpty() and
           region.remainingParts <= budget.maxPrimitives and
           region.nodes.count <= budget.maxNodes
        {
            let first = cast(u32, world.meshBoxes.count)
            .appendHlodBatch(ref region.catalog, region.remainingParts)
            for ref node in region.nodes
            {
                node.placements[0].mesh += first
            }

            region.remainingParts = 0
            region.catalog.meshes.free()
            region.meshIds.free()
            return #move region.nodes
        }

        var used: u64
        while region.remainingParts
        {
            var batch: Scene
            var added: u64
            while region.remainingMeshes()
            {
                let mesh  = ref region.catalog.meshes[region.meshIds.count]
                let count = mesh.primitives.count
                if (used + added and used + added + count > budget.maxPrimitives) or
                   (budget.maxMicroseconds and added and added + count > 64)
                {
                    break
                }

                region.meshIds.add(cast(u32, world.meshBoxes.count + batch.meshes.count))
                batch.meshes.add(#move deref mesh)
                added += count
            }

            if not added
            {
                return {}
            }

            .appendHlodBatch(ref batch, added)
            used += added
            region.remainingParts -= added
            if budget.maxMicroseconds and watch.elapsedMicroseconds() >= budget.maxMicroseconds
            {
                return {}
            }
        }

        let end = Math.min(region.nodes.count, region.nextNode + budget.maxNodes)
        while region.nextNode < end
        {
            let placement = ref region.nodes[region.nextNode].placements[0]
            placement.mesh  = region.meshIds[placement.mesh]
            region.nextNode += 1
            if budget.maxMicroseconds and
               region.nextNode % 128 == 0 and
               watch.elapsedMicroseconds() >= budget.maxMicroseconds
            {
                break
            }
        }

        if region.nextNode != region.nodes.count
        {
            return {}
        }

        // Every mesh was moved into a batch. Skip a linear drop of empty
        // slots on the frame that publishes the completed region.
        region.catalog.meshes.count = 0
        region.nextNode = 0
        region.meshIds.free()
        region.catalog.meshes.free()
        return #move region.nodes
    }
}
