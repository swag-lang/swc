#global private

using Core, Core.Math, Gpu.Vulkan

var g_DescriptorTimeline: maybe PFN_vkGetSemaphoreCounterValue
var g_DescriptorPolls:    u32
var g_DescriptorLimit:    u64

#[Swag.CallingConvention(.C)]
func countDescriptorTimeline(device: VkDevice, semaphore: VkSemaphore, value: maybe *u64)->VkResult
{
    g_DescriptorPolls += 1
    let result = (unwrap g_DescriptorTimeline)(device, semaphore, value)
    if result == .VK_SUCCESS and value
    {
        deref value = Math.min(deref value, g_DescriptorLimit)
    }

    return result
}

impl DeviceTable
{
    mtd setDescriptorTimeline(poll: PFN_vkGetSemaphoreCounterValue)
    {
        .vkGetSemaphoreCounterValue = poll
    }
}

// Fresh indices need no poll. Pending indices stay unavailable until their queue completes,
// and unrelated descriptor tables can still reserve fresh entries without polling.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: Env.variable("SWAG_GPU_VALIDATION") == "1", rayQueries: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let buffer = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(buffer)
    let sampler = expect gpu.createSampler({})
    defer gpu.destroySampler(sampler)

    let table = cast(u32, DescriptorKind.Buffer)
    let limit = device.tableSizes[table]
    let base = device.tableNext[table]
    Swag.require(limit > base + 1)
    let count = Math.min(limit - base - 1, 4096)
    device.tableSizes[table] = base + count
    defer device.tableSizes[table] = limit
    var descriptors: Array!{Descriptor}
    descriptors.reserve(count)
    defer
    {
        for descriptor in descriptors
        {
            gpu.destroyDescriptor(descriptor)
        }
    }

    g_DescriptorPolls = 0
    g_DescriptorLimit = Swag.U64.Max
    g_DescriptorTimeline = device.vkd.vkGetSemaphoreCounterValue
    device.vkd.setDescriptorTimeline(ref countDescriptorTimeline)
    defer device.vkd.setDescriptorTimeline(unwrap g_DescriptorTimeline)
    for _ in count
    {
        descriptors.add(expect gpu.createBufferDescriptor(buffer, 0, 0))
    }

    Swag.require(g_DescriptorPolls == 0, Format.toString("% timeline polls for % fresh descriptors", g_DescriptorPolls, count))

    g_DescriptorLimit = 0
    var commands: CommandList
    let ticket = expect gpu.submit({lists: [ref commands]})
    Swag.require(ticket.isValid())
    let previous = descriptors[0]
    gpu.destroyDescriptor(previous)

    g_DescriptorPolls = 0
    let unrelated = expect gpu.createSamplerDescriptor(sampler)
    defer gpu.destroyDescriptor(unrelated)
    Swag.require(g_DescriptorPolls == 0)

    requireError(try gpu.createBufferDescriptor(buffer, 0, 0), Swag.SystemError)
    Swag.require(g_DescriptorPolls == device.queues.count)
    Swag.require(device.tableFree[table].isEmpty())

    g_DescriptorLimit = Swag.U64.Max
    expect device.waitQueue(0, ticket.value)
    device.tableSizes[table] = limit
    let reused = expect gpu.createBufferDescriptor(buffer, 0, 0)
    defer gpu.destroyDescriptor(reused)
    Swag.require(reused.index == previous.index and reused.identity != previous.identity)
    Swag.require(device.tableNext[table] == base + count)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
