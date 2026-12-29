#global private
#global #[Swag.StrictSafety]

using Core, Gpu.Vulkan

#[Swag.Shader.Compute(1)]
func emptyCompute() {}

// Reuses released Vulkan slots without consuming a second slot on repeated destruction.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device

    let desc   = BufferDesc{size: 16, usage: .Storage}
    let first  = expect gpu.createBuffer(desc, [])
    let middle = expect gpu.createBuffer(desc, [])
    let last   = expect gpu.createBuffer(desc, [])
    gpu.destroyBuffer(first)
    gpu.destroyBuffer(last)
    gpu.destroyBuffer(last)
    requireError(try gpu.createBuffer({}, []), Errors.BadParameterError)

    let reusedLast  = expect gpu.createBuffer(desc, [])
    let reusedFirst = expect gpu.createBuffer(desc, [])
    let fresh       = expect gpu.createBuffer(desc, [])
    Swag.require(resourceSlot(reusedLast.id) == resourceSlot(last.id) and resourceSlot(reusedFirst.id) == resourceSlot(first.id))
    Swag.require(reusedLast.id != last.id and reusedFirst.id != first.id)
    Swag.require(resourceSlot(fresh.id) != resourceSlot(first.id) and resourceSlot(fresh.id) != resourceSlot(middle.id) and resourceSlot(fresh.id) != resourceSlot(last.id))

    let textureDesc = TextureDesc{width: 4, height: 4, mipmaps: false}
    let texture     = expect gpu.createTexture(textureDesc, [])
    gpu.destroyTexture(texture)
    let restoredTexture = expect gpu.createTexture(textureDesc, [])
    Swag.require(resourceSlot(restoredTexture.id) == resourceSlot(texture.id) and restoredTexture.id != texture.id)

    let targetDesc = TargetDesc{width: 4, height: 4}
    let target     = expect gpu.createTarget(targetDesc)
    gpu.destroyTarget(target)
    let restoredTarget = expect gpu.createTarget(targetDesc)
    Swag.require(resourceSlot(restoredTarget.id) == resourceSlot(target.id) and restoredTarget.id != target.id)

    let sampler = expect gpu.createSampler({})
    gpu.destroySampler(sampler)
    let restoredSampler = expect gpu.createSampler({})
    Swag.require(resourceSlot(restoredSampler.id) == resourceSlot(sampler.id) and restoredSampler.id != sampler.id)

    let pool = expect gpu.createQueryPool(1)
    gpu.destroyQueryPool(pool)
    let restoredPool = expect gpu.createQueryPool(1)
    Swag.require(resourceSlot(restoredPool.id) == resourceSlot(pool.id) and restoredPool.id != pool.id)

    let heap = expect gpu.createHeap(.Buffers, 4096)
    gpu.destroyHeap(heap)
    let restoredHeap = expect gpu.createHeap(.Buffers, 4096)
    Swag.require(resourceSlot(restoredHeap.id) == resourceSlot(heap.id) and restoredHeap.id != heap.id)

    let compute  = ComputePipelineDesc{shaders: {compute: Swag.shaderOf(emptyCompute)}}
    let pipeline = expect gpu.createComputePipeline(compute)
    gpu.destroyPipeline(pipeline)
    let restoredPipeline = expect gpu.createComputePipeline(compute)
    Swag.require(resourceSlot(restoredPipeline.id) == resourceSlot(pipeline.id) and restoredPipeline.id != pipeline.id)

    if gpu.features().rayQuery
    {
        let instances     = expect gpu.createBuffer({size: #sizeof(AccelerationInstance), usage: .AccelerationInput}, [])
        let structureDesc = AccelerationStructureDesc{level: .Top, instanceBuffer: instances, maxInstances: 1}
        let structure     = expect gpu.createAccelerationStructure(structureDesc)
        gpu.destroyAccelerationStructure(structure)
        let restoredStructure = expect gpu.createAccelerationStructure(structureDesc)
        Swag.require(resourceSlot(restoredStructure.id) == resourceSlot(structure.id) and restoredStructure.id != structure.id)
    }

    Swag.require(device.stats().validationMessages == 0)
}

// A list recorded before a release, a foreign device, and a handle of another kind cannot
// address the live resource that happens to occupy the same slot.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let other = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(other)
    let gpu: IDevice = device
    let foreign: IDevice = other

    let desc = BufferDesc{size: 16, usage: .Storage | .CopySource}
    let prior = expect gpu.createBuffer(desc, [])
    var pending: CommandList
    pending.barrier(Barrier.ofBuffer(prior, .AnyRead, .CopySource))
    let pendingLists: [1] *const CommandList = [ref pending]

    gpu.destroyBuffer(prior)
    let current = expect gpu.createBuffer(desc, [])
    let alien = expect foreign.createBuffer(desc, [])
    let texture = expect gpu.createTexture({width: 4, height: 4}, [])
    expect device.finishUploads()
    let before = device.queues[0].submitted

    requireError(try gpu.submit({lists: pendingLists}), Errors.BadParameterError)
    let bytes: [4] u8 = [66, 104, 221, 12]
    requireError(try gpu.writeBuffer(prior, 0, bytes), Errors.BadParameterError)
    requireError(try gpu.writeBuffer(alien, 0, bytes), Errors.BadParameterError)
    requireError(try gpu.createBufferDescriptor({texture.id}, 0, 0), Errors.BadParameterError)
    gpu.destroyBuffer(prior)
    gpu.destroyBuffer(alien)
    Swag.require(device.queues[0].submitted == before)
    let descriptor = expect gpu.createBufferDescriptor(current, 0, 0)
    Swag.require(descriptor.isValid())
    expect gpu.writeBuffer(current, 0, bytes)
    expect device.finishUploads()
    Swag.require(device.stats().validationMessages == 0)
}

