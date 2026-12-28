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
