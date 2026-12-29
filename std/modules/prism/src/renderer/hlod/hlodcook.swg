using Core, Core.Math

// A single temporary stream for finished blocks that cannot rely on a local pack.
// The regional index fixes the final offsets only after all counts are known.
#[Swag.NoCopy]
struct HlodSpool
{
    destination: string
    file:        File.FileStream
    written:     u64
    limit:       u64
    pending:     Array!{u8}
    memory:      Shared!{Cook.MemoryCharge}
    standalone:  bool     // The last retry must survive further cache eviction.
}

impl HlodSpool
{
    mtd opDrop()
    {
        if .file.isOpen()
        {
            .file.close()
            catch File.delete(.file.name.toString())
        }
    }

    mtd reset()
    {
        .pending = {}
        .memory  = {}
        .written = 0
    }

    mtd store(output: *HlodOutput) fail
    {
        let start = .pending.count
        try HlodCook.encode(ref output.mesh, ref .pending)
        try .finishStore(output, start)
    }

    mtd storePayload(output: *HlodOutput, payload: *Array!{u8}) fail
        where .pending keeps payload
    {
        let start = .pending.count
        if start
        {
            .pending.add(payload.toSlice())
        }
        else
        {
            .pending = #move deref payload
        }

        try .finishStore(output, start)
    }

    private mtd finishStore(output: *HlodOutput, start: u64) fail
    {
        output.spoolOffset = .written + start
        output.spoolLength = .pending.count - start

        // Batch small blocks. The last batch can be read straight from memory.
        if .pending.count < .limit
        {
            return
        }

        if not .file.isOpen()
        {
            let path = Format.toString("%.%{X016}.tmp", .destination, Guid64.random().value)
            .file = try File.open(path.toString(), .CreateNew, .ReadWrite, .Zero)
        }

        try .file.writeAllAt(.written, .pending.toSlice())
        .written += .pending.count
        .pending = {}
    }

    mtd payload(offset, length: u64, scratch: *Array!{u8})->[..] const u8 fail
        where result from me or scratch
    {
        if offset >= .written
        {
            let start = offset - .written
            return .pending.toSlice()[start until start + length]
        }

        scratch.resize(length)
        let payload = scratch.toSlice()
        if not try .file.readExactAt(offset, payload)
        {
            fail Errors.InvalidFormatError{"truncated HLOD cook pack"}
        }

        return payload
    }
}

