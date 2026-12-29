#global public

using Core

impl ITargetSelection for CpuDevice
{
    mtd impl selectTarget(desc: TargetDesc)->TargetDesc fail => try .chosenTarget(desc)
}

impl IDevice for CpuDevice
{
    mtd impl features()->DeviceFeatures => .caps

    // One heap of `heapSize` bytes, local to the device, holding the buffers, textures and targets.
    mtd impl memoryStatus()->DeviceMemory
    {
        var usage: u64
        for buffer in .buffers.items where buffer.live
        {
            usage += buffer.data.count
        }

        for texture in .textures.items where texture.live
        {
            usage += catch .textureBytes(texture.desc) orelse 0
        }

        for target in .targets.items where target.live
        {
            usage += targetBytes(target.desc)
        }

        var result = DeviceMemory{heapCount: 1}
        result.heaps[0] = {size: .heapSize, budget: .heapSize, usage: usage, deviceLocal: true}
        return result
    }

    mtd impl createBuffer(desc: BufferDesc, data: [..] const u8)->BufferHandle fail
    {
        let buffer = try .makeBuffer(desc, data)
        return {buffer.handleId}
    }

    mtd impl destroyBuffer(buffer: BufferHandle)
    {
        let owned = .buffers.find(buffer.id)
        if owned
        {
            .buffers.release(owned)
        }
    }

    mtd impl mapBuffer(buffer: BufferHandle)->[..] u8 fail
    {
        let owned = try .buffer(buffer)
        if owned.desc.memory == .Device
        {
            fail Errors.BadParameterError{"a buffer of device memory cannot be mapped"}
        }

        return Swag.makeSlice(owned.data.storage(), owned.desc.size)
    }

    mtd impl flushBuffer(buffer: BufferHandle, offset, size: u64) fail
    {
        let owned = try .buffer(buffer)
        if owned.desc.memory != .Upload or offset + size > owned.desc.size
        {
            fail Errors.BadParameterError{"the flushed range is not in a buffer of upload memory"}
        }
    }

    mtd impl invalidateBuffer(buffer: BufferHandle, offset, size: u64) fail
    {
        let owned = try .buffer(buffer)
        if owned.desc.memory != .Readback or offset + size > owned.desc.size
        {
            fail Errors.BadParameterError{"the invalidated range is not in a buffer of readback memory"}
        }
    }

    mtd impl bufferAddress(buffer: BufferHandle)->u64
    {
        let owned = .buffers.find(buffer.id)
        return owned ? owned.address : 0
    }

    mtd impl writeBuffer(buffer: BufferHandle, offset: u64, data: [..] const u8) fail
    {
        let owned = try .buffer(buffer)
        if owned.desc.memory != .Device or offset + data.count > owned.desc.size
        {
            fail Errors.BadParameterError{"the written range is not in a buffer of device memory"}
        }

        if data.count
        {
            Memory.copy(owned.data.storage() + offset, data.buffer, data.count)
        }
    }

    mtd impl writeBufferRanges(buffer: BufferHandle, writes: [..] const BufferWrite) fail
    {
        let owned = try .buffer(buffer)
        for write in writes where owned.desc.memory != .Device or write.offset + write.data.count > owned.desc.size
        {
            fail Errors.BadParameterError{"a written range is not in a buffer of device memory"}
        }

        for write in writes where write.data.count
        {
            Memory.copy(owned.data.storage() + write.offset, write.data.buffer, write.data.count)
        }
    }

    mtd impl createTexture(desc: TextureDesc, pixels: [..] const u8)->TextureHandle fail
    {
        let expected = try .pixelBytes(desc)
        if pixels.count and pixels.count != expected
        {
            fail Errors.BadParameterError{"texture pixels do not match the texture size"}
        }

        let texture = try .makeTexture(desc)
        defer #fail .textures.release(texture)
        if pixels.count
        {
            try .fillTexture(texture, pixels)
        }

        return {texture.handleId}
    }

    mtd impl destroyTexture(texture: TextureHandle)
    {
        let owned = .textures.find(texture.id)
        if owned
        {
            .textures.release(owned)
        }
    }

    mtd impl writeTexture(view: TextureView, pixels: [..] const u8) fail
    {
        let (texture, width, height) = try .textureView(view)
        if pixels.count != texture.desc.format.byteCount(width, height)
        {
            fail Errors.BadParameterError{"texture pixels do not match the size of the level"}
        }

        try .writeImage(ref texture.texture, view.level, imageOf(texture.desc.dimension, view), pixels)
    }

