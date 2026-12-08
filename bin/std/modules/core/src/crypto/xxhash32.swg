#global #[Swag.Proven(.BoundCheck)]
#global namespace Hash

using Swag

private
{
    const XxHash32Prime1 = 0x9E37_79B1_u32
    const XxHash32Prime2 = 0x85EB_CA77_u32
    const XxHash32Prime3 = 0xC2B2_AE3D_u32
    const XxHash32Prime4 = 0x27D4_EB2F_u32
    const XxHash32Prime5 = 0x1656_67B1_u32

    #[Inline, Safety(.Overflow, false)]
    func xxHash32Round(accumulator, input: u32)->u32
    {
        return Swag.rol(accumulator + input * XxHash32Prime2, 13) * XxHash32Prime1
    }

    #[Inline, Safety(.Overflow, false)]
    func readXxHash32Word(bytes: [*] const u8)->u32
    {
        var value: u32
        Memory.copy(cast([*] void, ref value), cast([*] const void, bytes), #sizeof(value))
        return Math.littleEndianToNative(value)
    }
}

// Computes the standard XXH32 hash of `buffer` with the optional seed.
//
// Empty input is valid, and `seed` defaults to zero. This non-cryptographic hash is useful when
// callers need XXH32-compatible values; [[Core.Hash.hashBytes32]] remains a separate hash with
// different output values and behavior.
#[ConstExpr, Safety(.Overflow, false)]
public func xxHash32(buffer: [..] const u8, seed: u32 = 0)->u32
{
    let length = buffer.count
    let end    = buffer.buffer + length
    var cursor = buffer.buffer
    var result: u32

    if length >= 16
    {
        var v1 = seed + XxHash32Prime1 + XxHash32Prime2
        var v2 = seed + XxHash32Prime2
        var v3 = seed
        var v4 = seed - XxHash32Prime1

        while end - cursor >= 16
        {
            v1     = xxHash32Round(v1, readXxHash32Word(cursor))
            v2     = xxHash32Round(v2, readXxHash32Word(cursor + 4))
            v3     = xxHash32Round(v3, readXxHash32Word(cursor + 8))
            v4     = xxHash32Round(v4, readXxHash32Word(cursor + 12))
            cursor += 16
        }

        result = Swag.rol(v1, 1) + Swag.rol(v2, 7) + Swag.rol(v3, 12) + Swag.rol(v4, 18)
    }
    else
    {
        result = seed + XxHash32Prime5
    }

    result += cast(u32, length)
    while end - cursor >= 4
    {
        result = Swag.rol(result + readXxHash32Word(cursor) * XxHash32Prime3, 17) * XxHash32Prime4
        cursor += 4
    }

    while cursor < end
    {
        result = Swag.rol(result + cast(u32, cursor[0]) * XxHash32Prime5, 11) * XxHash32Prime1
        cursor += 1
    }

    result ^= result >> 15
    result *= XxHash32Prime2
    result ^= result >> 13
    result *= XxHash32Prime3
    result ^= result >> 16
    return result
}
