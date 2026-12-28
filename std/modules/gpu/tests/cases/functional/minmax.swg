#global private

using Core

internal func verifySignedMinMaxDevice(device: IDevice) fail
{
    var values: [133] s32
    for ref value, index in values
    {
        deref value = cast(s32, index % 17) - 12
    }
    values[1] = Swag.S32.Min
    values[129] = Swag.S32.Max
    let saved = values

    var trace: Slice.CollectiveTrace
    for count in [1_u64, 63, 64, 65, 129, 133]
    {
        let selection = values[until count]
        let cpu = try Slice.minMax(selection, .Cpu)
        let gpu = try parallelS32MinMaxOn(device, selection, ref trace)
        Swag.require(gpu.min == cpu.min and gpu.max == cpu.max)
        Swag.require(trace.placement == .Gpu and trace.deviceName == device.features().name)
        Swag.require(trace.uploadBytes == 4 * count and trace.readbackBytes == 8 * ((count + 63) / 64))
        Swag.require(trace.dispatches == 1 and trace.barriers == 2 and trace.copies == 1 and trace.submissions == 1 and trace.waits == 1)
    }
    Swag.require(Slice.equals(values, saved))

    let negative = try parallelS32MinMaxOn(device, [-19_s32, Swag.S32.Min, -3, -19])
    Swag.require(negative.min == Swag.S32.Min and negative.max == -3)
    let positive = try parallelS32MinMaxOn(device, [1_s32, 4, Swag.S32.Max, 1])
    Swag.require(positive.min == 1 and positive.max == Swag.S32.Max)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let before = gpu.memoryStatus().heaps[0].usage
    var source: [65] s32
    requireError(try parallelS32MinMaxOn(device, source[until 0]), Errors.BadParameterError)

    let groupLimit = device.caps.maxDispatchGroups[0]
    device.caps.maxDispatchGroups[0] = 1
    requireError(try parallelS32MinMaxOn(device, source), Errors.BadParameterError)
    device.caps.maxDispatchGroups[0] = groupLimit
    let storageLimit = device.caps.maxStorageBufferBytes
    device.caps.maxStorageBufferBytes = 4
    requireError(try parallelS32MinMaxOn(device, source[until 1]), Errors.BadParameterError)
    device.caps.maxStorageBufferBytes = storageLimit
    Swag.require(device.stats().submissions == 0 and gpu.memoryStatus().heaps[0].usage == before)

    let table = cast(u32, DescriptorKind.Buffer)
    let capacity = device.tableSizes[table]
    device.tableSizes[table] = 2
    requireError(try parallelS32MinMaxOn(device, source), Swag.SystemError)
    device.tableSizes[table] = capacity
    Swag.require(device.stats().submissions == 0 and gpu.memoryStatus().heaps[0].usage == before)

    expect verifySignedMinMaxDevice(device)
    let stats = device.stats()
    Swag.require(stats.submissions == 8 and stats.dispatches == 8 and stats.copies == 8)
    Swag.require(gpu.memoryStatus().heaps[0].usage == before)
}