    mtd impl copyTextureLevels(source: TextureHandle, sourceLevel: u32, target: TextureHandle, targetLevel: u32, count: u32) fail
    {
        let from = try .texture(source)
        let dest = try .texture(target)
        let fits = from.desc.format == dest.desc.format and
                   from.desc.dimension == dest.desc.dimension and
                   from.images == dest.images and
                   sourceLevel + count <= from.levels and
                   targetLevel + count <= dest.levels and
                   source.id != target.id
        if not fits
        {
            fail Errors.BadParameterError{"the copied levels do not match between the two textures"}
        }

        for level in count
        {
            let (width, height) = levelSize(from.desc.width, from.desc.height, sourceLevel + level)
            let (otherWidth, otherHeight) = levelSize(dest.desc.width, dest.desc.height, targetLevel + level)
            let slices = imagesAt(from, sourceLevel + level)
            if width != otherWidth or
               height != otherHeight or
               slices != imagesAt(dest, targetLevel + level)
            {
                fail Errors.BadParameterError{"a copied level does not have the same size in both textures"}
            }
        }

        for level in count
        {
            for image in imagesAt(from, sourceLevel + level)
            {
                try .writeImage(ref dest.texture, targetLevel + level, image, .readImage(ref from.texture, sourceLevel + level, image))
            }
        }
    }

    mtd impl readTextureTexels(view: TextureView)->TexelReadback fail
    {
        let (format, width, height, texels) = try .readView(view)
        var result: #returntype = {width: width, height: height, format: format}
        result.bytes.add(texels)
        return result
    }

    mtd impl readTextureBytes(view: TextureView, bytes: *Array!{u8}) fail
    {
        let (_, _, _, texels) = try .readView(view)
        bytes.add(texels)
    }

    mtd impl createSampler(desc: SamplerDesc)->SamplerHandle fail
    {
        let sampler = try .samplers.take()
        sampler.desc    = desc
        sampler.sampler = makeSampler(desc)
        return {sampler.handleId}
    }

    mtd impl destroySampler(sampler: SamplerHandle)
    {
        let owned = .samplers.find(sampler.id)
        if owned
        {
            .samplers.release(owned)
        }
    }

    mtd impl createTarget(desc: TargetDesc)->TargetHandle fail
    {
        let chosen = try .chosenTarget(desc)
        let target = try .makeTarget(chosen)
        return {target.handleId}
    }

    mtd impl destroyTarget(target: TargetHandle)
    {
        let owned = .targets.find(target.id)
        if owned
        {
            .dropTarget(owned)
        }
    }

    mtd impl targetDesc(target: TargetHandle)->TargetDesc fail
    {
        return (try .target(target)).desc
    }

    mtd impl bufferMemory(desc: BufferDesc)->MemoryRequirements fail
    {
        try .checkBuffer(desc)
        return {alignedSize(desc.size), CpuHeapAlignment, desc.memory == .Device}
    }

    mtd impl textureMemory(desc: TextureDesc)->MemoryRequirements fail
    {
        return {alignedSize(try .textureBytes(desc)), CpuHeapAlignment, true}
    }

    mtd impl targetMemory(desc: TargetDesc)->MemoryRequirements fail
    {
        let chosen = try .chosenTarget(desc)
        return {alignedSize(targetBytes(chosen)), CpuHeapAlignment, true}
    }

    mtd impl createHeap(kind: HeapKind, size: u64)->HeapHandle fail
    {
        if not size
        {
            fail Errors.BadParameterError{"a heap has no size"}
        }

        let heap = try .heaps.take()
        heap.kind = kind
        heap.size = size
        return {heap.handleId}
    }

    mtd impl destroyHeap(heap: HeapHandle)
    {
        let owned = .heaps.find(heap.id)
        if owned
        {
            .heaps.release(owned)
        }
    }

    mtd impl placeBuffer(desc: BufferDesc, heap: HeapHandle, offset: u64)->BufferHandle fail
    {
        if not desc.size or desc.memory != .Device
        {
            fail Errors.BadParameterError{"only a buffer of device memory with a size is placed in a heap"}
        }

        try .checkPlacement(try .heap(heap, .Buffers), alignedSize(desc.size), offset)
        let buffer = try .makeBuffer(desc, [])
        return {buffer.handleId}
    }

    mtd impl placeTexture(desc: TextureDesc, heap: HeapHandle, offset: u64)->TextureHandle fail
    {
        try .checkPlacement(try .heap(heap, .Images), alignedSize(try .textureBytes(desc)), offset)
        let texture = try .makeTexture(desc)
        return {texture.handleId}
    }

