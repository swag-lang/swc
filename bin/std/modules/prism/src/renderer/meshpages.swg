#global internal

using Core, Core.Math, Assets

struct MeshRegionLevel
{
    part:       Streaming.Pack.Range
    chunk:      u32
    error:      f32
    indexCount: u32
}

struct MeshRegion
{
    bounds:    Bounds
    resource:  u32
    levels:    Array!{MeshRegionLevel}     // Coarsest first.
    slot:      u32 = NoLevel     // Entry in Renderer.meshLevels.
    resident:  u32 = NoLevel
    requested: u32 = NoLevel
    wanted:    u32 = NoLevel
    priority:  f32
    request:   Streaming.Request
}

struct MeshRegionDemand
{
    region:   u32
    level:    u32
    priority: f32
}

struct MeshRegionLoad
{
    mesh:   u32
    region: u32
    level:  u32 = NoLevel
}

func readMeshRegions(pack: *const Streaming.Pack.Index, indexCount: u32)->Array!{MeshRegion}
{
    var result: #returntype
    var indices = 0_u64
    for resource in pack.resourceCount() where pack.resourceKind(cast(u32, resource)) == cast(u32, CookedSection.MeshRegions)
    {
        let id         = cast(u32, resource)
        let descriptor = pack.descriptor(id)
        let parts      = pack.partCount(id)
        let chunks     = pack.resourceChunks(id)
        var chunkIndex = chunks.first
        if chunks.count == 0
        {
            return {}
        }

        let lastChunk = chunks.first + chunks.count - 1
        var chunk     = pack.chunk(chunkIndex)
        var offset    = 0_u64
        var firstPart = 0_u32
        while offset < descriptor.count
        {
            const HeaderSize = #sizeof(Bounds) + #sizeof(CookedMeshDescriptor)
            if descriptor.count - offset < HeaderSize
            {
                return {}
            }

            var region = MeshRegion{resource: id}
            var header: CookedMeshDescriptor
            Memory.copy(ref region.bounds, descriptor.buffer + offset, #sizeof(Bounds))
            Memory.copy(ref header, descriptor.buffer + offset + #sizeof(Bounds), #sizeof(CookedMeshDescriptor))
            let size = HeaderSize + cast(u64, header.levels) * #sizeof(CookedMeshLevel)
            if size > descriptor.count - offset or
               header.levels > parts - firstPart or
               region.bounds.isEmpty() or
               not Math.isFinite(region.bounds.radius())
            {
                return {}
            }

            let levels = MeshCook.levelsOf(descriptor[offset + #sizeof(Bounds) until offset + size])
            if not levels.count
            {
                return {}
            }

            var previous = 0_u32
            var error    = Swag.F32.Max
            for level, number in levels
            {
                let part = pack.part(id, firstPart + cast(u32, number))
                while chunkIndex < lastChunk and part.offset >= chunk.start + chunk.outputSize
                {
                    chunkIndex += 1
                    chunk      = pack.chunk(chunkIndex)
                }

                if part.offset < chunk.start or
                   part.offset > chunk.start + chunk.outputSize or
                   part.size < #sizeof(StreamedGeometry) or
                   part.size > chunk.start + chunk.outputSize - part.offset or
                   part.size != level.bytes or
                   level.indexCount <= previous or
                   level.indexCount % 3 or
                   level.indexCount > MeshPageCook.RegionTriangles * 3 or
                   not Math.isFinite(level.error) or
                   level.error < 0 or
                   level.error > error
                {
                    return {}
                }

                previous = level.indexCount
                error    = level.error
                region.levels.add({part, chunkIndex, level.error, level.indexCount})
            }

            offset    += size
            firstPart += header.levels
            indices   += previous
            result.add(#move region)
        }

        if firstPart != parts
        {
            return {}
        }
    }

    return indices == indexCount ? result : Array!{MeshRegion}{}
}

// The pack writes regions in spatial order. Group testing skips runs of culled regions.
func meshRegionGroups(regions: [..] const MeshRegion)->Array!{Bounds3}
{
    var result: #returntype
    for group in (regions.count + MeshPageCook.RegionsPerResource - 1) / MeshPageCook.RegionsPerResource
    {
        var bounds: Bounds
        let first = group * MeshPageCook.RegionsPerResource
        let end   = Math.min(first + MeshPageCook.RegionsPerResource, regions.count)
        for ref region in regions[first until end]
        {
            bounds.add(region.bounds)
        }

        result.add({min: bounds.min, max: bounds.max})
    }

    return result
}

private impl Renderer
{
    mtd addMeshPageDraw(item: DrawItem, level: u32 = NoLevel)
    {
        .meshPageDraws.add(item)
        .meshPageDrawLevels.add(level)
    }

    // Plans the camera's draws of a dense primitive. When the visible subset would save
    // enough triangles to justify several draws, ask for its regions. Switch only once
    // all visible regions have a resident level. The classic mesh covers the wait.
    mtd measureMeshRegions(world: *const RenderWorld, item: DrawItem, viewProjection: Matrix4x4, meshIndex: u32, scale: f32, eye: Vector3, pixels: f32, draw: bool = false)->bool
    {
        let streaming = unwrap .meshStreaming
        let streamed  = ref streaming.meshes[meshIndex]
        if streamed.regions.isEmpty() or
           not streamed.pack or
           streamed.regionsFailed or
           streamed.priority <= 0 or
           .materials[.primitives[item.primitive].material].transparent
        {
            return false
        }

        let error   = streaming.levelError
        var classic = streamed.levels.count - 1
        while classic and (error == 0 or streamed.levels[classic].error * scale > error)
        {
            classic -= 1
        }

        let indexLimit    = cast(u64, streamed.levels[classic].indexCount) * 2 / 3
        let fallbackBytes = streamed.levels.back().bytes
        let transform     = world.transforms[item.instance]
        let frustum       = Frustum3.fromMatrix(transform.multiplied(viewProjection))
        let worldScale    = largestScale(transform)
        .meshPageDemand.clear()
        var indices = 0_u64
        var minimum = 0_u64
        var ready   = true
        for group, number in streamed.regionGroups where frustum.intersects(group)
        {
            let first = number * MeshPageCook.RegionsPerResource
            let end   = Math.min(first + MeshPageCook.RegionsPerResource, streamed.regions.count)
            for index in first until end
            {
                let region = ref streamed.regions[index]
                if not frustum.intersects({min: region.bounds.min, max: region.bounds.max})
                {
                    continue
                }

                let bounds   = region.bounds.transformed(transform)
                let radius   = bounds.radius()
                let nearest  = Math.max((bounds.center() - eye).length() - radius, 0.0001)
                let measure  = pixels * worldScale / nearest
                let priority = pixels * radius / nearest * streamed.priority
                var level    = 0_u32
                while level + 1 < region.levels.count and (error == 0 or region.levels[level].error * measure > error)
                {
                    level += 1
                }

                indices += region.levels[level].indexCount
                minimum += region.levels[0].part.size
                if minimum + fallbackBytes > .meshMemoryBudget or indices > indexLimit
                {
                    return false
                }

                ready = ready and region.resident != NoLevel
                .meshPageDemand.add({cast(u32, index), level, priority})
            }
        }

        if draw
        {
            if not ready
            {
                return false
            }

            for demand in .meshPageDemand
            {
                .addMeshPageDraw(item, streamed.regions[demand.region].slot)
            }

            return true
        }

        for demand in .meshPageDemand
        {
            let region = ref streamed.regions[demand.region]
            if region.wanted == NoLevel
            {
                streaming.pageDemand.add({meshIndex, demand.region})
                region.wanted = demand.level
            }
            else
            {
                region.wanted = Math.max(demand.level, region.wanted)
            }

            region.priority = Math.max(demand.priority, region.priority)
        }

        return true
    }

    mtd expandRegionalDraws(world: *const RenderWorld, viewProjection: Matrix4x4)
    {
        .meshPageDrawLevels.clear()
        if not .meshStreaming or not .meshStreaming.hasRegions
        {
            return
        }

        let streaming = .meshStreaming
        .meshPageDraws.clear()
        for item in .drawItems
        {
            if item.primitive < streaming.byPrimitive.count
            {
                let index = streaming.byPrimitive[item.primitive]
                if index != MeshStreaming.NotStreamed
                {
                    let view = .screenMeasure(world, item.instance, item.primitive, .lodEye, .lodPixels, 1)
                    if view.seen and .measureMeshRegions(world, deref item, viewProjection, index, view.scale, .lodEye, .lodPixels, draw: true)
                    {
                        continue
                    }
                }
            }

            .addMeshPageDraw(deref item)
        }

        var original   = #move .drawItems
        .drawItems     = #move .meshPageDraws
        .meshPageDraws = #move original
    }

    // Gives visible region levels the space left by the existing mesh plan, most needed
    // first. Out-of-view pages are released. When the preferred level does not fit, a
    // smaller one can still cover the region.
    mtd pumpMeshRegions(streaming: *MeshStreaming, room: u64, spent: *u64) fail
    {
        for load in streaming.previousPages
        {
            let region = ref streaming.meshes[load.mesh].regions[load.region]
            if region.wanted == NoLevel
            {
                .dropMeshRegion(streaming, region)
            }
        }

        var resident = 0_u64
        .meshPageKeys.clear()
        for ref load, number in streaming.pageDemand
        {
            let mesh   = ref streaming.meshes[load.mesh]
            let region = ref mesh.regions[load.region]
            load.level = NoLevel
            if not mesh.pack or mesh.regionsFailed or mesh.priority <= 0
            {
                .dropMeshRegion(streaming, region)
                continue
            }

            if region.resident != NoLevel
            {
                resident += .meshLevels[region.slot].bytes
            }

            .meshPageKeys.add((cast(u64, ~orderedBits(region.priority)) << 32) | number)
        }

        let classic   = .meshResidentBytes() - resident
        var remaining = classic < .meshMemoryBudget ? Math.min(room, .meshMemoryBudget - classic) : 0
        Slice.sort(.meshPageKeys.toSlice())
        for key in .meshPageKeys
        {
            let load   = ref streaming.pageDemand[key & 0xFFFF_FFFF]
            let region = ref streaming.meshes[load.mesh].regions[load.region]
            var level  = region.wanted
            while level and region.levels[level].part.size > remaining
            {
                level -= 1
            }

            let bytes = region.levels[level].part.size
            if bytes > remaining
            {
                .dropMeshRegion(streaming, region)
                continue
            }

            remaining  -= bytes
            load.level = level
            if region.resident != NoLevel and region.levels[region.resident].part.size > bytes
            {
                .releaseMeshRegion(streaming, region)
            }
        }

        for key in .meshPageKeys
        {
            let load = streaming.pageDemand[key & 0xFFFF_FFFF]
            let mesh = ref streaming.meshes[load.mesh]
            if load.level != NoLevel and not mesh.regionsFailed
            {
                try .pumpMeshRegion(streaming, mesh, ref mesh.regions[load.region], load.level, spent)
            }
        }
    }

    mtd dropMeshRegion(streaming: *MeshStreaming, region: *MeshRegion)
    {
        if region.request.isValid()
        {
            streaming.loader.release(region.request)
            region.request   = {}
            region.requested = NoLevel
        }

        .releaseMeshRegion(streaming, region)
    }

    mtd releaseMeshRegion(streaming: *MeshStreaming, region: *MeshRegion)
    {
        if region.resident != NoLevel
        {
            .releaseLevel(ref .meshLevels[region.slot])
            region.resident = NoLevel
            streaming.residentRegions -= 1
        }
    }

    mtd pumpMeshRegion(streaming: *MeshStreaming, mesh: *StreamedMesh, region: *MeshRegion, level: u32, spent: *u64) fail
    {
        let target = region.levels[level]
        if region.requested != level
        {
            if region.request.isValid()
            {
                streaming.loader.release(region.request)
                region.request   = {}
                region.requested = NoLevel
            }
        }

        if level == region.resident
        {
            return
        }

        if not region.request.isValid()
        {
            let pack  = unwrap mesh.pack
            let index = pack.packIndex()
            let chunk = index.chunk(target.chunk)

            // Each consumer holds a ticket on the same decoded chunk, including when
            // different regions request different levels within that chunk.
            let identity: [2] u64 = [index.key, chunk.fileOffset]
            let key = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref identity), #sizeof(identity)), 0xA29B_0418_5EAE_9815)
            region.request = streaming.loader.request({source: pack,
                                                       resource: index.resourceName(region.resource),
                                                       offset: chunk.start,
                                                       size: chunk.outputSize,
                                                       priority: MeshStreaming.CoarsePriority + Math.log2(Math.max(region.priority, 1)),
                                                       key: key})
            region.requested = level
            return
        }

        switch streaming.loader.state(region.request)
        {
        case .Failed:
            mesh.regionsFailed = true
            .dropMeshRegion(streaming, region)

        case .Ready:
            if deref spent and deref spent + target.part.size > .meshUploadBudget
            {
                return
            }

            let data     = streaming.loader.data(region.request)
            let chunk    = (unwrap mesh.pack).packIndex().chunk(target.chunk)
            let offset   = target.part.offset - chunk.start
            let geometry = catch geometryOf(data[offset until offset + target.part.size])
            {
                mesh.regionsFailed = true
                .dropMeshRegion(streaming, region)
                return
            }

            let head = geometry.head
            if head.indexCount != target.indexCount or
               head.vertexCount > MeshPageCook.RegionTriangles * 3 or
               head.extraSets > 3 or
               head.extraCount != head.vertexCount * (head.extraSets * 2 + (head.hasColors ? 4 : 0))
            {
                mesh.regionsFailed = true
                .dropMeshRegion(streaming, region)
                return
            }

            for index in geometry.view.indices where index >= geometry.view.vertices.count
            {
                mesh.regionsFailed = true
                .dropMeshRegion(streaming, region)
                return
            }

            let buffers = try .createGeometry(geometry.view)
            if region.slot == NoLevel
            {
                region.slot = cast(u32, .meshLevels.count)
                .meshLevels.add(GpuMeshLevel{})
            }

            .releaseMeshRegion(streaming, region)
            let slot = ref .meshLevels[region.slot]
            deref slot = {vertices: buffers.vertices, extras: buffers.extras, indices: buffers.indices,
                          indexCount: target.indexCount, error: target.error, bytes: buffers.bytes}
            .meshLevelBytes += buffers.bytes
            deref spent     += target.part.size
            streaming.bytes += target.part.size
            region.resident = level
            streaming.residentRegions += 1
            streaming.loader.release(region.request)
            region.request   = {}
            region.requested = NoLevel

        default:
            break
        }
    }
}
