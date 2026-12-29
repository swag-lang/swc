#global private

using Core, Gpu.Vulkan

enum Refusal
{
    Record
    Encode
    End
    Submit
}

#[Swag.CallingConvention(.C)]
func refuseEnd(_: VkCommandBuffer)->VkResult => .VK_ERROR_OUT_OF_HOST_MEMORY

#[Swag.CallingConvention(.C)]
func refuseSubmit(_: VkQueue, _: u32, _: maybe [*] const VkSubmitInfo2, _: VkFence)->VkResult => .VK_ERROR_OUT_OF_HOST_MEMORY

impl DeviceTable
{
    mtd setSubmitEntries(end: PFN_vkEndCommandBuffer, submit: PFN_vkQueueSubmit2)
    {
        .vkEndCommandBuffer = end
        .vkQueueSubmit2     = submit
    }
}

// Rejected command lists leave the states and the completion timeline of the last accepted work.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let end          = device.vkd.vkEndCommandBuffer
    let submit       = device.vkd.vkQueueSubmit2
    for inParallel in [false, true]
    {
        device.parallelCommands = inParallel ? 0 : Swag.U64.Max
        let buffer = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
        defer gpu.destroyBuffer(buffer)
        let texture = expect gpu.createTexture({width: 8, height: 8, mipmaps: true}, [])
        defer gpu.destroyTexture(texture)
        let target = expect gpu.createTarget({width: 8, height: 8})
        defer gpu.destroyTarget(target)
        var instances: BufferHandle
        var structure: AccelerationStructureHandle
        defer gpu.destroyBuffer(instances)
        defer gpu.destroyAccelerationStructure(structure)
        if gpu.features().rayQuery
        {
            var inactive: [#sizeof(AccelerationInstance)] u8
            instances = expect gpu.createBuffer({size: inactive.count, usage: .AccelerationInput}, inactive)
            structure = expect gpu.createAccelerationStructure({level: .Top, instanceBuffer: instances, maxInstances: 1})
        }

        expect device.flushUploads()

        var prefix: CommandList
        prefix.barrier(Barrier.ofBuffer(buffer, .AnyRead, .CopyDest))
        prefix.barrier(Barrier.ofBuffer(buffer, .CopyDest, .ShaderRead))
        prefix.barrier(Barrier.ofTexture(texture, .ShaderRead, .CopySource))
        prefix.barrier(Barrier.ofTarget(target, .Color, .ColorTarget, .CopySource))
        if structure.isValid()
        {
            prefix.barrier(Barrier.ofAccelerationStructure(structure, .AccelerationRead, .AccelerationWrite))
            prefix.buildAccelerationStructure(structure)
            prefix.barrier(Barrier.ofAccelerationStructure(structure, .AccelerationWrite, .AccelerationRead))
        }

        let previous   = device.queues[0].submitted
        let mismatches = device.stats().stateMismatches
        for refusal in Refusal
        {
            var suffix: CommandList
            if refusal == .Record
            {
                suffix.barrier(Barrier.ofBuffer({}, .AnyRead, .CopyDest))
            }

            if refusal == .Encode
            {
                suffix.setPipeline({})
            }

            let lists: [2] *const CommandList = [ref prefix, ref suffix]
            scope
            {
                defer device.vkd.setSubmitEntries(end, submit)
                switch refusal
                {
                case .End:
                    device.vkd.setSubmitEntries(ref refuseEnd, submit)
                    requireError(try gpu.submit({lists: lists}), ResultError)

                case .Submit:
                    device.vkd.setSubmitEntries(end, ref refuseSubmit)
                    requireError(try gpu.submit({lists: lists}), ResultError)

                default:
                    requireError(try gpu.submit({lists: lists}), Errors.BadParameterError)
                }
            }

            Swag.require((expect device.buffer(buffer)).state == .AnyRead)
            for state in (expect device.texture(texture)).image.states
            {
                Swag.require(state == .ShaderRead)
            }

            Swag.require((expect device.target(target)).colors[0].states[0] == .ColorTarget)
            if structure.isValid()
            {
                let recorded = expect device.structure(structure)
                Swag.require(not recorded.built and recorded.state == .AccelerationRead)
            }

            Swag.require(device.queues[0].submitted == previous and device.stats().stateMismatches == mismatches)
        }

        let lists: [1] *const CommandList = [ref prefix]
        let accepted = expect gpu.submit({lists: lists})
        expect gpu.wait(accepted)
        Swag.require(accepted.value == previous + 1 and device.stats().stateMismatches == mismatches)
        Swag.require((expect device.buffer(buffer)).state == .ShaderRead)
        if structure.isValid()
        {
            let recorded = expect device.structure(structure)
            Swag.require(recorded.built and recorded.state == .AccelerationRead)
        }

        var refused: CommandList
        refused.barrier(Barrier.ofBuffer(buffer, .ShaderRead, .CopyDest))
        refused.setPipeline({})
        let next: [1] *const CommandList = [ref refused]
        requireError(try gpu.submit({lists: next}), Errors.BadParameterError)
        Swag.require((expect device.buffer(buffer)).state == .ShaderRead)
        Swag.require(device.queues[0].submitted == accepted.value)

        Swag.require(device.stats().validationMessages == 0)
    }
}

