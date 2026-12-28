#global private

using Core

internal func verifyStableSortDevice(device: IDevice) fail
{
    var keys, values: [133] u32
    var expectedKeys, expectedValues: [133] u32
    let choices = [0x8000_0000_u32, 17, 0, Swag.U32.Max, 0x7FFF_FFFF, 2, 0x8000_0000, 17]
    for count in [2_u64, 63, 64, 65, 129]
    {
        for i in count
        {
            keys[i] = choices[(i * 13 + 5) % choices.count]
            values[i] = cast(u32, i)
        }
        let ks = keys[until count]
        let vs = values[until count]
        let expectedK = expectedKeys[until count]
        let expectedV = expectedValues[until count]
        Slice.copy(expectedK, ks)
        Slice.copy(expectedV, vs)
        try Slice.stableSortByKey(expectedK, expectedV, .Cpu)

        var report: Slice.CollectiveTrace
        try parallelStableSortOn(device, ks, vs, ref report)
        Swag.require(Slice.equals(ks, expectedK) and Slice.equals(vs, expectedV))
        Swag.require(report.placement == .Gpu and report.deviceName == device.features().name)
        Swag.require(report.uploadBytes == 8 * count and report.readbackBytes == 8 * count)
        Swag.require(report.dispatches == 128 and report.barriers > 0 and report.copies == 1 and report.submissions == 1 and report.waits == 1)

        for i in 1 until count
        {
            Swag.require(ks[i - 1] <= ks[i])
            if ks[i - 1] == ks[i]
            {
                Swag.require(vs[i - 1] < vs[i])
            }
        }
    }

    Slice.fill(keys[until 65], 0xDEAD_BEEF)
    for i in 65
    {
        values[i] = 100 - cast(u32, i)
    }
    try parallelStableSortOn(device, keys[until 65], values[until 65])
    for i in 65
    {
        Swag.require(keys[i] == 0xDEAD_BEEF and values[i] == 100 - cast(u32, i))
    }
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let before = gpu.memoryStatus().heaps[0].usage
    var keys:   [5] u32 = [9, 2, 1, 5, 6]
    var values: [5] u32 = [81, 82, 83, 84, 85]
    let savedKeys = keys
    let savedValues = values
    let table = cast(u32, DescriptorKind.Buffer)
    let capacity = device.tableSizes[table]
    device.tableSizes[table] = 4
    requireError(try parallelStableSortOn(gpu, keys, values), Swag.SystemError)
    device.tableSizes[table] = capacity
    Swag.require(Slice.equals(keys, savedKeys) and Slice.equals(values, savedValues))
    Swag.require(device.stats().submissions == 0 and gpu.memoryStatus().heaps[0].usage == before)

    expect verifyStableSortDevice(device)
    Swag.require(gpu.memoryStatus().heaps[0].usage == before)
    let stats = device.stats()
    Swag.require(stats.submissions == 6 and stats.dispatches == 768 and stats.copies == 6)
}
