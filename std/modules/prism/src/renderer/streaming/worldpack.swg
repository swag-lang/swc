#global public

using Core

// Metadata of a self-contained world pack whose geometry and images can be streamed later.
//
// Open packs on a loading thread. Mount them on the render thread with
// [[Prism.WorldStreaming.mountPack]]. Keep the pack file available and unchanged while the
// renderer uses it.
#[Swag.Opaque]
struct WorldPack
{
    internal const Producer = 0x505249534D43454C_u64
    internal const Resource = "catalog.glb"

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
        if not Gltf.isGlb(glb)
        {
            fail Errors.InvalidFormatError{"a Prism world pack needs a GLB catalog"}
        }

        var writer = Streaming.Pack.Writer.create(Producer, Hash.xxHash64(glb))
        var parts: [1] [..] const u8 = [glb]
        writer.add(0, Resource, parts)
        try writer.save(path)
    }

    // Reads a world's catalog from `path`, deferring geometry and image data to the renderer.
    //
    // Fails for a missing or invalid pack or for a catalog with assets that require eager
    // decoding. `options` bounds the import. The two file deferral options are always enabled.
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

        for mesh in scene.meshes
        {
            for primitive in mesh.primitives where primitive.deferred.isEmpty()
            {
                fail Errors.UnsupportedFormatError{"a Prism world pack contains geometry that cannot be streamed by range"}
            }
        }

        for material in scene.materials
        {
            for reference in material.textures
            {
                let image = scene.imageOf(reference)
                if image < scene.images.count and (image >= scene.imageFiles.count or scene.imageFiles[image].path.isEmpty())
                {
                    fail Errors.UnsupportedFormatError{"a Prism world pack contains an image that cannot be streamed by range"}
                }
            }
        }

        return {#move location, #move index, #move scene}
    }

    internal func readCatalog(index: *const Streaming.Pack.Index, resource: u32, path: string, files: Streaming.ISource, options: ImportOptions)->Scene fail
    {
        var source: Streaming.Pack.Source
        source.open(deref index, path, files)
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
