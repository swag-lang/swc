#global public

using Core, Core.Math

// Metadata of a world pack with streamable geometry, images and placement cells.
//
// Open packs on a loading thread. Mount them on the render thread with
// [[Prism.WorldStreaming.mountPack]]. Keep the pack file available and unchanged while the
// renderer uses it.
#[Swag.Opaque]
struct WorldPack
{
    internal const Producer = 0x505249534D43454C_u64
    internal const Resource = "catalog.glb"
    internal const CellKind = 1_u32

    // Input for one stored placement cell in [[Prism.WorldPack.write]].
    public struct Cell
    {
        public
        {
            coordinate: WorldCell     // Grid coordinate used to load this cell.
            placements: [..] const StreamCellPlacement     // Cell-local transforms and pack-local mesh indices, borrowed for the write.
        }
    }

    path:  String
    index: Streaming.Pack.Index
    scene: Scene
}

impl WorldPack
{
    // Writes an asset pack from a self-contained GLB with file-backed static meshes and images.
    //
    // Run during asset preparation. The GLB is stored in individually checked chunks so a
    // runtime reader can fetch the catalog and referenced byte ranges independently.
    func write(path: string, glb: [..] const u8) fail
    {
        try write(path, glb, [])
    }

    // Writes the GLB and one independently readable placement resource per nonempty cell.
    //
    // The cell coordinates must be distinct and the placements must name meshes in the catalog.
    // The transforms are finite affine matrices relative to the cell origin. Empty cells use no
    // storage. Mesh buffers and images remain in the GLB and are shared across cells.
    // External buffer and image URIs and inline data that requires eager meshes or images
    // cause the write to fail before publication.
    func write(path: string, glb: [..] const u8, cells: [..] const Cell) fail
    {
        if not Gltf.isGlb(glb)
        {
            fail Errors.InvalidFormatError{"a Prism world pack needs a GLB catalog"}
        }

        let meshes = try validateCatalog(glb, readMeshes: cells.count != 0)
        var key    = Hash.xxHash64(glb)
        if cells.count
        {
            var coordinates: HashSet!{u64}
            for cell in cells
            {
                let id = cell.coordinate.id()
                if coordinates.contains(id)
                {
                    fail Errors.BadParameterError{"a world pack cannot contain a cell twice"}
                }

                discard coordinates.add(id)
                for placement in cell.placements where not validPlacement(placement, meshes)
                {
                    fail Errors.BadParameterError{"a world pack cell has an unknown mesh or an invalid transform"}
                }

                if cell.placements.count
                {
                    let name = cellName(cell.coordinate)
                    key = Hash.xxHash64(name.toSlice(), key)
                    key = Hash.xxHash64(StreamCellPlacement.bytesOf(cell.placements), key)
                }
            }
        }

        var writer = Streaming.Pack.Writer.create(Producer, key)
        let catalog: [1] [..] const u8 = [glb]
        writer.add(0, Resource, catalog)
        for cell in cells where cell.placements.count
        {
            let name = cellName(cell.coordinate)
            let parts: [1] [..] const u8 = [StreamCellPlacement.bytesOf(cell.placements)]
            writer.add(CellKind, name.toString(), parts)
        }

        try writer.save(path)
    }

    // Pack reads resolve ranges in the installed file. Reject references that would need
    // a source directory before either writer creates or replaces the output.
    internal func validateCatalog(glb: [..] const u8, readMeshes: bool)->u64 fail
    {
        let read = func|glb|(offset: u64, destination: [..] u8)->bool fail
        {
            if offset > glb.count or destination.count > glb.count - offset
            {
                return false
            }

            Slice.copy(destination, glb[offset until offset + destination.count])
            return true
        }
        let layout = try Gltf.readGlbLayout(glb.count, read)

        struct ResourceTable
        {
            buffers: Array!{CatalogUri}
            images:  Array!{CatalogUri}
        }

        // Mesh indices in the runtime catalog follow the GLB's table.
        struct PlacementCatalog
        {
            buffers: Array!{CatalogUri}
            images:  Array!{CatalogUri}
            meshes:  Array!{Gltf.MeshEntry}
        }

        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        let json = glb[layout.json.offset until layout.json.offset + layout.json.size]
        if readMeshes
        {
            let catalog = try decoder.readAll!{PlacementCatalog}(json)
            defer Memory.delete(catalog)
            try validateCatalogResources(glb.count, read, catalog.buffers.toSlice(), catalog.images.toSlice())
            return catalog.meshes.count
        }

        let catalog = try decoder.readAll!{ResourceTable}(json)
        defer Memory.delete(catalog)
        try validateCatalogResources(glb.count, read, catalog.buffers.toSlice(), catalog.images.toSlice())
        return 0
    }

    private func validateCatalogResources(size: u64, read: func||(u64, [..] u8)->bool fail,
                                          buffers, images: [..] const CatalogUri) fail
    {
        let inlineBuffers = try validateCatalogUris(buffers, "buffer")
        let inlineImages  = try validateCatalogUris(images, "image")
        if inlineBuffers or inlineImages
        {
            // Inline bytes can be harmless, for example on an unused image. Apply the same
            // streamability check as the installed pack, without a file stamp during preflight.
            let options = ImportOptions{documentPath: Resource, deferMeshBuffers: true, deferImageFiles: true}
            let scene = try Gltf.loadGlbRanges(size, null, options, read, stampImages: false)
            try validateStreamable(ref scene)
        }
    }

