#global private
#global #[Swag.StrictSafety]

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)

    var values: [148] u32
    let empty = values[0 until 0]
    Swag.require((expect parallelExtremeOn(device, empty, true)) == 0)
    Swag.require((expect parallelExtremeOn(device, empty, false)) == Swag.U32.Max)
    Swag.require(device.stats().submissions == 0)

    Swag.require((expect parallelExtremeOn(device, values, true)) == 0)
    Swag.require((expect parallelExtremeOn(device, values, false)) == 0)
    for ref value in values
    {
        deref value = Swag.U32.Max
    }
    Swag.require((expect parallelExtremeOn(device, values, true)) == Swag.U32.Max)
    Swag.require((expect parallelExtremeOn(device, values, false)) == Swag.U32.Max)

    for index in values.count
    {
        values[index] = (cast(u32, index) * #wrap 0x9E3779B9_u32) ^ 0xEFB6_D025_u32
    }
    let before = values
    for count in [1_u32, 63, 64, 65, 129]
    {
        let selection = values[7 until 7 + count]
        var smallest = Swag.U32.Max
        var largest  = 0_u32
        for value in selection
        {
            smallest = Swag.min(smallest, value)
            largest  = Swag.max(largest, value)
        }

        Swag.require((expect parallelExtremeOn(device, selection, true)) == largest)
        Swag.require((expect parallelExtremeOn(device, selection, false)) == smallest)
    }

    for value, index in values
    {
        Swag.require(value == before[index])
    }
}

private func runExtreme(source: [..] const u32, isMax: bool)->u32 fail
{
    let device = try CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    return try parallelExtremeOn(device, source, isMax)
}

#test
{
    Swag.registerParallelExtremeProvider(ref runExtreme)
    defer Swag.registerParallelExtremeProvider(ref parallelExtremeHardware)

    let input: [9] u32 = [0, Swag.U32.Max, 5, 10, 4, 17, 26, 3, 11]
    var minimum = 1_u32
    var maximum = 5_u32
    expect parallel for #gpu |const input, reduce minimum with min| i in 2 until 9
    {
        minimum = Swag.min(minimum, input[i])
    }
    expect parallel for #gpu |const input, reduce maximum with max| i in 2 until 9
    {
        maximum = Swag.max(maximum, input[i])
    }

    Swag.require(minimum == 1 and maximum == 26)
}
