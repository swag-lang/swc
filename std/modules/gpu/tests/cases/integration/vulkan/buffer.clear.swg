#global private
#global namespace Vulkan

using Core

const Initial: [3] u8 = [11, 22, 33]

func checkBytes(bytes, initial: [..] const u8)
{
    Swag.require(bytes.count == 11)
    for value, index in bytes
    {
        Swag.require(value == (index < initial.count ? initial[index] : 0))
    }
}

func checkDeviceBuffer(device: *VulkanDevice, initial: [..] const u8, streamed: bool) fail
{
    let gpu: IDevice = device
    device.setTransferCapture(streamed)
    let source = try gpu.createBuffer({size: 11, usage: .CopySource}, initial)
    defer gpu.destroyBuffer(source)
    if streamed
    {
        device.setTransferCapture(false)
        device.drainStreamTransfers()
    }

    let readback = try gpu.createBuffer({size: 11, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    var list: CommandList
    list.barrier(Barrier.ofBuffer(source, .AnyRead, .CopySource))
    list.copyBuffer(source, 0, readback, 0, 11)
    try gpu.wait(try gpu.submit({lists: [ref list]}))
    try gpu.invalidateBuffer(readback, 0, 11)
    checkBytes(try gpu.mapBuffer(readback), initial)
}

// Initial data can end at an unaligned byte. Device fills and staging must still zero every tail byte.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: Env.variable("SWAG_GPU_VALIDATION") == "1"})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device

    for kind in [MemoryKind.Upload, .Readback]
    {
        let handle = expect gpu.createBuffer({size: 11, memory: kind}, Initial)
        defer gpu.destroyBuffer(handle)
        checkBytes(expect gpu.mapBuffer(handle), Initial)
    }

    expect checkDeviceBuffer(device, [], false)
    expect checkDeviceBuffer(device, Initial, false)
    expect checkDeviceBuffer(device, Initial, true)
    Swag.require(device.stats().validationMessages == 0)
}

// A streaming owner keeps charging a destroyed buffer while a recorded copy can still use it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: Env.variable("SWAG_GPU_VALIDATION") == "1"})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    var release = Sync.Event.create()
    var worker: Swag.Work
    Diagnostics.submitTransferWork(device, ref worker, func|ref release|() { release.wait() })
    defer
    {
        release.signal()
        worker.wait()
        device.drainStreamTransfers()
    }

    device.setTransferCapture(true)
    let buffer = expect gpu.createBuffer({size: 4, usage: .Storage}, "data")
    device.setTransferCapture(false)
    let sequence = device.latestTransferSequence()
    device.sealStreamBatch()
    device.destroyTrackedBuffer(buffer)
    expect device.beginStreamingUploads()
    device.endStreamingUploads()
    Swag.require(not device.streamDone(sequence) and device.bufferAwaitingRetirement(buffer))
    Swag.require(device.stats().retiringBytes >= 4)

    release.signal()
    worker.wait()
    device.drainStreamTransfers()
    expect device.beginStreamingUploads()
    device.endStreamingUploads()
    Swag.require(device.streamDone(sequence) and not device.bufferAwaitingRetirement(buffer))
    Swag.require(not device.stats().retiringBytes and not device.stats().validationMessages)
}
