#global internal

using Core, Core.Math.Simd

private struct CompactPush
{
    source:   Canvas.ConstElements!{u32}
    mask:     Canvas.ConstElements!{u32}
    prefixes: Canvas.ConstElements!{u32}
    offsets:  Canvas.ConstElements!{U32x2}
    pending:  Canvas.Elements!{u32}
    count:    u32
    capacity: u32
}

#[Swag.Shader.Compute(PrefixSumGroup)]
private func scatterCompact(push: CompactPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index >= push.count or push.mask[index] == 0
    {
        return
    }

    let slot = push.prefixes[index] + push.offsets[Swag.Shader.workgroupId().x].x
    if slot < push.capacity
    {
        push.pending[slot] = push.source[index]
    }
}

func parallelCompactOn(device: IDevice, source, keep: [..] const u32, output: [..] u32,
                       trace: maybe *Slice.CollectiveTrace = null)->u64 fail
    where waits
{
    if source.count != keep.count or source.count > Swag.U32.Max
    {
        fail Errors.BadParameterError{"Compact input and mask lengths exceed the device extent or differ"}
    }
    if source.count == 0
    {
        return 0
    }

    let count    = cast(u32, source.count)
    let capacity = cast(u32, Math.min(source.count, output.count))
    let features = device.features()
    let groups   = try prefixGroupCount!{true}(features, count)
    let bytes    = try computeStorageSize(features, count, #sizeof(u32))
    let totalsBytes = try computeStorageSize(features, groups + 1, #sizeof(U32x2))
    let outputBytes = cast(u64, capacity) * #sizeof(u32)
    let resultBytes = outputBytes + #sizeof(U32x2)

    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    let mask = try createCollectiveBuffer(device, bytes, .Storage, Slice.asBytes(keep))
    defer mask.release(device)
    let prefixes = try createCollectiveBuffer(device, bytes, .Storage)
    defer prefixes.release(device)
    let offsets = try createCollectiveBuffer(device, totalsBytes, .Storage | .CopySource)
    defer offsets.release(device)
    let readback = try device.createBuffer({size: resultBytes, usage: .CopyDest, memory: .Readback}, [])
    defer device.destroyBuffer(readback)

    var tracker: ComputeResourceTracker
    var commands: CommandList
    try recordPrefix!{true}(ref commands, ref tracker, ref compute, mask, prefixes, offsets, count, groups, true)
    var input, pending: CollectiveBuffer
    defer if input.handle.isValid() { input.release(device) }
    defer if pending.handle.isValid() { pending.release(device) }
    if capacity != 0
    {
        input   = try createCollectiveBuffer(device, bytes, .Storage, Slice.asBytes(source))
        pending = try createCollectiveBuffer(device, outputBytes, .Storage | .CopySource)
        let sourceView  = try Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor)
        let maskView    = try Canvas.ConstElements!{u32}.fromDescriptor(mask.descriptor)
        let prefixView  = try Canvas.ConstElements!{u32}.fromDescriptor(prefixes.descriptor)
        let offsetsView = try Canvas.ConstElements!{U32x2}.fromDescriptor(offsets.descriptor)
        let outputView  = try Canvas.Elements!{u32}.fromDescriptor(pending.descriptor)
        tracker.transition(ref commands, [ComputeAccess.read(input.handle), ComputeAccess.read(mask.handle),
                                          ComputeAccess.read(prefixes.handle), ComputeAccess.read(offsets.handle), ComputeAccess.write(pending.handle)])
        try compute.dispatch(ref commands, scatterCompact, CompactPush{sourceView, maskView, prefixView, offsetsView, outputView, count, capacity}, count)
    }
    tracker.restore(ref commands)

    if capacity != 0
    {
        commands.barrier(Barrier.ofBuffer(pending.handle, .AnyRead, .CopySource))
        commands.copyBuffer(pending.handle, 0, readback, 0, outputBytes)
    }
    commands.barrier(Barrier.ofBuffer(offsets.handle, .AnyRead, .CopySource))
    commands.copyBuffer(offsets.handle, totalsBytes - #sizeof(U32x2), readback, outputBytes, #sizeof(U32x2))
    try device.wait(try device.submit({lists: [ref commands]}))
    try device.invalidateBuffer(readback, 0, resultBytes)
    let returned = try device.mapBuffer(readback)
    if returned.count < resultBytes
    {
        fail Errors.InvalidFormatError{"The compact readback is incomplete"}
    }

    let total = Slice.loadAt!{U32x2}(returned, outputBytes)
    if total.y != 0 or total.x > capacity
    {
        fail Swag.ParallelComputeRangeError{"The compact output is too small for the selected elements"}
    }
    let selected = cast(u64, total.x)
    Slice.copy(Slice.asMutableBytes(output[until selected]), returned[until selected * #sizeof(u32)])
    let uploaded = capacity == 0 ? bytes : bytes * 2
    captureCollectiveTrace(trace, ref commands, features.name, uploaded, resultBytes)
    return selected
}

private func compactHardware(source, keep: [..] const u32, output: [..] u32, trace: maybe *Slice.CollectiveTrace)->u64 fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    return try parallelCompactOn(device, source, keep, output, trace)
}

#premain
{
    Slice.registerCompactProvider(ref compactHardware)
}
