#global internal

using Core, Vulkan

// Vulkan's serialized KHR header precedes the opaque bytes. The TLAS references follow it.
const AccelerationSerializedBytes = 32_u64
const AccelerationRestoredBytes   = 40_u64
const AccelerationReferenceCount  = 48_u64
const AccelerationReferences      = 56_u64
const AccelerationCopyAlignment   = 256_u32

// Returns the bytes of the structures that one batch may copy: a part of the free memory, and 16 MiB at least.
func accelerationCookLimit()->u64 => Hardware.freeMemoryShare(16 * 1024 * 1024, 32)

#[Swag.NoCopy]
public struct VulkanAccelerationRestore
{
    work:     Swag.Work
    ready:    Sync.Event
    pool:     VkCommandPool
    commands: VkCommandBuffer
    staging:  VulkanRawBuffer
    copies:   Array!{VkCopyMemoryToAccelerationStructureInfoKHR}
    result:   VkResult
}

public func accelerationWord(bytes: [..] const u8, offset: u64)->u64
{
    var value: u64
    Memory.copy(ref value, bytes.buffer + offset, #sizeof(u64))
    return value
}

func setAccelerationWord(bytes: [..] u8, offset, value: u64)
{
    Memory.copy(bytes.buffer + offset, ref value, #sizeof(u64))
}

impl VulkanAccelerationRestore
{
    public mtd waitForReadiness(timeout: Time.Duration)->bool fail => try .ready.waitFor(timeout)
    public mtd waitForRecording()->void => .work.wait()
    public mtd const isRecording()->bool => .work.isPending()
}

impl VulkanDevice
{
    // Copies the built BLAS and then the TLAS to a host-visible buffer. The saved TLAS
    // names its children by their index in `handles`, independent of their device addresses.
    public mtd serializeAcceleration(handles: [..] const AccelerationStructureHandle)->Array!{Array!{u8}} fail
    {
        let count = cast(u32, handles.count)
        var structures: Array!{VkAccelerationStructureKHR}
        var addresses:  Array!{u64}
        for handle in handles
        {
            let structure = try .structure(handle)
            structures.add(structure.structure)
            addresses.add(structure.address)
        }

        const Query = VkQueryType.VK_QUERY_TYPE_ACCELERATION_STRUCTURE_SERIALIZATION_SIZE_KHR
        var pool: VkQueryPool
        var query = VkQueryPoolCreateInfo{queryType: Query, queryCount: count}
        try check(.vkd.vkCreateQueryPool(.device, ref query, null, ref pool), "vkCreateQueryPool")
        defer .vkd.vkDestroyQueryPool(.device, pool, null)
        let measure = try .beginCommands(ref .queues[0])
        .vkd.vkCmdResetQueryPool(measure, pool, 0, count)
        .accelerationCookBarrier(measure)
        .vkd.vkCmdWriteAccelerationStructuresPropertiesKHR!(measure, count, structures.buffer, Query, pool, 0)
        try .waitQueue(0, try .submitCommands(0, [measure], []))

        var sizes: Array!{u64}
        sizes.resize(count)
        try check(.vkd.vkGetQueryPoolResults(.device, pool, 0, count, sizes.count * 8, sizes.buffer, 8, .VK_QUERY_RESULT_64_BIT), "vkGetQueryPoolResults")
        let total   = try accelerationCopyBytes(sizes.toSlice())
        let staging = try .createRawBuffer(total + AccelerationCopyAlignment, .VK_BUFFER_USAGE_TRANSFER_DST_BIT | .VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT, .Readback)
        defer .releaseAccelerationStaging(staging)
        let address = .accelerationStagingAddress(staging)
        let copy    = try .beginCommands(ref .queues[0])
        .accelerationCookBarrier(copy)
        var offset = 0_u64
        for size, index in sizes
        {
            var info = VkCopyAccelerationStructureToMemoryInfoKHR{src: structures[index], mode: .VK_COPY_ACCELERATION_STRUCTURE_MODE_SERIALIZE_KHR}
            info.dst.deviceAddress = address.aligned + offset
            .vkd.vkCmdCopyAccelerationStructureToMemoryKHR!(copy, ref info)
            offset += Memory.align(size, AccelerationCopyAlignment)
        }

        try .waitQueue(0, try .submitCommands(0, [copy], []))
        try .memory.invalidate(staging.allocation, 0, total + AccelerationCopyAlignment)
        let bytes = unwrap staging.allocation.mapped
        var result: #returntype
        result.resize(count)
        offset = address.aligned - address.base
        for size, index in sizes
        {
            result[index].add(Swag.makeSlice(bytes + offset, size))
            offset += Memory.align(size, AccelerationCopyAlignment)
        }

        let top        = result.backPtr().toSlice()
        let references = accelerationWord(top, AccelerationReferenceCount)
        if references > (top.count - AccelerationReferences) / 8
        {
            fail Errors.InvalidFormatError{}
        }

        for slot in references
        {
            let at    = AccelerationReferences + slot * 8
            let child = accelerationWord(top, at)
            var index = 0_u64
            while index + 1 < addresses.count and addresses[index] != child
            {
                index += 1
            }

            if index + 1 == addresses.count
            {
                fail Errors.InvalidFormatError{}
            }

            setAccelerationWord(top, at, index)
        }

        return result
    }

    // Starts a complete restore and relocates its TLAS references to the new BLAS addresses.
    // Checks the entire snapshot before recording the first deserialization command.
    public mtd beginAccelerationRestore(handles: [..] const AccelerationStructureHandle, blobs: [..] const ([..] const u8), observer: maybe IPipelineObserver = null)->*VulkanAccelerationRestore fail
    {
        var sizes:      Array!{u64}
        var structures: Array!{VkAccelerationStructureKHR}
        var addresses:  Array!{u64}
        if handles.count < 2 or handles.count != blobs.count
        {
            fail Errors.InvalidFormatError{}
        }

        for handle, index in handles
        {
            let structure = try .structure(handle)
            let blob      = blobs[index]
            if blob.count < AccelerationReferences or accelerationWord(blob, AccelerationSerializedBytes) != blob.count
            {
                fail Errors.InvalidFormatError{}
            }

            let size = accelerationWord(blob, AccelerationRestoredBytes)
            if not size or size > structure.storageSize
            {
                fail Errors.InvalidFormatError{}
            }

            let version = VkAccelerationStructureVersionInfoKHR{pVersionData: blob.buffer}
            var compatible: VkAccelerationStructureCompatibilityKHR
            .vkd.vkGetDeviceAccelerationStructureCompatibilityKHR!(.device, ref version, ref compatible)
            if compatible != .VK_ACCELERATION_STRUCTURE_COMPATIBILITY_COMPATIBLE_KHR
            {
                fail Errors.InvalidFormatError{}
            }

            sizes.add(blob.count)
            structures.add(structure.structure)
            addresses.add(structure.address)
        }

        let sourceTop  = blobs[blobs.count - 1]
        let references = accelerationWord(sourceTop, AccelerationReferenceCount)
        if references > (sourceTop.count - AccelerationReferences) / 8
        {
            fail Errors.InvalidFormatError{}
        }

        for slot in references where accelerationWord(sourceTop, AccelerationReferences + slot * 8) >= handles.count - 1
        {
            fail Errors.InvalidFormatError{}
        }

        let total   = try accelerationCopyBytes(sizes.toSlice())
        let restore = Memory.new!{VulkanAccelerationRestore}()
        defer #fail .releaseAccelerationRestore(restore)
        restore.staging = try .createRawBuffer(total + AccelerationCopyAlignment, .VK_BUFFER_USAGE_TRANSFER_SRC_BIT | .VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT, .Upload)
        let address = .accelerationStagingAddress(restore.staging)
        let mapped  = unwrap restore.staging.allocation.mapped
        let padding = address.aligned - address.base
        var offset  = padding
        for blob, index in blobs
        {
            Memory.copy(mapped + offset, blob.buffer, blob.count)
            if index + 1 == blobs.count
            {
                let top = Swag.makeSlice(mapped + offset, blob.count)
                for slot in references
                {
                    let at = AccelerationReferences + slot * 8
                    setAccelerationWord(top, at, addresses[accelerationWord(top, at)])
                }
            }

            var info = VkCopyMemoryToAccelerationStructureInfoKHR{dst: structures[index], mode: .VK_COPY_ACCELERATION_STRUCTURE_MODE_DESERIALIZE_KHR}
            info.src.deviceAddress = address.base + offset
            restore.copies.add(info)
            offset += Memory.align(blob.count, AccelerationCopyAlignment)
        }

        try .memory.flush(restore.staging.allocation, 0, total + AccelerationCopyAlignment)
        let pool = VkCommandPoolCreateInfo{queueFamilyIndex: .queues[0].family}
        try check(.vkd.vkCreateCommandPool(.device, ref pool, null, ref restore.pool), "vkCreateCommandPool")
        let allocate = VkCommandBufferAllocateInfo{commandPool: restore.pool, level: .VK_COMMAND_BUFFER_LEVEL_PRIMARY, commandBufferCount: 1}
        try check(.vkd.vkAllocateCommandBuffers(.device, ref allocate, ref restore.commands), "vkAllocateCommandBuffers")
        restore.ready.init(manual: true)
        let device = me
        restore.work.submit(func|restore, device, observer|()
        {
            defer restore.ready.signal()
            let ticket = observer?.begin("Restore ray tracing acceleration structures", false) orelse 0
            defer observer?.finish(ticket, restore.result == .VK_SUCCESS)
            let begin = VkCommandBufferBeginInfo{flags: .VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT}
            restore.result = device.vkd.vkBeginCommandBuffer(restore.commands, ref begin)
            if restore.result != .VK_SUCCESS
            {
                return
            }

            for ref info, index in restore.copies
            {
                if index + 1 == restore.copies.count
                {
                    device.accelerationCookBarrier(restore.commands)
                }

                device.vkd.vkCmdCopyMemoryToAccelerationStructureKHR!(restore.commands, info)
            }

            device.accelerationCookBarrier(restore.commands)
            restore.result = device.vkd.vkEndCommandBuffer(restore.commands)
        })
        return restore
    }

    // Submits the recorded copies on the graphics queue and waits before exposing the structures.
    public mtd finishAccelerationRestore(restore: *VulkanAccelerationRestore, handles: [..] const AccelerationStructureHandle) fail
    {
        restore.work.wait()
        try check(restore.result, "record acceleration structure restore")
        try .flushUploads()

        var fence:  VkFence
        let create: VkFenceCreateInfo = {}
        try check(.vkd.vkCreateFence(.device, ref create, null, ref fence), "vkCreateFence")
        defer .vkd.vkDestroyFence(.device, fence, null)
        try .submitPrivateGraphics(restore.commands, fence)
        let status = .vkd.vkWaitForFences(.device, 1, ref fence, VK_TRUE, Swag.U64.Max)
        .observeStatus(status, "vkWaitForFences")
        try check(status, "vkWaitForFences")
        for handle in handles
        {
            let structure = try .structure(handle)
            structure.built = true
        }
    }

    public mtd releaseAccelerationRestore(restore: *VulkanAccelerationRestore)
        where ends restore
    {
        restore.work.wait()
        .vkd.vkDestroyCommandPool(.device, restore.pool, null)
        .releaseAccelerationStaging(restore.staging)
        Memory.delete(restore)
    }

    public mtd deserializeAcceleration(handles: [..] const AccelerationStructureHandle, blobs: [..] const ([..] const u8)) fail
    {
        let restore = try .beginAccelerationRestore(handles, blobs)
        defer .releaseAccelerationRestore(restore)
        try .finishAccelerationRestore(restore, handles)
    }

    private func accelerationCopyBytes(sizes: [..] const u64)->u64 fail
    {
        let limit = accelerationCookLimit()
        var total = 0_u64
        for size in sizes
        {
            if size < AccelerationReferences or size > limit
            {
                fail Errors.InvalidFormatError{}
            }

            total += Memory.align(size, AccelerationCopyAlignment)
            if total > limit
            {
                fail Errors.InvalidFormatError{}
            }
        }

        return total
    }

    private mtd accelerationStagingAddress(staging: VulkanRawBuffer)->struct {base, aligned: u64}
    {
        let info = VkBufferDeviceAddressInfo{buffer: staging.buffer}
        let base = .vkd.vkGetBufferDeviceAddress(.device, ref info)
        return {base, Memory.align(base, AccelerationCopyAlignment)}
    }

    private mtd releaseAccelerationStaging(staging: VulkanRawBuffer)
    {
        .vkd.vkDestroyBuffer(.device, staging.buffer, null)
        .memory.free(staging.allocation)
    }

    private mtd accelerationCookBarrier(commands: VkCommandBuffer)
    {
        let memory = VkMemoryBarrier2{srcStageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, srcAccessMask: .VK_ACCESS_2_MEMORY_WRITE_BIT,
                                      dstStageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                                      dstAccessMask: .VK_ACCESS_2_MEMORY_READ_BIT | .VK_ACCESS_2_MEMORY_WRITE_BIT}
        let dependency = VkDependencyInfo{memoryBarrierCount: 1, pMemoryBarriers: ref memory}
        .vkd.vkCmdPipelineBarrier2(commands, ref dependency)
    }
}
