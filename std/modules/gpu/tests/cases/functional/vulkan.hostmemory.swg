#global private

using Core, Gpu.Vulkan

var g_HostBytes:   [16384] u8
var g_LiveBuffers: u32
var g_Allocated:   u64
var g_Releases:    u32     // Command buffer resets that gave their memory back.
var g_Resets:      u32

#[Swag.CallingConvention(.C)]
func allocateHost(_: VkDevice, info: maybe *const VkMemoryAllocateInfo, _: maybe *const VkAllocationCallbacks, result: maybe *VkDeviceMemory)->VkResult
{
    g_Allocated         += (unwrap info).allocationSize
    deref unwrap result = cast(VkDeviceMemory, 1)
    return .VK_SUCCESS
}

#[Swag.CallingConvention(.C)]
func freeHost(_: VkDevice, _: VkDeviceMemory, _: maybe *const VkAllocationCallbacks) {}

#[Swag.CallingConvention(.C)]
func mapHost(_: VkDevice, _: VkDeviceMemory, _: VkDeviceSize, _: VkDeviceSize, _: VkMemoryMapFlags, data: maybe *maybe *void)->VkResult
{
    deref unwrap data = cast(*void, g_HostBytes.buffer)
    return .VK_SUCCESS
}

var g_BufferSize: u64

#[Swag.CallingConvention(.C)]
func createHostBuffer(_: VkDevice, info: maybe *const VkBufferCreateInfo, _: maybe *const VkAllocationCallbacks, buffer: maybe *VkBuffer)->VkResult
{
    g_LiveBuffers       += 1
    g_BufferSize        = (unwrap info).size
    deref unwrap buffer = cast(VkBuffer, g_LiveBuffers)
    return .VK_SUCCESS
}

#[Swag.CallingConvention(.C)]
func requireHostBuffer(_: VkDevice, _: VkBuffer, requirements: maybe *VkMemoryRequirements)
{
    deref unwrap requirements = {size: g_BufferSize, alignment: 256, memoryTypeBits: 1}
}

#[Swag.CallingConvention(.C)]
func bindHostBuffer(_: VkDevice, _: VkBuffer, _: VkDeviceMemory, _: VkDeviceSize)->VkResult => .VK_SUCCESS

#[Swag.CallingConvention(.C)]
func destroyHostBuffer(_: VkDevice, _: VkBuffer, _: maybe *const VkAllocationCallbacks)
{
    g_LiveBuffers -= 1
}

#[Swag.CallingConvention(.C)]
func resetHostCommands(_: VkCommandBuffer, flags: VkCommandBufferResetFlags)->VkResult
{
    g_Resets += 1
    if flags & .VK_COMMAND_BUFFER_RESET_RELEASE_RESOURCES_BIT
    {
        g_Releases += 1
    }

    return .VK_SUCCESS
}

#[Swag.CallingConvention(.C)]
func beginHostCommands(_: VkCommandBuffer, _: maybe *const VkCommandBufferBeginInfo)->VkResult => .VK_SUCCESS

impl DeviceTable
{
    mtd useHostMock()
    {
        .vkAllocateMemory     = ref allocateHost
        .vkFreeMemory         = ref freeHost
        .vkMapMemory          = ref mapHost
        .vkCreateBuffer       = ref createHostBuffer
        .vkGetBufferMemoryRequirements = ref requireHostBuffer
        .vkBindBufferMemory   = ref bindHostBuffer
        .vkDestroyBuffer      = ref destroyHostBuffer
        .vkResetCommandBuffer = ref resetHostCommands
        .vkBeginCommandBuffer = ref beginHostCommands
    }
}

// Returns the memory of a device with one host-visible heap.
func hostMemory(dispatch: *const DeviceTable)->VulkanMemory
    where result from dispatch
{
    var result = VulkanMemory{vkd: dispatch, device: cast(VkDevice, 0), atomSize: 64}
    result.properties.memoryHeapCount = 1
    result.properties.memoryTypeCount = 1
    result.properties.memoryTypes[0]  = {propertyFlags: .VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | .VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, heapIndex: 0}
    return result
}

