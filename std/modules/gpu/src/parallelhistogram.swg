#global internal

using Core

private struct HistogramPush
{
    source:   Canvas.ConstElements!{u32}
    counts:   Canvas.Elements!{u32}
    length:   u32
    binCount: u32
}

#[Swag.Shader.Compute(64)]
private func countHistogramBins(push: HistogramPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.length
    {
        let bin = push.source[index]
        if bin < push.binCount
        {
            discard Swag.Shader.atomicAdd(ref push.counts[bin], 1)
        }
        else
        {
            discard Swag.Shader.atomicOr(ref push.counts[push.binCount], 1)
        }
    }
}

// Keeps the extra fault word beside the counts in a single readback.
func parallelHistogramOn(device: IDevice, source: [..] const u32, bins: [..] u32,
                         trace: maybe *Slice.CollectiveTrace = null) fail
    where waits
{
    if source.count > Swag.U32.Max or bins.count > Swag.U32.Max
    {
        fail Swag.ParallelComputeRangeError{"Histogram input and bin counts must fit in u32"}
    }
    if source.count == 0
    {
        try Slice.histogram(source, bins, .Cpu, trace)
        return
    }
    if bins.count == 0
    {
        fail Swag.ParallelComputeRangeError{"A histogram input exceeds the bin range"}
    }

    let count    = cast(u32, source.count)
    let features = device.features()
    discard try checkComputeDispatch(features, Swag.Shader.of(countHistogramBins), #sizeof(HistogramPush), [count, 1, 1])
    let sourceBytes = try computeStorageSize(features, source.count, #sizeof(u32))
    let resultBytes = try computeStorageSize(features, bins.count + 1, #sizeof(u32))
    let countsBytes = resultBytes - #sizeof(u32)

    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    let input = try createCollectiveBuffer(device, sourceBytes, .Storage, Slice.asBytes(source))
    defer input.release(device)
    let counts = try createCollectiveBuffer(device, resultBytes, .Storage | .CopySource)
    defer counts.release(device)
    let readback = try device.createBuffer({size: resultBytes, usage: .CopyDest, memory: .Readback}, [])
    defer device.destroyBuffer(readback)

    let push = HistogramPush{source: try Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                             counts: try Canvas.Elements!{u32}.fromDescriptor(counts.descriptor),
                             length: count, binCount: cast(u32, bins.count)}
    var tracker: ComputeResourceTracker
    var commands: CommandList
    tracker.transition(ref commands, [ComputeAccess.read(input.handle), ComputeAccess.write(counts.handle)])
    try compute.dispatch(ref commands, countHistogramBins, push, count)
    tracker.restore(ref commands)

    commands.barrier(Barrier.ofBuffer(counts.handle, .AnyRead, .CopySource))
    commands.copyBuffer(counts.handle, 0, readback, 0, resultBytes)
    try device.wait(try device.submit({lists: [ref commands]}))
    try device.invalidateBuffer(readback, 0, resultBytes)
    let returned = try device.mapBuffer(readback)
    if returned.count < resultBytes
    {
        fail Errors.InvalidFormatError{"The histogram readback is incomplete"}
    }
    if Slice.loadAt!{u32}(returned, countsBytes) != 0
    {
        fail Swag.ParallelComputeRangeError{"A histogram input exceeds the bin range"}
    }
    Slice.copy(Slice.asMutableBytes(bins), returned[until countsBytes])
    captureCollectiveTrace(trace, ref commands, features.name, sourceBytes, resultBytes)
}

private func histogramHardware(source: [..] const u32, bins: [..] u32, trace: maybe *Slice.CollectiveTrace) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelHistogramOn(device, source, bins, trace)
}

#premain
{
    Slice.registerHistogramProvider(ref histogramHardware)
}
