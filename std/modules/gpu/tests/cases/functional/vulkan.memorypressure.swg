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

impl DeviceTable
{
    mtd usePressureMock()
    {
        .vkAllocateMemory = ref allocateUnderPressure
        .vkFreeMemory = ref freeUnderPressure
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
    requireError(try memory.allocate(requirements, .Device, false), ResultError)
    Swag.require(g_MemoryCalls == 1 and not memory.allocatedBytes and not memory.usedBytes)

    g_MemoryCalls = 0
    requirements.memoryTypeBits = 0b111
    memory.budget = requirements.size - 1
    requireError(try memory.allocate(requirements, .Device, false), GpuMemoryBudgetError)
    Swag.require(not g_MemoryCalls and memory.budgetDenials == 1)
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
