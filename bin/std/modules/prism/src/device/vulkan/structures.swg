#global internal

using Core, Vulkan

// The geometries of one build of an acceleration structure, and the primitive count of each.
struct VulkanBuildInput
{
    geometries: Array!{VkAccelerationStructureGeometryKHR}
    ranges:     Array!{VkAccelerationStructureBuildRangeInfoKHR}
    counts:     Array!{u32}
}

// Returns the Vulkan format of the positions an acceleration structure reads.
func structureVertexFormat(format: VertexFormat)->VkFormat
{
    switch format
    {
    case .Float2: return .VK_FORMAT_R32G32_SFLOAT
    case .Float3: return .VK_FORMAT_R32G32B32_SFLOAT
    case .Float4: return .VK_FORMAT_R32G32B32A32_SFLOAT
    }
}

impl VulkanDevice
{
    mtd structure(handle: AccelerationStructureHandle)->*VulkanStructure fail
    {
        if not handle.id or handle.id > .structures.count or not .structures[handle.id - 1].live
        {
            fail Errors.BadParameterError{"the acceleration structure handle names no acceleration structure of this device"}
        }

        return ref .structures[handle.id - 1]
    }

    // Returns the device address of `offset` bytes into a buffer created with `AccelerationInput`.
    mtd inputAddress(handle: BufferHandle, offset: u64)->u64 fail
    {
        let buffer = try .buffer(handle)
        if not buffer.usage.has(.AccelerationInput) or offset >= buffer.size
        {
            fail Errors.BadParameterError{"an acceleration structure reads a buffer without the usage AccelerationInput, or past its end"}
        }

        return buffer.address + offset
    }

    // Describes the geometries of `structure` for a build of `instanceCount` instances, zero for
    // the most a top level holds; with `addresses`, the buffers are read where they are now.
    mtd buildInput(structure: *const VulkanStructure, instanceCount: u32, addresses: bool)->VulkanBuildInput fail
    {
        var result: VulkanBuildInput
        if structure.level == .Top
        {
            let count = instanceCount ? instanceCount : structure.maxInstances
            if count > structure.maxInstances
            {
                fail Errors.BadParameterError{"a build of a top level holds more instances than the structure was created for"}
            }

            var geometry = VkAccelerationStructureGeometryKHR{geometryType: .VK_GEOMETRY_TYPE_INSTANCES_KHR}
            geometry.geometry.instances = VkAccelerationStructureGeometryInstancesDataKHR{}
            if addresses
            {
                geometry.geometry.instances.data.deviceAddress = try .inputAddress(structure.instanceBuffer, structure.instanceOffset)
            }

            result.geometries.add(geometry)
            result.ranges.add(VkAccelerationStructureBuildRangeInfoKHR{primitiveCount: count})
            result.counts.add(count)
            return result
        }

        for part in structure.geometries
        {
            let triangles = part.indexBuffer.isValid() ? part.indexCount / 3 : part.vertexCount / 3
            with var data: VkAccelerationStructureGeometryTrianglesDataKHR
            {
                .vertexFormat = structureVertexFormat(part.vertexFormat)
                .vertexStride = part.vertexStride
                .maxVertex    = part.vertexCount ? part.vertexCount - 1 : 0
                .indexType    = part.indexBuffer.isValid() ? (part.indexFormat == .U16 ? .VK_INDEX_TYPE_UINT16 : .VK_INDEX_TYPE_UINT32) : .VK_INDEX_TYPE_NONE_KHR
            }

            if addresses
            {
                data.vertexData.deviceAddress = try .inputAddress(part.vertexBuffer, part.vertexOffset)
                if part.indexBuffer.isValid()
                {
                    data.indexData.deviceAddress = try .inputAddress(part.indexBuffer, part.indexOffset)
                }
            }

            var geometry = VkAccelerationStructureGeometryKHR{geometryType: .VK_GEOMETRY_TYPE_TRIANGLES_KHR}
            geometry.geometry.triangles = data
            if part.opaque
            {
                geometry.flags = .VK_GEOMETRY_OPAQUE_BIT_KHR
            }

            result.geometries.add(geometry)
            result.ranges.add(VkAccelerationStructureBuildRangeInfoKHR{primitiveCount: triangles})
            result.counts.add(triangles)
        }

        return result
    }

