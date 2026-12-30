#global private

using Core, Gpu.Vulkan

struct MemoryAttempt
{
    type: u32
    size: u64
}

var g_MemoryAttempts: [4] MemoryAttempt
var g_MemoryCalls:   u32
var g_PrimaryLimit:  u64
var g_PrimaryError:  VkResult = .VK_ERROR_OUT_OF_DEVICE_MEMORY
var g_MappedBytes:   [8192] u8

#[Swag.CallingConvention(.C)]
func allocateUnderPressure(_: VkDevice, info: maybe *const VkMemoryAllocateInfo,
                           _: maybe *const VkAllocationCallbacks, result: maybe *VkDeviceMemory)->VkResult
{
    let allocation = unwrap info
    g_MemoryAttempts[g_MemoryCalls] = {allocation.memoryTypeIndex, allocation.allocationSize}
    g_MemoryCalls += 1
    if allocation.memoryTypeIndex < 2 and allocation.allocationSize > g_PrimaryLimit
    {
        return g_PrimaryError
    }

    deref unwrap result = cast(VkDeviceMemory, allocation.memoryTypeIndex + 1)
    return .VK_SUCCESS
}

#[Swag.CallingConvention(.C)]
func freeUnderPressure(_: VkDevice, _: VkDeviceMemory, _: maybe *const VkAllocationCallbacks) {}

#[Swag.CallingConvention(.C)]
func mapUnderPressure(_: VkDevice, _: VkDeviceMemory, _: VkDeviceSize, _: VkDeviceSize,
                      _: VkMemoryMapFlags, data: maybe *maybe *void)->VkResult
{
    deref unwrap data = cast(*void, g_MappedBytes.buffer)
    return .VK_SUCCESS
}

impl DeviceTable
{
    mtd usePressureMock()
    {
        .vkAllocateMemory = ref allocateUnderPressure
        .vkFreeMemory = ref freeUnderPressure
        .vkMapMemory = ref mapUnderPressure
    }
}

func pressureMemory(dispatch: *const DeviceTable)->VulkanMemory
    where result from dispatch
{
    var result = VulkanMemory{vkd: dispatch, device: cast(VkDevice, 0), atomSize: 64}
    result.properties.memoryHeapCount = 2
    result.properties.memoryTypeCount = 3
    for index in 3
    {
        result.properties.memoryTypes[index] = {propertyFlags: .VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT,
                                                heapIndex: index < 2 ? 0 : 1}
    }

    return result
}

// A second compatible type on the same exhausted heap cannot relieve the pressure.
#test
{
    var dispatch: DeviceTable
    dispatch.usePressureMock()
    var memory = pressureMemory(ref dispatch)
    g_MemoryCalls = 0
    g_PrimaryLimit = 0
    let requirements = VkMemoryRequirements{size: VulkanBlockSize, alignment: 256, memoryTypeBits: 0b111}
    let allocation = expect memory.allocate(requirements, .Device, false)
    Swag.require(g_MemoryCalls == 2 and g_MemoryAttempts[0].type == 0 and g_MemoryAttempts[1].type == 2)
    Swag.require(allocation.memory == cast(VkDeviceMemory, 3) and memory.usedBytes == requirements.size)
    Swag.require(memory.allocatedBytes == requirements.size and memory.allocations == 1)
    Swag.require(memory.committedByHeap[0] == 0 and memory.committedByHeap[1] == requirements.size)
    Console.printf("Vulkan allocation committed % bytes on type % after % attempts\n",
                   memory.allocatedBytes, g_MemoryAttempts[1].type, g_MemoryCalls)
    memory.free(allocation)
    Swag.require(not memory.usedBytes and not memory.allocatedBytes)
}

