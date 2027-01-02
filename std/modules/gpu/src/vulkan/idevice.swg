#global public

using Core, Vulkan

private const ColorAttachmentUsage = VkImageUsageFlagBits.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT
private const DepthAttachmentUsage = VkImageUsageFlagBits.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT
private const ResolvedColorUsage = ColorAttachmentUsage | .VK_IMAGE_USAGE_TRANSFER_SRC_BIT | .VK_IMAGE_USAGE_TRANSFER_DST_BIT
private const SampledImageUsage = VkImageUsageFlagBits.VK_IMAGE_USAGE_SAMPLED_BIT

impl ITargetSelection for VulkanDevice
{
    mtd impl selectTarget(desc: TargetDesc)->TargetDesc fail => try .chosenTarget(desc)
}

impl IDevice for VulkanDevice
{
    mtd impl features()->DeviceFeatures => .caps

    mtd impl memoryStatus()->DeviceMemory => .accountHeapUsage(.queryHeaps())

    mtd impl createBuffer(desc: BufferDesc, data: [..] const u8)->BufferHandle fail
        => try .createDeviceBuffer(desc, data)

    mtd impl destroyBuffer(buffer: BufferHandle)->void => .retireBuffer(buffer, tracked: false)

    mtd impl mapBuffer(buffer: BufferHandle)->[..] u8 fail
    {
        let owned = try .buffer(buffer)
        if owned.kind == .Device
        {
            fail Errors.BadParameterError{"a buffer of device memory cannot be mapped"}
        }

        return Swag.makeSlice(unwrap owned.allocation.mapped, owned.size)
    }

    mtd impl flushBuffer(buffer: BufferHandle, offset, size: u64) fail
    {
        let owned = try .buffer(buffer)
        if owned.kind != .Upload or offset + size > owned.size
        {
            fail Errors.BadParameterError{"the flushed range is not in a buffer of upload memory"}
        }

        try .memory.flush(owned.allocation, offset, size)
    }

    mtd impl writeBuffer(buffer: BufferHandle, offset: u64, data: [..] const u8) fail
    {
        let owned = try .buffer(buffer)
        if owned.kind != .Device or offset + data.count > owned.size
        {
            fail Errors.BadParameterError{"the written range is not in a buffer of device memory"}
        }

        if not data.count
        {
            return
        }

        if .captureTransfers
        {
            try .captureStreamBuffer(owned, offset, data)
            return
        }

        // Earlier work finishes with the buffer before the copy, later work reads after it.
        let commands = try .uploadCommands()
        let state    = owned.state
        var barriers: Array!{VkBufferMemoryBarrier2}
        .transitionBuffer(ref barriers, owned, .CopyDest, .All, .Undefined)
        .emitBarriers(commands, [], barriers.toSlice())
        try .stageBuffer(owned.buffer, offset, data)
        barriers.clear()
        .transitionBuffer(ref barriers, owned, state, .All, .Undefined)
        .emitBarriers(commands, [], barriers.toSlice())
    }

    mtd impl writeBufferRanges(buffer: BufferHandle, writes: [..] const BufferWrite) fail
    {
        let owned = try .buffer(buffer)
        var bytes = 0_u64
        for write in writes
        {
            if owned.kind != .Device or write.offset + write.data.count > owned.size
            {
                fail Errors.BadParameterError{"a written range is not in a buffer of device memory"}
            }

            bytes += write.data.count
        }

        if not bytes
        {
            return
        }

        if .captureTransfers
        {
            for write in writes where write.data.count
            {
                try .captureStreamBuffer(owned, write.offset, write.data)
            }

            return
        }

        // One pair of barriers and one copy command cover every range.
        let staging = try .transient(bytes, 16)
        .copyRegions.clear()
        .copyRegions.reserve(writes.count)
        var used = 0_u64
        for write in writes where write.data.count
        {
            Memory.copy(staging.mapped + used, write.data.buffer, write.data.count)
            .copyRegions.add(VkBufferCopy{srcOffset: staging.offset + used, dstOffset: write.offset, size: write.data.count})
            used += write.data.count
        }

        let commands = try .uploadCommands()
        let state    = owned.state
        var barriers: Array!{VkBufferMemoryBarrier2}
        .transitionBuffer(ref barriers, owned, .CopyDest, .All, .Undefined)
        .emitBarriers(commands, [], barriers.toSlice())
        .vkd.vkCmdCopyBuffer(commands, staging.buffer, owned.buffer, cast(u32, .copyRegions.count), .copyRegions.storage())
        barriers.clear()
        .transitionBuffer(ref barriers, owned, state, .All, .Undefined)
        .emitBarriers(commands, [], barriers.toSlice())
    }

    mtd impl invalidateBuffer(buffer: BufferHandle, offset, size: u64) fail
    {
        let owned = try .buffer(buffer)
        if owned.kind != .Readback or offset + size > owned.size
        {
            fail Errors.BadParameterError{"the invalidated range is not in a buffer of readback memory"}
        }

        try .memory.invalidate(owned.allocation, offset, size)
    }

    mtd impl bufferAddress(buffer: BufferHandle)->u64
    {
        let owned = catch .buffer(buffer) { return 0 }
        return owned.address
    }

    mtd impl createTexture(desc: TextureDesc, pixels: [..] const u8)->TextureHandle fail
        => try .createDeviceTexture(desc, pixels)

