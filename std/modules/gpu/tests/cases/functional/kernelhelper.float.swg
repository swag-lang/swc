#global private
#global #[Swag.StrictSafety]

// One overload uses unsigned arithmetic. Device specialization must preserve
// the host's decision and take the strict contract from that exact callee.
func adjust(value, scale: u32)->u32 => value ^ scale

#[Swag.StrictFloat]
func adjust(value, scale: f32)->f32
{
    let product = value * scale
    return product - 1.0_f32
}

#[Swag.StrictFloat]
func half(value: f32)->f32
{
    let factor: f32 = 0.5_f32
    let scaled = value * factor
    return scaled
}

func identity(value: f32)->f32 => value

func runRange(kernel: *const Swag.Shader.Code, result: [..] f32, source: [..] const f32, first: u32, scalar: f32) fail
{
    let device = try CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    try parallelFloatTransformOn(device, kernel, result, source, first, scalar)
}

func runGrid(kernel: *const Swag.Shader.Code, result: [..] f32, source: [..] const f32, width, height: u32, scalar: f32) fail
{
    let device = try CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    try parallelFloatGridTransformOn(device, kernel, result, source, width, height, scalar)
}

#test
{
    Swag.registerParallelFloatTransformProvider(ref runRange)
    defer Swag.registerParallelFloatTransformProvider(ref parallelFloatTransformHardware)
    Swag.registerParallelFloatGridTransformProvider(ref runGrid)
    defer Swag.registerParallelFloatGridTransformProvider(ref parallelFloatGridTransformHardware)

    var input, native, direct, actual: [121] f32
    let bits = [0x3F80_0001_u32, 0x8000_0000, 0x0080_0000, 0xBF80_0001, 0x4000_0001]
    for i in input.count
    {
        input[i] = cast #bit(f32, bits[i % bits.count])
        actual[i] = 77
        native[i] = 77
        direct[i] = 77
    }

    let scale = cast #bit(f32, 0x3F7F_FFFE_u32)
    parallel for #cpu |const input, ref native, scale| i in 5 until 70
    {
        native[i] = adjust(input[i], scale)
    }
    expect parallel for #gpu |const input, ref direct, scale| i in 5 until 70
    {
        direct[i] = input[i] * scale - 1.0_f32
    }
    expect parallel for #gpu |const input, ref actual, scale| i in 5 until 70
    {
        actual[i] = adjust(identity(input[i]), scale)
    }

    // Fused multiplication and subtraction would leave a nonzero residual.
    Swag.require(cast #bit(u32, actual[5]) == 0)
    for value, i in actual
    {
        Swag.require(cast #bit(u32, value) == cast #bit(u32, native[i]))
        Swag.require(cast #bit(u32, value) == cast #bit(u32, direct[i]))
    }

    let shape = Swag.grid2(13, 9)
    parallel for |const input, ref native| cell in shape
    {
        native[cell.index] = half(input[cell.wrappedIndex(-1, 0)])
    }
    expect parallel for #gpu |const input, ref actual| cell in shape
    {
        actual[cell.index] = half(input[cell.wrappedIndex(-1, 0)])
    }
    Swag.require(cast #bit(u32, actual[2]) == 0x8000_0000)
    Swag.require(cast #bit(u32, actual[3]) == 0x0040_0000)
    for value, i in actual
    {
        Swag.require(cast #bit(u32, value) == cast #bit(u32, native[i]))
        Swag.require(cast #bit(u32, input[i]) == bits[i % bits.count])
    }
}