// Reuse after submission leaves the previous native resource alive for its accepted readers.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device

    let desc = BufferDesc{size: 4, usage: .CopySource}
    let a: [4] u8 = [129, 83, 2, 31]
    let b: [4] u8 = [23, 228, 90, 116]
    let prior = expect gpu.createBuffer(desc, a)
    let readback = expect gpu.createBuffer({size: 4, memory: .Readback, usage: .CopyDest}, [])
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(prior, .AnyRead, .CopySource))
    commands.copyBuffer(prior, 0, readback, 0, 4)
    let lists: [1] *const CommandList = [ref commands]
    let ticket = expect gpu.submit({lists: lists})
    let allocation = (expect device.buffer(prior)).allocation
    let used = device.allocationStats().heaps[allocation.heapIndex]
    gpu.destroyBuffer(prior)
    let retiring = device.allocationStats().heaps[allocation.heapIndex]
    Swag.require(retiring.committedBytes == used.committedBytes and retiring.usedBytes == used.usedBytes)
    Swag.require(retiring.retiringBytes == used.retiringBytes + allocation.size)
    let current = expect gpu.createBuffer(desc, b)
    Swag.require(resourceSlot(current.id) == resourceSlot(prior.id) and current.id != prior.id)
    expect gpu.wait(ticket)
    Swag.require(device.allocationStats().heaps[allocation.heapIndex].retiringBytes == 0)
    expect gpu.invalidateBuffer(readback, 0, 4)
    let bytes = expect gpu.mapBuffer(readback)
    for index in 4
    {
        Swag.require(bytes[index] == a[index])
    }

    Swag.require(device.stats().validationMessages == 0)
}



// Two resources placed at the same offset share one committed and assigned range.
// Releasing the buffers leaves the placement heap live until its owner releases it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    expect device.finishUploads()
    let baseline = device.allocationStats()

    let desc = BufferDesc{size: 256, usage: .CopyDest}
    let bytes = (expect gpu.bufferMemory(desc)).size
    let heap = expect gpu.createHeap(.Buffers, bytes)
    let heapIndex = (expect device.heap(heap, .Buffers)).allocation.heapIndex
    let first  = expect gpu.placeBuffer(desc, heap, 0)
    let second = expect gpu.placeBuffer(desc, heap, 0)
    let live   = device.allocationStats().heaps[heapIndex]
    let base   = baseline.heaps[heapIndex]
    Swag.require(live.committedBytes == base.committedBytes + bytes and live.usedBytes == base.usedBytes + bytes)
    gpu.destroyBuffer(first)
    gpu.destroyBuffer(second)
    Swag.require(device.allocationStats().heaps[heapIndex].retiringBytes == base.retiringBytes)
    gpu.destroyHeap(heap)
    let pending = device.allocationStats().heaps[heapIndex]
    Swag.require(pending.retiringBytes == base.retiringBytes + bytes and pending.usedBytes == live.usedBytes)
    device.collectCompletedResources()
    let idle = device.allocationStats().heaps[heapIndex]
    Swag.require(idle.committedBytes == base.committedBytes and idle.usedBytes == base.usedBytes)
    Swag.require(idle.retiringBytes == base.retiringBytes and device.stats().validationMessages == 0)
}
