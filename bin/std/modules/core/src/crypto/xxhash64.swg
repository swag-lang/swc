#global #[Swag.Proven(.BoundCheck)]
#global namespace Hash

using Swag

private
{
    const XxHash64Prime1 = 0x9E37_79B1_85EB_CA87_u64
    const XxHash64Prime2 = 0xC2B2_AE3D_27D4_EB4F_u64
    const XxHash64Prime3 = 0x1656_67B1_9E37_79F9_u64
    const XxHash64Prime4 = 0x85EB_CA77_C2B2_AE63_u64
    const XxHash64Prime5 = 0x27D4_EB2F_1656_67C5_u64

    #[Inline, Safety(.Overflow, false)]
    func xxHash64Round(accumulator, input: u64)->u64
    {
        return Swag.rol(accumulator + input * XxHash64Prime2, 31) * XxHash64Prime1
    }

    #[Inline, Safety(.Overflow, false)]
    func xxHash64Merge(accumulator, value: u64)->u64
    {
        return (accumulator ^ xxHash64Round(0, value)) * XxHash64Prime1 + XxHash64Prime4
    }

    #[Inline, Safety(.Overflow, false)]
    func readXxHash64Word(bytes: [*] const u8)->u64
    {
        var value: u64
        Memory.copy(cast([*] void, ref value), cast([*] const void, bytes), #sizeof(value))
        return Math.littleEndianToNative(value)
    }

    #[Inline, Safety(.Overflow, false)]
    func readXxHash64Dword(bytes: [*] const u8)->u32
    {
        var value: u32
        Memory.copy(cast([*] void, ref value), cast([*] const void, bytes), #sizeof(value))
        return Math.littleEndianToNative(value)
    }
}

// Computes the standard XXH64 hash of `buffer` with the optional seed.
//
// Empty input is valid, and `seed` defaults to zero. This non-cryptographic hash is useful when
// callers need XXH64-compatible values; [[Core.Hash.hash64]] and [[Core.Hash.xxHash32]] are distinct
// hash functions with different output values and behavior.
#[ConstExpr, Safety(.Overflow, false)]
public func xxHash64(buffer: [..] const u8, seed: u64 = 0)->u64
{
    let length = buffer.count
    let end    = buffer.buffer + length
    var cursor = buffer.buffer
    var result: u64

    if length >= 32
    {
        var v1 = seed + XxHash64Prime1 + XxHash64Prime2
        var v2 = seed + XxHash64Prime2
        var v3 = seed
        var v4 = seed - XxHash64Prime1

        while end - cursor >= 32
        {
            v1     = xxHash64Round(v1, readXxHash64Word(cursor))
            v2     = xxHash64Round(v2, readXxHash64Word(cursor + 8))
            v3     = xxHash64Round(v3, readXxHash64Word(cursor + 16))
            v4     = xxHash64Round(v4, readXxHash64Word(cursor + 24))
            cursor += 32
        }

        result = Swag.rol(v1, 1) + Swag.rol(v2, 7) + Swag.rol(v3, 12) + Swag.rol(v4, 18)
        result = xxHash64Merge(result, v1)
        result = xxHash64Merge(result, v2)
        result = xxHash64Merge(result, v3)
        result = xxHash64Merge(result, v4)
    }
    else
    {
        result = seed + XxHash64Prime5
    }

    result += length
    while end - cursor >= 8
    {
        let lane = xxHash64Round(0, readXxHash64Word(cursor))
        result = Swag.rol(result ^ lane, 27) * XxHash64Prime1 + XxHash64Prime4
        cursor += 8
    }

    if end - cursor >= 4
    {
        let lane = cast(u64, readXxHash64Dword(cursor)) * XxHash64Prime1
        result = Swag.rol(result ^ lane, 23) * XxHash64Prime2 + XxHash64Prime3
        cursor += 4
    }

    while cursor < end
    {
        result = Swag.rol(result ^ (cast(u64, cursor[0]) * XxHash64Prime5), 11) * XxHash64Prime1
        cursor += 1
    }

    result ^= result >> 33
    result *= XxHash64Prime2
    result ^= result >> 29
    result *= XxHash64Prime3
    result ^= result >> 32
    return result
}
