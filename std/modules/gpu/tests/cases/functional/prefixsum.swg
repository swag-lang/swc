#global private

using Core

internal func verifyPrefixSumDevice(device: IDevice) fail
{
    var source: [133] u32
    var expected, actual: [133] u32
    for index in source.count
    {
        source[index] = (cast(u32, index) * 13 + 7) % 31
    }

    var report: Slice.PrefixSumTrace
    for count in [1_u32, 63, 64, 65, 129]
    {
        let input = source[3 until 3 + count]
        let expectation = expected[1 until 1 + count]
        let output = actual[2 until 2 + count]
        for mode in [Slice.PrefixSumMode.Inclusive, .Exclusive]
        {
            let total = try Slice.prefixSum(input, expectation, mode, .Cpu)
            let gpuTotal = try parallelPrefixSumOn(device, input, output, mode, ref report)
            Swag.require(gpuTotal == total)
            Swag.require(Slice.equals(output, expectation))
            Swag.require(report.placement == .Gpu and report.deviceName == device.features().name)
            Swag.require(report.uploadBytes == 4_u64 * count and report.readbackBytes == 4_u64 * count + 8)
            Swag.require(report.dispatches == 3 and report.barriers == 8 and report.copies == 2 and report.submissions == 1 and report.waits == 1)
        }
    }

    var inplace = source
    let total = try Slice.prefixSum(source, expected, .Exclusive)
    let gpuTotal = try parallelPrefixSumOn(device, inplace, inplace, .Exclusive)
    Swag.require(gpuTotal == total and Slice.equals(inplace, expected))
    for value, index in source
    {
        Swag.require(value == (cast(u32, index) * 13 + 7) % 31)
    }
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let baseline = gpu.memoryStatus().heaps[0].usage
    var input, destination: [65] u32
    Slice.fill(destination, 77)
    let table = cast(u32, DescriptorKind.Buffer)
    let capacity = device.tableSizes[table]
    device.tableSizes[table] = 3
    requireError(try parallelPrefixSumOn(gpu, input, destination, .Inclusive), Swag.SystemError)
    device.tableSizes[table] = capacity
    for value in destination
    {
        Swag.require(value == 77)
    }
    Swag.require(device.stats().submissions == 0 and gpu.memoryStatus().heaps[0].usage == baseline)

    expect verifyPrefixSumDevice(gpu)
    let after = device.stats()
    Swag.require(after.dispatches == 33 and after.submissions == 11 and after.copies == 22)
    Swag.require(gpu.memoryStatus().heaps[0].usage == baseline)

    var values, output: [65] u32
    values[0] = Swag.U32.Max
    let largest = expect parallelPrefixSumOn(gpu, values, output, .Inclusive)
    Swag.require(largest == Swag.U32.Max and output[0] == largest and output[64] == largest)

    values[64] = 1
    Slice.fill(output, 77)
    for mode in [Slice.PrefixSumMode.Inclusive, .Exclusive]
    {
        requireError(try parallelPrefixSumOn(gpu, values, output, mode), Swag.ParallelComputeRangeError,
                     "The prefix sum exceeds u32")
        for value in output
        {
            Swag.require(value == 77)
        }
        Swag.require(gpu.memoryStatus().heaps[0].usage == baseline)
    }
}
