#global internal

using Core, Core.Math.Simd

const PrefixSumGroup = 64_u32
private groupshared var LocalPrefixSum: [2 * PrefixSumGroup] U32x2

private struct PrefixBlockPush
{
    source:    Canvas.ConstElements!{u32}
    values:    Canvas.Elements!{u32}
    totals:    Canvas.Elements!{U32x2}
    count:     u32
    exclusive: u32
}

private struct PrefixTotalsPush
{
    totals: Canvas.Elements!{U32x2}
    groups: u32
}

private struct PrefixOffsetPush
{
    values: Canvas.Elements!{u32}
    totals: Canvas.ConstElements!{U32x2}
    count:  u32
}

private func addPrefixWords(left, right: U32x2)->U32x2
{
    let low   = left.x + #wrap right.x
    let carry = low < left.x ? 1_u32 : 0_u32
    return [low, left.y + right.y + carry]
}

#[Swag.Shader.Compute(PrefixSumGroup)]
private func scanPrefixBlocks!{Normalize: bool}(push: PrefixBlockPush)
{
    let index = Swag.Shader.globalInvocationId().x
    let lane  = Swag.Shader.localInvocationId().x
    var value: u32
    if index < push.count
    {
        value = push.source[index]
    }
    #static if Normalize
    {
        value = value != 0 ? 1 : 0
    }

    var prefix: U32x2 = [value, 0]
    var page: u32
    LocalPrefixSum[lane] = prefix
    Swag.Shader.workgroupBarrier()

    var offset = 1_u32
    while offset < PrefixSumGroup
    {
        if lane >= offset
        {
            prefix = addPrefixWords(prefix, LocalPrefixSum[page + lane - offset])
        }
        page ^= PrefixSumGroup
        LocalPrefixSum[page + lane] = prefix
        Swag.Shader.workgroupBarrier()
        offset *= 2
    }

    if index < push.count
    {
        push.values[index] = push.exclusive != 0 ? prefix.x - #wrap value : prefix.x
    }
    if lane == PrefixSumGroup - 1
    {
        push.totals[Swag.Shader.workgroupId().x] = prefix
    }
}

// Scans the small array of group totals in place, followed by the exact total.
#[Swag.Shader.Compute]
private func scanPrefixTotals(push: PrefixTotalsPush)
{
    var total: U32x2
    for index in push.groups
    {
        let partial = push.totals[index]
        push.totals[index] = total
        total = addPrefixWords(total, partial)
    }
    push.totals[push.groups] = total
}

#[Swag.Shader.Compute(PrefixSumGroup)]
private func addPrefixOffsets(push: PrefixOffsetPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.values[index] = push.values[index] + #wrap push.totals[Swag.Shader.workgroupId().x].x
    }
}

struct CollectiveBuffer
{
    handle:     BufferHandle
    descriptor: Descriptor
}

impl CollectiveBuffer
{
    mtd const release(device: IDevice)
    {
        device.destroyDescriptor(.descriptor)
        device.destroyBuffer(.handle)
    }
}

func createCollectiveBuffer(device: IDevice, size: u64, usage: BufferUsage, data: [..] const u8 = [])->CollectiveBuffer fail
{
    let handle = try device.createBuffer({size: size, usage: usage}, data)
    defer #fail device.destroyBuffer(handle)
    let descriptor = try device.createBufferDescriptor(handle, 0, size)
    return {handle, descriptor}
}

func prefixGroupCount!{Normalize: bool}(features: DeviceFeatures, count: u32)->u32 fail
{
    let program = Swag.Shader.of(scanPrefixBlocks!{Normalize})
    let groups  = try checkComputeDispatch(features, program, #sizeof(PrefixBlockPush), [count, 1, 1])
    return groups[0]
}

// Records local prefixes and scans the small array of group totals on the same list.
func recordPrefix!{Normalize: bool}(commands: *CommandList, tracker: *ComputeResourceTracker, compute: *ComputeContext,
                                   input, values, totals: CollectiveBuffer, count, groups: u32, exclusive: bool) fail
    where ends commands.commands
{
    let sourceView = try Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor)
    let valuesView = try Canvas.Elements!{u32}.fromDescriptor(values.descriptor)
    let totalsView = try Canvas.Elements!{U32x2}.fromDescriptor(totals.descriptor)
    let mode       = exclusive ? 1_u32 : 0_u32
    tracker.transition(commands, [ComputeAccess.read(input.handle), ComputeAccess.write(values.handle), ComputeAccess.write(totals.handle)])
    try compute.dispatch(commands, scanPrefixBlocks!{Normalize}, PrefixBlockPush{sourceView, valuesView, totalsView, count, mode}, count)
    tracker.transition(commands, [ComputeAccess.write(totals.handle)])
    try compute.dispatch(commands, scanPrefixTotals, PrefixTotalsPush{totalsView, groups}, 1)
}

