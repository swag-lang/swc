#global private
#global #[Swag.StrictFloat]

using Core, Core.Math.Simd

tls var FloatMapDevice: maybe IDevice

func runFloatMapShader(shader: *const Swag.Shader.Code, result: [..] F32x4, input: [..] const F32x4,
                       first: u32, scalar: F32x4) fail
{
    try parallelF32x4TransformOn(unwrap FloatMapDevice, shader, result, input, first, scalar)
}

internal func verifyFloatMapDevice(device: IDevice)->bool
{
    FloatMapDevice = device
    defer FloatMapDevice = null
    Swag.registerParallelF32x4TransformProvider(ref runFloatMapShader)
    defer Swag.registerParallelF32x4TransformProvider(ref parallelF32x4TransformHardware)

    let factor: F32x4 = [cast #bit(f32, 0x3F7F_FFFE_u32), 0.5, 0.25, 1]
    var input, native, target: [73] F32x4
    for i in input.count
    {
        input[i] = [cast #bit(f32, 0xBF80_0001_u32), cast(f32, i) * 0.25,
                    cast #bit(f32, 0x0000_0001_u32), -(cast(f32, i) + 1)]
        native[i] = [19, 28, 37, 46]
        target[i] = native[i]
    }

    parallel for #cpu |const input, ref native, factor| i in 3 to 67
    {
        let product = input[i] * factor
        native[i] = product + factor
    }
    Swag.require(cast #bit(u32, native[3].x) == 0xB400_0000_u32)

    var rejected: Swag.Error
    catch parallel for #gpu |const input, ref target, factor| i in 3 to 67
    {
        let product = input[i] * factor
        target[i] = product + factor
    }
    as error
    {
        rejected.capture(error)
    }

    let caps = device.features()
    if not (caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve)
    {
        Swag.require(rejected.value() is Errors.BadParameterError)
        for value in target
        {
            Swag.require(value.x == 19 and value.y == 28 and value.z == 37 and value.w == 46)
        }
        return false
    }

    Swag.require(rejected.isEmpty())
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))

    expect parallel for #gpu |const input, ref target| i in 7 until 63
    {
        target[i] = input[i]
    }
    Swag.require(Slice.equals(Slice.asBytes(target[7 until 63]), Slice.asBytes(input[7 until 63])))
    // With epsilon = 2^-23, a rounded (1 + epsilon)^2 minus (1 + epsilon)
    // is exactly epsilon. Fusing these operations leaves one extra bit.
    let next = cast #bit(f32, 0x3F80_0001_u32)
    let scale: F32x4 = [next, -1, 2, 0.5]
    input[3] = [next, 0, cast #bit(f32, 1_u32), 9]
    parallel for #cpu |const input, ref native, scale| i in 3 to 67
    {
        let product = input[i] * scale
        native[i] = product - input[i]
    }
    expect parallel for #gpu |const input, ref target, scale| i in 3 to 67
    {
        let product = input[i] * scale
        target[i] = product - input[i]
    }
    Swag.require(cast #bit(u32, native[3].x) == 0x3400_0000)
    Swag.require(cast #bit(u32, native[3].y) == 0x8000_0000)
    Swag.require(cast #bit(u32, native[3].z) == 1)
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
    return true
}
