#global private

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    let device = expect VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer VulkanDevice.close(device)
    var values: [73] u32
    expect parallelFillOn(device, values[13 until 72], 13, 100, 3)
    for value, index in values
    {
        Swag.require(value == (index >= 13 and index < 72 ? 100 + 3 * cast(u32, index) : 0))
    }

    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    var values: [73] u32
    expect parallel for #gpu |ref values| index in 13 until 72
    {
        values[index] = 100 + 3 * cast(u32, index)
    }

    for value, index in values
    {
        Swag.require(value == (index >= 13 and index < 72 ? 100 + 3 * cast(u32, index) : 0))
    }
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    var values: [73] u32
    expect parallel for #gpu |ref values| index in 7 until 72
    {
        values[index] = (cast(u32, index) * cast(u32, index) + 1) ^ 0x7F_u32
    }

    for value, index in values
    {
        let i = cast(u32, index)
        Swag.require(value == (i >= 7 and i < 72 ? (i * i + 1) ^ 0x7F_u32 : 0))
    }
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    let device = expect VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer VulkanDevice.close(device)

    var values: [73] u32
    for index in values.count
    {
        values[index] = Swag.U32.Max - cast(u32, index)
    }

    var expected = 0_u64
    for value in values[3 until 72]
    {
        expected += value
    }

    Swag.require((expect parallelSumOn(device, values[3 until 72])) == expected)
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    var total = 11_u32
    var source: [77] u32
    var expected = total
    for index in source.count
    {
        source[index] = cast(u32, index) * 3
        if index >= 3 and index < 72
        {
            expected += source[index]
        }
    }

    expect parallel for #gpu |const source, reduce total with +| i in 3 until 72
    {
        total += source[i]
    }
    Swag.require(total == expected)
    for value, index in source
    {
        Swag.require(value == cast(u32, index) * 3)
    }
}
