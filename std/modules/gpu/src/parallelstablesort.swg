#global internal

using Core, Core.Math.Simd

private struct RadixMaskPush
{
    pairs: Canvas.ConstElements!{U32x2}
    mask:  Canvas.Elements!{u32}
    count: u32
    bit:   u32
}

private struct RadixScatterPush
{
    pairs:    Canvas.ConstElements!{U32x2}
    sorted:   Canvas.Elements!{U32x2}
    prefixes: Canvas.ConstElements!{u32}
    totals:   Canvas.ConstElements!{U32x2}
    count:    u32
    groups:   u32
    bit:      u32
}

#[Swag.Shader.Compute(PrefixSumGroup)]
private func markRadixZeros(push: RadixMaskPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        let isZero = (push.pairs[index].x & push.bit) == 0
        push.mask[index] = isZero ? 1 : 0
    }
}

#[Swag.Shader.Compute(PrefixSumGroup)]
private func scatterRadixPairs(push: RadixScatterPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        let pair      = push.pairs[index]
        let group     = Swag.Shader.workgroupId().x
        let zeros     = push.prefixes[index] + push.totals[group].x
        let totalZero = push.totals[push.groups].x
        let slot      = (pair.x & push.bit) == 0 ? zeros : totalZero + (index - zeros)
        push.sorted[slot] = pair
    }
}

// Keeps every stable radix partition resident until the final pair readback.
func parallelStableSortOn(device: IDevice, keys, values: [..] u32, trace: maybe *Slice.CollectiveTrace = null) fail
    where waits
{
    if keys.count != values.count or keys.count > Swag.U32.Max
    {
        fail Errors.BadParameterError{"Stable sort key and value lengths exceed the device extent or differ"}
    }
    if keys.count < 2
    {
        return
    }

    let count    = cast(u32, keys.count)
    let features = device.features()
    let groups   = try prefixGroupCount!{false}(features, count)
    let pairBytes   = try computeStorageSize(features, count, #sizeof(U32x2))
    let wordBytes   = try computeStorageSize(features, count, #sizeof(u32))
    let totalsBytes = try computeStorageSize(features, groups + 1, #sizeof(U32x2))

    var pairs: Array!{U32x2}
    pairs.resize(count)
    for key, index in keys
    {
        pairs[index] = [key, values[index]]
    }

    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    let first = try createCollectiveBuffer(device, pairBytes, .Storage | .CopySource, Slice.asBytes(pairs.toSlice()))
    defer first.release(device)
    let second = try createCollectiveBuffer(device, pairBytes, .Storage | .CopySource)
    defer second.release(device)
    let mask = try createCollectiveBuffer(device, wordBytes, .Storage)
    defer mask.release(device)
    let prefixes = try createCollectiveBuffer(device, wordBytes, .Storage)
    defer prefixes.release(device)
    let totals = try createCollectiveBuffer(device, totalsBytes, .Storage)
    defer totals.release(device)
    let readback = try device.createBuffer({size: pairBytes, usage: .CopyDest, memory: .Readback}, [])
    defer device.destroyBuffer(readback)

    let maskView   = try Canvas.Elements!{u32}.fromDescriptor(mask.descriptor)
    let prefixView = try Canvas.ConstElements!{u32}.fromDescriptor(prefixes.descriptor)
    let totalsView = try Canvas.ConstElements!{U32x2}.fromDescriptor(totals.descriptor)
    var tracker: ComputeResourceTracker
    var commands: CommandList
    var current = first
    var next    = second
    for shift in 32_u32
    {
        let bit = 1_u32 << shift
        let into = try Canvas.Elements!{U32x2}.fromDescriptor(next.descriptor)
        let from = try Canvas.ConstElements!{U32x2}.fromDescriptor(current.descriptor)
        tracker.transition(ref commands, [ComputeAccess.read(current.handle), ComputeAccess.write(mask.handle)])
        try compute.dispatch(ref commands, markRadixZeros, RadixMaskPush{from, maskView, count, bit}, count)
        try recordPrefix!{false}(ref commands, ref tracker, ref compute, mask, prefixes, totals, count, groups, true)
        tracker.transition(ref commands, [ComputeAccess.read(current.handle), ComputeAccess.read(prefixes.handle),
                                          ComputeAccess.read(totals.handle), ComputeAccess.write(next.handle)])
        try compute.dispatch(ref commands, scatterRadixPairs, RadixScatterPush{from, into, prefixView, totalsView, count, groups, bit}, count)
        let previous = current
        current = next
        next = previous
    }
    tracker.restore(ref commands)

    commands.barrier(Barrier.ofBuffer(current.handle, .AnyRead, .CopySource))
    commands.copyBuffer(current.handle, 0, readback, 0, pairBytes)
    try device.wait(try device.submit({lists: [ref commands]}))
    try device.invalidateBuffer(readback, 0, pairBytes)
    let returned = try device.mapBuffer(readback)
    if returned.count < pairBytes
    {
        fail Errors.InvalidFormatError{"The stable sort readback is incomplete"}
    }

    for index in count
    {
        let pair = Slice.loadAt!{U32x2}(returned, cast(u64, index) * #sizeof(U32x2))
        keys[index]   = pair.x
        values[index] = pair.y
    }
    captureCollectiveTrace(trace, ref commands, features.name, pairBytes, pairBytes)
}

private func stableSortHardware(keys, values: [..] u32, trace: maybe *Slice.CollectiveTrace) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelStableSortOn(device, keys, values, trace)
}

#premain
{
    Slice.registerStableSortProvider(ref stableSortHardware)
}
