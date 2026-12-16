using Core, Core.Math, Assets

// A cache entry holds the local geometry of one unique block. Cell IDs, parent
// origins and child lists are rebuilt by the grid and never enter a cached mesh.
#[Swag.NoCopy]
struct HlodCook
{
    cache: maybe *Cook.Cache
}

impl HlodCook
{
    const Resource = "block"

    mtd opDrop()
    {
        if .cache
        {
            Memory.delete(.cache)
        }
    }

    func cooker()->Cook.Cooker => cookerOf("prism-hlod")

    // Hash each distinct source once, even when thousands of blocks use it.
    // File-backed inputs follow the mesh cook's decoding recipe and source index.
    private func sourceKey(cache: *Cook.Cache, mesh: *const Mesh)->Cook.Key fail
    {
        var builder = Cook.KeyBuilder.create(cooker())
        for ref part in mesh.primitives
        {
            if part.variants.count
            {
                fail Errors.BadParameterError{"HLOD requires a fixed material"}
            }

            builder.addNumber("material", part.material)
            if not part.deferred.isEmpty()
            {
                builder.addKey("geometry", try cache.keyOf(MeshCook.recipe(ref part.deferred, false)))
                continue
            }

            builder.addNumber("layout", try hlodLayout(part, part.material))
            builder.add("positions", hlodBytes(part.positions.toSlice()))
            builder.add("normals", hlodBytes(part.normals.toSlice()))
            builder.add("tangents", hlodBytes(part.tangents.toSlice()))
            builder.add("colors", hlodBytes(part.colors.toSlice()))
            for ref set in part.texCoordSets
            {
                builder.add("uv", hlodBytes(set.toSlice()))
            }

            builder.add("indices", hlodBytes(part.indices.toSlice()))
        }

        return builder.finish()
    }