// A refused implicit upload keeps its staging and deferred destruction until the queue accepts it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let end          = device.vkd.vkEndCommandBuffer
    let submit       = device.vkd.vkQueueSubmit2
    let first  = expect gpu.createBuffer({size: 4, usage: .CopySource}, [])
    let second = expect gpu.createBuffer({size: 4, usage: .CopySource}, [])
    let freed  = expect gpu.createBuffer({size: 4, usage: .CopySource}, [])
    let readback = expect gpu.createBuffer({size: 8, memory: .Readback, usage: .CopyDest}, [])
    defer gpu.destroyBuffer(first)
    defer gpu.destroyBuffer(second)
    defer gpu.destroyBuffer(readback)
    expect device.finishUploads()

    let accepted = device.graphicsTicket()
    let before   = accepted.value
    let a: [4] u8 = [35, 198, 71, 140]
    let b: [4] u8 = [201, 49, 62, 18]
    expect gpu.writeBuffer(first, 0, a)
    expect gpu.writeBuffer(freed, 0, a)
    let pending = device.uploads
    Swag.require(pending != cast(VkCommandBuffer, 0))
    scope
    {
        defer device.vkd.setSubmitEntries(end, submit)
        device.vkd.setSubmitEntries(end, ref refuseSubmit)
        requireError(try device.flushUploads(), ResultError)
        gpu.destroyBuffer(freed)
        Swag.require(device.uploads == pending and device.queues[0].submitted == before)
        expect gpu.wait(accepted)
        var protected = false
        for item in device.garbage
        {
            protected = protected or item.afterUploads
        }

        Swag.require(protected)
        let writes: [1] BufferWrite = [{offset: 0, data: b}]
        requireError(try gpu.writeBufferRanges(second, writes), ResultError)
    }

    // Recording a new write retries the closed upload before allocating more staging.
    let writes: [1] BufferWrite = [{offset: 0, data: b}]
    expect gpu.writeBufferRanges(second, writes)
    Swag.require(device.queues[0].submitted == before + 1 and device.uploads != pending)
    var copy: CommandList
    copy.barrier(Barrier.ofBuffer(first, .AnyRead, .CopySource))
    copy.barrier(Barrier.ofBuffer(second, .AnyRead, .CopySource))
    copy.copyBuffer(first, 0, readback, 0, 4)
    copy.copyBuffer(second, 0, readback, 4, 4)
    let lists: [1] *const CommandList = [ref copy]
    let ticket = expect gpu.submit({lists: lists})
    expect gpu.wait(ticket)
    expect gpu.invalidateBuffer(readback, 0, 8)
    let bytes = expect gpu.mapBuffer(readback)
    for index in 4
    {
        Swag.require(bytes[index] == a[index] and bytes[4 + index] == b[index])
    }

    Swag.require(ticket.value == before + 3 and device.stats().validationMessages == 0)
    for item in device.garbage
    {
        Swag.require(not item.afterUploads)
    }
}

