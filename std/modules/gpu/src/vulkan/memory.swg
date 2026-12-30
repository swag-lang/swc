#global #[Swag.StrictSafety]
#global internal

using Core, Vulkan

// Size of the blocks the allocator carves resources from; larger resources get their own block.
const VulkanBlockSize = 64_u64 * 1024 * 1024

// One range of device memory given to a resource.
//
// `block` is the index of the block plus one, or zero for a dedicated allocation that owns its
// memory. `mapped` points at the first byte of the range when the memory is host visible. A
// `placed` range belongs to a heap: the resource does not own it, and freeing it does nothing.
struct VulkanAllocation
{
    memory:   VkDeviceMemory
    offset:   u64
    size:     u64
    #[Swag.View]
    mapped:   maybe [*] u8
    block:    u32
    coherent: bool
    placed:   bool
    heapIndex: u8    // Physical heap of the owning allocation.
}

// A free range inside a block.
struct VulkanFreeRange
{
    offset: u64
    size:   u64
}

// One `VkDeviceMemory` shared by many resources of one memory type.
//
// Buffers and images never share a block, so `bufferImageGranularity` never separates two
// neighbors. Free ranges are kept sorted by offset and merged with their neighbors when released.
struct VulkanMemoryBlock
{
    memory:    VkDeviceMemory
    size:      u64
    used:      u64      // Bytes of the block handed out to resources.
    typeIndex: u32
    linear:    bool
    #[Swag.View]
    mapped:    maybe [*] u8
    free:      Array!{VulkanFreeRange}
    freeLimit: u64      // Upper bound on the size of any free range, tightened after a failed search.
}

// Sub-allocates device memory for buffers and images.
//
// Every resource takes a range of a 64 MiB block of its memory type, aligned as the driver
// requires, from the fullest block that has room: the emptier blocks can then drain and go back to
// the driver. A resource of a quarter of a block or more gets a dedicated allocation. Host-visible
// blocks are mapped once for their whole life, so mapping a buffer costs nothing.
struct VulkanMemory
{
    #[Swag.View]
    vkd:                *const DeviceTable
    device:             VkDevice
    properties:         VkPhysicalDeviceMemoryProperties
    atomSize:           u64      // `nonCoherentAtomSize`, the granularity of flushes.
    deviceAddress:      bool     // Whether memory is allocated with device addresses.
    blocks:             Array!{VulkanMemoryBlock}     // Blocks by index; a released block has no memory.
    allocatedBytes:     u64      // Bytes of every live `VkDeviceMemory`.
    committedByHeap:    [MaxDeviceMemoryHeaps] u64    // Same commitments, partitioned by physical heap.
    allocations:        u64      // Allocations made through `vkAllocateMemory`, including those since freed.
    usedBytes:          u64      // Bytes handed out to resources.
    usedByHeap:         [MaxDeviceMemoryHeaps] u64
    retiringByHeap:     [MaxDeviceMemoryHeaps] u64
    budget:             u64
    renderReserve:      u64
    streaming:          bool
    peakAllocatedBytes: u64
    budgetDenials:      u64
}

impl VulkanMemory
{
    // Releases every block; resources must be destroyed first.
    mtd release()
        where ends .blocks
        where ends any VulkanMemoryBlock.free
    {
        for index in .blocks.count where .blocks[index].memory != cast(VkDeviceMemory, 0)
        {
            .releaseBlock(cast(u32, index))
        }

        .blocks.clear()
    }

    // Returns the memory type allowed by `typeBits` with every `required` flag, preferring one with
    // the `preferred` flags too.
    mtd const findType(typeBits: u32, required, preferred: VkMemoryPropertyFlags)->u32 fail
    {
        var fallback = Swag.U32.Max
        for index in .properties.memoryTypeCount where typeBits & (1_u32 << cast(u32, index))
        {
            let flags = .properties.memoryTypes[index].propertyFlags
            if (flags & required) != required
            {
                continue
            }

            if (flags & preferred) == preferred
            {
                return cast(u32, index)
            }

            if fallback == Swag.U32.Max
            {
                fallback = cast(u32, index)
            }
        }

        if fallback == Swag.U32.Max
        {
            fail Swag.SystemError{"the Vulkan device has no memory type for this resource"}
        }

        return fallback
    }

