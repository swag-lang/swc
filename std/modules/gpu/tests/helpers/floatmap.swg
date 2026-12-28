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
    verifyFloatPair()
    verifyFloatTriple()
    verifyFloatBinaryRange()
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

func runFloatMapPairShader(shader: *const Swag.Shader.Code, result: [..] F32x2, input: [..] const F32x2,
                       first: u32, scalar: F32x2) fail
{
    try parallelF32x2TransformOn(unwrap FloatMapDevice, shader, result, input, first, scalar)
}

private func verifyFloatPair()
{
    Swag.registerParallelF32x2TransformProvider(ref runFloatMapPairShader)
    defer Swag.registerParallelF32x2TransformProvider(ref parallelF32x2TransformHardware)
    var input, native, target: [71] F32x2

    let next = cast #bit(f32, 0x3F80_0001_u32)
    let scale: F32x2 = [next, -1]
    for i in input.count
    {
        input[i] = [cast(f32, i), cast(f32, i) * 0.125]
        native[i] = [81, 19]
        target[i] = native[i]
    }
    input[3] = [next, 0]
    input[4] = [cast #bit(f32, 1_u32), cast #bit(f32, 0x8000_0000_u32)]
    let snapshot = input
    parallel for #cpu |const input, ref native, scale| i in 3 to 67 { native[i] = input[i] * scale - input[i] }
    Swag.require(cast #bit(u32, native[3].x) == 0x3400_0000)
    Swag.require(cast #bit(u32, native[3].y) == 0x8000_0000)

    var rejected: Swag.Error
    catch parallel for #gpu |const input, ref target, scale| i in 3 to 67 { target[i] = input[i] * scale - input[i] }
    as error { rejected.capture(error) }

    let caps = (unwrap FloatMapDevice).features()
    if not (caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve)
    {
        Swag.require(rejected.value() is Errors.BadParameterError)
        for value in target { Swag.require(value.x == 81 and value.y == 19) }
        return
    }

    Swag.require(rejected.isEmpty())
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))

    expect parallel for #gpu |const input, ref target| i in 4 until 61 { target[i] = input[i] }
    Swag.require(Slice.equals(Slice.asBytes(target[4 until 61]), Slice.asBytes(input[4 until 61])))
    Swag.require(Slice.equals(Slice.asBytes(input), Slice.asBytes(snapshot)))
}

func runFloatMapTripleShader(shader: *const Swag.Shader.Code, result: [..] F32x3, input: [..] const F32x3,
                       first: u32, scalar: F32x3) fail
{
    Swag.require(shader.hasResourceInfo and shader.resources.count == 2)
    for resource in shader.resources { Swag.require(resource.stride == 12) }
    try parallelF32x3TransformOn(unwrap FloatMapDevice, shader, result, input, first, scalar)
}

private func verifyFloatTriple()
{
    Swag.registerParallelF32x3TransformProvider(ref runFloatMapTripleShader)
    defer Swag.registerParallelF32x3TransformProvider(ref parallelF32x3TransformHardware)
    var input, native, target: [71] F32x3

    let next = cast #bit(f32, 0x3F80_0001_u32)
    let scale: F32x3 = [next, -1, 0.5]
    for i in input.count
    {
        input[i] = [cast(f32, i), cast(f32, i) * 0.125, 100 + cast(f32, i)]
        native[i] = [81, 19, 53]
        target[i] = native[i]
    }
    input[3] = [next, 0, 1]
    input[4] = [cast #bit(f32, 1_u32), cast #bit(f32, 0x8000_0000_u32), 7]
    let snapshot = input
    parallel for #cpu |const input, ref native, scale| i in 3 to 67 { native[i] = input[i] * scale - input[i] }
    Swag.require(cast #bit(u32, native[3].x) == 0x3400_0000)
    Swag.require(cast #bit(u32, native[3].y) == 0x8000_0000)

    var rejected: Swag.Error
    catch parallel for #gpu |const input, ref target, scale| i in 3 to 67 { target[i] = input[i] * scale - input[i] }
    as error { rejected.capture(error) }

    let caps = (unwrap FloatMapDevice).features()
    if not (caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve)
    {
        Swag.require(rejected.value() is Errors.BadParameterError)
        for value in target { Swag.require(value.x == 81 and value.y == 19 and value.z == 53) }
        return
    }

    Swag.require(rejected.isEmpty())
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))

    // 66 and 67 straddle a group boundary, 68 is outside the dispatch.
    Swag.require(target[66].z == native[66].z and target[67].x == native[67].x and target[68].x == 81)
    expect parallel for #gpu |const input, ref target| i in 4 until 61 { target[i] = input[i] }
    Swag.require(Slice.equals(Slice.asBytes(target[4 until 61]), Slice.asBytes(input[4 until 61])))
    Swag.require(Slice.equals(Slice.asBytes(input), Slice.asBytes(snapshot)))
}

func runFloatBinaryRangeShader(shader: *const Swag.Shader.Code, result: [..] f32, left, right: [..] const f32, first: u32) fail
{
    try parallelBinaryTransformOn(unwrap FloatMapDevice, shader, result, left, right, first)
}

private func verifyFloatBinaryRange()
{
    Swag.registerParallelFloatBinaryTransformProvider(ref runFloatBinaryRangeShader)
    defer Swag.registerParallelFloatBinaryTransformProvider(ref parallelFloatBinaryTransformHardware)
    var a, b, native, target: [71] f32
    for i in a.count
    {
        a[i] = cast(f32, i) * 0.125
        b[i] = 100 - cast(f32, i)
        native[i] = 81
        target[i] = 81
    }

    a[3] = cast #bit(f32, 0x3F80_0001_u32)
    b[3] = a[3]
    a[4] = 0
    b[4] = -1
    a[5] = cast #bit(f32, 1_u32)
    b[5] = 2
    let originalA = a
    let originalB = b
    parallel for #cpu |const a, ref native, const b| i in 3 to 67
    {
        let product = a[i] * b[i]
        native[i] = product - a[i]
    }
    Swag.require(cast #bit(u32, native[3]) == 0x3400_0000)
    Swag.require(cast #bit(u32, native[4]) == 0x8000_0000)
    Swag.require(cast #bit(u32, native[5]) == 1)

    var rejected: Swag.Error
    catch parallel for #gpu |const b, ref target, const a| i in 3 to 67
    {
        let product = a[i] * b[i]
        target[i] = product - a[i]
    }
    as error { rejected.capture(error) }

    let caps = (unwrap FloatMapDevice).features()
    if not (caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve)
    {
        Swag.require(rejected.value() is Errors.BadParameterError)
        for value in target { Swag.require(value == 81) }
        return
    }

    Swag.require(rejected.isEmpty())
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))

    // Both read-only captures can name the same slice.
    parallel for #cpu |const a, ref native| i in 4 until 61 { native[i] = a[i] + a[i] }
    expect parallel for #gpu |const a, const second = a, ref target| i in 4 until 61 { target[i] = a[i] + second[i] }
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
    Swag.require(Slice.equals(Slice.asBytes(a), Slice.asBytes(originalA)))
    Swag.require(Slice.equals(Slice.asBytes(b), Slice.asBytes(originalB)))
}