    mtd impl placeTarget(desc: TargetDesc, heap: HeapHandle, offset: u64)->TargetHandle fail
    {
        let chosen = try .chosenTarget(desc)
        try .checkPlacement(try .heap(heap, .Images), alignedSize(targetBytes(chosen)), offset)
        let target = try .makeTarget(chosen)
        return {target.handleId}
    }

    mtd impl createPipeline(desc: PipelineDesc)->PipelineHandle fail => try .createGraphics(desc)

    mtd impl createComputePipeline(desc: ComputePipelineDesc)->PipelineHandle fail => try .createCompute(desc)

    mtd impl destroyPipeline(pipeline: PipelineHandle)
    {
        let owned = .pipelines.find(pipeline.id)
        if owned
        {
            .pipelines.release(owned)
        }
    }

    mtd impl createTextureDescriptor(texture: TextureHandle)->Descriptor fail
    {
        discard try .texture(texture)
        return try .takeDescriptor(.Texture, {source: .Texture, id: texture.id})
    }

    mtd impl createTargetDescriptor(target: TargetHandle)->Descriptor fail
    {
        return try .createTargetColorDescriptor(target, 0)
    }

    mtd impl createTargetColorDescriptor(target: TargetHandle, color: u32)->Descriptor fail
    {
        let owned = try .target(target)
        if not owned.desc.sampled or color >= owned.desc.colorCount
        {
            fail Errors.BadParameterError{"a descriptor names a color image of a target that was not created sampled, or that it does not have"}
        }

        return try .takeDescriptor(.Texture, {source: .TargetColor, id: target.id, index: color})
    }

    mtd impl createTargetDepthDescriptor(target: TargetHandle)->Descriptor fail
    {
        let owned = try .target(target)
        if not owned.desc.sampledDepth
        {
            fail Errors.BadParameterError{"a descriptor names the depth image of a target that was not created with sampledDepth"}
        }

        return try .takeDescriptor(.Texture, {source: .TargetDepth, id: target.id})
    }

    mtd impl createStorageTextureDescriptor(texture: TextureHandle, level: u32)->Descriptor fail
    {
        let owned = try .texture(texture)
        if not owned.desc.storage or level >= owned.levels
        {
            fail Errors.BadParameterError{"a storage descriptor names a texture not created with storage, or a level it does not have"}
        }

        return try .takeDescriptor(.StorageTexture, {source: .StorageTexture, id: texture.id, index: level})
    }

    mtd impl createSamplerDescriptor(sampler: SamplerHandle)->Descriptor fail
    {
        if not sampler.isValid()
        {
            fail Errors.BadParameterError{"a sampler descriptor names no sampler"}
        }

        discard try .sampler(sampler)
        return try .takeDescriptor(.Sampler, {source: .Sampler, id: sampler.id})
    }

    mtd impl createBufferDescriptor(buffer: BufferHandle, offset, size: u64)->Descriptor fail
    {
        let owned = try .buffer(buffer)
        let range = try storageDescriptorRange(owned.desc.size, offset, size, .caps.maxStorageBufferBytes)
        return try .takeDescriptor(.Buffer, {source: .Buffer, id: buffer.id, offset: offset, size: range})
    }

    mtd impl createAccelerationStructureDescriptor(structure: AccelerationStructureHandle)->Descriptor fail
    {
        let owned = try .structure(structure)
        if owned.level != .Top
        {
            fail Errors.BadParameterError{"rays trace top level acceleration structures only"}
        }

        return try .takeDescriptor(.AccelerationStructure, {source: .AccelerationStructure, id: structure.id})
    }

    mtd impl destroyDescriptor(descriptor: Descriptor)
    {
        let table = cast(u32, descriptor.kind)
        if not descriptor.identity or table >= DescriptorTableCount or
           descriptor.index >= .tables[table].count or
           .tables[table][descriptor.index].identity != descriptor.identity
        {
            return
        }

        .tables[table][descriptor.index] = {}
        .tableFree[table].add(descriptor.index)
    }

    mtd impl createAccelerationStructure(desc: AccelerationStructureDesc)->AccelerationStructureHandle fail => try .makeStructure(desc)

    mtd impl destroyAccelerationStructure(structure: AccelerationStructureHandle)
    {
        let owned = .structures.find(structure.id)
        if owned
        {
            .structures.release(owned)
        }
    }