    // Follow the same order as geometry emission. A change to one source
    // invalidates only the groups containing it.
    func restore(cache: *Cook.Cache, scene: *const Scene, batches: [..] const HlodBatch,
                 outputs: [..] HlodOutput, ratio, maxError: f32, disk: bool, repair: [..] const bool) fail
    {
        cache.register(cooker())
        var base = Cook.KeyBuilder.create(cooker())
        let build = buildIdentity()
        base.add("build", build.toSlice())
        base.addNumber("ratio", cast #bit (u32, ratio))
        base.addNumber("error", cast #bit (u32, maxError))
        var builders: Array!{Cook.KeyBuilder}
        builders.resize(outputs.count)
        builders.fill(base)
        for ref batch in batches
        {
            let key = try sourceKey(cache, ref scene.meshes[batch.mesh])
            for ref instance in batch.instances
            {
                if disk
                {
                    outputs[instance.group].remaining += scene.meshes[batch.mesh].primitives.count
                }

                let builder = ref builders[instance.group]
                builder.addKey("source", key)
                builder.add("transform", Swag.makeSlice(cast([*] const u8, ref instance.transform), #sizeof(Matrix4x4)))
            }
        }

        for ref output, index in outputs
        {
            output.key = builders[index].finish()
            let found = cache.lookup(cooker(), output.key)
            if not found.isHit()
            {
                continue
            }

            // The regional index precedes geometry. Count the parts without
            // expanding every block. Older packs have no descriptor and use
            // the regular restore path, as do blocks that failed verification.
            if disk and (not repair.count or not repair[index])
            {
                let count = catch countParts(found.path.toString(), output.key) orelse 0_u64
                if count
                {
                    output.cachePath = found.path
                    output.partCount = count
                    output.cached    = true
                    continue
                }
            }

            var mesh = catch read(found.path.toString(), output.key)
            {
                cache.remove(cooker(), output.key)
                continue
            }

            output.mesh = #move mesh
            output.cached = true
        }
    }

    private func checkIndex(index: *const Streaming.Pack.Index, key: Cook.Key) fail
    {
        let resource = index.find(Resource)
        if index.producer != cooker().producer() or index.key != key.value64() or
           resource == Streaming.Pack.NoResource or index.resourceKind(resource) != cast(u32, CookedSection.Hlod)
        {
            fail Errors.InvalidFormatError{"invalid HLOD cook pack"}
        }
    }

    private func countParts(path: string, key: Cook.Key)->u64 fail
    {
        let index = try Streaming.Pack.Index.load(path)
        try checkIndex(ref index, key)
        let resource = index.find(Resource)
        let descriptor = index.descriptor(resource)
        var count: u64
        if descriptor.count == #sizeof(u64)
        {
            Memory.copy(ref count, descriptor.buffer, #sizeof(u64))
        }

        return count <= index.resourceSize(resource) / #sizeof(HlodPart) ? count : 0
    }

    private func readPayload(path: string, key: Cook.Key)->Array!{u8} fail
    {
        // One pack holds exactly one block. Read it synchronously in one pass
        // and use the normal pack reader for integrity checks and decompression.
        var stream = try File.open(path, .Open, .Read, .Read | .Delete)
        var pack: Array!{u8}
        pack.resize(try stream.size())
        if not try stream.readExactAt(0, pack.toSlice())
        {
            fail Errors.InvalidFormatError{"truncated HLOD cook pack"}
        }

        let index = try Streaming.Pack.Index.parse(pack.toSlice())
        try checkIndex(ref index, key)
        var files: Streaming.MemorySource
        files.add(path, pack.toSlice())
        var source: Streaming.Pack.Source
        source.open(index, path, ref files)
        return try source.readResource(Resource)
    }

    func read(path: string, key: Cook.Key)->Mesh fail
    {
        let payload = try readPayload(path, key)
        let bytes = payload.toSlice()
        var mesh: Mesh
        var offset: u64
        while offset < bytes.count
        {
            if bytes.count - offset < #sizeof(HlodPart)
            {
                fail Errors.InvalidFormatError{"incomplete cooked HLOD part"}
            }

            var entry: HlodPart
            Memory.copy(ref entry, bytes.buffer + offset, #sizeof(HlodPart))
            offset += #sizeof(HlodPart)
            let size = hlodSize(entry.flags, entry.vertices, entry.indices)
            if size > bytes.count - offset or entry.sets > 29 or ((entry.flags >> 3) >> entry.sets) or entry.indices % 3
            {
                fail Errors.InvalidFormatError{"invalid cooked HLOD layout"}
            }

            let file = PrimitiveFile{vertexCount: entry.vertices, indexCount: entry.indices,
                                     hlod: true, hlodFlags: entry.flags, hlodSets: entry.sets, hlodDigest: entry.digest}
            var ranges: [1] [..] const u8 = [bytes[offset until offset + size]]
            var part = try file.decodeHlod(ranges)
            part.material = entry.material
            mesh.primitives.add(#move part)
            offset += size
        }

        if mesh.primitives.isEmpty()
        {
            fail Errors.InvalidFormatError{"empty HLOD cook pack"}
        }

        return mesh
    }

    // A shared source can finish thousands of blocks. Release each completed
    // mesh before processing the next instance. Cache writes are best effort,
    // so retain owned geometry when there is no local pack to read back.
    func publishBlock(cache: *Cook.Cache, output: *HlodOutput) fail
    {
        try publish(cache, output)
        output.cached = true
        let path = cache.localPath(cooker(), output.key)
        if path.count and File.exists(path.toString())
        {
            output.cachePath = path
            output.partCount = output.mesh.primitives.count
            output.mesh = {}
            output.others = {}
        }
    }

    // Encode directly after each header slot. Appending geometry can move
    // the allocation, so keep only the offset until the digest is available.
    private func addBlock(writer: *Streaming.Pack.Writer, mesh: *const Mesh) fail
    {
        var payload: Array!{u8}
        for ref part in mesh.primitives
        {
            let offset = payload.count
            payload.resize(offset + #sizeof(HlodPart))
            let entry = try appendHlodPart(part, 0, ref payload)
            Memory.copy(payload.storage() + offset, ref entry, #sizeof(HlodPart))
        }

        var parts: [1] [..] const u8 = [payload.toSlice()]
        let count = mesh.primitives.count
        let descriptor = Swag.makeSlice(cast([*] const u8, ref count), #sizeof(u64))
        writer.add(cast(u32, CookedSection.Hlod), Resource, parts, descriptor)
    }

    func publish(cache: *Cook.Cache, output: *const HlodOutput) fail
    {
        var writer = Streaming.Pack.Writer.create(cooker().producer(), output.key.value64())
        // The writer owns its copy. Drop the staging buffer before compression.
        try addBlock(ref writer, ref output.mesh)
        let pack = writer.finish()
        cache.publish(cooker(), output.key, pack.toSlice())
    }
}