// A cache entry holds the local geometry of one unique block. Cell IDs, parent
// origins and child lists are rebuilt by the grid and never enter a cached mesh.
#[Swag.NoCopy]
struct HlodCook
{
    cache:    maybe *Cook.Cache
    spool:    maybe *HlodSpool
    onDemand: bool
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
    mtd restore(scene: *const Scene, batches: [..] const HlodBatch, outputs: [..] HlodOutput, ratio, maxError: f32, disk: bool, repair: [..] const bool, charges: maybe *Array!{Shared!{Cook.MemoryCharge}} = null) fail
    {
        let cache = unwrap .cache
        cache.register(cooker())
        var base  = Cook.KeyBuilder.create(cooker())
        let build = buildIdentity()
        base.add("build", build.toSlice())
        base.add("geometry code generation", geometryCookCodegen())
        base.addNumber("simplifier", MeshSimplifier.CookVersion)
        base.addNumber("affine shading frame", 1)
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
            let found = cache.lookup(cooker(), output.key, null, copyShared: not charges, allowEncodedShared: true)
            if not found.isHit()
            {
                continue
            }

            var charge: Shared!{Cook.MemoryCharge}
            if charges
            {
                let index = catch parseCookedIndex(found.path, cache) { continue }
                catch checkIndex(ref index, output.key) { continue }
                let resource = index.find(Resource)
                let bytes = Cook.addWorkingBytes(Cook.addWorkingBytes(16 * 1024, index.fileSize(), 2),
                                                 index.resourceSize(resource), 4)
                charge = cache.reserveCookMemory(bytes)
                if not charge.hasValue()
                {
                    continue
                }
            }

            // The regional index precedes geometry. Count the parts without
            // expanding every block. Older packs have no descriptor and use
            // the regular restore path, as do blocks that failed verification.
            if disk and not cache.packTier(found.path) and not (.spool and .spool.standalone) and (not repair.count or not repair[index])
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

            if .spool
            {
                // Validate before staging so damaged hits become ordinary
                // misses. Temporary file errors must propagate to the caller.
                var bytes: Array!{u8}
                output.partCount = catch readChecked(found.path.toString(), output.key, ref bytes, cache)
                {
                    cache.remove(cooker(), output.key)
                    continue
                }

                try .spool.storePayload(output, ref bytes)
            }
            else
            {
                output.mesh = catch read(found.path.toString(), output.key, cache)
                {
                    cache.remove(cooker(), output.key)
                    continue
                }
            }

            output.cached = true
            if charges
            {
                charges.add(charge)
            }
        }
    }

    private func checkIndex(index: *const Streaming.Pack.Index, key: Cook.Key) fail
    {
        let resource = index.find(Resource)
        if index.producer != cooker().producer() or
           index.key != key.value64() or
           resource == Streaming.Pack.NoResource or
           index.resourceKind(resource) != cast(u32, CookedSection.Hlod)
        {
            fail Errors.InvalidFormatError{"invalid HLOD cook pack"}
        }
    }

    private func countParts(path: string, key: Cook.Key)->u64 fail
    {
        let index = try Streaming.Pack.Index.load(path)
        try checkIndex(ref index, key)
        let resource   = index.find(Resource)
        let descriptor = index.descriptor(resource)
        var count: u64
        if descriptor.count == #sizeof(u64)
        {
            Memory.copy(ref count, descriptor.buffer, #sizeof(u64))
        }

        return count <= index.resourceSize(resource) / #sizeof(HlodPart) ? count : 0
    }

    func readPayload(path: string, key: Cook.Key, cache: maybe *Cook.Cache = null)->Array!{u8} fail
    {
        if cache and cache.packTier(path)
        {
            let index = try parseCookedIndex(path, cache)
            try checkIndex(ref index, key)
            let files: Streaming.ISource = unwrap cache.packTier(path)
            var source: Streaming.Pack.Source
            source.open(index, path, files)
            return try source.readResource(Resource)
        }

        // One pack holds exactly one block. Read it synchronously in one pass
        // and use the normal pack reader for integrity checks and decompression.
        var stream = try File.open(path, .Open, .Read, .Read | .Delete)
        var pack: Array!{u8}
        pack.resize(try stream.size())
        let payload = pack.toSlice()
        if not try stream.readExactAt(0, payload)
        {
            fail Errors.InvalidFormatError{"truncated HLOD cook pack"}
        }

        return try unpack(path, key, payload)
    }

    private func unpack(path: string, key: Cook.Key, pack: [..] const u8)->Array!{u8} fail
    {
        let index = try Streaming.Pack.Index.parse(pack)
        try checkIndex(ref index, key)
        var files: Streaming.MemorySource
        files.add(path, pack)
        var source: Streaming.Pack.Source
        source.open(index, path, ref files)
        return try source.readResource(Resource)
    }

    func read(path: string, key: Cook.Key, cache: maybe *Cook.Cache = null)->Mesh fail
    {
        let payload = try readPayload(path, key, cache)
        return try decode(payload.toSlice())
    }

    // Cook packs and temporary blocks have the same interleaved headers
    // and geometry. Borrow one range at a time from the caller's payload.
    func nextPart(bytes: [..] const u8, offset: *u64, entry: *HlodPart)->[..] const u8 fail
        where result from bytes
    {
        if bytes.count - deref offset < #sizeof(HlodPart)
        {
            fail Errors.InvalidFormatError{"incomplete cooked HLOD part"}
        }

        Memory.copy(entry, bytes.buffer + deref offset, #sizeof(HlodPart))
        deref offset += #sizeof(HlodPart)
        let start = deref offset
        let size  = hlodSize(entry.flags, entry.vertices, entry.indices)
        if size > bytes.count - start or
           not entry.vertices or
           not entry.indices or
           entry.sets > 29 or
           ((entry.flags >> 3) >> entry.sets) or
           entry.indices % 3
        {
            fail Errors.InvalidFormatError{"invalid cooked HLOD layout"}
        }

        deref offset += size
        return bytes[start until start + size]
    }

    func checkedPart(payload: [..] const u8, cursor: *u64, entry: *HlodPart)->[..] const u8 fail
        where result from payload
    {
        let geometry = try nextPart(payload, cursor, entry)
        if Hash.xxHash64(geometry) != entry.digest
        {
            fail Errors.InvalidFormatError{"invalid HLOD primitive payload"}
        }

        let start   = geometry.count - cast(u64, entry.indices) * #sizeof(u32)
        let indices = Swag.makeSlice(cast([*] const u32, geometry.buffer + start), entry.indices)
        for index in indices where index >= entry.vertices
        {
            fail Errors.InvalidFormatError{"HLOD index exceeds its vertex range"}
        }

        return geometry
    }

    private func readChecked(path: string, key: Cook.Key, bytes: *Array!{u8}, cache: *Cook.Cache)->u64 fail
    {
        deref bytes = try readPayload(path, key, cache)
        if not bytes.count
        {
            fail Errors.InvalidFormatError{"empty HLOD cook pack"}
        }

        var cursor, count: u64
        while cursor < bytes.count
        {
            var entry: HlodPart
            discard try checkedPart(bytes.toSlice(), ref cursor, ref entry)
            count += 1
        }

        return count
    }

    func decode(bytes: [..] const u8)->Mesh fail
    {
        var mesh:   Mesh
        var offset: u64
        while offset < bytes.count
        {
            var entry: HlodPart
            let geometry = try nextPart(bytes, ref offset, ref entry)
            let file     = PrimitiveFile{vertexCount: entry.vertices, indexCount: entry.indices,
                                         hlod: true, hlodFlags: entry.flags, hlodSets: entry.sets, hlodDigest: entry.digest}
            var ranges: [1] [..] const u8 = [geometry]
            var part = try file.decodeHlod(ranges)
            part.material = entry.material
            mesh.primitives.add(#move part)
        }

        if mesh.primitives.isEmpty()
        {
            fail Errors.InvalidFormatError{"empty HLOD cook pack"}
        }

        return mesh
    }

    // Publish normally even on the final retry. Only defer the read when
    // the regional export can still recover from another eviction.
    mtd finishBlock(output: *HlodOutput) fail
    {
        let count = output.mesh.primitives.count
        output.cached = true
        if .onDemand and .spool and .spool.standalone
        {
            discard try publish(unwrap .cache, output, consume: true, snapshot: .spool)
        }
        else if .onDemand
        {
            let cache = unwrap .cache
            var pack  = try publish(cache, output, consume: true)
            let path  = cache.localPath(cooker(), output.key)
            if path.count and File.exists(path.toString())
            {
                output.cachePath = path
            }
            else
            {
                // Keep the exact bytes sent to the cache without recooking.
                var bytes = try unpack(Resource, output.key, pack.toSlice())
                pack = {}
                if not .spool
                {
                    output.mesh = try decode(bytes.toSlice())
                    return
                }

                try .spool.storePayload(output, ref bytes)
            }
        }
        else if .spool
        {
            try .spool.store(output)
        }
        else
        {
            return
        }

        output.partCount = count
        output.mesh      = {}
        output.others    = {}
    }

    // Encode directly after each header slot. Appending geometry can move
    // the allocation, so keep only the offset until the digest is available.
    func encode(mesh: *const Mesh, payload: *Array!{u8}) fail
    {
        for ref part in mesh.primitives
        {
            let offset = payload.count
            payload.resize(offset + #sizeof(HlodPart))
            let entry = try appendHlodPart(part, 0, payload)
            Memory.copy(payload.storage() + offset, ref entry, #sizeof(HlodPart))
        }
    }

    private func addBlock(writer: *Streaming.Pack.Writer, output: *HlodOutput, consume: bool, snapshot: maybe *HlodSpool) fail
    {
        var payload: Array!{u8}
        let count = output.mesh.primitives.count
        try encode(ref output.mesh, ref payload)

        // Disk exports only need the encoded bytes from this point on.
        // Release vertex buffers before the pack writer copies its input.
        if consume
        {
            output.mesh = {}
        }

        var parts: [1] [..] const u8 = [payload.toSlice()]
        let descriptor = Swag.makeSlice(cast([*] const u8, ref count), #sizeof(u64))
        writer.add(cast(u32, CookedSection.Hlod), Resource, parts, descriptor)
        if snapshot
        {
            try snapshot.storePayload(output, ref payload)
        }
    }

    func publish(cache: *Cook.Cache, output: *HlodOutput, consume: bool = false, snapshot: maybe *HlodSpool = null)->Array!{u8} fail
    {
        var writer = Streaming.Pack.Writer.create(cooker().producer(), output.key.value64())

        // The writer owns its copy. Drop the staging buffer before compression.
        try addBlock(ref writer, output, consume, snapshot)
        var pack = writer.finish()
        cache.publish(cooker(), output.key, pack.toSlice())
        return #move pack
    }
}
