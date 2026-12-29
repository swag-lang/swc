#global private
#global #[Swag.StrictSafety]

using Core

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

private func runFloatTransform(shader: *const Swag.Shader.Code, values: [..] f32, source: [..] const f32,
                               first: u32, scalar: f32) fail
{
    let device = try CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    try parallelFloatTransformOn(device, shader, values, source, first, scalar)
}

#[Swag.StrictFloat, Swag.NoInline]
private func strictProduct(left, right: f32)->f32 => left * right

#[Swag.StrictFloat, Swag.NoInline]
private func strictProductPlusOne(left, right: f32)->f32
{
    let product = left * right
    return product + 1.0_f32
}

#test
{
    Swag.registerParallelFloatTransformProvider(ref runFloatTransform)
    defer Swag.registerParallelFloatTransformProvider(ref parallelFloatTransformHardware)

    var input:  [76] f32
    var output: [79] f32
    let bits = [0x0080_0000_u32, 0x8000_0000, 0x3F80_0001, 0xBF80_0001, 0x4000_0001]
    for index in input.count
    {
        input[index] = cast #bit(f32, bits[index % bits.count])
    }
    let before = input
    for ref value in output
    {
        deref value = 99
    }

    expect parallel for #gpu |const input, ref output| i in 7 until 72
    {
        output[i] = input[i] * 0.5_f32
    }
    for value, index in output
    {
        let expected = index >= 7 and index < 72 ? strictProduct(input[index], 0.5) : 99_f32
        Swag.require(cast #bit(u32, value) == cast #bit(u32, expected))
    }

    let scale = cast #bit(f32, 0x3F7F_FFFE_u32)
    expect parallel for #gpu |const input, ref output, scale| i in 7 until 72
    {
        let product = input[i] * scale
        output[i] = product + 1.0
    }

    for value, index in output
    {
        let expected = index >= 7 and index < 72 ? strictProductPlusOne(input[index], scale) : 99_f32
        Swag.require(cast #bit(u32, value) == cast #bit(u32, expected))
    }
    // A fused multiply-add would leave a nonzero result at index eight.
    Swag.require(cast #bit(u32, output[8]) == 0)

    // The corresponding positive input at index seven rounds to one before
    // subtraction. A fused multiply-subtract would keep a nonzero residual.
    expect parallel for #gpu |const input, ref output, scale| i in 7 until 72
    {
        output[i] = input[i] * scale - 1.0_f32
    }
    Swag.require(cast #bit(u32, output[7]) == 0)
    Swag.require(output[8] == -2 and output[6] == 99 and output[72] == 99)
    for value, index in input
    {
        Swag.require(cast #bit(u32, value) == cast #bit(u32, before[index]))
    }
}

private func runFloatWithoutDenorm(shader: *const Swag.Shader.Code, values: [..] f32, source: [..] const f32,
                                   first: u32, scalar: f32) fail
{
    let device = try CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    device.caps.float32DenormPreserve = false
    try parallelFloatTransformOn(device, shader, values, source, first, scalar)
}

#test
{
    Swag.registerParallelFloatTransformProvider(ref runFloatWithoutDenorm)
    defer Swag.registerParallelFloatTransformProvider(ref parallelFloatTransformHardware)

    let input: [3] f32 = [3, 5, 7]
    var output: [3] f32 = [90, 91, 92]
    var rejected = false
    catch parallel for #gpu |const input, ref output| i in 3
    {
        output[i] = input[i] * 0.5_f32
    }
    as error
    {
        Swag.require(error is Errors.BadParameterError)
        Swag.require(Errors.message(error) == "The shader requires float32 denormal preservation")
        rejected = true
    }
    Swag.require(rejected and output[0] == 90 and output[1] == 91 and output[2] == 92)
}

private func runBinaryTransform(shader: *const Swag.Shader.Code, values: [..] u32,
                                left, right: [..] const u32, first: u32) fail
{
    let cpu = try CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(cpu)
    try parallelBinaryTransformOn(cpu, shader, values, left, right, first)
}

#test
{
    Swag.registerParallelBinaryTransformProvider(ref runBinaryTransform)
    defer Swag.registerParallelBinaryTransformProvider(ref parallelBinaryTransformHardware)
    expect verifyBinaryTransform()
}

internal func verifyBinaryTransform() fail
{
    var left, right: [79] u32
    var output: [83] u32
    for i in left.count
    {
        left[i]  = cast(u32, i) * 123 + 45
        right[i] = (cast(u32, i) * 37) ^ 31
    }

    try parallel for #gpu |ref output, const left, const right| i in 5 until 74
    {
        output[i] = (left[i] & 255) + (right[i] & 15) + cast(u32, i)
    }
    for value, i in output
    {
        let index    = cast(u32, i)
        let expected = (((index * 123 + 45) & 255) + (((index * 37) ^ 31) & 15)) + index
        Swag.require(value == (i >= 5 and i < 74 ? expected : 0))
    }

    try parallel for #gpu |const lhs = left, const rhs = left, ref output| i in 5 until 74
    {
        output[i] = (lhs[i] ^ rhs[i]) | 0x80_u32
    }
    for value, i in output
    {
        Swag.require(value == (i >= 5 and i < 74 ? 128 : 0))
    }
    for value, i in left
    {
        Swag.require(value == cast(u32, i) * 123 + 45)
        Swag.require(right[i] == ((cast(u32, i) * 37) ^ 31))
    }
}

private func checkNeighbors(width, height: u32)
{
    var input, expected, actual: [105] u32
    for i in input.count
    {
        input[i]    = cast(u32, i) * 12169 + 1
        expected[i] = Swag.U32.Max
        actual[i]   = Swag.U32.Max
    }

    let shape = Swag.grid2(width, height)
    parallel for #cpu |ref expected, const input| at in shape
    {
        let left = input[at.clampedIndex(-1, 0)]
        let down = input[at.clampedIndex(1, 1)]
        expected[at.index] = left ^ down ^ input[at.clampedIndex(0, -1)] ^ input[at.index]
    }

    expect parallel for #gpu |ref actual, const input| at in shape
    {
        let left = input[at.clampedIndex(-1, 0)]
        let down = input[at.clampedIndex(1, 1)]
        actual[at.index] = left ^ down ^ input[at.clampedIndex(0, -1)] ^ input[at.index]
    }

    for value, i in actual
    {
        Swag.require(value == expected[i])
    }
}

#test
{
    Swag.registerParallelGridTransformProvider(ref runGridTransform)
    defer Swag.registerParallelGridTransformProvider(ref parallelGridTransformHardware)
    checkNeighbors(0, 3)
    checkNeighbors(1, 1)
    checkNeighbors(1, 11)
    checkNeighbors(9, 1)
    checkNeighbors(8, 8)
    checkNeighbors(9, 11)
}
