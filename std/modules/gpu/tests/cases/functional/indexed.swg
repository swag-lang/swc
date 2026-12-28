#global private

using Core

internal func verifyIndexedDevice(device: IDevice) fail
{
    var source: [191] u32
    var indices: [133] u32
    for i in source.count
    {
        source[i] = cast(u32, i) * 541 + 5
    }
    for i in indices.count
    {
        indices[i] = cast(u32, i * 17 % source.count)
    }

    var gathered: [133] u32
    var trace: Slice.CollectiveTrace
    try parallelIndexedOn(device, .Gather, source, indices, gathered, ref trace)
    for value, i in gathered
    {
        Swag.require(value == source[indices[i]])
    }
    Swag.require(trace.placement == .Gpu and trace.deviceName == device.features().name)
    Swag.require(trace.uploadBytes == 1296 and trace.readbackBytes == 536)
    Swag.require(trace.dispatches == 1 and trace.barriers == 6 and trace.copies == 2 and trace.submissions == 1 and trace.waits == 1)

    var scattered, expected: [191] u32
    Slice.fill(scattered, 99)
    Slice.fill(expected, 99)
    try Slice.scatter(gathered, indices, expected, .Cpu)
    try parallelIndexedOn(device, .Scatter, gathered, indices, scattered, ref trace)
    Swag.require(Slice.equals(scattered, expected))
    Swag.require(trace.uploadBytes == 1828 and trace.readbackBytes == 768)
    Swag.require(trace.dispatches == 1 and trace.barriers == 8 and trace.copies == 2 and trace.submissions == 1 and trace.waits == 1)

    let gatheredIndices: [4] u32 = [3, 0, 3, 1]
    var shifted: [6] u32 = [11, 21, 31, 41, 95, 96]
    try parallelIndexedOn(device, .Gather, shifted[until 4], gatheredIndices, shifted[1 until 5])
    Swag.require(Slice.equals(shifted, [11_u32, 41, 11, 41, 21, 96]))

    let put: [3] u32 = [1, 4, 0]
    var inSource: [6] u32 = [10, 20, 30, 40, 50, 60]
    try parallelIndexedOn(device, .Scatter, inSource[until 3], put, inSource)
    Swag.require(Slice.equals(inSource, [30_u32, 10, 30, 40, 20, 60]))

    let updates: [3] u32 = [11, 21, 31]
    var inIndices: [6] u32 = [1, 4, 0, 40, 50, 60]
    try parallelIndexedOn(device, .Scatter, updates, inIndices[until 3], inIndices)
    Swag.require(Slice.equals(inIndices, [31_u32, 11, 0, 40, 21, 60]))

    let before = scattered
    indices[64] = indices[0]
    requireError(try parallelIndexedOn(device, .Scatter, gathered, indices, scattered),
                 Swag.ParallelComputeRangeError, "Scatter indices must be distinct")
    Swag.require(Slice.equals(scattered, before))

    indices[132] = Swag.U32.Max
    requireError(try parallelIndexedOn(device, .Scatter, gathered, indices, scattered),
                 Swag.ParallelComputeRangeError, "A scatter index exceeds the output length")
    Swag.require(Slice.equals(scattered, before))
    let previousGather = gathered
    requireError(try parallelIndexedOn(device, .Gather, source, indices, gathered),
                 Swag.ParallelComputeRangeError, "A gather index exceeds the source length")
    Swag.require(Slice.equals(gathered, previousGather))
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let baseline = gpu.memoryStatus().heaps[0].usage
    expect verifyIndexedDevice(gpu)
    Swag.require(gpu.memoryStatus().heaps[0].usage == baseline)
    let actual = device.stats()
    Swag.require(actual.submissions == 8 and actual.dispatches == 8 and actual.copies == 16)
}