    private func validateCatalogUris(entries: [..] const CatalogUri, kind: string)->bool fail
    {
        var inlineData = false
        for entry, index in entries
        {
            let uri = entry.uri.toString()
            if not uri.count
            {
                continue
            }

            if not Utf8.startsWith(uri, "data:")
            {
                let message = Format.toString("world pack catalog % % refers to the external file \"%\"", kind, index, uri)
                fail Errors.UnsupportedFormatError{Errors.mkString(message)}
            }

            inlineData = true
        }

        return inlineData
    }

    // Loads the placements of one grid cell from the pack without reading the others.
    //
    // Run on a loading thread. Pass [[Prism.WorldPackMount.firstMesh]] after mounting the pack
    // to produce renderer mesh indices for [[Prism.WorldStreaming.prefetchCell]]. The result
    // owns its placements. Missing cells return an empty array. Fails when the records are
    // damaged, name an invalid mesh, or exceed `maxPlacements`.
    mtd const loadCell(coordinate: WorldCell, firstMesh: u32 = 0, maxPlacements: u32 = 1_000_000)->Array!{StreamCellPlacement} fail
    {
        let name     = cellName(coordinate)
        let resource = .index.find(name)
        if resource == Streaming.Pack.NoResource
        {
            return {}
        }

        let size   = .index.resourceSize(resource)
        let layout = try .placementLayout(resource, firstMesh, maxPlacements)

        var result: #returntype
        if not layout.count
        {
            return result
        }

        result.resize(layout.count)
        var files = Streaming.FileSource.create()
        var source: Streaming.Pack.Source
        source.openBorrowed(ref .index, .path.toString(), ref files)
        if layout.compactSide
        {
            var packed: Array!{u8}
            packed.resizeUninitialized(size)
            try source.readInto(name.toString(), packed.toSlice())
            try decodeCompactPlacements(result.toSlice(), packed.toSlice(), layout.compactSide, .scene.meshes.count, firstMesh)
        }
        else
        {
            try source.readInto(name.toString(), Swag.makeSlice(cast([*] u8, result.storage()), size))
            try resolvePlacements(result.toSlice(), .scene.meshes.count, firstMesh)
        }

        return result
    }

    internal mtd const placementLayout(resource, firstMesh, limit: u32)->struct {count: u64, compactSide: f32} fail
    {
        let descriptor  = .index.descriptor(resource)
        var compactSide = 0.0_f32
        if descriptor.count
        {
            if descriptor.count != #sizeof(CompactCell)
            {
                fail Errors.InvalidFormatError{"a compact world cell has an invalid descriptor size"}
            }

            let format = Streaming.Pack.readRaw!{CompactCell}(descriptor, 0)
            if format.version != CompactCell.Version or
               not Math.isFinite(format.side) or
               format.side <= 0 or
               format.side > CompactCell.MaximumCellSize
            {
                fail Errors.InvalidFormatError{"a compact world cell has an invalid format or size"}
            }

            compactSide = format.side
        }

        let size   = .index.resourceSize(resource)
        let stride = compactSide ? #sizeof(CompactPlacement) : #sizeof(StreamCellPlacement)
        let count  = size / stride
        if .index.resourceKind(resource) != CellKind or
           size % stride or
           count > limit or
           cast(u64, firstMesh) + .scene.meshes.count > Swag.U32.Max
        {
            fail Errors.InvalidFormatError{"a world pack cell exceeds its placement range"}
        }

        return {count, compactSide}
    }