// Small transfers leave a chunk made for a large one idle, and it goes after a quiet second. An
// ordinary chunk stays.
#test
{
    var dispatch: DeviceTable
    dispatch.useHostMock()
    var loader: Loader
    var device = VulkanDevice{loader: ref loader, memory: hostMemory(ref dispatch)}
    device.vkd.useHostMock()
    device.queues.add(VulkanQueue{})
    g_LiveBuffers = 0
    let large = expect device.transient(3 * VulkanChunkSize, 16)
    let small = expect device.transient(1024, 16)
    Swag.require(large.buffer != small.buffer and device.chunks.count == 2)

    // Both retire together.
    for ref chunk in device.chunks
    {
        chunk.active = false
    }

    device.retireChunks()
    Swag.require(device.chunks.count == 2 and device.chunks[0].releaseAt != 0 and device.chunks[1].releaseAt == 0)

    // A small transfer takes the small chunk, though the large one comes first. A large one takes
    // the large chunk again without an allocation.
    let next = expect device.transient(1024, 16)
    Swag.require(next.buffer == small.buffer)
    let again = expect device.transient(2 * VulkanChunkSize, 16)
    Swag.require(again.buffer == large.buffer and g_LiveBuffers == 2)
    for ref chunk in device.chunks
    {
        chunk.active = false
    }

    device.retireChunks()
    Swag.require(device.chunks.count == 2)
    for ref chunk in device.chunks where chunk.size > VulkanChunkSize
    {
        chunk.releaseAt = Time.monotonicMilliseconds()
    }

    device.retireChunks()
    Swag.require(device.chunks.count == 1 and device.chunks[0].buffer == small.buffer and g_LiveBuffers == 1)
}

// A list takes the lightest command buffer that held as many commands, or the heaviest.
#test
{
    let idle: [3] VulkanIdleCommands = [{weight: 5000}, {weight: 100}, {weight: 900}]
    Swag.require(idleCommandsFor(idle, 50) == 1)
    Swag.require(idleCommandsFor(idle, 101) == 2)
    Swag.require(idleCommandsFor(idle, 900) == 2)
    Swag.require(idleCommandsFor(idle, 901) == 0)
    Swag.require(idleCommandsFor(idle, 9000) == 0)
    Swag.require(idleCommandsFor(idle, 0) == 1)

    Swag.require(not outgrowsCommands(LightCommands, 1))
    Swag.require(not outgrowsCommands(4000, 1000) and outgrowsCommands(4001, 1000))
}

// A buffer that held a long list gives its memory back before a short one, and when no submission
// uses it for long.
#test
{
    var dispatch: DeviceTable
    dispatch.useHostMock()
    var loader: Loader
    var device = VulkanDevice{loader: ref loader, memory: hostMemory(ref dispatch)}
    device.vkd.useHostMock()
    device.queues.add(VulkanQueue{})
    let queue = ref device.queues[0]
    g_Resets   = 0
    g_Releases = 0
    let commands = cast(VkCommandBuffer, 7)
    device.recycle(queue, commands, 0, 10000, 1)

    var weight: u64
    Swag.require(expect device.beginCommands(queue, count: 4000, weight: ref weight) == commands)
    Swag.require(weight == 10000 and g_Resets == 1 and g_Releases == 0)
    device.recycle(queue, commands, 0, weight, 2)
    Swag.require(expect device.beginCommands(queue, count: 10, weight: ref weight) == commands)
    Swag.require(weight == 10 and g_Resets == 2 and g_Releases == 1)

    device.recycle(queue, commands, 0, 10000, 3)
    queue.submitted = 3 + IdleCommandSubmissions - 1
    queue.trimmed   = 0
    device.trimCommands(queue)
    Swag.require(queue.idle[0].weight == 10000 and g_Releases == 1)
    queue.submitted = 3 + 2 * IdleCommandSubmissions
    device.trimCommands(queue)
    Swag.require(queue.idle[0].weight == 0 and g_Releases == 2)
    queue.submitted += IdleCommandSubmissions
    device.trimCommands(queue)
    Swag.require(g_Releases == 2, "an empty command buffer was released again")
}

// A list recorded again keeps its memory, and gives it back once it needs far less.
#test
{
    var list: CommandList
    for _ in 5000
    {
        list.draw(3)
    }

    list.clear()
    let kept = list.commands.capacity
    Swag.require(kept >= 5000)
    for _ in 3000
    {
        list.draw(3)
    }

    list.clear()
    Swag.require(list.commands.capacity == kept)
    list.draw(3)
    list.clear()
    Swag.require(list.commands.capacity == 0)
}