    mtd impl accelerationStructureAddress(structure: AccelerationStructureHandle)->u64
    {
        return .structures.find(structure.id) ? (structure.id | CpuStructureAddressBit) : 0
    }

    mtd impl createQueryPool(count: u32)->QueryPoolHandle fail
    {
        return try .makeQueryPool(count, false)
    }

    mtd impl destroyQueryPool(pool: QueryPoolHandle)
    {
        let owned = .queryPools.find(pool.id)
        if owned
        {
            .queryPools.release(owned)
        }
    }

    mtd impl readTimestamps(pool: QueryPoolHandle, first: u32, results: [..] u64) fail
    {
        let owned = try .queryPool(pool)
        if owned.statistics
        {
            fail Errors.BadParameterError{"a timestamp read needs a timestamp query pool"}
        }

        if first + results.count > owned.values.count
        {
            fail Errors.BadParameterError{"the timestamps read leave the query pool"}
        }

        for index in results.count
        {
            results[index] = owned.values[first + index]
        }
    }

    // Runs the lists of `desc` in order, and returns a ticket that is complete.
    mtd impl submit(desc: SubmitDesc)->SubmitTicket fail
    {
        for wait in desc.waits
        {
            try .wait(wait)
        }

        // The parts of a split pass run as one pass: a suspended list is followed by the list that
        // resumes it, within the submission.
        for list, index in desc.lists
        {
            try checkDispatchGroupCounts(list.dispatchGroups, .caps.maxDispatchGroups)
            let resumable = index + 1 < desc.lists.count and desc.lists[index + 1].isResumed()
            if list.isSuspended() != resumable
            {
                fail Errors.BadParameterError{"a suspended command list is not followed by a resumed one in its submission"}
            }

            if list.isResumed() and not index
            {
                fail Errors.BadParameterError{"a resumed command list starts its submission"}
            }
        }

        // A list that names a resource the device does not own submits nothing.
        for list in desc.lists
        {
            var encoder = CpuEncoder{device: me, list: list}
            try encoder.validate()
        }

        for list in desc.lists
        {
            var encoder = CpuEncoder{device: me, list: list}
            try encoder.run()
        }

        if .checkShaders
        {
            try .failOnFaults()
        }

        .counters.submissions += 1
        return .completeTicket(desc.queue)
    }

    mtd impl isComplete(ticket: SubmitTicket)->bool
    {
        return not ticket.isValid() or
               (ticket.issuer == .ticketIssuer and cast(u32, ticket.queue) <= cast(u32, QueueKind.Transfer) and
                ticket.value <= Swag.atomicLoad(ref .queueValues[0]))
    }

    mtd impl wait(ticket: SubmitTicket) fail
    {
        discard try me.ISubmissionTicketPolling.pollSubmissionTicket(ticket)
    }

    // CPU submissions return only once their work is complete.
    mtd completeTicket(queue: QueueKind)->SubmitTicket
    {
        let value = .queueValues[0] + 1
        Swag.atomicStore(ref .queueValues[0], value)
        return {queue, value, .ticketIssuer}
    }

    mtd impl readTargetTexels(target: TargetHandle)->TexelReadback fail
    {
        let owned = try .target(target)
        var result: #returntype = {width: owned.desc.width, height: owned.desc.height, format: owned.desc.format}
        result.bytes.add(.targetTexels(owned))
        return result
    }

    mtd impl copyTargetToBuffer(target: TargetHandle, buffer: BufferHandle, offset: u64)->SubmitTicket fail
    {
        let owned = try .target(target)
        let into  = try .buffer(buffer)
        let bytes = .targetTexels(owned)
        if into.desc.memory != .Readback or offset + bytes.count > into.desc.size
        {
            fail Errors.BadParameterError{"the target does not fit in the readback memory of the buffer"}
        }

        Memory.copy(into.data.storage() + offset, bytes.buffer, bytes.count)
        .counters.copies += 1
        return .completeTicket(.Graphics)
    }
}

impl ISubmissionTicketPolling for CpuDevice
{
    mtd impl pollSubmissionTicket(ticket: SubmitTicket)->bool fail
    {
        if not me.IDevice.isComplete(ticket)
        {
            fail Errors.BadParameterError{"the submission ticket names no issued work on this device"}
        }

        return true
    }
}

impl ITimestampCalibration for CpuDevice
{
    // The timestamps of the device count on a clock of their own, which the CPU's monotonic clock
    // does not drive: they calibrate to themselves, one nanosecond apart at most.
    mtd impl calibrateTimestamp(nanoseconds: u64)->CalibratedTimestamp => CalibratedTimestamp{nanoseconds, 1}
}

