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

private func runValidatedTransform(shader: *const Swag.Shader.Code, values: [..] u32, source: [..] const u32,
                                   first, scalar: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer VulkanDevice.close(device)
    try parallelTransformOn(device, shader, values, source, first, scalar)
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    Swag.registerParallelTransformProvider(ref runValidatedTransform)
    defer Swag.registerParallelTransformProvider(ref parallelTransformHardware)

    var input:  [83] u32
    var output: [79] u32
    for i in input.count
    {
        input[i] = cast(u32, i) * 123 + 3
    }

    let scale = 0x9E3779B9_u32
    expect parallel for #gpu |const input, ref output, scale| i in 7 until 72
    {
        output[i] = (input[i] * #wrap scale) ^ (cast(u32, i) >> 3)
    }

    for value, i in output
    {
        let index    = cast(u32, i)
        let expected = ((index * 123 + 3) * #wrap scale) ^ (index >> 3)
        Swag.require(value == (i >= 7 and i < 72 ? expected : 0))
    }
    for value, i in input
    {
        Swag.require(value == cast(u32, i) * 123 + 3)
    }
}

private func runValidatedGrid(shader: *const Swag.Shader.Code, values: [..] u32, width, height: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer VulkanDevice.close(device)
    try parallelGridOn(device, shader, values, width, height)
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    Swag.registerParallelGridProvider(ref runValidatedGrid)
    defer Swag.registerParallelGridProvider(ref parallelGridHardware)

    const Width  = 13_u32
    const Height = 9_u32
    const Count  = Width * Height
    var pixels: [Count + 3] u32
    expect parallel for #gpu |ref pixels| cell in Swag.grid2(Width, Height)
    {
        pixels[cell.index] = 100 + 3 * cell.x + 123 * cell.y + cast(u32, cell.index)
    }

    for value, i in pixels
    {
        let index    = cast(u32, i)
        let expected = 100 + 3 * (index % Width) + 123 * (index / Width) + index
        Swag.require(value == (i < Count ? expected : 0))
    }
}

private func runValidatedGridTransform(shader: *const Swag.Shader.Code, values: [..] u32, source: [..] const u32,
                                       width, height, scalar: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer VulkanDevice.close(device)
    try parallelGridTransformOn(device, shader, values, source, width, height, scalar)
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    Swag.registerParallelGridTransformProvider(ref runValidatedGridTransform)
    defer Swag.registerParallelGridTransformProvider(ref parallelGridTransformHardware)

    const Width  = 9_u32
    const Height = 11_u32
    const Count  = Width * Height
    var input:  [Count + 2] u32
    var output: [Count + 5] u32
    for i in input.count
    {
        input[i] = cast(u32, i) * 7211 + 41
    }

    let mask = 255_u32
    expect parallel for #gpu |const input, ref output, mask| cell in Swag.grid2(Width, Height)
    {
        output[cell.index] = (input[cell.index] & mask) + #wrap (cell.x + 123 * cell.y)
    }

    for value, i in output
    {
        let index    = cast(u32, i)
        let expected = ((index * 7211 + 41) & mask) + index % Width + 123 * (index / Width)
        Swag.require(value == (i < Count ? expected : 0))
    }
    for value, index in input
    {
        Swag.require(value == cast(u32, index) * 7211 + 41)
    }
}

private func runValidatedVolume(shader: *const Swag.Shader.Code, values: [..] u32, width, height, depth: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer VulkanDevice.close(device)
    try parallelVolumeOn(device, shader, values, width, height, depth)
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    Swag.registerParallelVolumeProvider(ref runValidatedVolume)
    defer Swag.registerParallelVolumeProvider(ref parallelVolumeHardware)

    const Width  = 5_u32
    const Height = 3_u32
    const Depth  = 7_u32
    const Count  = Width * Height * Depth
    var voxels: [Count + 7] u32
    expect parallel for #gpu |ref voxels| cell in Swag.grid3(Width, Height, Depth)
    {
        voxels[cell.index] = 100 + 3 * cell.x + 123 * cell.y + 1103 * cell.z + cast(u32, cell.index)
    }

    for value, i in voxels
    {
        let index = cast(u32, i)
        let x     = index % Width
        let y     = index / Width % Height
        let z     = index / (Width * Height)
        let expected = 100 + 3 * x + 123 * y + 1103 * z + index
        Swag.require(value == (i < Count ? expected : 0))
    }
}

private func runValidatedExtreme(source: [..] const u32, isMax: bool)->u32 fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer VulkanDevice.close(device)
    let result = try parallelExtremeOn(device, source, isMax)
    Swag.require(device.stats().validationMessages == 0)
    return result
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    Swag.registerParallelExtremeProvider(ref runValidatedExtreme)
    defer Swag.registerParallelExtremeProvider(ref parallelExtremeHardware)

    var source: [77] u32
    for index in source.count
    {
        source[index] = 0x8000_0000_u32 | cast(u32, index)
    }
    source[0] = 0
    source[76] = Swag.U32.Max
    let before = source

    var smallest = Swag.U32.Max
    var largest  = 11_u32
    expect parallel for #gpu |const source, reduce smallest with min| i in 3 until 72
    {
        smallest = Swag.min(smallest, source[i])
    }
    expect parallel for #gpu |const source, reduce largest with max| i in 3 until 72
    {
        largest = Swag.max(largest, source[i])
    }

    Swag.require(smallest == 0x8000_0003 and largest == 0x8000_0047)
    for value, index in source
    {
        Swag.require(value == before[index])
    }
}

private var floatValidationDevice: maybe *VulkanDevice

private func runValidatedFloatTransform(shader: *const Swag.Shader.Code, values: [..] f32, source: [..] const f32,
                                        first: u32, scalar: f32) fail
{
    try parallelFloatTransformOn(unwrap floatValidationDevice, shader, values, source, first, scalar)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    let device = expect VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer VulkanDevice.close(device)
    floatValidationDevice = device
    defer floatValidationDevice = null
    Swag.registerParallelFloatTransformProvider(ref runValidatedFloatTransform)
    defer Swag.registerParallelFloatTransformProvider(ref parallelFloatTransformHardware)

    var input:  [77] f32
    var output: [79] f32
    for index in input.count
    {
        input[index] = cast(f32, index + 1)
    }
    for ref value in output
    {
        deref value = 99
    }

    let scale = 0.5_f32
    var rejected: Swag.Error
    catch parallel for #gpu |const input, ref output, scale| i in 3 until 72
    {
        output[i] = input[i] * scale
    }
    as error
    {
        rejected.capture(error)
    }

    let features = cast(IDevice, device).features()
    let strict = features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve and features.float32Rte
    if strict
    {
        Swag.require(rejected.isEmpty())
        Core.Console.printf("strict_float32=verified device=\"%\"\n", features.name)
    }
    else
    {
        Swag.require(rejected.value() is Core.Errors.BadParameterError)
        let expected = not features.float32DenormPreserve ? "The shader requires float32 denormal preservation" :
                       not features.float32SignedZeroInfNanPreserve ? "The shader requires float32 signed zero, infinity and NaN preservation" :
                       "The shader requires float32 round-to-nearest-even"
        Swag.require(Core.Errors.message(rejected.value()) == expected)
        Core.Console.printf("strict_float32=rejected device=\"%\" reason=\"%\"\n", features.name, expected)
    }

    for value, index in output
    {
        let expected = strict and index >= 3 and index < 72 ? cast(f32, index + 1) * 0.5 : 99_f32
        Swag.require(value == expected)
    }
    for value, index in input
    {
        Swag.require(value == cast(f32, index + 1))
    }
    Swag.require(device.stats().validationMessages == 0)
}

private func runValidatedBinaryTransform(shader: *const Swag.Shader.Code, values: [..] u32,
                                         left, right: [..] const u32, first: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer VulkanDevice.close(device)
    try parallelBinaryTransformOn(device, shader, values, left, right, first)
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    Swag.registerParallelBinaryTransformProvider(ref runValidatedBinaryTransform)
    defer Swag.registerParallelBinaryTransformProvider(ref parallelBinaryTransformHardware)

    expect verifyBinaryTransform()
}