    // Allocates a range for a resource with `requirements`, in memory of `kind`.
    //
    // `linear` tells buffers from images, which live in separate blocks.
    mtd allocate(requirements: VkMemoryRequirements, kind: MemoryKind, linear: bool)->VulkanAllocation fail
        where ends .blocks
    {
        var required, preferred: VkMemoryPropertyFlags
        switch kind
        {
        case .Device:
            preferred = .VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT

        case .Upload:
            required  = .VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT
            preferred = .VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | .VK_MEMORY_PROPERTY_HOST_COHERENT_BIT

        case .Readback:
            required  = .VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT
            preferred = .VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | .VK_MEMORY_PROPERTY_HOST_CACHED_BIT
        }

        let typeIndex = try .findType(requirements.memoryTypeBits, required, preferred)
        let initial   = try .allocateForType(requirements, kind, linear, typeIndex)
        if initial.memory != cast(VkDeviceMemory, 0)
        {
            return initial
        }

        // The driver refused a commitment on this heap. Keep the requested memory flags
        // and consider each other compatible heap in the driver's memory type order.
        let chosen       = ref .properties.memoryTypes[typeIndex]
        let retryFlags   = (chosen.propertyFlags & preferred) == preferred ? required | preferred : required
        var refusedHeaps = 1_u32 << chosen.heapIndex
        for index in .properties.memoryTypeCount where requirements.memoryTypeBits & (1_u32 << cast(u32, index))
        {
            let candidate = ref .properties.memoryTypes[index]
            let heap = 1_u32 << candidate.heapIndex
            if (refusedHeaps & heap) or (candidate.propertyFlags & retryFlags) != retryFlags
            {
                continue
            }

            let allocation = try .allocateForType(requirements, kind, linear, cast(u32, index))
            if allocation.memory != cast(VkDeviceMemory, 0)
            {
                return allocation
            }

            refusedHeaps |= heap
        }

        fail ResultError{"vkAllocateMemory could not allocate on a compatible heap", result: .VK_ERROR_OUT_OF_DEVICE_MEMORY, memoryHeaps: refusedHeaps}
    }

    private mtd allocateForType(requirements: VkMemoryRequirements, kind: MemoryKind, linear: bool, typeIndex: u32)->VulkanAllocation fail
    {
        let flags    = .properties.memoryTypes[typeIndex].propertyFlags
        let coherent = (flags & .VK_MEMORY_PROPERTY_HOST_COHERENT_BIT) != 0

        // Independent mapped buffers may be filled on different threads. A flush that rounds to
        // an atom must never reach the neighboring buffer.
        let atom           = kind == .Upload and not coherent ? .atomSize : 1
        let alignment      = Math.max(requirements.alignment, atom)
        let allocationSize = (requirements.size + atom - 1) & ~(atom - 1)

        let blockSize = .budget ? Math.clamp(.budget / 16, 64 * 1024_u64, VulkanBlockSize) : VulkanBlockSize
        if allocationSize >= blockSize / 4
        {
            return try .allocateDedicated(allocationSize, typeIndex, coherent)
        }

        // A failed search can leave a range that is large enough but badly aligned, so each round
        // only considers the blocks after the last one tried, from the fullest to the emptiest.
        var tried = Swag.U64.Max
        var after = Swag.U64.Max
        for
        {
            var best = Swag.U64.Max
            for ref block, index in .blocks
            {
                if block.memory == cast(VkDeviceMemory, 0) or block.typeIndex != typeIndex or block.linear != linear or
                   block.freeLimit < allocationSize
                {
                    continue
                }

                let later = block.used < tried or (block.used == tried and index > after)
                if later and (best == Swag.U64.Max or block.used > .blocks[best].used)
                {
                    best = index
                }
            }

            if best == Swag.U64.Max
            {
                break
            }

            var allocation: VulkanAllocation
            if .take(cast(u32, best), allocationSize, alignment, ref allocation)
            {
                allocation.coherent = coherent
                return allocation
            }

            tried = .blocks[best].used
            after = best
        }

        // No block has room: add one, reusing a released slot.
        var slot = .blocks.count
        for block, index in .blocks where block.memory == cast(VkDeviceMemory, 0)
        {
            slot = index
            break
        }

        let size  = Math.max(allocationSize, Math.min(blockSize, .available()))
        let fresh = try .allocateMemory(size, typeIndex, allowHeapPressure: true)
        if fresh.memory == cast(VkDeviceMemory, 0)
        {
            // A smaller commitment might fit where the whole pool block does not.
            if size > allocationSize
            {
                return try .allocateDedicated(allocationSize, typeIndex, coherent)
            }

            return {}
        }

        if slot == .blocks.count
        {
            .blocks.add(VulkanMemoryBlock{})
        }

        with ref .blocks[slot]
        {
            .memory    = fresh.memory
            .size      = size
            .used      = 0
            .typeIndex = typeIndex
            .linear    = linear
            .mapped    = fresh.mapped
            .freeLimit = size
            .free.clear()
            .free.add(VulkanFreeRange{0, size})
        }

        var allocation: VulkanAllocation
        discard .take(cast(u32, slot), allocationSize, alignment, ref allocation)
        allocation.coherent = coherent
        return allocation
    }