    internal func decodeCompactPlacements(placements: [..] StreamCellPlacement, bytes: [..] const u8, side: f32, meshes: u64, firstMesh: u32) fail
    {
        if bytes.count != placements.count * #sizeof(CompactPlacement)
        {
            fail Errors.InvalidFormatError{"a compact world cell has an invalid size"}
        }

        for ref placement, index in placements
        {
            let compact = Streaming.Pack.readRaw!{CompactPlacement}(bytes, index * #sizeof(CompactPlacement))
            deref placement = try compact.decode(side, meshes, firstMesh)
        }
    }

    internal func resolvePlacements(placements: [..] StreamCellPlacement, meshes: u64, firstMesh: u32) fail
    {
        for ref placement in placements
        {
            if not validPlacement(placement, meshes)
            {
                fail Errors.InvalidFormatError{"a world pack cell has an unknown mesh or an invalid transform"}
            }

            placement.mesh += firstMesh
        }
    }

    internal func cellName(coordinate: WorldCell)->String => Format.toString("placements-v1.%", coordinate.id())

    internal func validPlacement(placement: *const StreamCellPlacement, meshes: u64)->bool
    {
        let transform = ref placement.transform
        if placement.mesh >= meshes or
           transform.m[0, 3] != 0 or
           transform.m[1, 3] != 0 or
           transform.m[2, 3] != 0 or
           transform.m[3, 3] != 1
        {
            return false
        }

        for row in 4
        {
            for column in 3 where not Math.isFinite(transform.m[row, column])
            {
                return false
            }
        }

        return true
    }

    // Reads a world's catalog from `path`, deferring geometry and image data to the renderer.
    //
    // Fails for a missing or invalid pack or for a catalog with assets that require eager
    // decoding. `options` bounds the import. The two file deferral options are always enabled.
    // Cell placement payloads remain on disk until [[Prism.WorldPack.loadCell]] reads them.
    func open(path: string, options: ImportOptions = {})->WorldPack fail
    {
        // The deferred ranges are read long after the current directory may have changed.
        var location = try Path.absolute(path)
        var index    = try Streaming.Pack.Index.load(location)
        let resource = index.find(Resource)
        if index.producer != Producer or resource == Streaming.Pack.NoResource
        {
            fail Errors.InvalidFormatError{"the pack has no Prism world catalog"}
        }

        var files: Streaming.FileSource = Streaming.FileSource.create()
        var scene = try readCatalog(ref index, resource, location, ref files, options)
        try validateStreamable(ref scene)
        return {#move location, #move index, #move scene}
    }

    private func validateStreamable(scene: *const Scene) fail
    {
        for mesh, meshIndex in scene.meshes
        {
            for primitive, primitiveIndex in mesh.primitives where primitive.deferred.isEmpty()
            {
                let message = Format.toString("world pack catalog mesh % primitive % cannot be streamed by range", meshIndex, primitiveIndex)
                fail Errors.UnsupportedFormatError{Errors.mkString(message)}
            }
        }

        for material in scene.materials
        {
            for reference in material.textures
            {
                let image = scene.imageOf(reference)
                if image < scene.images.count and (image >= scene.imageFiles.count or scene.imageFiles[image].path.isEmpty())
                {
                    let message = Format.toString("world pack catalog image % cannot be streamed by range", image)
                    fail Errors.UnsupportedFormatError{Errors.mkString(message)}
                }
            }
        }
    }

    internal func readCatalog(index: *const Streaming.Pack.Index, resource: u32, path: string, files: Streaming.ISource, options: ImportOptions)->Scene fail
    {
        var source: Streaming.Pack.Source
        source.openBorrowed(index, path, files)
        var reader  = WorldCatalogReader{index: index, resource: resource, source: ref source, loader: Streaming.Loader.create({manual: true})}
        let catalog = ref reader
        var located = options
        located.documentPath     = path
        located.deferMeshBuffers = true
        located.deferImageFiles  = true
        return try Gltf.loadGlbRanges(index.resourceSize(resource), null, located, func|catalog|(offset, destination)->bool fail
        {
            return catalog.read(offset, destination)
        })
    }
}

private struct CatalogUri
{
    uri: String
}

private struct CatalogChunk
{
    start: u64
    bytes: Array!{u8}
}

// Only the opening reads share these bytes. Large uncached spans still go to the
// existing pack reader as one request.
private struct WorldCatalogReader
{
    index:    *const Streaming.Pack.Index
    resource: u32
    source:   Streaming.ISource
    loader:   Streaming.Loader
    cached:   [4] CatalogChunk
    next:     u64
}

private impl WorldCatalogReader
{
    mtd readRange(offset: u64, destination: [..] u8)->bool
    {
        let request = .loader.request({source: .source, resource: WorldPack.Resource, offset: offset, size: destination.count})
        defer .loader.release(request)
        .loader.waitFor(request)
        let data = .loader.data(request)
        if data.count != destination.count
        {
            return false
        }

        Memory.copy(destination.buffer, data.buffer, data.count)
        return true
    }

    mtd read(offset: u64, destination: [..] u8)->bool
    {
        let entry = .index.resources[.resource]
        if offset > entry.size or destination.count > entry.size - offset
        {
            return destination.count == 0
        }

        var position = offset
        var output   = destination
        while output.count
        {
            var end    = position + output.count
            var copied = 0_u64
            for ref line in .cached where not line.bytes.isEmpty()
            {
                if line.start > position
                {
                    end = Math.min(end, line.start)
                    continue
                }

                let skip = position - line.start
                if skip < line.bytes.count
                {
                    copied = Math.min(line.bytes.count - skip, output.count)
                    Memory.copy(output.buffer, line.bytes.toSlice().buffer + skip, copied)
                    break
                }
            }

            if not copied
            {
                let size = end - position
                if size <= Streaming.Pack.ChunkSize
                {
                    let chunk = .index.chunk(.index.chunkAt(entry, position))
                    let slot  = ref .cached[.next]
                    .next = (.next + 1) % .cached.count
                    slot.bytes.resize(chunk.outputSize)
                    if not .readRange(chunk.start, slot.bytes.toSlice())
                    {
                        slot.bytes.clear()
                        return false
                    }

                    slot.start = chunk.start
                    continue
                }

                if not .readRange(position, output[0 until size])
                {
                    return false
                }

                copied = size
            }

            position += copied
            output   = output[copied until output.count]
        }

        return true
    }
}
