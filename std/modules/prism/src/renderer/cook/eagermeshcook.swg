#global internal

using Core, Core.Math, Swag

// Geometry already decoded by an importer. Keep only the original positions
// and indices needed by the partitioner, and move the built GPU streams.
#[Swag.NoCopy]
struct EagerMeshCook
{
    primitive: Primitive
    streams: GeometryStreams
    head: StreamedGeometry
    memory: Shared!{Cook.MemoryCharge}
    baseOnly: bool
}

impl EagerMeshCook
{
    func key(geometry: GeometryView, head: StreamedGeometry, rawPages = false)->Cook.Key
    {
        var builder = Cook.KeyBuilder.create(MeshCook.cooker())
        builder.addNumber("decoded hierarchy", MeshPageCook.LayoutVersion)
        if rawPages
        {
            builder.addNumber("raw mesh pages", 1)
        }

        builder.addNumber("simplifier", MeshSimplifier.CookVersion)
        let build = buildIdentity()
        builder.add("build", build.toSlice())
        builder.add("geometry code generation", geometryCookCodegen())
        builder.add("descriptor", Swag.makeSlice(cast([*] const u8, ref head), #sizeof(StreamedGeometry)))
        for stream in geometry.streams()
        {
            builder.add("stream", stream)
        }
        return builder.finish()
    }

    mtd publish(context: *Streaming.DecodeContext, cook: MeshCook, cache: *Cook.Cache)->bool
    {
        if context.isCancelled() or not MeshPageCook.supports(ref .primitive)
        {
            return false
        }

        let geometry = .streams.view(.primitive.indices.toSlice())
        if .baseOnly
        {
            // No file decode or pack writer in this path. Keep only the
            // coarsest valid classic level and never cache it as a hierarchy.
            var classic = MeshCook.cookLevels(.head, .streams, geometry.indices, .primitive.bounds().radius(), [])
            var base: CookedMesh
            base.infos.add(classic.infos.back())
            base.levels.add(#move classic.levels[classic.levels.count - 1])
            appendCookedMesh(ref context.output, base, false)
            return true
        }

        let dag = MeshPageCook.build(ref .primitive, .head, geometry, context, uploadReady: cook.rawPages)
        // The hierarchy and its cuts read the streams and the indices, not this owned copy.
        .primitive.positions.free()
        var checked: CookedMesh
        if not cookMeshHierarchy(ref checked, dag, .head, geometry, context, baseOnly: true) or context.isCancelled()
        {
            return false
        }

        // Make the coarsest cut available without waiting for the cache
        // writer. The remaining levels will be read back from the pack.
        appendCookedMesh(ref context.output, checked, true)
        cook.enqueuePack(checked, dag, cache, context)
        return context.publication.state() != .Unqueued
    }
}

// Camera and shadow cuts can draw opaque and masked materials. If a
// selectable variant needs transparency, keep classic geometry for the
// entire material family so a switch does not depend on cluster residency.
func canPageMaterials(primitive: *const Primitive, materials: [..] const GpuMaterial, material, variantMaterialCount: u32)->bool
{
    if materials[material].transparent
    {
        return false
    }

    for variant in primitive.variants where variant.material < variantMaterialCount and materials[variant.material].transparent
    {
        return false
    }

    return true
}

impl Renderer
{
    // Keeps a lookup key for drawable imported geometry. A cold cook keeps its
    // owned snapshot only after admitting the source and workspace together.
    mtd prepareEagerMesh(sceneMesh: *const Mesh, primitive: *const Primitive, gpu: *const GpuPrimitive, index: u32,
                         materials: [..] const GpuMaterial, streams: *GeometryStreams, texelScales: maybe *const ([4] f32))->StreamedMesh
        where ends streams
    {
        let cache = .cookCache
        if not cache or not .cooking.meshes or not .device.features().storageBuffers or
           primitive.indices.count < MeshPageCook.MinTriangles * 3 or
           primitive.indices.count > Swag.U32.Max or primitive.indices.count % 3 or
           primitive.positions.count > Swag.U32.Max or primitive.positions.isEmpty() or
           sceneMesh.isSkinned() or sceneMesh.targetCount()
        {
            return {}
        }

        if not canPageMaterials(primitive, materials, gpu.material, cast(u32, materials.count - 1))
        {
            return {}
        }

        for vertex in primitive.indices where vertex >= primitive.positions.count
        {
            return {}
        }

        let view = streams.view(primitive.indices.toSlice())
        let scales = texelScales ? deref texelScales : coordinateScales(primitive)
        let head = geometryHead(view, gpu.center, scales)
        let eagerBytes = view.byteCount()
        let key = EagerMeshCook.key(view, head, .cooking.rawMeshPages)
        var input: maybe *EagerMeshCook
        var limited = false
        if not cache.hasLocalCook(MeshCook.cooker(), key)
        {
            if not .cooking.onDemand
            {
                return {}
            }

            let counts = PrimitiveFile{vertexCount: primitive.positions.count, indexCount: primitive.indices.count}
            let workspace = MeshCook.workingBytes(ref counts, true)
            let owned = Cook.addWorkingBytes(eagerBytes, primitive.positions.count, #sizeof(Vector3))
            var memory = cache.reserveCookMemory(Cook.addWorkingBytes(workspace, owned, 1))
            limited = not memory.hasValue()
            if limited
            {
                // The input is decoded. A classic reduction needs no source
                // ranges, decompression workspace or hierarchy construction.
                let vertices = Cook.addWorkingBytes(owned, counts.vertexCount, 320)
                memory = cache.reserveCookMemory(Cook.addWorkingBytes(vertices, Math.max(counts.indexCount, counts.vertexCount), 48))
            }

            if memory.hasValue()
            {
                let source = Memory.new!{EagerMeshCook}()
                source.baseOnly = limited
                source.primitive.positions = primitive.positions
                source.primitive.indices = primitive.indices
                source.head = head
                source.memory = memory
                source.streams = #move deref streams
                input = source
            }
        }

        let name = sceneMesh.name.isEmpty() ? Format.toString("Primitive %", index) : sceneMesh.name
        return {profileName: name, primitive: index, eager: input,
                eagerIndices: cast(u32, primitive.indices.count), eagerBudgetLimited: limited,
                cook: {key: key, paged: true, rawPages: .cooking.rawMeshPages}}
    }
}

impl MeshStreaming
{
    mtd lookupEagerMesh(index: u32)
    {
        let mesh = ref .meshes[index]
        let cache = unwrap .cache
        let cook = mesh.cook
        .forget(mesh.head)
        mesh.stage = .Header
        mesh.looking = true
        mesh.requested = .coarsePriority(mesh)
        mesh.head = .loader.request({priority: mesh.requested, profileAsset: mesh.profileName, profileType: .Mesh,
                                     profileStage: "Look up cooked mesh",
                                     decode: func|cache, cook|(context: *Streaming.DecodeContext) fail
                                     {
                                         let cancelled = context.cancellationFlag()
                                         let found = cache.lookup(MeshCook.cooker(), cook.key, ref context.profile,
                                                                  coalesceTouch: true, allowEncodedShared: true, cancelled: cancelled)
                                         if not context.isCancelled()
                                         {
                                             context.output = found.encode()
                                         }
                                     }})
        .owners.add(mesh.head.id(), index)
    }

    mtd loadEagerMesh(index: u32, cooking: bool)
    {
        let mesh = ref .meshes[index]
        let input = mesh.eager
        mesh.eager = null
        let cook = mesh.cook
        if cooking
        {
            let joined = .loader.joinContent(cook.key.digest, mesh.requested)
            if joined.isValid()
            {
                Memory.delete(input)
                mesh.stage = .Whole
                mesh.request = joined
                .owners.add(joined.id(), index)
                return
            }
        }

        if not cooking or not input
        {
            Memory.delete(input)
            mesh.stage = .Failed
            if cooking
            {
                mesh.limitedCook = true
                reportViewCook(.activity, .Meshes, .Unavailable, generation: .cookGeneration)
                if mesh.eagerBudgetLimited
                {
                    .cache?.noteLimitedMeshCook()
                    reportViewMeshLoadFailure(.activity, mesh.profileName, "The mesh cook could not reserve its source and workspace.", generation: .cookGeneration)
                }
                else
                {
                    reportViewMeshLoadFailure(.activity, mesh.profileName, "No cluster result is available.", generation: .cookGeneration)
                }
            }
            return
        }

        let source: *EagerMeshCook = input
        let cache = unwrap .cache
        let activity = .activity
        let generation = .cookGeneration
        mesh.stage = .Whole
        let desc = Streaming.RequestDesc{priority: mesh.requested, cookMemory: source.memory,
                                        profileAsset: mesh.profileName, profileType: .Mesh,
                                        queued: func|activity, generation|() { reportViewCook(activity, .Meshes, .Queued, generation: generation) },
                                        skipped: func|source, activity, generation|(_: Streaming.RequestFailureKind)
                                        {
                                            Memory.delete(source)
                                            reportViewCook(activity, .Meshes, .Dropped, generation: generation)
                                        },
                                        decode: func|source, cache, cook, activity, generation|(context: *Streaming.DecodeContext) fail
                                        {
                                            defer Memory.delete(source)
                                            reportViewActivity(activity, .Meshes, generation: generation)
                                            reportViewCook(activity, .Meshes, .Started, generation: generation)
                                            let published = source.publish(context, cook, cache)
                                            reportViewCook(activity, .Meshes, context.isCancelled() ? .Cancelled :
                                                                             published ? .Finished : .Failed, generation: generation)
                                        }}
        if source.baseOnly
        {
            cache.noteLimitedMeshCook()
            mesh.request = .loader.request(desc)
        }
        else
        {
            mesh.request = .loader.requestContent(desc, cook.key.digest)
        }
        .owners.add(mesh.request.id(), index)
    }

    mtd finishEagerMesh(index: u32, request: Streaming.Request, ready: bool)
    {
        let mesh = ref .meshes[index]
        if ready and .loader.data(request).count
        {
            .ready.add(MeshDelivery{index, Whole, request})
            return
        }

        .forget(request)
        mesh.request = {}
        mesh.stage = .Failed
        mesh.limitedCook = true
        reportViewMeshLoadFailure(.activity, mesh.profileName, "The cluster cook did not produce a base level.", generation: .cookGeneration)
    }
}