    // Creates an acceleration structure, its buffer and the scratch memory of its builds.
    mtd createStructure(desc: AccelerationStructureDesc)->AccelerationStructureHandle fail
    {
        if not .rayQuery
        {
            fail Swag.SystemError{"the Vulkan device has no ray queries"}
        }

        var structure: VulkanStructure
        defer #fail .destroyStructureNow(ref structure)
        structure.level       = desc.level
        structure.allowUpdate = desc.allowUpdate
        structure.state       = .AccelerationRead
        if desc.level == .Top
        {
            if not desc.maxInstances or desc.instanceOffset % 16
            {
                fail Errors.BadParameterError{"a top level holds at least one instance, from an offset that is a multiple of 16"}
            }

            discard try .inputAddress(desc.instanceBuffer, desc.instanceOffset)
            structure.instanceBuffer = desc.instanceBuffer
            structure.instanceOffset = desc.instanceOffset
            structure.maxInstances   = desc.maxInstances
        }
        else
        {
            if not desc.geometries.count
            {
                fail Errors.BadParameterError{"a bottom level holds at least one geometry"}
            }

            for part in desc.geometries
            {
                var properties: VkFormatProperties
                .vki.vkGetPhysicalDeviceFormatProperties(.physical, structureVertexFormat(part.vertexFormat), ref properties)
                if not (properties.bufferFeatures & .VK_FORMAT_FEATURE_ACCELERATION_STRUCTURE_VERTEX_BUFFER_BIT_KHR)
                {
                    fail Errors.BadParameterError{"the Vulkan device does not build acceleration structures from positions of this format"}
                }

                discard try .inputAddress(part.vertexBuffer, part.vertexOffset)
                if part.indexBuffer.isValid()
                {
                    discard try .inputAddress(part.indexBuffer, part.indexOffset)
                }
            }

            structure.geometries.add(desc.geometries)
        }

        var flags = desc.preferFastBuild ? VkBuildAccelerationStructureFlagBitsKHR.VK_BUILD_ACCELERATION_STRUCTURE_PREFER_FAST_BUILD_BIT_KHR : .VK_BUILD_ACCELERATION_STRUCTURE_PREFER_FAST_TRACE_BIT_KHR
        if desc.allowUpdate
        {
            flags |= .VK_BUILD_ACCELERATION_STRUCTURE_ALLOW_UPDATE_BIT_KHR
        }

        structure.flags = flags
        let input = try .buildInput(ref structure, 0, false)
        let type  = desc.level == .Top ? VkAccelerationStructureTypeKHR.VK_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL_KHR : .VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR
        with var info: VkAccelerationStructureBuildGeometryInfoKHR
        {
            .type          = type
            .flags         = flags
            .mode          = .VK_BUILD_ACCELERATION_STRUCTURE_MODE_BUILD_KHR
            .geometryCount = cast(u32, input.geometries.count)
            .pGeometries   = input.geometries.buffer
        }

        var sizes: VkAccelerationStructureBuildSizesInfoKHR
        .vkd.vkGetAccelerationStructureBuildSizesKHR!(.device, .VK_ACCELERATION_STRUCTURE_BUILD_TYPE_DEVICE_KHR, ref info, input.counts.buffer, ref sizes)

        let storage = try .createRawBuffer(sizes.accelerationStructureSize, .VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_STORAGE_BIT_KHR | .VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT, .Device)
        structure.buffer     = storage.buffer
        structure.allocation = storage.allocation

        let scratchSize = Math.max(sizes.buildScratchSize, desc.allowUpdate ? sizes.updateScratchSize : 0) + .scratchAlignment
        let scratch     = try .createRawBuffer(scratchSize, .VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | .VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT, .Device)
        structure.scratch = scratch.buffer
        structure.scratchAllocation = scratch.allocation
        var scratchInfo = VkBufferDeviceAddressInfo{buffer: scratch.buffer}
        let scratchBase = .vkd.vkGetBufferDeviceAddress(.device, ref scratchInfo)
        structure.scratchAddress = (scratchBase + .scratchAlignment - 1) & ~(.scratchAlignment - 1)

        var createInfo = VkAccelerationStructureCreateInfoKHR{buffer: storage.buffer, size: sizes.accelerationStructureSize, type: type}
        try check(.vkd.vkCreateAccelerationStructureKHR!(.device, ref createInfo, null, ref structure.structure), "vkCreateAccelerationStructureKHR")
        var addressInfo = VkAccelerationStructureDeviceAddressInfoKHR{accelerationStructure: structure.structure}
        structure.address = .vkd.vkGetAccelerationStructureDeviceAddressKHR!(.device, ref addressInfo)
        structure.live    = true

        let id = allocate(ref .structures, func(s: *const VulkanStructure)->bool => not s.live)
        .structures[id - 1] = #move structure
        return {id}
    }