// A small resource can fit even when the driver's remaining budget cannot hold a full pool block.
#test
{
    var dispatch: DeviceTable
    dispatch.usePressureMock()
    var memory = pressureMemory(ref dispatch)
    g_MemoryCalls = 0
    g_PrimaryLimit = 64 * 1024
    let requirements = VkMemoryRequirements{size: 4096, alignment: 256, memoryTypeBits: 1}
    let allocation = expect memory.allocate(requirements, .Device, true)
    Swag.require(g_MemoryCalls == 2 and g_MemoryAttempts[0].size == VulkanBlockSize)
    Swag.require(g_MemoryAttempts[1].type == 0 and g_MemoryAttempts[1].size == requirements.size)
    Swag.require(memory.allocatedBytes == requirements.size and memory.allocations == 1)
    Console.printf("Vulkan allocation committed % bytes on type % after % attempts\n",
                   memory.allocatedBytes, g_MemoryAttempts[1].type, g_MemoryCalls)
    memory.free(allocation)
    Swag.require(not memory.usedBytes and not memory.allocatedBytes)
}

// Heap pressure must preserve the resource's type mask and the device's configured byte limit.
#test
{
    var dispatch: DeviceTable
    dispatch.usePressureMock()
    var memory = pressureMemory(ref dispatch)
    g_MemoryCalls = 0
    g_PrimaryLimit = 0
    var requirements = VkMemoryRequirements{size: VulkanBlockSize, alignment: 256, memoryTypeBits: 0b011}
    var heaps: u32
    catch { discard try memory.allocate(requirements, .Device, false) } as failure
    {
        if failure is ResultError as native where native.result == .VK_ERROR_OUT_OF_DEVICE_MEMORY
        {
            heaps = Gpu.allocationFailureHeaps(failure)
        }
    }

    Swag.require(heaps == 1 and g_MemoryCalls == 1 and not memory.allocatedBytes and not memory.usedBytes)

    g_MemoryCalls = 0
    requirements.memoryTypeBits = 0b111
    memory.budget = requirements.size - 1
    requireError(try memory.allocate(requirements, .Device, false), GpuMemoryBudgetError)
    Swag.require(not g_MemoryCalls and memory.budgetDenials == 1)
}

// A small resource goes to the fullest block with room, so that the emptier block can drain and be
// released. A resource of a quarter of a block owns its memory.
#test
{
    const Large = VulkanBlockSize / 4 - 4096
    var dispatch: DeviceTable
    dispatch.usePressureMock()
    var memory = pressureMemory(ref dispatch)
    g_MemoryCalls = 0
    g_PrimaryLimit = Swag.U64.Max
    var held: Array!{VulkanAllocation}
    for _ in 8
    {
        held.add(expect memory.allocate({size: Large, alignment: 256, memoryTypeBits: 1}, .Device, true))
    }

    Swag.require(g_MemoryCalls == 2 and memory.allocatedBytes == 2 * VulkanBlockSize)
    memory.free(held[0])
    memory.free(held[1])
    memory.free(held[4])
    let small = expect memory.allocate({size: 65536, alignment: 256, memoryTypeBits: 1}, .Device, true)
    Swag.require(small.block == held[4].block and small.block != held[0].block)

    let image = expect memory.allocate({size: 65536, alignment: 256, memoryTypeBits: 1}, .Device, false)
    Swag.require(image.block != held[0].block and image.block != held[4].block)
    memory.free(image)

    memory.free(held[2])
    memory.free(held[3])
    Swag.require(memory.allocatedBytes == VulkanBlockSize)

    let dedicated = expect memory.allocate({size: VulkanBlockSize / 4, alignment: 256, memoryTypeBits: 1}, .Device, true)
    Swag.require(dedicated.block == 0 and memory.allocatedBytes == VulkanBlockSize + VulkanBlockSize / 4)
    memory.free(dedicated)
    memory.free(small)
    for index in 5_u64 until 8
    {
        memory.free(held[index])
    }

    Swag.require(not memory.usedBytes and not memory.allocatedBytes)
}

