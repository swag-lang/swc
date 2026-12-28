#global private
#global namespace Vulkan

using Core

var g_CreateStreamPool: maybe PFN_vkCreateCommandPool
var g_AllocateStreamCommands: maybe PFN_vkAllocateCommandBuffers
var g_ResetStreamPool: maybe PFN_vkResetCommandPool
var g_StreamPoolsCreated: u32
var g_StreamCommandsAllocated: u32
var g_StreamPoolsReset: u32

#[Swag.CallingConvention(.C)]
func countStreamPool(device: VkDevice, info: maybe *const VkCommandPoolCreateInfo,
                     allocator: maybe *const VkAllocationCallbacks, pool: maybe *VkCommandPool)->VkResult
{
    g_StreamPoolsCreated += 1
    return g_CreateStreamPool!(device, info, allocator, pool)
}

#[Swag.CallingConvention(.C)]
func countStreamCommands(device: VkDevice, info: maybe *const VkCommandBufferAllocateInfo,
                         commands: maybe [*] VkCommandBuffer)->VkResult
{
    g_StreamCommandsAllocated += 1
    return g_AllocateStreamCommands!(device, info, commands)
}

#[Swag.CallingConvention(.C)]
func countStreamReset(device: VkDevice, pool: VkCommandPool, flags: VkCommandPoolResetFlags)->VkResult
{
    g_StreamPoolsReset += 1
    return g_ResetStreamPool!(device, pool, flags)
}

#[Swag.CallingConvention(.C)]
func refuseStreamReset(_: VkDevice, _: VkCommandPool, _: VkCommandPoolResetFlags)->VkResult => .VK_ERROR_OUT_OF_HOST_MEMORY

impl DeviceTable
{
    mtd setStreamPoolEntries(create: PFN_vkCreateCommandPool, allocate: PFN_vkAllocateCommandBuffers, reset: PFN_vkResetCommandPool)
    {
        .vkCreateCommandPool      = create
        .vkAllocateCommandBuffers = allocate
        .vkResetCommandPool       = reset
    }
}

// Complete small transfers reuse the same recording slots, including across empty sequences and drains.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Slots = VulkanDevice.StreamBatchesInFlight
    const Bytes = Slots * 4
    let device = expect VulkanDevice.open({validation: Env.variable("SWAG_GPU_VALIDATION") == "1"})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let target = expect device.createStreamDestination({size: Bytes, usage: .CopySource})
    defer gpu.destroyBuffer(target)
    let payload: [4] u8 = [19, 51, 79, 101]
    let replacement: [4] u8 = [2, 4, 6, 8]

    scope
    {
        g_CreateStreamPool          = device.vkd.vkCreateCommandPool
        g_AllocateStreamCommands    = device.vkd.vkAllocateCommandBuffers
        g_ResetStreamPool           = device.vkd.vkResetCommandPool
        g_StreamPoolsCreated        = 0
        g_StreamCommandsAllocated    = 0
        g_StreamPoolsReset           = 0
        device.vkd.setStreamPoolEntries(ref countStreamPool, ref countStreamCommands, ref countStreamReset)
        defer
        {
            device.setTransferCapture(false)
            device.drainStreamTransfers()
            device.vkd.setStreamPoolEntries(unwrap g_CreateStreamPool, unwrap g_AllocateStreamCommands, unwrap g_ResetStreamPool)
        }

        for _ in 96
        {
            device.setTransferCapture(true)
            expect gpu.writeBuffer(target, 0, payload)
            device.sealStreamBatch()
            let sequence = device.latestTransferSequence()
            Threading.waitUntil("the stream recording slot has retired", func|device, sequence|()->bool
            {
                device.collectStreamTransfers()
                return device.streamDone(sequence)
            })
        }

        for _ in 8
        {
            for slot in Slots
            {
                expect gpu.writeBuffer(target, slot * 4, payload)
                device.sealStreamBatch()
                if slot == 0
                {
                    for _ in Slots
                    {
                        discard expect device.prepareTransferBatch()
                        device.sealStreamBatch()
                    }
                }
            }

            Swag.require(not device.canQueueStreamTransfer())
            let last = device.latestTransferSequence()
            device.drainStreamTransfers()
            Swag.require(device.streamDone(last) and device.canQueueStreamTransfer())
        }

        Console.printf("stream pools: % transfers, % pools, % command buffers, % resets\n",
                       96 + 8 * Slots, g_StreamPoolsCreated, g_StreamCommandsAllocated, g_StreamPoolsReset)
        Swag.require(g_StreamPoolsCreated == Slots and g_StreamCommandsAllocated == Slots)
        Swag.require(g_StreamPoolsReset == 96 + 8 * Slots - Slots)

        device.vkd.setStreamPoolEntries(ref countStreamPool, ref countStreamCommands, ref refuseStreamReset)
        expect gpu.writeBuffer(target, 0, payload)
        let failed = unwrap device.streamDraft
        let rejected = failed.sequence
        device.sealStreamBatch()
        failed.work.wait()
        requireError(try device.checkStreamTransfers(), ResultError)
        Swag.require(not device.streamDone(rejected))
        device.drainStreamTransfers()

        device.vkd.setStreamPoolEntries(ref countStreamPool, ref countStreamCommands, ref countStreamReset)
        expect gpu.writeBuffer(target, 0, replacement)
        device.sealStreamBatch()
        let retried = device.latestTransferSequence()
        device.drainStreamTransfers()
        Swag.require(device.streamDone(retried) and g_StreamPoolsCreated == Slots)
    }

    let readback = expect gpu.createBuffer({size: Bytes, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(target, .AnyRead, .CopySource))
    commands.copyBuffer(target, 0, readback, 0, Bytes)
    expect gpu.wait(expect gpu.submit({lists: [ref commands]}))
    expect gpu.invalidateBuffer(readback, 0, Bytes)
    let copied = expect gpu.mapBuffer(readback)
    for slot in Slots
    {
        let expected = slot ? payload[0 to] : replacement[0 to]
        Swag.require(copied[slot * 4 until (slot + 1) * 4] == expected)
    }

    Swag.require(not device.stats().validationMessages)
}
