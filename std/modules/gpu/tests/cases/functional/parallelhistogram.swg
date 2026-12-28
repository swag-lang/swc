#global private

using Core

internal func verifyHistogramDevice(device: IDevice) fail
{
    var inputs: [133] u32
    var bins, expected: [19] u32
    for i in inputs.count
    {
        inputs[i] = cast(u32, i % 9)
    }

    var report: Slice.CollectiveTrace
    for count in [1_u64, 63, 64, 65, 133]
    {
        let source = inputs[until count]
        Slice.fill(bins, 999)
        try Slice.histogram(source, expected, .Cpu)
        try parallelHistogramOn(device, source, bins, ref report)
        Swag.require(Slice.equals(bins, expected))
        Swag.require(report.placement == .Gpu and report.deviceName == device.features().name)
        Swag.require(report.uploadBytes == 4 * count and report.readbackBytes == 4 * (bins.count + 1))
        Swag.require(report.dispatches == 1 and report.barriers > 0 and report.copies == 1 and report.submissions == 1 and report.waits == 1)
    }

    Slice.fill(inputs, 18)
    try parallelHistogramOn(device, inputs, bins)
    Swag.require(bins[18] == inputs.count)
    for count in bins[until 18]
    {
        Swag.require(count == 0)
    }

    let prior = bins
    inputs[131] = Swag.U32.Max
    requireError(try parallelHistogramOn(device, inputs, bins), Swag.ParallelComputeRangeError, "A histogram input exceeds the bin range")
    Swag.require(Slice.equals(bins, prior))

    var overlap: [6] u32 = [91, 2, 1, 2, 1, 92]
    try parallelHistogramOn(device, overlap[1 until 5], overlap[2 until 5])
    Swag.require(Slice.equals(overlap, [91_u32, 2, 0, 2, 2, 92]))
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let before = gpu.memoryStatus().heaps[0].usage
    let input: [3] u32 = [2, 0, 2]
    var bins:  [4] u32 = [12, 14, 16, 18]
    let saved = bins

    let storageLimit = device.caps.maxStorageBufferBytes
    device.caps.maxStorageBufferBytes = 16
    requireError(try parallelHistogramOn(gpu, input, bins), Errors.BadParameterError)
    device.caps.maxStorageBufferBytes = storageLimit
    Swag.require(Slice.equals(bins, saved))
    Swag.require(device.stats().submissions == 0 and gpu.memoryStatus().heaps[0].usage == before)

    let table = cast(u32, DescriptorKind.Buffer)
    let capacity = device.tableSizes[table]
    device.tableSizes[table] = 2
    requireError(try parallelHistogramOn(gpu, input, bins), Swag.SystemError)
    device.tableSizes[table] = capacity
    Swag.require(Slice.equals(bins, saved))
    Swag.require(device.stats().submissions == 0 and gpu.memoryStatus().heaps[0].usage == before)

    expect verifyHistogramDevice(device)
    Swag.require(gpu.memoryStatus().heaps[0].usage == before)
    let stats = device.stats()
    Swag.require(stats.submissions == 8 and stats.dispatches == 8 and stats.copies == 8)
}
