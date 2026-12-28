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