    // Returns the memory type of heaps: device local, the first the driver lists.
    mtd const heapType()->u32 fail
    {
        var required, preferred: VkMemoryPropertyFlags
        preferred = .VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT
        return try .findType(Swag.U32.Max, required, preferred)
    }

    // Allocates the dedicated memory of a heap of `size` bytes, in the memory type of heaps.
    mtd allocateHeap(size: u64)->VulkanAllocation fail
    {
        var result = try .allocateMemory(size, try .heapType())
        .accountRange(ref result)
        return result
    }

    // Checks a new driver commitment, including allocations pending GPU retirement.
    mtd checkBudget(size: u64) fail
    {
        if size > .available()
        {
            .budgetDenials += 1
            fail GpuMemoryBudgetError{"the Vulkan device memory budget is exhausted"}
        }
    }

    mtd const available()->u64
    {
        if not .budget
        {
            return Swag.U64.Max
        }

        let limit = .streaming ? .budget - Math.min(.budget, .renderReserve) : .budget
        return limit - Math.min(limit, .allocatedBytes)
    }

    // Records a successful native commitment and remembers its heap for dedicated frees.
    mtd accountAllocation(allocation: *VulkanAllocation, typeIndex: u32)
    {
        let heapIndex = cast(u8, .properties.memoryTypes[typeIndex].heapIndex)
        allocation.heapIndex        = heapIndex
        .committedByHeap[heapIndex] += allocation.size
        .allocatedBytes            += allocation.size
        .allocations               += 1
        .peakAllocatedBytes         = Math.max(.peakAllocatedBytes, .allocatedBytes)
    }

    mtd accountRange(allocation: *const VulkanAllocation)
    {
        .usedBytes                        += allocation.size
        .usedByHeap[allocation.heapIndex] += allocation.size
    }

    // Returns a range to its block, or frees a dedicated allocation.
    mtd free(allocation: VulkanAllocation)
        where ends .blocks
        where ends any VulkanMemoryBlock.free
    {
        if allocation.memory == cast(VkDeviceMemory, 0) or allocation.placed
        {
            return
        }

        .usedBytes                        -= allocation.size
        .usedByHeap[allocation.heapIndex] -= allocation.size
        if not allocation.block
        {
            .releaseCommitment(allocation.memory, allocation.size, allocation.heapIndex)
            return
        }

        let block = ref .blocks[allocation.block - 1]
        block.used -= allocation.size
        var index = 0_u64
        while index < block.free.count and block.free[index].offset < allocation.offset
        {
            index += 1
        }

        block.free.insertAt(index, VulkanFreeRange{allocation.offset, allocation.size})

        // Merge with the following range, then with the previous one.
        if index + 1 < block.free.count and block.free[index].offset + block.free[index].size == block.free[index + 1].offset
        {
            block.free[index].size += block.free[index + 1].size
            block.free.removeAtOrdered(index + 1)
        }

        if index > 0 and block.free[index - 1].offset + block.free[index - 1].size == block.free[index].offset
        {
            block.free[index - 1].size += block.free[index].size
            block.free.removeAtOrdered(index)
            index -= 1
        }

        block.freeLimit = Math.max(block.freeLimit, block.free[index].size)

        // An empty block goes back to the driver, so memory follows the working set.
        if block.free.count == 1 and block.free[0].size == block.size
        {
            .releaseBlock(allocation.block - 1)
        }
    }

    // Makes host writes of a range visible to the device, when the memory is not coherent.
    mtd const flush(allocation: VulkanAllocation, offset, size: u64) fail
    {
        if allocation.coherent
        {
            return
        }

        var range = .atomRange(allocation, offset, size)
        try check(.vkd.vkFlushMappedMemoryRanges(.device, 1, ref range), "vkFlushMappedMemoryRanges")
    }

    // Snapshot the mapped range on the allocator's owner before handing it to a worker.
    mtd const streamFlushRange(allocation: VulkanAllocation, offset, size: u64)->VkMappedMemoryRange
    {
        return allocation.coherent ? {} : .atomRange(allocation, offset, size)
    }

    // Makes device writes of a range visible to the host, when the memory is not coherent.
    mtd const invalidate(allocation: VulkanAllocation, offset, size: u64) fail
    {
        if allocation.coherent
        {
            return
        }

        var range = .atomRange(allocation, offset, size)
        try check(.vkd.vkInvalidateMappedMemoryRanges(.device, 1, ref range), "vkInvalidateMappedMemoryRanges")
    }
}