    // Destroys the objects of a structure that was never handed out.
    mtd destroyStructureNow(structure: *VulkanStructure)
    {
        if structure.structure != cast(VkAccelerationStructureKHR, 0)
        {
            .vkd.vkDestroyAccelerationStructureKHR!(.device, structure.structure, null)
        }

        .vkd.vkDestroyBuffer(.device, structure.buffer, null)
        .vkd.vkDestroyBuffer(.device, structure.scratch, null)
        .memory.free(structure.allocation)
        .memory.free(structure.scratchAllocation)
    }

    // Queues the objects of a structure for destruction once the GPU no longer uses them.
    mtd destroyStructure(handle: AccelerationStructureHandle)
    {
        let owned   = catch .structure(handle) { return; }
        var garbage = VulkanGarbage{structure: owned.structure}
        garbage.buffers.add(owned.buffer)
        garbage.buffers.add(owned.scratch)
        garbage.allocations.add(owned.allocation)
        garbage.allocations.add(owned.scratchAllocation)
        .discardLater(#move garbage)
        deref owned = {}
    }
}

impl VulkanEncoder
{
    // Records the build or the update of an acceleration structure. A tracked list moves what the
    // build reads and writes, and leaves the structure ready for rays and for the builds of top
    // levels.
    mtd buildStructure(command: Command) fail
    {
        let device    = .device
        let structure = try device.structure(command.structure)
        let update    = command.keep

        // An explicit list had its builds checked and marked before its translation.
        if not .explicit and update and (not structure.allowUpdate or not structure.built)
        {
            fail Errors.BadParameterError{"an update names an acceleration structure that was not created with allowUpdate, or never built"}
        }

        let input = try device.buildInput(structure, command.count, true)
        if not .explicit
        {
            if structure.level == .Top
            {
                try .useBuffer(structure.instanceBuffer, .AccelerationInput)
            }

            for part in structure.geometries
            {
                try .useBuffer(part.vertexBuffer, .AccelerationInput)
                if part.indexBuffer.isValid()
                {
                    try .useBuffer(part.indexBuffer, .AccelerationInput)
                }
            }

            // The bottom levels a top level instances were built earlier in submission order.
            var buffers: Array!{VkBufferMemoryBarrier2}
            if structure.level == .Top
            {
                with var built: VkMemoryBarrier2
                {
                    .srcStageMask  = .VK_PIPELINE_STAGE_2_ACCELERATION_STRUCTURE_BUILD_BIT_KHR
                    .srcAccessMask = .VK_ACCESS_2_ACCELERATION_STRUCTURE_WRITE_BIT_KHR
                    .dstStageMask  = .VK_PIPELINE_STAGE_2_ACCELERATION_STRUCTURE_BUILD_BIT_KHR
                    .dstAccessMask = .VK_ACCESS_2_ACCELERATION_STRUCTURE_READ_BIT_KHR
                }

                var dependency = VkDependencyInfo{memoryBarrierCount: 1, pMemoryBarriers: ref built}
                device.vkd.vkCmdPipelineBarrier2(.commands, ref dependency)
            }

            device.transitionStructure(ref buffers, structure, .AccelerationWrite, .All, .Undefined)
            device.emitBarriers(.commands, [], buffers.toSlice(), .graphics)
            .touch(.AccelerationStructure, command.structure.id)
        }

        let type = structure.level == .Top ? VkAccelerationStructureTypeKHR.VK_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL_KHR : .VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR
        with var info: VkAccelerationStructureBuildGeometryInfoKHR
        {
            .type                     = type
            .flags                    = structure.flags
            .mode                     = update ? .VK_BUILD_ACCELERATION_STRUCTURE_MODE_UPDATE_KHR : .VK_BUILD_ACCELERATION_STRUCTURE_MODE_BUILD_KHR
            .srcAccelerationStructure = update ? structure.structure : cast(VkAccelerationStructureKHR, 0)
            .dstAccelerationStructure = structure.structure
            .geometryCount            = cast(u32, input.geometries.count)
            .pGeometries              = input.geometries.buffer
        }

        info.scratchData.deviceAddress = structure.scratchAddress
        let ranges: [1] maybe *const VkAccelerationStructureBuildRangeInfoKHR = [input.ranges.buffer]
        device.vkd.vkCmdBuildAccelerationStructuresKHR!(.commands, 1, ref info, ranges.buffer)
        if not .explicit
        {
            structure.built = true
        }

        // A tracked list makes the build visible to every later trace and build.
        if not .explicit
        {
            var buffers: Array!{VkBufferMemoryBarrier2}
            device.transitionStructure(ref buffers, structure, .AccelerationRead, .All, .Undefined)
            device.emitBarriers(.commands, [], buffers.toSlice(), .graphics)
        }
    }
}
