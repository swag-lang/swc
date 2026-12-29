#global private
#global #[Swag.StrictSafety]

// The two overloads intentionally differ. Host overload selection must be
// preserved even when the u32 call is inlined in a device kernel.
func shade(x, y: f32)->f32 => x - y
func shade(x, y: u32)->u32
{
    let mask: u32 = 255
    let v = (x ^ y) & mask
    return v + (x & 3)
}
func fold(x: u32)->u32
{
    return x * #wrap 0x9E3779B9
}
func bump(x: u32)->u32 => x + 1

func runHelper(shader: *const Swag.ShaderCode, values: [..] u32, source: [..] const u32, first, scalar: u32) fail
{
    let cpu = try CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(cpu)
    try parallelTransformOn(cpu, shader, values, source, first, scalar)
}

#test
{
    Swag.registerParallelTransformProvider(ref runHelper)
    defer Swag.registerParallelTransformProvider(ref parallelTransformHardware)
    var input, native, actual: [79] u32
    for i in input.count
    {
        input[i] = cast(u32, i) * #wrap 0x87654321
    }

    let mask = 0xC5_u32
    parallel for #cpu |ref native, const input, mask| i in 7 until 72
    {
        let v = shade(fold(input[i]), mask)
        native[i] = bump(v) ^ shade(input[i], cast(u32, i))
    }

    expect parallel for #gpu |ref actual, const input, mask| i in 7 until 72
    {
        let v = shade(fold(input[i]), mask)
        actual[i] = bump(v) ^ shade(input[i], cast(u32, i))
    }

    for value, i in actual
    {
        Swag.require(value == native[i])
        Swag.require(input[i] == cast(u32, i) * #wrap 0x87654321)
    }
}
