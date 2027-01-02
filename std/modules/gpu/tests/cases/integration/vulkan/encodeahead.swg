#global private

using Core, Gpu.Vulkan

// Two lists copy a buffer on, one submission each. The second submission reads what the first wrote.
struct CopyChain
{
    buffers: [3] BufferHandle
    lists:   [2] CommandList
}

impl CopyChain
{
    mtd prepare(gpu: IDevice, bytes: [..] const u8) fail
    {
        .buffers[0] = try gpu.createBuffer({size: bytes.count, usage: .CopySource}, bytes)
        .buffers[1] = try gpu.createBuffer({size: bytes.count, usage: .Storage}, [])
        .buffers[2] = try gpu.createBuffer({size: bytes.count, memory: .Readback, usage: .CopyDest}, [])
        .lists[0].barrier(Barrier.ofBuffer(.buffers[0], .AnyRead, .CopySource))
        .lists[0].barrier(Barrier.ofBuffer(.buffers[1], .AnyRead, .CopyDest))
        .lists[0].copyBuffer(.buffers[0], 0, .buffers[1], 0, bytes.count)
        .lists[0].barrier(Barrier.ofBuffer(.buffers[1], .CopyDest, .CopySource))
        .lists[1].copyBuffer(.buffers[1], 0, .buffers[2], 0, bytes.count)
    }

    mtd release(gpu: IDevice)
    {
        for buffer in .buffers
        {
            gpu.destroyBuffer(buffer)
        }
    }

    mtd requireCopied(gpu: IDevice, ticket: SubmitTicket, bytes: [..] const u8) fail
    {
        try gpu.wait(ticket)
        try gpu.invalidateBuffer(.buffers[2], 0, bytes.count)
        let copied = try gpu.mapBuffer(.buffers[2])
        for value, index in bytes
        {
            Swag.require(copied[index] == value)
        }
    }
}

// Submissions translated ahead run in order, keep the record of states and count their lists once.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let encoding     = cast(ISubmissionEncoding, device)
    device.parallelCommands = 0

    let bytes: [4] u8 = [12, 250, 77, 133]
    var chain: CopyChain
    expect chain.prepare(gpu, bytes)
    defer chain.release(gpu)

    let first:  [1] *const CommandList = [ref chain.lists[0]]
    let second: [1] *const CommandList = [ref chain.lists[1]]
    let descs:  [2] SubmitDesc = [{lists: first}, {lists: second}]
    let before = device.stats()
    encoding.encodeAhead(descs)
    Swag.require(device.encodedAhead.count == 2)
    Swag.require((expect device.buffer(chain.buffers[1])).state == .AnyRead)

    discard expect gpu.submit(descs[0])
    Swag.require((expect device.buffer(chain.buffers[1])).state == .CopySource)
    let ticket = expect gpu.submit(descs[1])
    Swag.require(device.encodedAhead.isEmpty())
    expect chain.requireCopied(gpu, ticket, bytes)

    let after = device.stats()
    Swag.require(after.parallelLists - before.parallelLists == 2)
    Swag.require(after.stateMismatches == before.stateMismatches and after.validationMessages == 0)
}

// Another submission, an empty slice and lists that cannot run drop what was translated, and the
// submissions still run or report their own error.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let encoding     = cast(ISubmissionEncoding, device)
    device.parallelCommands = 0

    let bytes: [4] u8 = [91, 3, 208, 64]
    var chain: CopyChain
    expect chain.prepare(gpu, bytes)
    defer chain.release(gpu)

    let first:  [1] *const CommandList = [ref chain.lists[0]]
    let second: [1] *const CommandList = [ref chain.lists[1]]
    let descs:  [2] SubmitDesc = [{lists: first}, {lists: second}]
    encoding.encodeAhead(descs)
    encoding.encodeAhead([])
    Swag.require(device.encodedAhead.isEmpty())

    var broken: CommandList
    broken.setPipeline({})
    let refused: [1] *const CommandList = [ref broken]
    let failing: [2] SubmitDesc = [{lists: first}, {lists: refused}]
    encoding.encodeAhead(failing)
    Swag.require(device.encodedAhead.isEmpty())
    requireError(try gpu.submit(failing[1]), Errors.BadParameterError)

    encoding.encodeAhead(descs)
    var other: CommandList
    other.barrier(Barrier.ofBuffer(chain.buffers[0], .AnyRead, .AnyRead))
    let between: [1] *const CommandList = [ref other]
    discard expect gpu.submit({lists: between})
    Swag.require(device.encodedAhead.isEmpty())

    discard expect gpu.submit(descs[0])
    let ticket = expect gpu.submit(descs[1])
    expect chain.requireCopied(gpu, ticket, bytes)
    Swag.require(device.stats().validationMessages == 0)
}