private impl VulkanMemory
{
    mtd releaseCommitment(memory: VkDeviceMemory, size: u64, heapIndex: u8)
    {
        .vkd.vkFreeMemory(.device, memory, null)
        .allocatedBytes            -= size
        .committedByHeap[heapIndex] -= size
    }

    mtd releaseBlock(blockIndex: u32)
        where ends any VulkanMemoryBlock.free
    {
        let block     = ref .blocks[blockIndex]
        let heapIndex = cast(u8, .properties.memoryTypes[block.typeIndex].heapIndex)
        .releaseCommitment(block.memory, block.size, heapIndex)
        block.memory = cast(VkDeviceMemory, 0)
        block.mapped = null
        block.free.clear()
    }

    mtd allocateDedicated(size: u64, typeIndex: u32, coherent: bool)->VulkanAllocation fail
    {
        var result = try .allocateMemory(size, typeIndex, allowHeapPressure: true)
        if result.memory != cast(VkDeviceMemory, 0)
        {
            result.coherent = coherent
            .accountRange(ref result)
        }

        return result
    }

    // Allocates one `VkDeviceMemory` of `size` bytes, mapped when it is host visible.
    mtd allocateMemory(size: u64, typeIndex: u32, allowHeapPressure = false)->VulkanAllocation fail
    {
        try .checkBudget(size)
        var flagsInfo = VkMemoryAllocateFlagsInfo{flags: .VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT}
        with var info: VkMemoryAllocateInfo
        {
            .pNext = me.deviceAddress ? ref flagsInfo : null
            .allocationSize  = size
            .memoryTypeIndex = typeIndex
        }

        var result: VulkanAllocation
        let status = .vkd.vkAllocateMemory(.device, ref info, null, ref result.memory)
        if allowHeapPressure and status == .VK_ERROR_OUT_OF_DEVICE_MEMORY
        {
            return {}
        }

        try check(status, "vkAllocateMemory")
        defer #fail .vkd.vkFreeMemory(.device, result.memory, null)
        result.size = size
        if .properties.memoryTypes[typeIndex].propertyFlags & .VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT
        {
            var mapped: maybe *void
            try check(.vkd.vkMapMemory(.device, result.memory, 0, VK_WHOLE_SIZE, cast(VkMemoryMapFlags, 0), ref mapped), "vkMapMemory")
            result.mapped = cast(maybe [*] u8, mapped)
        }

        .accountAllocation(ref result, typeIndex)
        return result
    }

    // Takes `size` bytes aligned to `alignment` from the first free range of `block` that holds
    // them into `result`; returns false when no range does.
    mtd take(blockIndex: u32, size, alignment: u64, result: *VulkanAllocation)->bool
    {
        let block = ref .blocks[blockIndex]
        if size > block.freeLimit
        {
            return false
        }

        var largest: u64
        for ref range, index in block.free
        {
            let start = (range.offset + alignment - 1) & ~(alignment - 1)
            if start + size > range.offset + range.size
            {
                largest = Math.max(largest, range.size)
                continue
            }

            // The alignment padding stays free in front; the rest of the range stays free behind.
            let end  = range.offset + range.size
            let head = start - range.offset
            if head
            {
                range.size = head
                if end > start + size
                {
                    block.free.insertAt(index + 1, VulkanFreeRange{start + size, end - start - size})
                }
            }
            else if end > start + size
            {
                range.offset = start + size
                range.size   = end - start - size
            }
            else
            {
                block.free.removeAtOrdered(index)
            }

            block.used       += size
            result.memory    = block.memory
            result.offset    = start
            result.size      = size
            result.mapped    = block.mapped ? block.mapped + start : null
            result.block     = blockIndex + 1
            result.heapIndex = cast(u8, .properties.memoryTypes[block.typeIndex].heapIndex)
            .accountRange(result)
            return true
        }

        // Keep the unaligned size. A later request can have a smaller alignment.
        block.freeLimit = largest
        return false
    }

    // Returns the mapped range of `allocation` from `offset` to `size`, widened to whole atoms.
    mtd const atomRange(allocation: VulkanAllocation, offset, size: u64)->VkMappedMemoryRange
    {
        let atom  = Math.max(.atomSize, 1)
        let start = ((allocation.offset + offset) / atom) * atom
        var end   = ((allocation.offset + offset + size + atom - 1) / atom) * atom
        let limit = allocation.block ? .blocks[allocation.block - 1].size : allocation.size
        end = Math.min(end, limit)
        return VkMappedMemoryRange{memory: allocation.memory, offset: start, size: end - start}
    }
}
