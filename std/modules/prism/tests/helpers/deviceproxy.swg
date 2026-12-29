#global internal

using Core

// Keeps a different runtime interface identity while sending all device calls to the same backend.
struct DeviceProxy
{
    device: IDevice
}

impl IDevice for DeviceProxy
{
    mtd impl features()->DeviceFeatures
        => .device.features()

    mtd impl memoryStatus()->DeviceMemory
        => .device.memoryStatus()

    mtd impl createBuffer(desc: BufferDesc, data: [..] const u8)->BufferHandle fail
        => try .device.createBuffer(desc, data)

    mtd impl mapBuffer(buffer: BufferHandle)->[..] u8 fail
        => try .device.mapBuffer(buffer)

    mtd impl flushBuffer(buffer: BufferHandle, offset, size: u64) fail
        => try .device.flushBuffer(buffer, offset, size)

    mtd impl invalidateBuffer(buffer: BufferHandle, offset, size: u64) fail
        => try .device.invalidateBuffer(buffer, offset, size)

    mtd impl bufferAddress(buffer: BufferHandle)->u64
        => .device.bufferAddress(buffer)

    mtd impl writeBuffer(buffer: BufferHandle, offset: u64, data: [..] const u8) fail
        => try .device.writeBuffer(buffer, offset, data)

    mtd impl writeBufferRanges(buffer: BufferHandle, writes: [..] const BufferWrite) fail
        => try .device.writeBufferRanges(buffer, writes)

    mtd impl destroyBuffer(buffer: BufferHandle)
        => .device.destroyBuffer(buffer)

    mtd impl createTexture(desc: TextureDesc, pixels: [..] const u8)->TextureHandle fail
        => try .device.createTexture(desc, pixels)

    mtd impl destroyTexture(texture: TextureHandle)
        => .device.destroyTexture(texture)

    mtd impl writeTexture(view: TextureView, pixels: [..] const u8) fail
        => try .device.writeTexture(view, pixels)

    mtd impl copyTextureLevels(source: TextureHandle, sourceLevel: u32, target: TextureHandle, targetLevel: u32, count: u32) fail
        => try .device.copyTextureLevels(source, sourceLevel, target, targetLevel, count)

    mtd impl readTextureTexels(view: TextureView)->TexelReadback fail
        => try .device.readTextureTexels(view)

    mtd impl readTextureBytes(view: TextureView, bytes: *Array!{u8}) fail
        => try .device.readTextureBytes(view, bytes)

    mtd impl createSampler(desc: SamplerDesc)->SamplerHandle fail
        => try .device.createSampler(desc)

    mtd impl destroySampler(sampler: SamplerHandle)
        => .device.destroySampler(sampler)

    mtd impl createTarget(desc: TargetDesc)->TargetHandle fail
        => try .device.createTarget(desc)

    mtd impl destroyTarget(target: TargetHandle)
        => .device.destroyTarget(target)

    mtd impl targetDesc(target: TargetHandle)->TargetDesc fail
        => try .device.targetDesc(target)

    mtd impl bufferMemory(desc: BufferDesc)->MemoryRequirements fail
        => try .device.bufferMemory(desc)

    mtd impl textureMemory(desc: TextureDesc)->MemoryRequirements fail
        => try .device.textureMemory(desc)

    mtd impl targetMemory(desc: TargetDesc)->MemoryRequirements fail
        => try .device.targetMemory(desc)

    mtd impl createHeap(kind: HeapKind, size: u64)->HeapHandle fail
        => try .device.createHeap(kind, size)

    mtd impl destroyHeap(heap: HeapHandle)
        => .device.destroyHeap(heap)

    mtd impl placeBuffer(desc: BufferDesc, heap: HeapHandle, offset: u64)->BufferHandle fail
        => try .device.placeBuffer(desc, heap, offset)

    mtd impl placeTexture(desc: TextureDesc, heap: HeapHandle, offset: u64)->TextureHandle fail
        => try .device.placeTexture(desc, heap, offset)

    mtd impl placeTarget(desc: TargetDesc, heap: HeapHandle, offset: u64)->TargetHandle fail
        => try .device.placeTarget(desc, heap, offset)

    mtd impl createPipeline(desc: PipelineDesc)->PipelineHandle fail
        => try .device.createPipeline(desc)

    mtd impl createComputePipeline(desc: ComputePipelineDesc)->PipelineHandle fail
        => try .device.createComputePipeline(desc)

    mtd impl destroyPipeline(pipeline: PipelineHandle)
        => .device.destroyPipeline(pipeline)

    mtd impl createTextureDescriptor(texture: TextureHandle)->Descriptor fail
        => try .device.createTextureDescriptor(texture)

    mtd impl createTargetDescriptor(target: TargetHandle)->Descriptor fail
        => try .device.createTargetDescriptor(target)

    mtd impl createTargetColorDescriptor(target: TargetHandle, color: u32)->Descriptor fail
        => try .device.createTargetColorDescriptor(target, color)

    mtd impl createTargetDepthDescriptor(target: TargetHandle)->Descriptor fail
        => try .device.createTargetDepthDescriptor(target)

    mtd impl createStorageTextureDescriptor(texture: TextureHandle, level: u32)->Descriptor fail
        => try .device.createStorageTextureDescriptor(texture, level)

    mtd impl createSamplerDescriptor(sampler: SamplerHandle)->Descriptor fail
        => try .device.createSamplerDescriptor(sampler)

    mtd impl createBufferDescriptor(buffer: BufferHandle, offset, size: u64)->Descriptor fail
        => try .device.createBufferDescriptor(buffer, offset, size)

    mtd impl createAccelerationStructureDescriptor(structure: AccelerationStructureHandle)->Descriptor fail
        => try .device.createAccelerationStructureDescriptor(structure)

    mtd impl destroyDescriptor(descriptor: Descriptor)
        => .device.destroyDescriptor(descriptor)

    mtd impl createAccelerationStructure(desc: AccelerationStructureDesc)->AccelerationStructureHandle fail
        => try .device.createAccelerationStructure(desc)

    mtd impl destroyAccelerationStructure(structure: AccelerationStructureHandle)
        => .device.destroyAccelerationStructure(structure)

    mtd impl accelerationStructureAddress(structure: AccelerationStructureHandle)->u64
        => .device.accelerationStructureAddress(structure)

    mtd impl createQueryPool(count: u32)->QueryPoolHandle fail
        => try .device.createQueryPool(count)

    mtd impl destroyQueryPool(pool: QueryPoolHandle)
        => .device.destroyQueryPool(pool)

    mtd impl readTimestamps(pool: QueryPoolHandle, first: u32, results: [..] u64) fail
        => try .device.readTimestamps(pool, first, results)

    mtd impl submit(desc: SubmitDesc)->SubmitTicket fail
        => try .device.submit(desc)

    mtd impl isComplete(ticket: SubmitTicket)->bool
        => .device.isComplete(ticket)

    mtd impl wait(ticket: SubmitTicket) fail
        => try .device.wait(ticket)

    mtd impl readTargetTexels(target: TargetHandle)->TexelReadback fail
        => try .device.readTargetTexels(target)

    mtd impl copyTargetToBuffer(target: TargetHandle, buffer: BufferHandle, offset: u64)->SubmitTicket fail
        => try .device.copyTargetToBuffer(target, buffer, offset)
}
