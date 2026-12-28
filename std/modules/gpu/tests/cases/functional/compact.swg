#global private

using Core

internal func verifyCompactDevice(device: IDevice) fail
{
    var source, mask: [133] u32
    for i in source.count
    {
        source[i] = cast(u32, i) * 317 + 11
        mask[i] = i % 3 == 1 ? 0x8000_0000 : 0
    }

    var expected, output: [50] u32
    Slice.fill(expected, 99)
    Slice.fill(output, 99)
    const Selected = 44_u64
    for index in Selected
    {
        expected[index] = source[3 * index + 1]
    }
    var report: Slice.CollectiveTrace
    let selected = try parallelCompactOn(device, source, mask, output, ref report)
    Swag.require(selected == Selected and Slice.equals(output, expected))
    Swag.require(report.placement == .Gpu and report.deviceName == device.features().name)
    Swag.require(report.uploadBytes == 1064 and report.readbackBytes == 208)
    Swag.require(report.dispatches == 3 and report.barriers == 9 and report.copies == 2 and report.submissions == 1 and report.waits == 1)

    var inplace = source
    Swag.require((try parallelCompactOn(device, inplace, mask, inplace[until 50])) == selected)
    Swag.require(Slice.equals(inplace[until selected], expected[until selected]))
    Swag.require(Slice.equals(inplace[selected to], source[selected to]))

    var inplaceMask = mask
    Swag.require((try parallelCompactOn(device, source, inplaceMask, inplaceMask[until 50])) == selected)
    Swag.require(Slice.equals(inplaceMask[until selected], expected[until selected]))
    Swag.require(Slice.equals(inplaceMask[selected to], mask[selected to]))

    var shared = mask
    Swag.require((try parallelCompactOn(device, shared, shared, shared[until 50])) == selected)
    for value in shared[until selected]
    {
        Swag.require(value == 0x8000_0000)
    }
    Swag.require(Slice.equals(shared[selected to], mask[selected to]))

    let before = output
    requireError(try parallelCompactOn(device, source, mask, output[until 3]),
                 Swag.ParallelComputeRangeError, "The compact output is too small for the selected elements")
    Swag.require(Slice.equals(output, before))

    var none: [133] u32
    Swag.require((try parallelCompactOn(device, source, none, output[until 0], ref report)) == 0)
    Swag.require(report.uploadBytes == 532 and report.readbackBytes == 8)
    Swag.require(report.dispatches == 2 and report.barriers == 6 and report.copies == 1 and report.submissions == 1 and report.waits == 1)

    let all: [5] u32 = [1, 2, 3, 4, 5]
    var whole: [7] u32
    Slice.fill(whole, 99)
    Swag.require((try parallelCompactOn(device, source[until 5], all, whole)) == 5)
    Swag.require(Slice.equals(whole[until 5], source[until 5]) and whole[5] == 99 and whole[6] == 99)

    for value, i in source
    {
        Swag.require(value == cast(u32, i) * 317 + 11)
        Swag.require(mask[i] == (i % 3 == 1 ? 0x8000_0000 : 0))
    }
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let baseline = gpu.memoryStatus().heaps[0].usage

    let source: [5] u32 = [7, 2, 3, 11, 6]
    let mask: [5] u32 = [1, 0, 0, 1, 1]
    var target: [5] u32 = [99, 99, 99, 99, 99]
    let table = cast(u32, DescriptorKind.Buffer)
    let capacity = device.tableSizes[table]
    device.tableSizes[table] = 4
    requireError(try parallelCompactOn(device, source, mask, target), Swag.SystemError)
    device.tableSizes[table] = capacity
    for value in target
    {
        Swag.require(value == 99)
    }
    Swag.require(device.stats().submissions == 0 and gpu.memoryStatus().heaps[0].usage == baseline)

    expect verifyCompactDevice(gpu)
    Swag.require(gpu.memoryStatus().heaps[0].usage == baseline)
    let actual = device.stats()
    Swag.require(actual.submissions == 7 and actual.dispatches == 20 and actual.copies == 13)
}
