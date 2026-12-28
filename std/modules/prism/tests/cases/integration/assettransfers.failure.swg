#global private

using Core, Gpu.Vulkan

var g_CreateCommandPool: maybe PFN_vkCreateCommandPool
var g_RecordingAttempts: u32

#[Swag.CallingConvention(.C)]
func refuseFirstRecording(device: VkDevice, info: maybe *const VkCommandPoolCreateInfo,
                          allocator: maybe *const VkAllocationCallbacks, pool: maybe *VkCommandPool)->VkResult
{
    g_RecordingAttempts += 1
    if g_RecordingAttempts == 1
    {
        return .VK_ERROR_OUT_OF_HOST_MEMORY
    }

    return (unwrap g_CreateCommandPool)(device, info, allocator, pool)
}

// A failed copy and a later skipped copy both retire without becoming publishable.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var released = 0_u32
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    let data: [4] u8 = [2, 4, 6, 8]

    device.setTransferCapture(true)
    let initial = expect gpu.createBuffer({size: data.count, usage: .Storage}, data)
    device.setTransferCapture(false)
    defer gpu.destroyBuffer(initial)
    let completed = device.latestTransferSequence()
    device.sealStreamBatch()
    Threading.waitUntil("the initial transfer completes without a frame", func|ref renderer, device, completed|()->bool
    {
        discard expect renderer.serviceStreaming()
        return device.streamDone(completed)
    })

    g_RecordingAttempts = 0
    g_CreateCommandPool = Gpu.Diagnostics.exchangeCommandPoolEntry(device, ref refuseFirstRecording)
    defer discard Gpu.Diagnostics.exchangeCommandPoolEntry(device, unwrap g_CreateCommandPool)

    var uploads: [2] BufferHandle
    defer
    {
        device.drainStreamTransfers()
        for upload in uploads
        {
            gpu.destroyBuffer(upload)
        }
    }

    // Hold the reusable slot until collection so the next batch has to create a pool.
    device.setTransferCapture(true)
    expect gpu.writeBuffer(initial, 0, data)
    device.sealStreamBatch()
    let reused = device.latestTransferSequence()
    for ref upload in uploads
    {
        deref upload = expect gpu.createBuffer({size: data.count, usage: .Storage}, data)
        expect device.onStreamRetired(func|ref released|() { discard Atomic.add(ref released, 1) })
        device.sealStreamBatch()
    }

    device.setTransferCapture(false)
    let skipped = device.latestTransferSequence()
    let failed  = skipped - 1
    var recorded: Swag.Work
    defer recorded.wait()
    Gpu.Diagnostics.submitTransferWork(device, ref recorded, func||() {})
    Threading.waitUntil("both recording jobs have returned", func|ref recorded|()->bool => recorded.isDone())

    var error: Swag.Error
    discard catch renderer.serviceStreaming() into error
    Swag.require(not error.isEmpty(), "service did not report the failed recording")
    let native = expect cast(*const ResultError, unwrap error.value())
    Swag.require(native.result == .VK_ERROR_OUT_OF_HOST_MEMORY)
    Swag.require(Utf8.startsWith(Errors.message(error.value()), "vkCreateCommandPool returned"))
    let empty = expect device.prepareTransferBatch()
    device.sealStreamBatch()
    Swag.require(device.streamDone(completed) and not device.streamDone(failed) and not device.streamDone(skipped))
    Swag.require(not device.streamDone(empty), "retiring an empty draft made a failed copy publishable")
    Threading.waitUntil("both unsubmitted transfers release their leases", func|ref renderer, ref released, device|()->bool
    {
        discard catch renderer.serviceStreaming()
        return Swag.atomicLoad(ref released) == 2 and not device.hasTransferWork()
    })
    Swag.require(not device.hasTransferWork() and device.streamDone(reused))
    Swag.require(not device.streamDone(failed) and not device.streamDone(skipped))
    requireError(try renderer.serviceStreaming(), ResultError)

    device.drainStreamTransfers()
    let stillPending = expect renderer.serviceStreaming()
    Swag.require(not stillPending)
    Swag.require(not device.streamDone(failed) and not device.streamDone(skipped))
}
