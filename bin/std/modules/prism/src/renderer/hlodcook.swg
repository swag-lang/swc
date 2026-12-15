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
                 outputs: [..] HlodOutput, ratio, maxError: f32, disk: bool) fail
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
                let builder = ref builders[instance.group]
                builder.addKey("source", key)
                builder.add("transform", Swag.makeSlice(cast([*] const u8, ref instance.transform), #sizeof(Matrix4x4)))
            }
        }

        var files = Streaming.FileSource.create({threads: 1})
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
            // the regular restore path.
            if disk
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

            var mesh = catch read(ref files, found.path.toString(), output.key)
            {
                cache.remove(cooker(), output.key)
                continue
            }

            output.mesh = #move mesh
            output.cached = true
        }
    }

    private func checkedIndex(path: string, key: Cook.Key)->Streaming.Pack.Index fail
    {
        let index = try Streaming.Pack.Index.load(path)
        let resource = index.find(Resource)
        if index.producer != cooker().producer() or index.key != key.value64() or
           resource == Streaming.Pack.NoResource or index.resourceKind(resource) != cast(u32, CookedSection.Hlod)
        {
            fail Errors.InvalidFormatError{"invalid HLOD cook pack"}
        }

        return index
    }

    private func countParts(path: string, key: Cook.Key)->u64 fail
    {
        let index = try checkedIndex(path, key)
        let resource = index.find(Resource)
        let descriptor = index.descriptor(resource)
        var count: u64
        if descriptor.count == #sizeof(u64)
        {
            Memory.copy(ref count, descriptor.buffer, #sizeof(u64))
        }

        return count <= index.resourceSize(resource) / #sizeof(HlodPart) ? count : 0
    }

    func read(files: *Streaming.FileSource, path: string, key: Cook.Key)->Mesh fail
    {
        let index = try checkedIndex(path, key)
        var source: Streaming.Pack.Source
        source.open(index, path, files)
        let payload = try source.readResource(Resource)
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

    func publish(cache: *Cook.Cache, output: *const HlodOutput) fail
    {
        var payload, bytes: Array!{u8}
        for ref part in output.mesh.primitives
        {
            let entry = try encodeHlodPart(part, 0, ref bytes)
            payload.add(Swag.makeSlice(cast([*] const u8, ref entry), #sizeof(HlodPart)))
            payload.add(bytes.toSlice())
        }

        var writer = Streaming.Pack.Writer.create(cooker().producer(), output.key.value64())
        var parts: [1] [..] const u8 = [payload.toSlice()]
        let count = output.mesh.primitives.count
        let descriptor = Swag.makeSlice(cast([*] const u8, ref count), #sizeof(u64))
        writer.add(cast(u32, CookedSection.Hlod), Resource, parts, descriptor)
        let pack = writer.finish()
        cache.publish(cooker(), output.key, pack.toSlice())
    }
}