// A block whose free range is large enough but badly aligned does not hide the next one.
#test
{
    const Large = VulkanBlockSize / 4 - 4096
    const Align = 1024_u64 * 1024
    var dispatch: DeviceTable
    dispatch.usePressureMock()
    var memory = pressureMemory(ref dispatch)
    g_MemoryCalls = 0
    g_PrimaryLimit = Swag.U64.Max
    var held: Array!{VulkanAllocation}
    for _ in 5
    {
        held.add(expect memory.allocate({size: Large, alignment: 256, memoryTypeBits: 1}, .Device, true))
    }

    memory.free(held[1])
    let aligned = expect memory.allocate({size: Large, alignment: Align, memoryTypeBits: 1}, .Device, true)
    Swag.require(aligned.block == held[4].block and aligned.offset % Align == 0 and g_MemoryCalls == 2)
    let filling = expect memory.allocate({size: Large, alignment: 256, memoryTypeBits: 1}, .Device, true)
    Swag.require(filling.block == held[0].block and filling.offset == held[1].offset)
}

// A non-pressure error is still returned to the caller after one driver call.
#test
{
    var dispatch: DeviceTable
    dispatch.usePressureMock()
    var memory = pressureMemory(ref dispatch)
    g_MemoryCalls = 0
    g_PrimaryLimit = 0
    g_PrimaryError = .VK_ERROR_DEVICE_LOST
    defer g_PrimaryError = .VK_ERROR_OUT_OF_DEVICE_MEMORY
    let requirements = VkMemoryRequirements{size: 4096, alignment: 256, memoryTypeBits: 0b111}
    var lost = false
    catch { discard try memory.allocate(requirements, .Device, true) } as failure
    {
        if failure is ResultError as native
        {
            lost = native.result == .VK_ERROR_DEVICE_LOST
        }
    }

    Swag.require(lost and g_MemoryCalls == 1 and not memory.allocatedBytes)
}


// Budget queries are optional. A nonlocal upload pool must still appear on its own
// heap, and a second upload in the pool must not increase committed bytes.
#test
{
    var dispatch: DeviceTable
    dispatch.usePressureMock()
    var loader: Loader
    var device = VulkanDevice{loader: ref loader, memory: pressureMemory(ref dispatch)}
    device.memory.properties.memoryTypes[2].propertyFlags = .VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | .VK_MEMORY_PROPERTY_HOST_COHERENT_BIT
    g_MemoryCalls = 0
    g_PrimaryLimit = Swag.U64.Max
    let local = expect device.memory.allocate({size: VulkanBlockSize, alignment: 256, memoryTypeBits: 1}, .Device, false)
    let upload = VkMemoryRequirements{size: 4096, alignment: 256, memoryTypeBits: 0b100}
    let first  = expect device.memory.allocate(upload, .Upload, true)
    let second = expect device.memory.allocate(upload, .Upload, true)
    Swag.require(g_MemoryCalls == 2 and second.offset > first.offset)

    var topology = DeviceMemory{heapCount: 2}
    topology.heaps[0].deviceLocal = true
    let full = device.accountHeapUsage(topology)
    Swag.require(full.heaps[0].usage == VulkanBlockSize and full.heaps[1].usage == VulkanBlockSize)
    Swag.require(full.localUsage() == VulkanBlockSize and device.memory.allocatedBytes == 2 * VulkanBlockSize)
    device.streamChunks.add({{allocation: first}, sequence: 1})
    device.streamChunks.add({{allocation: second}, sequence: 2})
    device.streamSubmitted = 1
    device.streamRetired   = 1
    let assigned = device.allocationStats()
    Swag.require(assigned.heapCount == 2 and assigned.heaps[0].usedBytes == VulkanBlockSize)
    Swag.require(assigned.heaps[1].usedBytes == 2 * upload.size and
                 assigned.heaps[1].freeBytes() == VulkanBlockSize - 2 * upload.size)
    Swag.require(not assigned.heaps[0].streamStagingQueuedBytes and not assigned.heaps[0].streamStagingReusableBytes)
    Swag.require(assigned.heaps[1].streamStagingQueuedBytes == upload.size and
                 assigned.heaps[1].streamStagingReusableBytes == upload.size and not assigned.heaps[1].streamStagingSubmittedBytes)
    device.streamChunks.clear()

    device.memory.free(first)
    Swag.require(device.accountHeapUsage(topology).heaps[1].usage == VulkanBlockSize)
    Swag.require(device.allocationStats().heaps[1].usedBytes == upload.size)
    device.memory.free(local)
    let staging = device.accountHeapUsage(topology)
    Swag.require(staging.localUsage() == 0 and staging.heaps[1].usage == VulkanBlockSize)
    device.memory.free(second)
    Swag.require(device.accountHeapUsage(topology).heaps[1].usage == 0 and device.memory.allocatedBytes == 0)

    topology.measured = true
    topology.heaps[0].usage = 100
    topology.heaps[1].usage = 200
    let measured = device.accountHeapUsage(topology)
    Swag.require(measured.heaps[0].usage == 100 and measured.heaps[1].usage == 200)
}


