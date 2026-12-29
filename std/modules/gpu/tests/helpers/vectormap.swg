#global private
#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

tls var VectorDevice: maybe IDevice

func runVectorShader(shader: *const Swag.Shader.Code, result: [..] U32x4, input: [..] const U32x4,
                     first: u32, scalar: U32x4) fail
{
    try parallelU32x4TransformOn(unwrap VectorDevice, shader, result, input, first, scalar)
}

internal func verifyVectorDevice(device: IDevice)
    where VectorDevice keeps device
{
    VectorDevice = device
    defer VectorDevice = null
    verifyUnsignedPair()
    verifyUnsignedTriple()
    Swag.registerParallelU32x4TransformProvider(ref runVectorShader)
    defer Swag.registerParallelU32x4TransformProvider(ref parallelU32x4TransformHardware)

    var input, native, gpu: [72] U32x4
    let mask: U32x4 = [0xFEDC_BA98, 1, 0x8888_4422, 0xFFFF_FFFF]
    for i in input.count
    {
        let x = cast(u32, i)
        input[i] = [3 * x + 17, 0xFFFF_FFFF - x, 239 * x + 3, 0x9000_0000 + x]
        native[i] = [19, 28, 37, 46]
        gpu[i] = native[i]
    }
    let snapshot = input
    parallel for #cpu |const input, ref native, mask| i in 3 to 67
    {
        let mixed = input[i] ^ mask
        native[i] = mixed & mask
    }
    expect parallel for #gpu |const input, ref gpu, mask| i in 3 to 67
    {
        let mixed = input[i] ^ mask
        gpu[i] = mixed & mask
    }
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(gpu)))

    expect parallel for #gpu |const input, ref gpu| i in 5 until 64
    {
        gpu[i] = input[i]
    }
    Swag.require(Slice.equals(Slice.asBytes(gpu[5 until 64]), Slice.asBytes(input[5 until 64])))
    Swag.require(Slice.equals(Slice.asBytes(input), Slice.asBytes(snapshot)))
}

func runVectorPairShader(shader: *const Swag.Shader.Code, result: [..] U32x2, input: [..] const U32x2,
                     first: u32, scalar: U32x2) fail
{
    try parallelU32x2TransformOn(unwrap VectorDevice, shader, result, input, first, scalar)
}

private func verifyUnsignedPair()
{
    Swag.registerParallelU32x2TransformProvider(ref runVectorPairShader)
    defer Swag.registerParallelU32x2TransformProvider(ref parallelU32x2TransformHardware)
    var input, native, target: [71] U32x2

    let mask: U32x2 = [0x9696_5555, 0x7AAA_0001]
    for i in input.count
    {
        let n = cast(u32, i)
        input[i] = [n, 0xFFFF_FFFF - n]
        native[i] = [81, 19]
        target[i] = native[i]
    }
    let snapshot = input
    parallel for #cpu |const input, ref native, mask| i in 3 to 67 { native[i] = (input[i] ^ mask) | (input[i] & mask) }
    expect parallel for #gpu |const input, ref target, mask| i in 3 to 67 { target[i] = (input[i] ^ mask) | (input[i] & mask) }
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))

    expect parallel for #gpu |const input, ref target| i in 4 until 61 { target[i] = input[i] }
    Swag.require(Slice.equals(Slice.asBytes(target[4 until 61]), Slice.asBytes(input[4 until 61])))
    Swag.require(Slice.equals(Slice.asBytes(input), Slice.asBytes(snapshot)))
}

func runVectorTripleShader(shader: *const Swag.Shader.Code, result: [..] U32x3, input: [..] const U32x3,
                     first: u32, scalar: U32x3) fail
{
    Swag.require(shader.hasResourceInfo and shader.resources.count == 2)
    for resource in shader.resources { Swag.require(resource.stride == 12) }
    try parallelU32x3TransformOn(unwrap VectorDevice, shader, result, input, first, scalar)
}

private func verifyUnsignedTriple()
{
    Swag.registerParallelU32x3TransformProvider(ref runVectorTripleShader)
    defer Swag.registerParallelU32x3TransformProvider(ref parallelU32x3TransformHardware)
    var input, native, target: [71] U32x3

    let mask: U32x3 = [0x9696_5555, 0x7AAA_0001, 0x0044_FE1C]
    for i in input.count
    {
        let n = cast(u32, i)
        input[i] = [n, 0xFFFF_FFFF - n, 5 + n * 3]
        native[i] = [81, 19, 53]
        target[i] = native[i]
    }
    let snapshot = input
    parallel for #cpu |const input, ref native, mask| i in 3 to 67 { native[i] = input[i] ^ mask }
    expect parallel for #gpu |const input, ref target, mask| i in 3 to 67 { target[i] = input[i] ^ mask }
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))

    // 66 and 67 straddle a group boundary, 68 is outside the dispatch.
    Swag.require(target[66].z == native[66].z and target[67].x == native[67].x and target[68].x == 81)
    expect parallel for #gpu |const input, ref target| i in 4 until 61 { target[i] = input[i] }
    Swag.require(Slice.equals(Slice.asBytes(target[4 until 61]), Slice.asBytes(input[4 until 61])))
    Swag.require(Slice.equals(Slice.asBytes(input), Slice.asBytes(snapshot)))
}
