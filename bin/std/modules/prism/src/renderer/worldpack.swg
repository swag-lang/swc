#global public

using Core, Assets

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
        var index    = try Streaming.Pack.Index.load(path)
        let resource = index.find(Resource)
        if index.producer != Producer or resource == Streaming.Pack.NoResource
        {
            fail Errors.InvalidFormatError{"the pack has no Prism world catalog"}
        }

        var files:  Streaming.FileSource = Streaming.FileSource.create()
        var source: Streaming.Pack.Source
        source.open(index, path, ref files)
        var loader    = Streaming.Loader.create({})
        let streaming = ref loader
        let pack      = ref source
        var located   = options
        located.documentPath     = path
        located.deferMeshBuffers = true
        located.deferImageFiles  = true
        var scene = try Gltf.loadGlbRanges(index.resourceSize(resource), null, located, func|streaming, pack|(offset, destination)->bool fail
        {
            if not destination.count
            {
                return true
            }

            let request = streaming.request({source: pack, resource: Resource, offset: offset, size: destination.count})
            defer streaming.release(request)
            streaming.waitFor(request)
            let data = streaming.data(request)
            if data.count != destination.count
            {
                return false
            }

            Memory.copy(destination.buffer, data.buffer, data.count)
            return true
        })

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

        return {String.from(path), #move index, #move scene}
    }
}
