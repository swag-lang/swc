#global private
#global #[Swag.StrictSafety]

using Core

tls var SignedMapDevice: maybe IDevice

func runSignedMap(shader: *const Swag.Shader.Code, result: [..] s32, input: [..] const s32, first: u32, scalar: s32) fail
{
    try parallelSignedTransformOn(unwrap SignedMapDevice, shader, result, input, first, scalar)
}

func runSignedBinaryMap(shader: *const Swag.Shader.Code, result: [..] s32, left, right: [..] const s32, first: u32) fail
{
    try parallelBinaryTransformOn(unwrap SignedMapDevice, shader, result, left, right, first)
}

internal func verifySignedMap(device: IDevice)
    where SignedMapDevice keeps device
{
    SignedMapDevice = device
    defer SignedMapDevice = null
    Swag.registerParallelSignedTransformProvider(ref runSignedMap)
    defer Swag.registerParallelSignedTransformProvider(ref parallelSignedTransformHardware)
    Swag.registerParallelSignedBinaryTransformProvider(ref runSignedBinaryMap)
    defer Swag.registerParallelSignedBinaryTransformProvider(ref parallelSignedBinaryTransformHardware)

    var a, b, native, target: [71] s32
    for i in a.count
    {
        a[i]      = cast(s32, i) * 131 - 3921
        b[i]      = 51 - cast(s32, i)
        native[i] = 739
        target[i] = native[i]
    }

    a[3] = Swag.S32.Min
    a[4] = Swag.S32.Max
    b[3] = -1
    b[4] = -1
    let snapshotA = a
    let snapshotB = b
    let operand   = -1_s32
    parallel for #cpu |ref native, const a, operand| i in 3 to 67
    {
        let product: s32 = a[i] * #wrap operand
        native[i] = product + #wrap operand
    }

    expect parallel for #gpu |ref target, const a, operand| i in 3 to 67
    {
        let product: s32 = a[i] * #wrap operand
        target[i] = product + #wrap operand
    }

    Swag.require(native[3] == Swag.S32.Max and native[4] == Swag.S32.Min)
    Swag.require(Slice.equals(native, target))

    parallel for #cpu |const a, ref native, const b| i in 3 to 67 { native[i] = a[i] - #wrap b[i] }
    expect parallel for #gpu |const b, ref target, const a| i in 3 to 67 { target[i] = a[i] - #wrap b[i] }
    Swag.require(native[4] == Swag.S32.Min and Slice.equals(native, target))

    let mask = -19_s32
    parallel for #cpu |const a, ref native, mask| i in 3 to 67 { native[i] = (a[i] ^ mask) | (a[i] & mask) }
    expect parallel for #gpu |const a, ref target, mask| i in 3 to 67 { target[i] = (a[i] ^ mask) | (a[i] & mask) }
    Swag.require(Slice.equals(native, target))

    // Constants are embedded as signed words, not transferred as captures.
    parallel for #cpu |ref native, const a| i in 3 to 67
    {
        let factor = -3_s32
        let low: s32 = -2147483648
        native[i] = ((a[i] * #wrap factor) + #wrap -7) ^ low
    }
    expect parallel for #gpu |ref target, const a| i in 3 to 67
    {
        let factor = -3_s32
        let low: s32 = -2147483648
        target[i] = ((a[i] * #wrap factor) + #wrap -7) ^ low
    }
    Swag.require(native[3] == -7 and Slice.equals(native, target))
    parallel for #cpu |ref native, const a| i in 3 to 67 { native[i] = a[i] ^ -2147483648_s32 }
    expect parallel for #gpu |ref target, const a| i in 3 to 67 { target[i] = a[i] ^ -2147483648_s32 }
    Swag.require(native[3] == 0 and native[4] == -1 and Slice.equals(native, target))

    // Two read-only captures may coincide, including lanes with the sign bit set.
    expect parallel for #gpu |const a, const second = a, ref target| i in 3 to 67 { target[i] = a[i] & second[i] }
    Swag.require(Slice.equals(target[3 until 68], a[3 until 68]))
    expect parallel for #gpu |const b, ref target| i in 4 until 66 { target[i] = b[i] }
    Swag.require(Slice.equals(target[4 until 66], b[4 until 66]))
    Swag.require(target[2] == 739 and target[68] == 739)
    Swag.require(Slice.equals(a, snapshotA) and Slice.equals(b, snapshotB))
}
