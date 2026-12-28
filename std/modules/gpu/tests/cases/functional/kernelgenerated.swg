#global private

private func runKernel(shader: *const Swag.ShaderCode, values: [..] u32, first: u32) fail
{
    Swag.require(shader.constantSize == 12 and shader.hasResourceInfo and shader.resources.count == 1)
    Swag.require(shader.resources[0].binding == 2 and shader.resources[0].descriptorOffset == 0)
    let cpu = try CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(cpu)
    try parallelKernelOn(cpu, shader, values, first)
}

#test
{
    Swag.registerParallelKernelProvider(ref runKernel)
    defer Swag.registerParallelKernelProvider(ref parallelKernelHardware)
    var a: [73] u32
    expect parallel for #gpu |ref a| i in 7 until 72 { a[i] = (cast(u32, i) * cast(u32, i) + 1) ^ 0x7F_u32 }
    for value, i in a
    {
        let x = cast(u32, i)
        Swag.require(value == (i >= 7 and i < 72 ? (x * x + 1) ^ 0x7F : 0))
    }

    expect parallel for #gpu |ref a| i in 73 { a[i] = (cast(u32, i) * #wrap 0x9E3779B9) ^ (cast(u32, i) >> 3) }
    for value, i in a
    {
        let x = cast(u32, i)
        Swag.require(value == ((x * #wrap 0x9E3779B9) ^ (x >> 3)))
    }

    expect parallel for #gpu |ref a| i in 73
    {
        a[i] = (((100 - cast(u32, i)) / 3) | (cast(u32, i) % 7)) & 15
    }

    for value, i in a
    {
        let x = cast(u32, i)
        Swag.require(value == ((((100 - x) / 3) | (x % 7)) & 15))
    }
}

private func runTransform(shader: *const Swag.ShaderCode, values: [..] u32, source: [..] const u32, first, scalar: u32) fail
{
    let cpu = try CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(cpu)
    try parallelTransformOn(cpu, shader, values, source, first, scalar)
}

#test
{
    Swag.registerParallelTransformProvider(ref runTransform)
    defer Swag.registerParallelTransformProvider(ref parallelTransformHardware)
    var input:  [76] u32
    var output: [79] u32
    for i in input.count
    {
        input[i] = cast(u32, i) * 123 + 3
    }

    expect parallel for #gpu |const input, ref output| i in 7 until 72
    {
        output[i] = ((input[i] & 255) + cast(u32, i)) ^ (input[i] >> 2)
    }

    for value, i in output
    {
        let index    = cast(u32, i)
        let original = index * 123 + 3
        Swag.require(value == (i >= 7 and i < 72 ? ((original & 255) + index) ^ (original >> 2) : 0))
        if i < input.count
        {
            Swag.require(input[i] == original)
        }
    }

    let scale = 0x9E3779B9_u32
    var expected: [79] u32
    parallel for #cpu |ref expected, const input, scale| i in 76
    {
        expected[i] = input[i] * #wrap scale
    }

    expect parallel for #gpu |scale, const input, ref output| i in 76
    {
        output[i] = input[i] * #wrap scale
    }

    for value, i in output
    {
        Swag.require(value == expected[i])
    }
}

private func runGrid(shader: *const Swag.ShaderCode, values: [..] u32, width, height: u32) fail
{
    let cpu = try CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(cpu)
    try parallelGridOn(cpu, shader, values, width, height)
}

// Exercise a partial workgroup on both axes with a bounded output view. The extra lanes
// of one row must never overwrite the first columns of the next row.
#test
{
    Swag.registerParallelGridProvider(ref runGrid)
    defer Swag.registerParallelGridProvider(ref parallelGridHardware)
    var pixels, expected: [128] u32
    for shape in [Swag.grid2(1, 1), Swag.grid2(7, 9), Swag.grid2(8, 8), Swag.grid2(9, 11)]
    {
        parallel for #cpu |ref expected| at in Swag.grid2(shape.width, shape.height)
        {
            expected[at.index] = 1 + 100 * at.y + at.x + cast(u32, at.index)
        }

        expect parallel for #gpu |ref pixels| at in Swag.grid2(shape.width, shape.height)
        {
            pixels[at.index] = 1 + 100 * at.y + at.x + cast(u32, at.index)
        }

        for value, i in pixels
        {
            Swag.require(value == expected[i])
        }
    }
}

private func runGridTransform(shader: *const Swag.ShaderCode, values: [..] u32, source: [..] const u32, width, height, scalar: u32) fail
{
    let cpu = try CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(cpu)
    try parallelGridTransformOn(cpu, shader, values, source, width, height, scalar)
}

#test
{
    Swag.registerParallelGridTransformProvider(ref runGridTransform)
    defer Swag.registerParallelGridTransformProvider(ref parallelGridTransformHardware)
    var input: [101] u32
    var actual, expected: [105] u32
    for i in input.count
    {
        input[i] = cast(u32, i) * 7211 + 41
    }

    let shape = Swag.grid2(9, 11)
    parallel for #cpu |const input, ref expected| at in shape
    {
        expected[at.index] = (input[at.index] & 255) + at.x + 100 * at.y
    }

    expect parallel for #gpu |ref actual, const input| at in shape
    {
        actual[at.index] = (input[at.index] & 255) + at.x + 100 * at.y
    }

    for value, i in actual
    {
        Swag.require(value == expected[i])
    }

    let scale = 0x9E3779B9_u32
    parallel for #cpu |const input, scale, ref expected| at in shape
    {
        expected[at.index] = (input[at.index] * #wrap scale) ^ cast(u32, at.index)
    }

    expect parallel for #gpu |scale, const input, ref actual| at in shape
    {
        actual[at.index] = (input[at.index] * #wrap scale) ^ cast(u32, at.index)
    }

    for value, i in actual
    {
        Swag.require(value == expected[i])
        if i < input.count
        {
            Swag.require(input[i] == cast(u32, i) * 7211 + 41)
        }
    }
}

private func runVolume(shader: *const Swag.ShaderCode, values: [..] u32, width, height, depth: u32) fail
{
    let cpu = try CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(cpu)
    try parallelVolumeOn(cpu, shader, values, width, height, depth)
}

#test
{
    Swag.registerParallelVolumeProvider(ref runVolume)
    defer Swag.registerParallelVolumeProvider(ref parallelVolumeHardware)
    var actual, expected: [128] u32
    let shape = Swag.grid3(5, 3, 7)
    parallel for #cpu |ref expected| at in shape
    {
        expected[at.index] = 1000 * at.z + 100 * at.y + at.x + cast(u32, at.index)
    }

    expect parallel for #gpu |ref actual| at in shape
    {
        actual[at.index] = 1000 * at.z + 100 * at.y + at.x + cast(u32, at.index)
    }

    for value, i in actual
    {
        Swag.require(value == expected[i])
    }

    Swag.require(actual[14] == 218 and actual[15] == 1015 and actual[104] == 6308)
}

// A shared intermediate must retain its u32 bound when reused by another binding.
#test
{
    Swag.registerParallelGridTransformProvider(ref runGridTransform)
    defer Swag.registerParallelGridTransformProvider(ref parallelGridTransformHardware)
    var input, expected, actual: [80] u32
    for i in input.count
    {
        input[i] = cast(u32, i) * 12169
    }

    let shape = Swag.grid2(9, 7)
    let mask  = 0x9E3779B9_u32
    parallel for #cpu |ref expected, const input, mask| at in shape
    {
        let base      = input[at.index]
        let mapped    = (base ^ mask) & 255
        let bias: u32 = 7
        expected[at.index] = mapped * mapped + bias + at.x + at.y
    }

    expect parallel for #gpu |ref actual, const input, mask| at in shape
    {
        let base      = input[at.index]
        let mapped    = (base ^ mask) & 255
        let bias: u32 = 7
        actual[at.index] = mapped * mapped + bias + at.x + at.y
    }

    for value, i in actual
    {
        Swag.require(value == expected[i])
    }
}