// A search that cannot use a fragmented block must leave that block eligible
// for a less aligned request and for larger requests after adjacent frees merge.
#test
{
    var dispatch: DeviceTable
    dispatch.usePressureMock()
    var memory = pressureMemory(ref dispatch)
    const Chunk = 8 * 1024_u64
    memory.budget = 16 * 8 * Chunk
    g_MemoryCalls = 0
    g_PrimaryLimit = Swag.U64.Max
    let small = VkMemoryRequirements{size: Chunk, alignment: 256, memoryTypeBits: 1}
    var initial: Array!{VulkanAllocation}
    for _ in 8
    {
        initial.add(expect memory.allocate(small, .Device, true))
    }

    memory.free(initial[1])
    memory.free(initial[3])
    let aligned = expect memory.allocate({size: Chunk, alignment: 2 * Chunk, memoryTypeBits: 1}, .Device, true)
    Swag.require(aligned.block != initial[0].block)
    let reused = expect memory.allocate(small, .Device, true)
    Swag.require(reused.block == initial[0].block and reused.offset == Chunk)
    memory.free(reused)

    let large = VkMemoryRequirements{size: Chunk + Chunk / 4, alignment: 256, memoryTypeBits: 1}
    let spilled = expect memory.allocate(large, .Device, true)
    Swag.require(spilled.block == aligned.block)
    memory.free(initial[2])
    let merged = expect memory.allocate(large, .Device, true)
    Swag.require(merged.block == initial[0].block and merged.offset == Chunk)
    Swag.require(g_MemoryCalls == 2)

    memory.free(merged)
    memory.free(aligned)
    memory.free(spilled)
    memory.free(initial[0])
    for index in 4_u64 until 8
    {
        memory.free(initial[index])
    }

    Swag.require(memory.allocatedBytes == 0 and memory.usedBytes == 0)
}

#test
{
    Swag.require(Gpu.isMemoryExhaustion(GpuMemoryBudgetError{}))
    Swag.require(Gpu.isMemoryExhaustion(ResultError{result: .VK_ERROR_OUT_OF_HOST_MEMORY}))
    Swag.require(Gpu.isMemoryExhaustion(ResultError{result: .VK_ERROR_OUT_OF_DEVICE_MEMORY}))
    Swag.require(not Gpu.isMemoryExhaustion(ResultError{result: .VK_ERROR_DEVICE_LOST}))
    Swag.require(not Gpu.isMemoryExhaustion(Errors.BadParameterError{}))
    Swag.require(Gpu.allocationFailureHeaps(GpuMemoryBudgetError{}) == 0)
    Swag.require(Gpu.allocationFailureHeaps(ResultError{result: .VK_ERROR_OUT_OF_HOST_MEMORY}) == 0)
    Swag.require(Gpu.allocationFailureHeaps(ResultError{result: .VK_ERROR_DEVICE_LOST}) == 0)
    Swag.require(Gpu.isDeviceLoss(ResultError{result: .VK_ERROR_DEVICE_LOST}))
    Swag.require(not Gpu.isDeviceLoss(ResultError{result: .VK_ERROR_OUT_OF_DEVICE_MEMORY}))
    Swag.require(not Gpu.isDeviceLoss(Errors.BadParameterError{}))
}