func captureCollectiveTrace(trace: maybe *Slice.CollectiveTrace, commands: *const CommandList,
                            deviceName: string, uploadBytes, readbackBytes: u64)
{
    if let report = trace
    {
        var barriers, copies, dispatches: u64
        for command in commands.commands
        {
            switch command.kind
            {
            case .Barrier:    barriers += commands.barriersOf(deref command).count
            case .CopyBuffer: copies += 1
            case .Dispatch:   dispatches += 1
            default: break
            }
        }
        deref report = {placement: .Gpu, deviceName: String.from(deviceName), uploadBytes: uploadBytes,
                        readbackBytes: readbackBytes, dispatches: dispatches,
                        barriers: barriers, copies: copies, submissions: 1, waits: 1}
    }
}

// Records all scan passes before the one host observation of output and the exact total.
func parallelPrefixSumOn(device: IDevice, source: [..] const u32, output: [..] u32, mode: Slice.PrefixSumMode,
                         trace: maybe *Slice.PrefixSumTrace = null)->u32 fail
    where waits
{
    if source.count != output.count or source.count > Swag.U32.Max
    {
        fail Errors.BadParameterError{"Prefix sum input and output lengths exceed the device extent or differ"}
    }
    if source.count == 0
    {
        return 0
    }

    let count    = cast(u32, source.count)
    let features = device.features()
    let groups   = try prefixGroupCount!{false}(features, count)
    let bytes    = try computeStorageSize(features, count, #sizeof(u32))
    let totalsBytes = try computeStorageSize(features, groups + 1, #sizeof(U32x2))
    let resultBytes = bytes + #sizeof(U32x2)

    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    let input = try createCollectiveBuffer(device, bytes, .Storage, Slice.asBytes(source))
    defer input.release(device)
    let values = try createCollectiveBuffer(device, bytes, .Storage | .CopySource)
    defer values.release(device)
    let totals = try createCollectiveBuffer(device, totalsBytes, .Storage | .CopySource)
    defer totals.release(device)
    let readback = try device.createBuffer({size: resultBytes, usage: .CopyDest, memory: .Readback}, [])
    defer device.destroyBuffer(readback)

    var tracker: ComputeResourceTracker
    var commands: CommandList
    try recordPrefix!{false}(ref commands, ref tracker, ref compute, input, values, totals, count, groups, mode == .Exclusive)
    let valuesView  = try Canvas.Elements!{u32}.fromDescriptor(values.descriptor)
    let readsTotals = try Canvas.ConstElements!{U32x2}.fromDescriptor(totals.descriptor)
    tracker.transition(ref commands, [ComputeAccess.write(values.handle), ComputeAccess.read(totals.handle)])
    try compute.dispatch(ref commands, addPrefixOffsets, PrefixOffsetPush{valuesView, readsTotals, count}, count)
    tracker.restore(ref commands)

    commands.barrier(Barrier.ofBuffer(values.handle, .AnyRead, .CopySource))
    commands.barrier(Barrier.ofBuffer(totals.handle, .AnyRead, .CopySource))
    commands.copyBuffer(values.handle, 0, readback, 0, bytes)
    commands.copyBuffer(totals.handle, totalsBytes - #sizeof(U32x2), readback, bytes, #sizeof(U32x2))
    try device.wait(try device.submit({lists: [ref commands]}))
    try device.invalidateBuffer(readback, 0, resultBytes)
    let returned = try device.mapBuffer(readback)
    if returned.count < resultBytes
    {
        fail Errors.InvalidFormatError{"The prefix sum readback is incomplete"}
    }

    let total = Slice.loadAt!{U32x2}(returned, bytes)
    if total.y != 0
    {
        fail Swag.ParallelComputeRangeError{"The prefix sum exceeds u32"}
    }
    Slice.copy(Slice.asMutableBytes(output), returned[until bytes])
    captureCollectiveTrace(trace, ref commands, features.name, bytes, resultBytes)
    return total.x
}

private func prefixSumHardware(source: [..] const u32, output: [..] u32, mode: Slice.PrefixSumMode,
                               trace: maybe *Slice.PrefixSumTrace)->u32 fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    return try parallelPrefixSumOn(device, source, output, mode, trace)
}

#premain
{
    Slice.registerPrefixSumProvider(ref prefixSumHardware)
}