// An upload that failed to close cannot supply the transitions a later submission expects.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let buffer = expect gpu.createBuffer({size: 4, usage: .CopySource}, [])
    defer gpu.destroyBuffer(buffer)
    expect device.finishUploads()

    let before = device.queues[0].submitted
    let bytes: [4] u8 = [1, 2, 3, 4]
    expect gpu.writeBuffer(buffer, 0, bytes)
    let end    = device.vkd.vkEndCommandBuffer
    let submit = device.vkd.vkQueueSubmit2
    scope
    {
        defer device.vkd.setSubmitEntries(end, submit)
        device.vkd.setSubmitEntries(ref refuseEnd, submit)
        requireError(try device.flushUploads(), ResultError)
    }

    requireError(try gpu.writeBuffer(buffer, 0, bytes), ResultError)
    var dependent: CommandList
    dependent.barrier(Barrier.ofBuffer(buffer, .AnyRead, .CopySource))
    let lists: [1] *const CommandList = [ref dependent]
    requireError(try gpu.submit({lists: lists}), ResultError)
    Swag.require(device.queues[0].submitted == before)
}

var g_RealConcurrentSubmit: maybe PFN_vkQueueSubmit2
var g_LastConcurrentSignal: u64

// Refuse a stale signal before it reaches Vulkan. The hook runs under submitLock.
#[Swag.CallingConvention(.C)]
func verifyConcurrentSignal(queue: VkQueue, count: u32, submits: maybe [*] const VkSubmitInfo2, fence: VkFence)->VkResult
{
    let info = (unwrap submits)[0]
    let signal = (unwrap info.pSignalSemaphoreInfos)[0].value
    if signal <= g_LastConcurrentSignal
    {
        return .VK_ERROR_OUT_OF_HOST_MEMORY
    }

    let result = (unwrap g_RealConcurrentSubmit)(queue, count, submits, fence)
    if result == .VK_SUCCESS
    {
        g_LastConcurrentSignal = signal
    }

    return result
}

func issueConcurrentPackets(device: *VulkanDevice, started: *Swag.AtomicValue!{u32}, accepted: *u64, count: u64)
{
    discard started.add(1)
    for _ in count
    {
        catch
        {
            discard try device.submitCommands(0, [], [])
        }
        {
            return
        }
        deref accepted += 1
    }
}

// Competing native-only submissions reserve distinct timeline values. No command
// lists or device resources are recorded by these workers.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Submissions = 32_u64
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let before = device.queues[0].submitted
    g_LastConcurrentSignal = before
    g_RealConcurrentSubmit = Gpu.Diagnostics.exchangeQueueSubmitEntry(device, ref verifyConcurrentSignal)
    defer discard Gpu.Diagnostics.exchangeQueueSubmitEntry(device, unwrap g_RealConcurrentSubmit)

    var executors: [2] Swag.Executor
    for ref executor in executors
    {
        executor.start()
    }
    defer
    {
        for ref executor in executors
        {
            executor.close()
        }
    }

    var started: Swag.AtomicValue!{u32}
    var acceptedA, acceptedB: u64
    var graph: Threading.TaskGraph
    let first = graph.add(func|device, ref started, ref acceptedA|(_)
    {
        issueConcurrentPackets(device, ref started, ref acceptedA, Submissions)
    })
    graph.pin(first, ref executors[0])
    let second = graph.add(func|device, ref started, ref acceptedB|(_)
    {
        issueConcurrentPackets(device, ref started, ref acceptedB, Submissions)
    })
    graph.pin(second, ref executors[1])
    device.submitLock.lock()
    discard graph.addCaller(func|device, ref started|(_)
    {
        Threading.waitUntil("both native submitters are ready", func|ref started|()->bool => started.load() == 2)
        device.submitLock.unlock()
    })
    expect graph.run()
    expect device.finishUploads()
    Console.printf("shared native queue: % and % submissions accepted\n", acceptedA, acceptedB)
    Swag.require(acceptedA == Submissions and acceptedB == Submissions)
    Swag.require(device.queues[0].submitted == before + Submissions * 2)
    Swag.require(device.stats().validationMessages == 0)
}