impl IPipelineStatistics for CpuDevice
{
    mtd impl createPipelineStatisticsPool(queue: QueueKind, count: u32)->QueryPoolHandle fail
    {
        if queue == .Transfer
        {
            fail Errors.BadParameterError{"the queue does not support pipeline statistics queries"}
        }

        return try .makeQueryPool(count, true)
    }

    mtd impl resetPipelineStatistics(pool: QueryPoolHandle, count: u32) fail
    {
        let owned = try .queryPool(pool)
        if not owned.statistics or count > owned.values.count
        {
            fail Errors.BadParameterError{"a reset needs pipeline statistics queries within the pool"}
        }
    }

    // The device counts no pipeline work: every statistic reads zero, measured.
    mtd impl readPipelineStatistics(pool: QueryPoolHandle, first: u32, results: [..] PipelineStatistics) fail
    {
        let owned = try .queryPool(pool)
        if not owned.statistics or first + results.count > owned.values.count
        {
            fail Errors.BadParameterError{"a read needs pipeline statistics queries within the pool"}
        }

        for index in results.count
        {
            results[index] = PipelineStatistics{measured: true}
        }
    }
}

internal impl CpuDevice
{
    // Returns `size` rounded up to the alignment of the placed resources.
    func alignedSize(size: u64)->u64 => (size + CpuHeapAlignment - 1) & ~(CpuHeapAlignment - 1)

    // Checks that a buffer of `desc` can be created.
    mtd checkBuffer(desc: BufferDesc) fail
    {
        if not desc.size
        {
            fail Errors.BadParameterError{"a buffer has no size"}
        }

        if desc.usage.has(.AccelerationInput) and not .caps.rayQuery
        {
            fail Swag.SystemError{"the CPU device has no ray queries"}
        }
    }

    // Creates a buffer of `desc`, holding `data` followed by zero bytes.
    mtd makeBuffer(desc: BufferDesc, data: [..] const u8)->*CpuBuffer fail
        where ends .addresses
        where ends .buffers
    {
        if data.count > desc.size
        {
            fail Errors.BadParameterError{"a buffer has no size, or less than its initial data"}
        }

        try .checkBuffer(desc)
        let buffer = try .buffers.take()
        buffer.desc = desc
        buffer.data.resize(desc.size)
        if data.count
        {
            Memory.copy(buffer.data.storage(), data.buffer, data.count)
        }

        if desc.deviceAddress
        {
            .addAddress(buffer)
        }

        return buffer
    }

    // Returns the bytes a texture of `desc` creates from: the first level of every image of a
    // texel format, every level of a block format.
    mtd pixelBytes(desc: TextureDesc)->u64 fail
    {
        let shape = try .textureShape(desc)
        var total = 0_u64
        if desc.format.isCompressed()
        {
            for level in shape.levels
            {
                let (width, height) = levelSize(desc.width, desc.height, level)
                total += desc.format.byteCount(width, height) * shape.images
            }

            return total
        }

        return desc.format.byteCount(desc.width, desc.height) * shape.slices * shape.images
    }

    // Checks that a resource of `size` bytes fits a heap from `offset`.
    mtd checkPlacement(heap: *CpuHeap, size, offset: u64) fail
    {
        if offset % CpuHeapAlignment != 0 or offset + size > heap.size
        {
            fail Errors.BadParameterError{"a placed resource does not fit its heap: its alignment or its range"}
        }
    }

    // Creates a pool of queries, all zero.
    mtd makeQueryPool(count: u32, statistics: bool)->QueryPoolHandle fail
        where ends .queryPools
    {
        if not count
        {
            fail Errors.BadParameterError{"a query pool holds at least one query"}
        }

        let pool = try .queryPools.take()
        pool.statistics = statistics
        pool.values.resize(count)
        return {pool.handleId}
    }
}

impl IStorageTextureLayers for CpuDevice
{
    mtd impl createStorageTextureLayers(texture: TextureHandle, level, firstLayer, layerCount: u32)->Descriptor fail
    {
        let owned = try .texture(texture)
        try checkStorageTextureLayers(owned.desc.dimension, owned.desc.storage, owned.levels, owned.images,
                                      level, firstLayer, layerCount)
        return try .takeDescriptor(.StorageTexture, {source: .StorageTexture, id: texture.id, index: level,
                                                     firstLayer: firstLayer, layerCount: layerCount})
    }
}