    mtd impl destroyTexture(texture: TextureHandle)
    {
        let owned = catch .texture(texture)
        {
            return
        }
        if owned.windowOwned
        {
            return
        }

        var garbage: VulkanGarbage
        garbage.afterStream   = owned.lastStream
        garbage.preparedImage = owned.prepared
        garbage.images.add(owned.image.image)
        garbage.allocations.add(owned.image.allocation)
        garbage.views.add(owned.image.view)
        for view in owned.passViews where view != cast(VkImageView, 0)
        {
            garbage.views.add(view)
        }

        for view in owned.storageViews where view != cast(VkImageView, 0)
        {
            garbage.views.add(view)
        }

        if owned.layerViews
        {
            for ref binding in .storageDescriptorViews where binding.texture == texture
            {
                garbage.views.add(binding.view)
                deref binding = {}
                owned.layerViews -= 1
                if not owned.layerViews
                {
                    break
                }
            }
        }

        .discardLater(#move garbage)
        deref owned = {}
        .freeTextures.add(resourceSlot(texture.id))
    }

    mtd impl writeTexture(view: TextureView, pixels: [..] const u8) fail
    {
        let (texture, width, height) = try .textureView(view)
        if pixels.count != texture.format.byteCount(width, height)
        {
            fail Errors.BadParameterError{"texture pixels do not match the size of the level"}
        }

        if .captureTransfers
        {
            try .captureStreamImage(texture, view.level, arrayLayer(texture.dimension, view), width, height, pixels)
            return
        }

        let staging = try .transient(pixels.count, 16)
        Memory.copy(staging.mapped, pixels.buffer, pixels.count)
        try .writeTextureFromStaging(view, texture, staging)
    }

    mtd impl copyTextureLevels(source: TextureHandle, sourceLevel: u32, target: TextureHandle, targetLevel: u32, count: u32) fail
    {
        let from = try .texture(source)
        let dest = try .texture(target)
        let fits = from.format == dest.format and
                   from.dimension == dest.dimension and
                   from.image.faces == dest.image.faces and
                   sourceLevel + count <= from.image.levels and
                   targetLevel + count <= dest.image.levels and
                   source.id != target.id
        if not fits
        {
            fail Errors.BadParameterError{"the copied levels do not match between the two textures"}
        }

        var regions: Array!{VkImageCopy}
        regions.reserve(count)
        for level in count
        {
            let width  = Math.max(from.image.width >> (sourceLevel + level), 1)
            let height = Math.max(from.image.height >> (sourceLevel + level), 1)
            let depth  = Math.max(from.image.depth >> (sourceLevel + level), 1)
            if width != Math.max(dest.image.width >> (targetLevel + level), 1) or height != Math.max(dest.image.height >> (targetLevel + level), 1)
            {
                fail Errors.BadParameterError{"a copied level does not have the same size in both textures"}
            }

            with var region: VkImageCopy
            {
                .srcSubresource = {aspectMask: from.image.aspect, mipLevel: sourceLevel + level, baseArrayLayer: 0, layerCount: from.image.faces}
                .dstSubresource = {aspectMask: dest.image.aspect, mipLevel: targetLevel + level, baseArrayLayer: 0, layerCount: dest.image.faces}
                .extent         = {width, height, depth}
            }

            regions.add(region)
        }

        if .captureTransfers
        {
            try .capturePreservedLevels(from, dest, regions.toSlice())
            return
        }

        let commands = try .uploadCommands()
        var barriers: Array!{VkImageMemoryBarrier2}
        .transitionImage(ref barriers, ref from.image, sourceLevel, count, 0, from.image.faces, .CopySource, .All, false, .Undefined)
        .transitionImage(ref barriers, ref dest.image, targetLevel, count, 0, dest.image.faces, .CopyDest, .All, true, .Undefined)
        .emitBarriers(commands, barriers.toSlice(), [])
        .vkd.vkCmdCopyImage(commands, from.image.image, .VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, dest.image.image, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, cast(u32, regions.count), regions.buffer)
        barriers.clear()
        .transitionImage(ref barriers, ref from.image, sourceLevel, count, 0, from.image.faces, .ShaderRead, .All, false, .Undefined)
        .transitionImage(ref barriers, ref dest.image, targetLevel, count, 0, dest.image.faces, .ShaderRead, .All, false, .Undefined)
        .emitBarriers(commands, barriers.toSlice(), [])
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
        let sampler = try .createVkSampler(desc)
        defer #fail .vkd.vkDestroySampler(.device, sampler, null)
        let id = try allocate(ref .samplers, ref .freeSamplers)
        .samplers[resourceSlot(id) - 1] = {id, sampler}
        return {id}
    }

    mtd impl destroySampler(sampler: SamplerHandle)
    {
        let record = findResource(ref .samplers, sampler.id)
        if not record
        {
            return
        }

        .discardLater(VulkanGarbage{sampler: record.sampler})
        deref record = {}
        .freeSamplers.add(resourceSlot(sampler.id))
    }

    mtd impl createTarget(desc: TargetDesc)->TargetHandle fail => try .createTargetImpl(desc)

    mtd impl destroyTarget(target: TargetHandle)
    {
        let owned = catch .target(target)
        {
            return
        }
        var garbage: VulkanGarbage
        for index in MaxColorImages
        {
            for image in [ref owned.colors[index], ref owned.msaa[index]] where image.image != cast(VkImage, 0)
            {
                garbage.images.add(image.image)
                garbage.allocations.add(image.allocation)
                garbage.views.add(image.view)
            }
        }

        garbage.images.add(owned.depth.image)
        garbage.allocations.add(owned.depth.allocation)
        garbage.views.add(owned.depth.view)
        .discardLater(#move garbage)
        if owned.samples
        {
            .discardLater(VulkanGarbage{tableKind: cast(u32, DescriptorKind.Texture) + 1, tableIndex: owned.samples})
        }

        deref owned = {}
        .freeTargets.add(resourceSlot(target.id))
    }

    mtd impl targetDesc(target: TargetHandle)->TargetDesc fail
    {
        return (try .target(target)).desc
    }

    mtd impl bufferMemory(desc: BufferDesc)->MemoryRequirements fail
    {
        if not desc.size
        {
            fail Errors.BadParameterError{"a buffer has no size"}
        }

        var info  = VkBufferCreateInfo{size: desc.size, usage: try .bufferUsage(desc), sharingMode: .VK_SHARING_MODE_EXCLUSIVE}
        var query = VkDeviceBufferMemoryRequirements{pCreateInfo: ref info}
        var result: VkMemoryRequirements2
        .vkd.vkGetDeviceBufferMemoryRequirements(.device, ref query, ref result)
        let requirements = result.memoryRequirements
        let heapType     = try .memory.heapType()
        return {requirements.size, Math.max(requirements.alignment, 1),
                desc.memory == .Device and (requirements.memoryTypeBits & (1_u32 << heapType)) != 0}
    }

    mtd impl textureMemory(desc: TextureDesc)->MemoryRequirements fail
    {
        let texture      = try .textureInfo(desc)
        let requirements = .imageRequirements(texture.info)
        let heapType     = try .memory.heapType()
        return {requirements.size, Math.max(requirements.alignment, 1), (requirements.memoryTypeBits & (1_u32 << heapType)) != 0}
    }

    mtd impl targetMemory(desc: TargetDesc)->MemoryRequirements fail
    {
        let chosen = try .chosenTarget(desc)
        let images = .targetImages(chosen)
        var offsets: Array!{u64}
        return try .layoutImages(images.toSlice(), ref offsets)
    }

    mtd impl createHeap(kind: HeapKind, size: u64)->HeapHandle fail
    {
        if not size
        {
            fail Errors.BadParameterError{"a heap has no size"}
        }

        let typeIndex  = try .memory.heapType()
        let allocation = try .memory.allocateHeap(size)
        defer #fail .memory.free(allocation)
        let id = try allocate(ref .heaps, ref .freeHeaps)
        .heaps[resourceSlot(id) - 1] = VulkanHeap{handleId: id, allocation: allocation, typeIndex: typeIndex, kind: kind, live: true}
        return {id}
    }

    mtd impl destroyHeap(heap: HeapHandle)
    {
        let owned = findResource(ref .heaps, heap.id)
        if not owned
        {
            return
        }

        var garbage: VulkanGarbage
        garbage.allocations.add(owned.allocation)
        .discardLater(#move garbage)
        deref owned = {}
        .freeHeaps.add(resourceSlot(heap.id))
    }

    mtd impl placeBuffer(desc: BufferDesc, heap: HeapHandle, offset: u64)->BufferHandle fail
    {
        if not desc.size or desc.memory != .Device
        {
            fail Errors.BadParameterError{"only a buffer of device memory with a size is placed in a heap"}
        }

        let owner = try .heap(heap, .Buffers)
        let usage = try .bufferUsage(desc)
        var info  = VkBufferCreateInfo{size: desc.size, usage: usage, sharingMode: .VK_SHARING_MODE_EXCLUSIVE}
        var buffer: VkBuffer
        try check(.vkd.vkCreateBuffer(.device, ref info, null, ref buffer), "vkCreateBuffer")
        defer #fail .vkd.vkDestroyBuffer(.device, buffer, null)
        var requirements: VkMemoryRequirements
        .vkd.vkGetBufferMemoryRequirements(.device, buffer, ref requirements)
        let allocation = try .placedRange({owner, offset}, requirements)
        try check(.vkd.vkBindBufferMemory(.device, buffer, allocation.memory, allocation.offset), "vkBindBufferMemory")
        return {try .addBuffer(buffer, allocation, desc, usage, true)}
    }

    mtd impl placeTexture(desc: TextureDesc, heap: HeapHandle, offset: u64)->TextureHandle fail
    {
        let owner   = try .heap(heap, .Images)
        let texture = try .textureInfo(desc)
        var image   = try .createImage(texture.info, texture.viewType, texture.aspect, {owner, offset})
        defer #fail .retireImage(ref image)
        return try .addTexture(ref image, desc)
    }

    mtd impl placeTarget(desc: TargetDesc, heap: HeapHandle, offset: u64)->TargetHandle fail
    {
        let owner = try .heap(heap, .Images)
        return try .createTargetImpl(desc, owner, offset)
    }

    mtd impl createPipeline(given: PipelineDesc)->PipelineHandle fail
    {
        let desc = try given.resolved()
        if not desc.shaders.mesh.isEmpty()
        {
            return try .createMeshPipeline(desc)
        }

        if .pipelinesLater
        {
            try .requireBuilt(.queueGraphicsPipeline(desc), desc.shaders.name)
        }

        for attribute in desc.attributes where attribute.slot >= MaxVertexSlots
        {
            fail Errors.BadParameterError{"vertex buffer slots must be below 8"}
        }

        var state          = try .pipelineState(desc)
        var vertexText, fragmentText, baseVertexText, baseFragmentText: String
        let vertexStage    = wholeStage(try requiredStage(desc.shaders.vertex), ref vertexText)
        let fragmentStage  = wholeStage(try requiredStage(desc.shaders.fragment), ref fragmentText)
        let vertexSource   = stageRequest(vertexStage, .Vertex, "vertex")
        let fragmentSource = stageRequest(fragmentStage, .Fragment, "fragment")

        // A pipeline prepared from the same stages and state was built off this thread.
        var prepared = .takePrepared(false, preparedKey(vertexStage, fragmentStage, desc.shaders.name), ref state)
        if prepared.found
        {
            return .trackShaders(try .addPipeline(#move prepared.pipeline), desc.shaders)
        }

        let cookingWork = .beginPipelineWork("Create graphics pipeline")
        defer cookingWork.finish(asset: desc.shaders.name)

        // A locally cached fallback lets the exact stages use the shared tier on a cook lane.
        let hasFallback = .options.shaderFallbacks and
                          not desc.fallback.vertex.isEmpty() and
                          not desc.fallback.fragment.isEmpty()
        let localFirst  = hasFallback and (.shaderCache?.canCookStage() orelse false)
        var vertex      = .findStage(vertexSource, localCacheOnly: localFirst)
        var fragment    = .findStage(fragmentSource, localCacheOnly: localFirst)
        var cooking     = false
        if not vertex.found or not fragment.found
        {
            let baseVertexSource   = stageRequest(wholeStage(desc.fallback.vertex, ref baseVertexText), .Vertex, "fallback-vertex")
            let baseFragmentSource = stageRequest(wholeStage(desc.fallback.fragment, ref baseFragmentText), .Fragment, "fallback-fragment")
            var baseVertex, baseFragment: StageLookup
            if localFirst
            {
                baseVertex   = .findStage(baseVertexSource, localCacheOnly: true)
                baseFragment = .findStage(baseFragmentSource, localCacheOnly: true)
                if not baseVertex.found or not baseFragment.found
                {
                    if not vertex.found
                    {
                        vertex = .findStage(vertexSource)
                    }

                    if not fragment.found
                    {
                        fragment = .findStage(fragmentSource)
                    }
                }
            }

            if hasFallback and (not vertex.found or not fragment.found)
            {
                if not baseVertex.found
                {
                    baseVertex = .findStage(baseVertexSource)
                }

                if not baseFragment.found
                {
                    baseFragment = .findStage(baseFragmentSource)
                }

                if baseVertex.found and baseFragment.found
                {
                    vertex   = #move baseVertex
                    fragment = #move baseFragment
                    cooking  = localFirst
                    .counters.fallbackPipelines += 1
                }
            }

            if not vertex.found
            {
                vertex.words = try .loadStage(vertexSource, desc.shaders.name)
            }

            if not fragment.found
            {
                fragment.words = try .loadStage(fragmentSource, desc.shaders.name)
            }
        }

        var pipeline = try .buildPipeline(state, ref vertex.words, ref fragment.words)
        let handle   = try .addPipeline(#move pipeline)
        if cooking
        {
            .queueCook(handle.id, #move state, vertexStage, fragmentStage)
        }

        return .trackShaders(handle, desc.shaders)
    }

    mtd impl createComputePipeline(given: ComputePipelineDesc)->PipelineHandle fail
    {
        let desc = try given.resolved()

        if .pipelinesLater
        {
            try .requireBuilt(.queueComputePipeline(desc), desc.shaders.name)
        }

        // A pipeline prepared from the same stage was built off this thread.
        let stage    = .computeStage(try requiredStage(desc.shaders.compute))
        var prepared = .takePrepared(true, preparedKey(stage.source(), {}, desc.shaders.name), null)
        if prepared.found
        {
            return .trackShaders(try .addPipeline(#move prepared.pipeline), desc.shaders)
        }

        let cookingWork = .beginPipelineWork("Create compute pipeline")
        defer cookingWork.finish(asset: desc.shaders.name)
        let words = try .loadStage(stageRequest(stage.source(), .Compute, "compute"), desc.shaders.name)
        return .trackShaders(try .addPipeline(try .buildComputePipeline(words, desc.shaders.name)), desc.shaders)
    }

    mtd impl destroyPipeline(pipeline: PipelineHandle)
    {
        let owned = catch .pipeline(pipeline)
        {
            return
        }
        .cancelCook(pipeline.id)
        .reload.forget(resourceSlot(pipeline.id))
        if not .keepPrepared(owned)
        {
            .discardPipeline(owned)
        }

        deref owned = {}
        .freePipelines.add(resourceSlot(pipeline.id))
    }

    mtd impl createTextureDescriptor(texture: TextureHandle)->Descriptor fail
    {
        let owned = try .texture(texture)
        let descriptor = try .takeDescriptor(.Texture)

        // Storage textures and streamed textures shared with other queues stay in GENERAL.
        .writeTextureIn(descriptor.index, owned.image.view, (owned.image.storage or owned.image.sharedRead) ? .VK_IMAGE_LAYOUT_GENERAL : .VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
        return descriptor
    }

    mtd impl createTargetDescriptor(target: TargetHandle)->Descriptor fail
    {
        let owned = try .target(target)
        if not owned.desc.sampled
        {
            fail Errors.BadParameterError{"a descriptor names a target that was not created sampled"}
        }

        let descriptor = try .takeDescriptor(.Texture)
        .writeTexture(descriptor.index, owned.colors[0].view)
        return descriptor
    }

    mtd impl createTargetColorDescriptor(target: TargetHandle, color: u32)->Descriptor fail
    {
        let owned = try .target(target)
        if not owned.desc.sampled or color >= owned.desc.colorCount
        {
            fail Errors.BadParameterError{"a descriptor names a color image of a target that was not created sampled, or that it does not have"}
        }

        let descriptor = try .takeDescriptor(.Texture)
        .writeTexture(descriptor.index, owned.colors[color].view)
        return descriptor
    }

    mtd impl createTargetDepthDescriptor(target: TargetHandle)->Descriptor fail
    {
        let owned = try .target(target)
        if not owned.desc.sampledDepth
        {
            fail Errors.BadParameterError{"a descriptor names the depth image of a target that was not created with sampledDepth"}
        }

        let descriptor = try .takeDescriptor(.Texture)
        .writeTextureIn(descriptor.index, owned.depth.view, .VK_IMAGE_LAYOUT_DEPTH_READ_ONLY_OPTIMAL)
        return descriptor
    }

    mtd impl createStorageTextureDescriptor(texture: TextureHandle, level: u32)->Descriptor fail
    {
        if not .storageImages
        {
            fail Swag.SystemError{"the Vulkan device has no storage textures"}
        }

        let owned = try .texture(texture)
        if not owned.image.storage or level >= owned.image.levels
        {
            fail Errors.BadParameterError{"a storage descriptor names a texture not created with storage, or a level it does not have"}
        }

        // Faces of a cube and layers of an array are layers of one 2D array image.
        if owned.storageViews[level] == cast(VkImageView, 0)
        {
            var viewType = VkImageViewType.VK_IMAGE_VIEW_TYPE_2D
            if owned.dimension == .Texture3D
            {
                viewType = .VK_IMAGE_VIEW_TYPE_3D
            }
            else if owned.image.faces > 1 or owned.dimension == .Array2D
            {
                viewType = .VK_IMAGE_VIEW_TYPE_2D_ARRAY
            }

            owned.storageViews[level] = try .createView(owned.image, viewType, level, 1, 0, owned.image.faces)
        }

        let descriptor = try .takeDescriptor(.StorageTexture)
        .writeStorageImage(descriptor.index, owned.storageViews[level])
        return descriptor
    }

    mtd impl createAccelerationStructureDescriptor(structure: AccelerationStructureHandle)->Descriptor fail
    {
        let owned = try .structure(structure)
        if owned.level != .Top
        {
            fail Errors.BadParameterError{"rays trace top level acceleration structures only"}
        }

        let descriptor = try .takeDescriptor(.AccelerationStructure)
        .writeStructure(descriptor.index, owned.structure)
        return descriptor
    }

    mtd impl createAccelerationStructure(desc: AccelerationStructureDesc)->AccelerationStructureHandle fail
    {
        return try .createStructure(desc)
    }

    mtd impl destroyAccelerationStructure(structure: AccelerationStructureHandle)
    {
        .destroyStructure(structure)
    }

    mtd impl accelerationStructureAddress(structure: AccelerationStructureHandle)->u64
    {
        let owned = catch .structure(structure) { return 0 }
        return owned.address
    }

    mtd impl createSamplerDescriptor(sampler: SamplerHandle)->Descriptor fail
    {
        if not sampler.isValid()
        {
            fail Errors.BadParameterError{"a sampler descriptor names no sampler"}
        }

        let owned = try .sampler(sampler)
        let descriptor = try .takeDescriptor(.Sampler)
        .writeSampler(descriptor.index, owned)
        return descriptor
    }

    mtd impl createBufferDescriptor(buffer: BufferHandle, offset, size: u64)->Descriptor fail
    {
        let owned = try .buffer(buffer)
        let limit = Math.min(.caps.maxStorageBufferBytes, cast(u64, .limits.maxStorageBufferRange))
        let range = try storageDescriptorRange(owned.size, offset, size, limit)
        let alignment = Math.max(.limits.minStorageBufferOffsetAlignment, 1)
        if offset % alignment
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the storage descriptor of buffer % starts at byte %, but the device needs % byte alignment",
                                                                          buffer.id, offset, alignment))}
        }

        let descriptor = try .takeDescriptor(.Buffer)
        .writeBuffer(descriptor.index, owned.buffer, offset, range)
        return descriptor
    }

    mtd impl destroyDescriptor(descriptor: Descriptor)
    {
        let table = cast(u32, descriptor.kind)
        if not descriptor.identity or table >= DescriptorTableCount
        {
            return
        }

        let owners = ref .tableOwners[table]
        if descriptor.index >= owners.count or owners[descriptor.index] != descriptor.identity
        {
            return
        }

        // Release CPU ownership immediately. The native entry remains readable until retirement.
        owners[descriptor.index] = 0
        var garbage = VulkanGarbage{tableKind: table + 1, tableIndex: descriptor.index}
        if descriptor.kind == .StorageTexture and descriptor.index < .storageDescriptorViews.count
        {
            let binding = ref .storageDescriptorViews[descriptor.index]
            if binding.texture.isValid()
            {
                let texture = findResource(ref .textures, binding.texture.id)
                if texture
                {
                    texture.layerViews -= 1
                }

                garbage.views.add(binding.view)
                deref binding = {}
            }
        }

        .discardLater(#move garbage)
    }

    mtd impl createQueryPool(count: u32)->QueryPoolHandle fail
    {
        let info = VkQueryPoolCreateInfo{queryType: .VK_QUERY_TYPE_TIMESTAMP, queryCount: count}
        return try .createNativeQueryPool(ref info, 0)
    }

    mtd impl destroyQueryPool(pool: QueryPoolHandle)
    {
        let owned = catch .queryPool(pool)
        {
            return
        }
        .discardLater(VulkanGarbage{queryPool: owned.pool})
        deref owned = {}
        .freeQueryPools.add(resourceSlot(pool.id))
    }

    mtd impl readTimestamps(pool: QueryPoolHandle, first: u32, results: [..] u64) fail
    {
        let owned = try .queryPool(pool)
        if owned.statistics
        {
            fail Errors.BadParameterError{"a timestamp read needs a timestamp query pool"}
        }

        if first + results.count > owned.count
        {
            fail Errors.BadParameterError{"the timestamps read leave the query pool"}
        }

        if not results.count
        {
            return
        }

        // Bits above those the queue writes are undefined; a value wraps around past the mask.
        let flags = VkQueryResultFlagBits.VK_QUERY_RESULT_64_BIT | .VK_QUERY_RESULT_WAIT_BIT
        try check(.vkd.vkGetQueryPoolResults(.device, owned.pool, first, cast(u32, results.count), results.count * 8, results.buffer, 8, flags), "vkGetQueryPoolResults")
        let mask = .queues[0].timestampMask
        for ref result in results
        {
            deref result = cast(u64, cast(f64, deref result & mask) * .timestampPeriod)
        }
    }

    mtd impl submit(desc: SubmitDesc)->SubmitTicket fail
    {
        return try .submitForPresentation(desc, cast(VkSemaphore, 0), cast(VkSemaphore, 0))
    }

    mtd impl isComplete(ticket: SubmitTicket)->bool
    {
        if not .ownsTicket(ticket)
        {
            return false
        }

        if not ticket.value
        {
            return true
        }

        var retirement: VulkanRetirement
        retirement.values[.kindQueue[cast(u32, ticket.queue)]] = ticket.value
        return .isRetired(retirement)
    }

    mtd impl wait(ticket: SubmitTicket) fail
    {
        try .checkTicket(ticket)
        if not ticket.value
        {
            return
        }

        try .waitQueue(.kindQueue[cast(u32, ticket.queue)], ticket.value)
        .collect(false)
    }

    mtd impl readTargetTexels(target: TargetHandle)->TexelReadback fail
    {
        let owned  = try .target(target)
        let width  = owned.desc.width
        let height = owned.desc.height
        let format = owned.desc.format
        let bytes  = cast(u64, width) * height * format.bytesPerTexel()
        let mapped = try .readImage(ref owned.colors[0], 0, 0, width, height, bytes, owned.colors[0].states[0])
        var result: #returntype = {width: width, height: height, format: format}
        result.bytes.add(Swag.makeSlice(mapped, bytes))
        return result
    }

    mtd impl copyTargetToBuffer(target: TargetHandle, buffer: BufferHandle, offset: u64)->SubmitTicket fail
    {
        let owned = try .target(target)
        let into  = try .buffer(buffer)
        let bytes = cast(u64, owned.desc.width) * owned.desc.height * owned.desc.format.bytesPerTexel()
        if into.kind != .Readback or offset + bytes > into.size
        {
            fail Errors.BadParameterError{"the target does not fit in the readback memory of the buffer"}
        }

        let image = ref owned.colors[0]
        let value = try .submitImageCopy(image, 0, 0, owned.desc.width, owned.desc.height, image.states[0], into.buffer, offset)
        return {.Graphics, value, .ticketIssuer}
    }
}

impl ITimestampCalibration for VulkanDevice
{
    mtd impl calibrateTimestamp(nanoseconds: u64)->CalibratedTimestamp
    {
        if not .caps.calibratedTimestamps
        {
            return {}
        }

        let domains: [2] VkCalibratedTimestampInfoKHR = [
            {timeDomain: .VK_TIME_DOMAIN_DEVICE_KHR}, {timeDomain: .timestampDomain}]
        var timestamps: [2] u64
        var deviation:  u64
        let sample = unwrap .sampleCalibratedTimestamps
        if sample(.device, 2, domains.buffer, timestamps.buffer, ref deviation) != .VK_SUCCESS
        {
            return {}
        }

        let mask    = .queues[0].timestampMask
        let gpuNs   = cast(f64, timestamps[0] & mask) * .timestampPeriod
        var deltaNs = cast(f64, nanoseconds) - gpuNs
        if mask != Swag.U64.Max
        {
            // Choose the occurrence nearest the sample, on either side of the wrap.
            let periodNs = cast(f64, mask + 1) * .timestampPeriod
            if deltaNs < -periodNs / 2
            {
                deltaNs += periodNs
            }
            else if deltaNs > periodNs / 2
            {
                deltaNs -= periodNs
            }
        }

        let cpuNs = cast(f64, monotonicTicksToNanoseconds(timestamps[1])) + deltaNs
        if cpuNs < 0 or cpuNs >= cast(f64, Swag.U64.Max)
        {
            return {}
        }

        return CalibratedTimestamp{cast(u64, cpuNs), deviation}
    }
}

impl IPipelineStatistics for VulkanDevice
{
    mtd impl createPipelineStatisticsPool(queue: QueueKind, count: u32)->QueryPoolHandle fail
    {
        if not .caps.pipelineStatistics or queue == .Transfer
        {
            fail Errors.BadParameterError{"the queue does not support pipeline statistics queries"}
        }

        let queueIndex = .kindQueue[cast(u32, queue)]
        var counters   = VkQueryPipelineStatisticFlagBits.VK_QUERY_PIPELINE_STATISTIC_COMPUTE_SHADER_INVOCATIONS_BIT
        if .queues[queueIndex].graphics
        {
            counters |= .VK_QUERY_PIPELINE_STATISTIC_INPUT_ASSEMBLY_PRIMITIVES_BIT |
                        .VK_QUERY_PIPELINE_STATISTIC_VERTEX_SHADER_INVOCATIONS_BIT |
                        .VK_QUERY_PIPELINE_STATISTIC_CLIPPING_INVOCATIONS_BIT |
                        .VK_QUERY_PIPELINE_STATISTIC_CLIPPING_PRIMITIVES_BIT |
                        .VK_QUERY_PIPELINE_STATISTIC_FRAGMENT_SHADER_INVOCATIONS_BIT
        }

        let info = VkQueryPoolCreateInfo{queryType: .VK_QUERY_TYPE_PIPELINE_STATISTICS,
                                         queryCount: count, pipelineStatistics: counters}
        return try .createNativeQueryPool(ref info, queueIndex)
    }

    mtd impl resetPipelineStatistics(pool: QueryPoolHandle, count: u32) fail
    {
        let owned = try .queryPool(pool)
        if not owned.statistics or count > owned.count
        {
            fail Errors.BadParameterError{"a reset needs pipeline statistics queries within the pool"}
        }

        if count
        {
            .vkd.vkResetQueryPool(.device, owned.pool, 0, count)
        }
    }

    mtd impl readPipelineStatistics(pool: QueryPoolHandle, first: u32, results: [..] PipelineStatistics) fail
    {
        let owned = try .queryPool(pool)
        if not owned.statistics or first + results.count > owned.count
        {
            fail Errors.BadParameterError{"a read needs pipeline statistics queries within the pool"}
        }

        if not results.count
        {
            return
        }

        // Vulkan returns one u64 per enabled counter, in bit order. Compute-only queues
        // write just the final counter, so leave the graphics counters clear.
        const Stride        = #sizeof(PipelineStatistics)
        const ComputeOffset = #offsetof(PipelineStatistics.computeInvocations)
        #assert(ComputeOffset == 5 * #sizeof(u64))
        #assert(#offsetof(PipelineStatistics.measured) == 6 * #sizeof(u64))
        for ref result in results
        {
            deref result = {}
        }

        let offset = .queues[owned.queue].graphics ? 0 : ComputeOffset
        let bytes  = cast([*] u8, results.buffer) + offset
        let size   = results.count * Stride - offset
        let flags  = VkQueryResultFlagBits.VK_QUERY_RESULT_64_BIT
        try check(.vkd.vkGetQueryPoolResults(.device, owned.pool, first, cast(u32, results.count), size, bytes, Stride, flags), "vkGetQueryPoolResults")
        for ref result in results
        {
            result.measured = true
        }
    }
}

internal impl VulkanDevice
{
    // Copies a streamed 2D mip from upload memory. `hostWrittenSource` confirms the loader filled
    // this range on the CPU and no GPU submission writes it.
    public mtd writeTextureFromBuffer(view: TextureView, source: BufferHandle, offset: u64, hostWrittenSource = false) fail
    {
        let (texture, width, height) = try .textureView(view)
        let size  = texture.format.byteCount(width, height)
        let owned = try .buffer(source)
        if offset > owned.size or size > owned.size - offset
        {
            fail Errors.BadParameterError{"a streamed level lies outside its upload buffer"}
        }

        if .captureTransfers
        {
            try .captureStreamImage(texture,
                                    view.level,
                                    arrayLayer(texture.dimension, view),
                                    width,
                                    height,
                                    [],
                                    owned,
                                    offset,
                                    size,
                                    texture.format.byteCount(1, 1),
                                    hostWrittenSource and owned.kind == .Upload)
            return
        }

        var staging   = VulkanStaging{owned.buffer, offset, unwrap owned.allocation.mapped + offset}
        let alignment = texture.format.byteCount(1, 1)
        if offset % alignment
        {
            // Older packs concatenate both normal planes without padding between mips.
            // Rebase a misaligned mip on the GPU before copying it into its image.
            staging = try .transient(size, 16)
            let commands = try .uploadCommands()
            let copy     = VkBufferCopy{srcOffset: offset, dstOffset: staging.offset, size: size}
            .vkd.vkCmdCopyBuffer(commands, owned.buffer, staging.buffer, 1, ref copy)
            let barrier = VkMemoryBarrier2{srcStageMask: .VK_PIPELINE_STAGE_2_COPY_BIT,
                                           srcAccessMask: .VK_ACCESS_2_TRANSFER_WRITE_BIT,
                                           dstStageMask: .VK_PIPELINE_STAGE_2_COPY_BIT,
                                           dstAccessMask: .VK_ACCESS_2_TRANSFER_READ_BIT}
            let dependency = VkDependencyInfo{memoryBarrierCount: 1, pMemoryBarriers: ref barrier}
            .vkd.vkCmdPipelineBarrier2(commands, ref dependency)
        }

        try .writeTextureFromStaging(view, texture, staging)
    }

    private mtd writeTextureFromStaging(view: TextureView, texture: *VulkanTexture, staging: VulkanStaging) fail
    {
        let commands = try .uploadCommands()
        let layer    = arrayLayer(texture.dimension, view)
        let slot     = view.level * texture.image.faces + layer
        var state    = texture.image.states[slot]
        if state == .Undefined
        {
            state = .ShaderRead
        }

        var barriers: Array!{VkImageMemoryBarrier2}
        .transitionImage(ref barriers, ref texture.image, view.level, 1, layer, 1, .CopyDest, .All, false, .Undefined)
        .emitBarriers(commands, barriers.toSlice(), [])
        .copyStagedImage(commands, ref texture.image, view.level, layer, staging, sliceOf(texture.dimension, view))
        barriers.clear()
        .transitionImage(ref barriers, ref texture.image, view.level, 1, layer, 1, state, .All, false, .Undefined)
        .emitBarriers(commands, barriers.toSlice(), [])
    }

    mtd createNativeQueryPool(info: *const VkQueryPoolCreateInfo, queue: u32)->QueryPoolHandle fail
        where ends .queryPools
        where ends .freeQueryPools
    {
        if not info.queryCount
        {
            fail Errors.BadParameterError{"a query pool holds at least one query"}
        }

        var pool: VkQueryPool
        try check(.vkd.vkCreateQueryPool(.device, info, null, ref pool), "vkCreateQueryPool")
        defer #fail .vkd.vkDestroyQueryPool(.device, pool, null)
        .vkd.vkResetQueryPool(.device, pool, 0, info.queryCount)
        let id         = try allocate(ref .queryPools, ref .freeQueryPools)
        let statistics = info.queryType == .VK_QUERY_TYPE_PIPELINE_STATISTICS
        .queryPools[resourceSlot(id) - 1] = {id, pool, info.queryCount, statistics, queue}
        return {id}
    }

    // Returns the format, dimensions and tightly packed texels of a view, first row first.
    mtd readView(view: TextureView)->(TextureFormat, u32, u32, [..] const u8) fail
    {
        let (texture, width, height) = try .textureView(view)
        if texture.format.isCompressed()
        {
            fail Errors.BadParameterError{"a block-compressed texture cannot be read back"}
        }

        let bytes  = cast(u64, width) * height * texture.format.bytesPerTexel()
        let image  = ref texture.image
        let layer  = arrayLayer(texture.dimension, view)
        let state  = image.states[view.level * image.faces + layer]
        let mapped = try .readImage(image, view.level, layer, width, height, bytes, state, sliceOf(texture.dimension, view))
        return (texture.format, width, height, Swag.makeSlice(mapped, bytes))
    }

    // Copies one image of a level into the readback buffer, waits, then returns it to `state`.
    mtd readImage(image: *VulkanImage, level, face, width, height: u32, bytes: u64, state: ResourceState, z: u32 = 0)->[*] u8 fail
    {
        if .readback.size < bytes
        {
            .vkd.vkDestroyBuffer(.device, .readback.buffer, null)
            .memory.free(.readback.allocation)
            .readback = {}

            let size = Math.max(bytes, 1024 * 1024)
            let raw  = try .createRawBuffer(size, .VK_BUFFER_USAGE_TRANSFER_DST_BIT, .Readback)
            .readback = {buffer: raw.buffer, allocation: raw.allocation, size: size}
        }

        let value = try .submitImageCopy(image, level, face, width, height, state, .readback.buffer, 0, z)
        try .waitQueue(0, value)
        try .memory.invalidate(.readback.allocation, 0, bytes)
        .collect(false)
        return unwrap .readback.allocation.mapped
    }

    // Copies one level of one face, layer or slice of `image` into `buffer` from byte `offset`,
    // tightly packed, on the graphics queue after the work submitted before, and returns the point
    // of its timeline that completes with the copy. The image returns to `state` afterwards.
    mtd submitImageCopy(image: *VulkanImage, level, face, width, height: u32, state: ResourceState, buffer: VkBuffer, offset: u64, z: u32 = 0)->u64 fail
    {
        try .flushUploads()
        let commands = try .beginCommands(ref .queues[0])
        var barriers: Array!{VkImageMemoryBarrier2}
        .transitionImage(ref barriers, image, level, 1, face, 1, .CopySource, .All, false, .Undefined)
        .emitBarriers(commands, barriers.toSlice(), [])
        with var region: VkBufferImageCopy
        {
            .bufferOffset     = offset
            .imageSubresource = {aspectMask: image.aspect, mipLevel: level, baseArrayLayer: face, layerCount: 1}
            .imageOffset      = {0, 0, cast(s32, z)}
            .imageExtent      = {width, height, 1}
        }

        .vkd.vkCmdCopyImageToBuffer(commands, image.image, .VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, buffer, 1, ref region)
        barriers.clear()
        .transitionImage(ref barriers, image, level, 1, face, 1, state == .Undefined ? .ShaderRead : state, .All, false, .Undefined)
        .emitBarriers(commands, barriers.toSlice(), [])
        return try .submitCommands(0, [commands], [], operation: "image readback")
    }

    // Destroys the objects of a pipeline that was never handed out.
    // Creates the mesh pipeline of `desc`, its stages found in a tier or cooked now: mesh
    // pipelines have no fallback and are not prepared ahead.
    mtd createMeshPipeline(desc: PipelineDesc)->PipelineHandle fail
    {
        if desc.attributes.count
        {
            fail Errors.BadParameterError{"a mesh pipeline reads no vertex attribute"}
        }

        let cookingWork = .beginPipelineWork("Create mesh pipeline")
        defer cookingWork.finish(asset: desc.shaders.name)
        let state = try .pipelineState(desc)
        var taskText, meshText, fragmentText: String
        var task: StageWords
        if not desc.shaders.task.isEmpty()
        {
            task = try .loadStage(stageRequest(wholeStage(try .requiredMeshStage(desc.shaders.task), ref taskText), .Task, "task"), desc.shaders.name)
        }

        var mesh     = try .loadStage(stageRequest(wholeStage(try .requiredMeshStage(desc.shaders.mesh), ref meshText), .Mesh, "mesh"), desc.shaders.name)
        var fragment = try .loadStage(stageRequest(wholeStage(try requiredStage(desc.shaders.fragment), ref fragmentText), .Fragment, "fragment"), desc.shaders.name)
        var pipeline = try .buildMeshPipeline(state, ref task, ref mesh, ref fragment)
        return .trackShaders(try .addPipeline(#move pipeline), desc.shaders)
    }

    mtd destroyPipelineNow(pipeline: *VulkanPipeline)
    {
        if let request = pipeline.prepared
        {
            Memory.delete(request)
            pipeline.prepared = null
        }

        .vkd.vkDestroyShaderModule(.device, pipeline.vertex, null)
        .vkd.vkDestroyShaderModule(.device, pipeline.fragment, null)
        .vkd.vkDestroyShaderModule(.device, pipeline.task, null)
        .vkd.vkDestroyShaderModule(.device, pipeline.mesh, null)
        .vkd.vkDestroyPipeline(.device, pipeline.pipeline, null)
        for variant in pipeline.variants
        {
            .vkd.vkDestroyPipeline(.device, variant.pipeline, null)
        }
    }
}

internal impl VulkanDevice
{
    // Returns the Vulkan usage of a buffer of `desc`.
    //
    // Fails when `desc` asks for acceleration structure inputs or addresses the device lacks.
    mtd bufferUsage(desc: BufferDesc)->VkBufferUsageFlags fail
    {
        var usage = VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_SRC_BIT | .VK_BUFFER_USAGE_TRANSFER_DST_BIT
        if desc.usage.has(.Vertex)
        {
            usage |= .VK_BUFFER_USAGE_VERTEX_BUFFER_BIT
        }

        if desc.usage.has(.Index)
        {
            usage |= .VK_BUFFER_USAGE_INDEX_BUFFER_BIT
        }

        if desc.usage.has(.Uniform)
        {
            usage |= .VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT
        }

        if desc.usage.has(.Storage)
        {
            usage |= .VK_BUFFER_USAGE_STORAGE_BUFFER_BIT
        }

        if desc.usage.has(.Indirect)
        {
            usage |= .VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT
        }

        // Builds of acceleration structures read their inputs by address.
        let structureInput = desc.usage.has(.AccelerationInput)
        if structureInput
        {
            if not .rayQuery
            {
                fail Swag.SystemError{"the Vulkan device has no ray queries"}
            }

            usage |= .VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_BIT_KHR
        }

        if desc.deviceAddress or structureInput
        {
            if not .deviceAddress
            {
                fail Swag.SystemError{"the Vulkan device has no buffer device addresses"}
            }

            usage |= .VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT
        }

        return usage
    }

    // Registers `buffer`, bound to `allocation`, as a buffer of `desc` with Vulkan `usage`, in its
    // resting state, or `Undefined` when `placed`, and returns its handle id.
    mtd addBuffer(buffer: VkBuffer, allocation: VulkanAllocation, desc: BufferDesc, usage: VkBufferUsageFlags, placed: bool)->u64 fail
    {
        let id = try allocate(ref .buffers, ref .freeBuffers)
        with let owned = ref .buffers[resourceSlot(id) - 1]
        {
            .handleId   = id
            .buffer     = buffer
            .allocation = allocation
            .size       = desc.size
            .usage      = desc.usage
            .kind       = desc.memory
            .live       = true
            .state      = placed ? ResourceState.Undefined : me.restingState(owned)
        }

        if usage & .VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT
        {
            var info = VkBufferDeviceAddressInfo{buffer: buffer}
            owned.address = .vkd.vkGetBufferDeviceAddress(.device, ref info)
        }

        return id
    }

    // Releases a buffer and lets a residency budget query when its native memory is reclaimed.
    public mtd destroyTrackedBuffer(buffer: BufferHandle)->void => .retireBuffer(buffer, tracked: true)

    // Reports whether a buffer released by [[destroyTrackedBuffer]] still holds native memory.
    public mtd const bufferAwaitingRetirement(buffer: BufferHandle)->bool => .trackedRetirements.contains(buffer.id)

    // Releases a private readback whose only GPU uses were copies through
    // [[Gpu.IDevice.copyTargetToBuffer]]. `lastCopy` must be its last copy ticket.
    // Buffers with no known copy or that may serve other declared uses retire conservatively.
    public mtd destroyTargetReadbackAfter(buffer: BufferHandle, lastCopy: SubmitTicket)
    {
        let graphics = lastCopy.isValid() and lastCopy.queue == .Graphics and .ownsTicket(lastCopy) ? lastCopy.value : 0
        .retireBuffer(buffer, tracked: false, lastGraphics: graphics)
    }

    private mtd retireBuffer(buffer: BufferHandle, tracked: bool, lastGraphics = 0_u64)
    {
        let owned   = catch .buffer(buffer)
        {
            return
        }
        var garbage = VulkanGarbage{buffer: owned.buffer, afterStream: owned.lastStream}
        if tracked
        {
            garbage.trackedBuffer = buffer.id
            discard .trackedRetirements.add(buffer.id)
        }

        let exclusive = lastGraphics != 0 and owned.kind == .Readback and owned.usage == .None and
                        not owned.address and not owned.lastStream and not owned.allocation.placed
        garbage.allocations.add(owned.allocation)
        .discardLater(#move garbage, lastGraphics: exclusive ? lastGraphics : 0)
        deref owned = {}
        .freeBuffers.add(resourceSlot(buffer.id))
    }

    public mtd createDeviceBuffer(desc: BufferDesc, data: [..] const u8, concurrentRead: bool = false)->BufferHandle fail
    {
        if not desc.size or data.count > desc.size
        {
            fail Errors.BadParameterError{"a buffer has no size, or less than its initial data"}
        }

        let handle = try .allocateBuffer(desc, concurrentRead)
        let device: IDevice = me
        defer #fail device.destroyBuffer(handle)
        let stored = ref .buffers[resourceSlot(handle.id) - 1]
        let allocation = stored.allocation

        if let mapped = allocation.mapped
        {
            if data.count < desc.size
            {
                Memory.clear(mapped + data.count, desc.size - data.count)
            }

            // Preserve the stream ticket for an initial transfer requested during capture.
            if .captureTransfers and data.count
            {
                if data.count < desc.size
                {
                    try .memory.flush(allocation, data.count, desc.size - data.count)
                }

                try .captureStreamBuffer(stored, 0, data, initializing: true)
            }
            else
            {
                if data.count
                {
                    Memory.copy(mapped, data.buffer, data.count)
                }

                try .memory.flush(allocation, 0, desc.size)
            }

            return handle
        }

        if data.count
        {
            try .stageBufferInitialization(stored, 0, data)
        }

        try .clearBufferTail(stored, data.count, desc.size)
        if not .captureTransfers
        {
            with var copied: VkMemoryBarrier2
            {
                .srcStageMask  = .VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT
                .srcAccessMask = .VK_ACCESS_2_TRANSFER_WRITE_BIT
                .dstStageMask  = .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
                .dstAccessMask = .VK_ACCESS_2_MEMORY_READ_BIT | .VK_ACCESS_2_MEMORY_WRITE_BIT
            }

            var dependency = VkDependencyInfo{memoryBarrierCount: 1, pMemoryBarriers: ref copied}
            .vkd.vkCmdPipelineBarrier2(try .uploadCommands(), ref dependency)
        }

        return handle
    }

    // Allocates an uninitialized device buffer for later uploads. Upload each range before
    // reading it. Set `concurrentRead` when graphics and compute share the buffer.
    public mtd createStreamDestination(desc: BufferDesc, concurrentRead: bool = false)->BufferHandle fail
    {
        if not desc.size or desc.memory != .Device
        {
            fail Errors.BadParameterError{"a stream destination needs a nonempty buffer of device memory"}
        }

        return try .allocateBuffer(desc, concurrentRead)
    }

    private mtd allocateBuffer(desc: BufferDesc, concurrentRead: bool)->BufferHandle fail
    {
        let usage = try .bufferUsage(desc)
        let raw   = try .createRawBuffer(desc.size, usage, desc.memory, concurrentRead: concurrentRead)
        defer #fail
        {
            .vkd.vkDestroyBuffer(.device, raw.buffer, null)
            .memory.free(raw.allocation)
        }

        return {try .addBuffer(raw.buffer, raw.allocation, desc, usage, false)}
    }

    mtd stageBufferInitialization(buffer: *VulkanBuffer, offset: u64, data: [..] const u8) fail
    {
        if .captureTransfers
        {
            try .captureStreamBuffer(buffer, offset, data, initializing: true)
        }
        else
        {
            try .stageBuffer(buffer.buffer, offset, data)
        }
    }

    // Fill the aligned middle on the device. At most three bytes at either edge use staging.
    mtd clearBufferTail(buffer: *VulkanBuffer, offset, end: u64) fail
    {
        if offset == end
        {
            return
        }

        const Zeros: [4] u8 = [0, 0, 0, 0]
        let leading = Math.min(end - offset, (4 - offset % 4) % 4)
        if leading
        {
            try .stageBufferInitialization(buffer, offset, Zeros[until leading])
        }

        let first = offset + leading
        let size  = (end - first) & ~3_u64
        if size
        {
            if .captureTransfers
            {
                try .captureInitialBufferClear(buffer, first, size)
            }
            else
            {
                .vkd.vkCmdFillBuffer(try .uploadCommands(), buffer.buffer, first, size, 0)
            }
        }

        let last = first + size
        if last < end
        {
            try .stageBufferInitialization(buffer, last, Zeros[until end - last])
        }
    }

    // Material textures reach both the G-buffer and ray queries through the bindless table.
    public mtd createDeviceTexture(desc: TextureDesc, pixels: [..] const u8, concurrentRead: bool = false)->TextureHandle fail
    {
        let texture    = try .textureInfo(desc)
        let levels     = texture.info.mipLevels
        let faces      = texture.info.arrayLayers
        let slices     = texture.info.extent.depth
        let depth      = desc.format == .Depth32Float
        let compressed = desc.format.isCompressed()

        // Texel formats give the first level of each image, block formats every level.
        let faceBytes = desc.format.byteCount(desc.width, desc.height) * slices
        var allBytes  = faceBytes * faces
        if compressed
        {
            allBytes = 0
            for level in levels
            {
                allBytes += desc.format.byteCount(Math.max(desc.width >> level, 1), Math.max(desc.height >> level, 1)) * faces
            }
        }

        if pixels.count and pixels.count != allBytes
        {
            fail Errors.BadParameterError{"texture pixels do not match the texture size"}
        }

        var image = try .createImage(texture.info, texture.viewType, texture.aspect, concurrentRead: concurrentRead)
        defer #fail .retireImage(ref image)

        if pixels.count and compressed
        {
            try .settleImage(ref image, .CopyDest)
            var offset = 0_u64
            for level in levels
            {
                let levelBytes = desc.format.byteCount(Math.max(desc.width >> level, 1), Math.max(desc.height >> level, 1))
                for face in faces
                {
                    try .stageImage(ref image, level, face, pixels[offset until offset + levelBytes])
                    offset += levelBytes
                }
            }
        }
        else if pixels.count
        {
            try .settleImage(ref image, .CopyDest)
            for face in faces
            {
                try .stageImage(ref image, 0, face, pixels[face * faceBytes until (face + 1) * faceBytes], 0, slices)
            }

            // Blits do not filter depth: the levels of a depth texture stay as given.
            if desc.mipmaps and levels > 1 and not depth
            {
                .recordMipmaps(try .uploadCommands(), ref image)
            }
        }

        try .settleImage(ref image, .ShaderRead)
        return try .addTexture(ref image, desc)
    }

    // Returns the image a texture of `desc` creates: its creation info, view type and aspect.
    //
    // Fails when the device does not create such a texture.
    mtd textureInfo(desc: TextureDesc)->VulkanImageInfo fail
    {
        let cube   = desc.dimension == .Cube
        let volume = desc.dimension == .Texture3D
        let array  = desc.dimension == .Array2D
        let faces  = desc.imageCount()
        let slices = volume ? desc.depth : 1_u32
        if not desc.width or
           not desc.height or
           (cube and desc.width != desc.height) or
           not slices or
           not faces
        {
            fail Errors.BadParameterError{"texture dimensions must be positive, and equal for a cube"}
        }

        var largest = .limits.maxImageDimension2D
        if cube
        {
            largest = .limits.maxImageDimensionCube
        }
        else if volume
        {
            largest = .limits.maxImageDimension3D
        }

        if desc.width > largest or
           desc.height > largest or
           slices > largest or
           (array and faces > .limits.maxImageArrayLayers)
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("texture dimensions exceed the % texels the device allows", largest))}
        }

        let depth  = desc.format == .Depth32Float
        let format = vulkanFormat(desc.format)
        var properties: VkFormatProperties
        .vki.vkGetPhysicalDeviceFormatProperties(.physical, format, ref properties)
        let features = properties.optimalTilingFeatures
        if desc.storage and
           (not .storageImages or
            not desc.format.supportsStorage() or
            not (features & .VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT))
        {
            fail Swag.SystemError{"the Vulkan device has no storage textures of this format"}
        }

        if desc.renderable and not (features & (depth ? VkFormatFeatureFlagBits.VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT : .VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT))
        {
            fail Swag.SystemError{"the Vulkan device does not draw into textures of this format"}
        }

        if desc.renderable and volume
        {
            fail Errors.BadParameterError{"a 3D texture cannot be renderable: passes draw into 2D images"}
        }

        let compressed = desc.format.isCompressed()
        if compressed and (desc.renderable or volume)
        {
            fail Errors.BadParameterError{"a block-compressed texture is only sampled: it cannot be renderable or 3D"}
        }

        if compressed and not .caps.samplesFormat(desc.format)
        {
            fail Swag.SystemError{"the Vulkan device does not sample textures of this block format"}
        }

        var fullChain = 1_u32
        while (Math.max(Math.max(desc.width, desc.height), slices) >> fullChain) != 0
        {
            fullChain += 1
        }

        let levels = desc.levels ? Math.min(desc.levels, fullChain) : (desc.mipmaps ? fullChain : 1)

        // Every texture is a copy source: a streamed texture, compressed or not, gains levels by
        // copying the ones it holds into a larger allocation (`copyTextureLevels`).
        var usage = VkImageUsageFlagBits.VK_IMAGE_USAGE_SAMPLED_BIT |
                    .VK_IMAGE_USAGE_TRANSFER_DST_BIT |
                    .VK_IMAGE_USAGE_TRANSFER_SRC_BIT
        if desc.renderable
        {
            usage |= depth ? .VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT : .VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT
        }

        if desc.storage
        {
            usage |= .VK_IMAGE_USAGE_STORAGE_BIT
        }

        with var info: VkImageCreateInfo
        {
            .flags         = cube ? .VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT : cast(VkImageCreateFlags, 0)
            .imageType     = volume ? .VK_IMAGE_TYPE_3D : .VK_IMAGE_TYPE_2D
            .format        = format
            .extent        = {desc.width, desc.height, slices}
            .mipLevels     = levels
            .arrayLayers   = faces
            .samples       = .VK_SAMPLE_COUNT_1_BIT
            .tiling        = .VK_IMAGE_TILING_OPTIMAL
            .usage         = usage
            .sharingMode   = .VK_SHARING_MODE_EXCLUSIVE
            .initialLayout = .VK_IMAGE_LAYOUT_UNDEFINED
        }

        var viewType = VkImageViewType.VK_IMAGE_VIEW_TYPE_2D
        switch desc.dimension
        {
        case .Cube:      viewType = .VK_IMAGE_VIEW_TYPE_CUBE
        case .Texture3D: viewType = .VK_IMAGE_VIEW_TYPE_3D
        case .Array2D:   viewType = .VK_IMAGE_VIEW_TYPE_2D_ARRAY
        default:         break
        }

        let aspect = depth ? VkImageAspectFlagBits.VK_IMAGE_ASPECT_DEPTH_BIT : .VK_IMAGE_ASPECT_COLOR_BIT
        return {info, viewType, aspect}
    }

    // Registers `image` as a texture of `desc` and returns its handle.
    mtd addTexture(image: *VulkanImage, desc: TextureDesc, prepared: bool = false)->TextureHandle fail
        where ends .textures
        where ends .freeTextures
    {
        let id     = try allocate(ref .textures, ref .freeTextures)
        let levels = image.levels
        let faces  = image.faces
        with let texture = ref .textures[resourceSlot(id) - 1]
        {
            .handleId   = id
            .image      = #move deref image
            .format     = desc.format
            .dimension  = desc.dimension
            .renderable = desc.renderable
            .prepared   = prepared
            .live       = true
            .passViews.clear()
            .passViews.resize(levels * faces)
            .storageViews.clear()
            .storageViews.resize(levels)
        }

        return {id}
    }

    // Returns the images of a target of `desc` in the order they take memory: each color image,
    // followed by its multisampled image when the target has several samples, then the depth
    // image. `samples` is the sample count the device chose.
    // Records the concrete combinations that targetImages creates, once per device.
    mtd describeTargets()
    {
        .targetFormatLimits.clear()
        for format in TextureFormat
        {
            var limits: VulkanTargetFormatLimits
            if format != .Depth32Float and not format.isCompressed()
            {
                let native = vulkanFormat(format)
                limits.attachment        = .attachmentLimits(native, ColorAttachmentUsage)
                limits.sampledAttachment = .attachmentLimits(native, ColorAttachmentUsage | SampledImageUsage)
                limits.resolved          = .attachmentLimits(native, ResolvedColorUsage)
                limits.sampledResolved   = .attachmentLimits(native, ResolvedColorUsage | SampledImageUsage)
            }

            .targetFormatLimits.add(limits)
        }

        .depthAttachment        = .attachmentLimits(.VK_FORMAT_D32_SFLOAT, DepthAttachmentUsage)
        .sampledDepthAttachment = .attachmentLimits(.VK_FORMAT_D32_SFLOAT, DepthAttachmentUsage | SampledImageUsage)
    }

    private mtd attachmentLimits(format: VkFormat, usage: VkImageUsageFlags)->VkImageFormatProperties
    {
        let query = VkPhysicalDeviceImageFormatInfo2{format: format, type: .VK_IMAGE_TYPE_2D, tiling: .VK_IMAGE_TILING_OPTIMAL, usage: usage}
        var properties: VkImageFormatProperties2
        if .vki.vkGetPhysicalDeviceImageFormatProperties2(.physical, ref query, ref properties) != .VK_SUCCESS
        {
            return {}
        }

        return properties.imageFormatProperties
    }

    private func samplesAt(limits: *const VkImageFormatProperties, width, height: u32)->u32
        => width <= limits.maxExtent.width and height <= limits.maxExtent.height ? cast(u32, limits.sampleCounts) : 0

    mtd targetImages(desc: TargetDesc)->Array!{VulkanImageInfo}
    {
        var result: #returntype
        for index in desc.colorCount
        {
            let format = vulkanFormat(desc.colorFormat(index))
            with var info: VkImageCreateInfo
            {
                .imageType   = .VK_IMAGE_TYPE_2D
                .format      = format
                .extent      = {desc.width, desc.height, 1}
                .mipLevels   = 1
                .arrayLayers = 1
                .samples     = .VK_SAMPLE_COUNT_1_BIT
                .tiling      = .VK_IMAGE_TILING_OPTIMAL
                .usage       = ResolvedColorUsage | (desc.sampled ? SampledImageUsage : cast(VkImageUsageFlags, 0))
                .sharingMode   = .VK_SHARING_MODE_EXCLUSIVE
                .initialLayout = .VK_IMAGE_LAYOUT_UNDEFINED
            }

            result.add(VulkanImageInfo{info, .VK_IMAGE_VIEW_TYPE_2D, .VK_IMAGE_ASPECT_COLOR_BIT})
            if desc.samples > 1
            {
                // A custom resolve reads the multisampled image of color image zero.
                info.samples = cast(VkSampleCountFlagBits, desc.samples)
                info.usage   = ColorAttachmentUsage
                if index == 0 and desc.resolve.isValid()
                {
                    info.usage |= SampledImageUsage
                }

                result.add(VulkanImageInfo{info, .VK_IMAGE_VIEW_TYPE_2D, .VK_IMAGE_ASPECT_COLOR_BIT})
            }
        }

        with var depthInfo: VkImageCreateInfo
        {
            .imageType     = .VK_IMAGE_TYPE_2D
            .format        = .VK_FORMAT_D32_SFLOAT
            .extent        = {desc.width, desc.height, 1}
            .mipLevels     = 1
            .arrayLayers   = 1
            .samples       = cast(VkSampleCountFlagBits, desc.samples)
            .tiling        = .VK_IMAGE_TILING_OPTIMAL
            .usage         = DepthAttachmentUsage | (desc.sampledDepth ? SampledImageUsage : cast(VkImageUsageFlags, 0))
            .sharingMode   = .VK_SHARING_MODE_EXCLUSIVE
            .initialLayout = .VK_IMAGE_LAYOUT_UNDEFINED
        }

        result.add(VulkanImageInfo{depthInfo, .VK_IMAGE_VIEW_TYPE_2D, .VK_IMAGE_ASPECT_DEPTH_BIT})
        return result
    }

    // Returns the memory an image of `info` takes, without creating it.
    mtd imageRequirements(info: VkImageCreateInfo)->VkMemoryRequirements
    {
        var created = info
        var query   = VkDeviceImageMemoryRequirements{pCreateInfo: ref created}
        var result: VkMemoryRequirements2
        .vkd.vkGetDeviceImageMemoryRequirements(.device, ref query, ref result)
        return result.memoryRequirements
    }

    // Returns the memory the images of `images` take one after the other, each aligned as it
    // requires, and the offset of each from the first, in `offsets`.
    mtd layoutImages(images: [..] const VulkanImageInfo, offsets: *Array!{u64})->MemoryRequirements fail
    {
        let heapType = try .memory.heapType()
        var result   = MemoryRequirements{alignment: 1, placeable: true}
        offsets.reserve(images.count)
        for image in images
        {
            let requirements = .imageRequirements(image.info)
            let alignment    = Math.max(requirements.alignment, 1)
            let offset       = (result.size + alignment - 1) & ~(alignment - 1)
            offsets.add(offset)
            result.size      = offset + requirements.size
            result.alignment = Math.max(result.alignment, alignment)
            if (requirements.memoryTypeBits & (1_u32 << heapType)) == 0
            {
                result.placeable = false
            }
        }

        return result
    }

    // Returns the target the device can create for `desc`. The chosen sample count fits
    // every attachment's exact format and usage. A custom resolve requires a sampled
    // multisampled color image, so it can fall back to the device resolve.
    public mtd chosenTarget(desc: TargetDesc)->TargetDesc fail
    {
        if not desc.width or not desc.height
        {
            fail Errors.BadParameterError{"target dimensions must be positive"}
        }

        if desc.width > .limits.maxFramebufferWidth or desc.height > .limits.maxFramebufferHeight
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("target dimensions exceed the % by % pixels the device allows", .limits.maxFramebufferWidth, .limits.maxFramebufferHeight))}
        }

        if not desc.colorCount or desc.colorCount > .caps.maxColorImages
        {
            fail Errors.BadParameterError{"a target has one color image, or several up to the most the device draws into at once"}
        }

        let depth = desc.sampledDepth ? ref .sampledDepthAttachment : ref .depthAttachment
        var supported = .sampleCounts & samplesAt(depth, desc.width, desc.height)
        if not (supported & 1)
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("Vulkan cannot create % by % depth for this target (sampled: %)", desc.width, desc.height, desc.sampledDepth))}
        }

        for index in desc.colorCount
        {
            let format = desc.colorFormat(index)
            let limits = ref .targetFormatLimits[cast(u32, format)]
            let resolved = desc.sampled ? ref limits.sampledResolved : ref limits.resolved
            if not (samplesAt(resolved, desc.width, desc.height) & 1)
            {
                fail Errors.BadParameterError{Errors.mkString(Format.toString("Vulkan cannot create % by % color attachment % of format % (sampled: %)", desc.width, desc.height, index, format, desc.sampled))}
            }

            supported &= samplesAt(ref limits.attachment, desc.width, desc.height) | 1
        }

        var result = desc
        result.samples = samplesInMask(desc.samples, supported)

        if desc.resolve.isValid()
        {
            if (try .pipeline(desc.resolve)).compute
            {
                fail Errors.BadParameterError{"a target resolves its samples with a graphics pipeline"}
            }

            let limits = ref .targetFormatLimits[cast(u32, desc.format)].sampledAttachment
            if result.samples == 1 or not (samplesAt(limits, desc.width, desc.height) & result.samples)
            {
                result.resolve = {}
            }
        }

        return result
    }

    mtd createTargetImpl(desc: TargetDesc, heap: maybe *const VulkanHeap = null, offset: u64 = 0)->TargetHandle fail
    {
        var target: VulkanTarget
        target.desc = try .chosenTarget(desc)
        let images = .targetImages(target.desc)
        var offsets: Array!{u64}
        if heap
        {
            let layout = try .layoutImages(images.toSlice(), ref offsets)
            if not layout.placeable
            {
                fail Errors.BadParameterError{"the target cannot be placed in a heap"}
            }
        }

        defer #fail
        {
            for index in MaxColorImages
            {
                .retireImage(ref target.colors[index])
                .retireImage(ref target.msaa[index])
            }

            .retireImage(ref target.depth)
        }

        // Images take the order of `targetImages`; a placed image starts with undefined content,
        // and its first barrier discards it.
        let samples = target.desc.samples
        var next    = 0_u32
        for index in desc.colorCount
        {
            let color = images[next]
            target.colors[index] = try .createImage(color.info, color.viewType, color.aspect, {heap, heap ? offset + offsets[next] : 0})
            next += 1
            if not heap
            {
                try .settleImage(ref target.colors[index], .ColorTarget)
            }

            if samples > 1
            {
                let multisampled = images[next]
                target.msaa[index] = try .createImage(multisampled.info, multisampled.viewType, multisampled.aspect, {heap, heap ? offset + offsets[next] : 0})
                next += 1
                if not heap
                {
                    try .settleImage(ref target.msaa[index], .ColorTarget)
                }
            }
        }

        let depth = images[next]
        target.depth = try .createImage(depth.info, depth.viewType, depth.aspect, {heap, heap ? offset + offsets[next] : 0})
        if not heap
        {
            try .settleImage(ref target.depth, .DepthWrite)
        }

        let id = try allocate(ref .targets, ref .freeTargets)
        defer #fail .freeTargets.add(resourceSlot(id))

        // A custom resolve reads the samples through the texture table, in the layout it moves
        // them to while it draws.
        if target.desc.resolve.isValid()
        {
            target.samples = try .takeIndex(.Texture)
            .writeTextureIn(target.samples, target.msaa[0].view, .VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
        }

        target.live     = true
        target.handleId = id
        .targets[resourceSlot(id) - 1] = #move target
        return {id}
    }
}

internal impl VulkanDevice
{
    // Only the physical device is queried. A worker can sample it without touching allocations.
    public mtd const queryHeaps()->DeviceMemory
    {
        var budgets    = VkPhysicalDeviceMemoryBudgetPropertiesEXT{}
        var properties = VkPhysicalDeviceMemoryProperties2{pNext: .memoryBudgets ? ref budgets : null}
        .vki.vkGetPhysicalDeviceMemoryProperties2(.physical, ref properties)

        let heaps  = ref properties.memoryProperties
        var result = DeviceMemory{heapCount: Math.min(heaps.memoryHeapCount, cast(u32, MaxDeviceMemoryHeaps)), measured: .memoryBudgets}
        for index in result.heapCount
        {
            let heap  = heaps.memoryHeaps[index]
            let local = (heap.flags & .VK_MEMORY_HEAP_DEVICE_LOCAL_BIT) != 0
            with ref result.heaps[index]
            {
                .size        = heap.size
                .deviceLocal = local
                .budget      = result.measured ? budgets.heapBudget[index] : heap.size
                .usage       = result.measured ? budgets.heapUsage[index] : 0
            }
        }

        return result
    }

    // Returns the bytes this device has committed on each heap.
    public mtd const heapCommitments()->[MaxDeviceMemoryHeaps] u64 => .memory.committedByHeap

    public mtd const accountHeapUsage(heaps: DeviceMemory)->DeviceMemory
    {
        if heaps.measured
        {
            return heaps
        }

        // Without driver telemetry, report this device's commitments on their actual heaps.
        var result = heaps
        for ref heap, index in result.heaps[0 until result.heapCount]
        {
            heap.usage = .memory.committedByHeap[index]
        }

        return result
    }
}

internal impl VulkanDevice
{
    mtd submitForPresentation(desc: SubmitDesc, acquire, present: VkSemaphore, presentTimeline: bool = false)->SubmitTicket fail
    {
        try .checkWaits(desc.waits)
        .pollShaderReload()

        // Pipelines whose shaders cooked take the place of their fallback before any list reads them.
        .publishCompletedPipelines()

        // Check before changing any resource states or encoding commands.
        for list, index in desc.lists
        {
            try checkDispatchGroupCounts(list.dispatchGroups, .limits.maxComputeWorkGroupCount)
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

        try .flushUploads()
        defer .submissionState.clear()
        defer #fail .submissionState.rollback()
        let queueIndex = .kindQueue[cast(u32, desc.queue)]
        let queue      = ref .queues[queueIndex]
        var timings: [..] ListTiming = desc.timings
        let timed      = timings.count != 0
        Swag.assert(not timed or desc.timings.count == desc.lists.count, "give one timing per submitted list")

        // Each run of lists translates into one command buffer. Lists read and write no record
        // while they are translated, so several runs translate in parallel, each into a command
        // buffer of its own lane, once the lists hold enough commands to pay for the jobs.
        var commands = 0_u64
        for list in desc.lists
        {
            commands += list.commands.count
        }

        var runs: Array!{VulkanListRun}
        let parallelWork = desc.lists.count > 1 and commands >= .parallelCommands
        let share        = Math.max(commands / (Hardware.processorCount() * 2), Math.min(.parallelCommands, MinRunCommands))
        planListRuns(desc.lists, parallelWork ? share : Swag.U64.Max, ref runs)
        let inParallel = parallelWork and runs.count > 1

        var buffers: Array!{VkCommandBuffer}
        var lanes:   Array!{u32}
        var weights: Array!{u64}
        buffers.reserve(runs.count)
        lanes.reserve(runs.count)
        weights.resize(runs.count)
        defer #fail
        {
            for buffer, index in buffers where buffer != cast(VkCommandBuffer, 0)
            {
                .recycle(queue, buffer, lanes[index], weights[index], queue.submitted)
            }
        }

        var encoded: VulkanDeviceStats
        if not inParallel
        {
            for run, index in runs
            {
                buffers.add(try .beginCommands(queue, count: run.commands, weight: ref weights[index]))
                lanes.add(0)
                for listIndex in run.first until run.first + run.count
                {
                    let list  = desc.lists[listIndex]
                    let begin = timed ? Time.monotonicTicks() : 0
                    var encoder = .encoder(list, queueIndex, buffers.back())
                    try .recordList(list)
                    try encoder.run()
                    addCounts(ref encoded, encoder.counts)
                    if timed
                    {
                        timings[listIndex] = {begin, Time.monotonicTicks()}
                    }
                }
            }
        }
        else
        {
            // Each job resets, begins and ends the command buffer of its own lane: on some drivers,
            // resetting a buffer that held a large list costs as much as a part of its translation,
            // and ending one takes longer than submitting it.
            try .createLanes(queue, cast(u32, runs.count))
            for list in desc.lists
            {
                try .recordList(list)
            }

            for index in runs.count
            {
                lanes.add(cast(u32, index))
            }

            buffers.resize(runs.count)

            // Jobs start longest first, the number of commands standing for the cost of a run:
            // the runners that take the last, short runs finish close together.
            Swag.assert(runs.count <= 0xFFFF, "submit at most 65535 command buffers at once")
            .encodeOrder.clear()
            for run, index in runs
            {
                .encodeOrder.add((run.commands << 16) | index)
            }

            .encodeOrder.sortReverse()

            var counts: Array!{VulkanDeviceStats}
            counts.resize(runs.count)
            var encoding = {device: me, queue, queueIndex, lists: desc.lists, runs: runs.toSlice(), order: .encodeOrder.toSlice(),
                            commands: buffers.toSlice(), weights: weights.toSlice(), counts: counts.toSlice(), timings: timings}
            try parallel for |ref encoding| job in runs.count
            {
                let index    = encoding.order[job] & 0xFFFF
                let run      = encoding.runs[index]
                let commands = try encoding.device.beginCommands(encoding.queue, cast(u32, index), run.commands, ref encoding.weights[index])
                encoding.commands[index] = commands
                for listIndex in run.first until run.first + run.count
                {
                    let begin   = encoding.timings.count ? Time.monotonicTicks() : 0
                    var encoder = encoding.device.encoder(encoding.lists[listIndex], encoding.queueIndex, commands)
                    try encoder.run()
                    addCounts(ref encoding.counts[index], encoder.counts)
                    if encoding.timings.count
                    {
                        encoding.timings[listIndex] = {begin, Time.monotonicTicks()}
                    }
                }

                try check(encoding.device.endCommands(commands, index + 1 == encoding.runs.count), "vkEndCommandBuffer")
            }

            for counted in counts
            {
                addCounts(ref encoded, counted)
            }
        }

        let value = try .submitCommands(queueIndex, buffers.toSlice(), desc.waits, lanes.toSlice(), weights.toSlice(), acquire, present, desc.lists, runs.toSlice(),
                                        presentTimeline: presentTimeline, commandsEnded: inParallel, trace: desc.trace)
        addCounts(ref .counters, encoded)
        .counters.stateMismatches += .submissionState.mismatches
        if inParallel
        {
            .counters.parallelLists += desc.lists.count
        }

        .collect(false)
        return {desc.queue, value, .ticketIssuer}
    }
}

impl IStorageTextureLayers for VulkanDevice
{
    mtd impl createStorageTextureLayers(texture: TextureHandle, level, firstLayer, layerCount: u32)->Descriptor fail
    {
        if not .storageImages
        {
            fail Swag.SystemError{"the Vulkan device has no storage textures"}
        }

        let owned = try .texture(texture)
        try checkStorageTextureLayers(owned.dimension, owned.image.storage, owned.image.levels, owned.image.faces,
                                      level, firstLayer, layerCount)
        let viewType = layerCount == 1 ? VkImageViewType.VK_IMAGE_VIEW_TYPE_2D : VkImageViewType.VK_IMAGE_VIEW_TYPE_2D_ARRAY
        let view = try .createView(owned.image, viewType, level, 1, firstLayer, layerCount)
        defer #fail .vkd.vkDestroyImageView(.device, view, null)
        let descriptor = try .takeDescriptor(.StorageTexture)
        if descriptor.index >= .storageDescriptorViews.count
        {
            .storageDescriptorViews.resize(cast(u64, descriptor.index) + 1)
        }

        .storageDescriptorViews[descriptor.index] = {texture, view}
        owned.layerViews += 1
        .writeStorageImage(descriptor.index, view)
        return descriptor
    }
}

impl IPipelinePreparation for VulkanDevice
{
    mtd impl canCookStage()->bool => .shaderStore()?.canCookStage() orelse false
    mtd impl prepareGraphics(desc: PipelineDesc)->void => .preparePipeline(desc)
    mtd impl prepareCompute(desc: ComputePipelineDesc)->void => .prepareComputePipeline(desc)
}

impl IPipelineAdoption for VulkanDevice
{
    mtd impl adoptGraphicsPipeline(desc: PipelineDesc)->PipelineHandle        => .adoptGraphics(desc)
    mtd impl adoptComputePipeline(desc: ComputePipelineDesc)->PipelineHandle => .adoptCompute(desc)
}

impl ISubmissionTicketValidation for VulkanDevice
{
    mtd impl ownsSubmissionTicket(ticket: SubmitTicket)->bool => .ownsTicket(ticket)
}

impl ISubmissionTicketPolling for VulkanDevice
{
    mtd impl pollSubmissionTicket(ticket: SubmitTicket)->bool fail => try .pollTicket(ticket)
}
