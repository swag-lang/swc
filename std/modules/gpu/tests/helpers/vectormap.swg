#global private

using Core, Core.Math.Simd

tls var VectorDevice: maybe IDevice

func runVectorShader(shader: *const Swag.Shader.Code, result: [..] U32x4, input: [..] const U32x4,
                     first: u32, scalar: U32x4) fail
{
    try parallelU32x4TransformOn(unwrap VectorDevice, shader, result, input, first, scalar)
}

internal func verifyVectorDevice(device: IDevice)
{
    VectorDevice = device
    defer VectorDevice = null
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
    parallel for #cpu |const input, ref native, const mask| i in 3 to 67
    {
        let mixed = input[i] ^ mask
        native[i] = mixed & mask
    }
    expect parallel for #gpu |const input, ref gpu, const mask| i in 3 to 67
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
