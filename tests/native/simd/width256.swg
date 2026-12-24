#global private
#global #[Swag.Safety(.Overflow, false)]

alias Quad  = #simd [4] u64
alias Octet = #simd [8] u32
const LowWord:   Quad = [0xFFFF_FFFF, 0xFFFF_FFFF, 0xFFFF_FFFF, 0xFFFF_FFFF]
const Increment: Quad = [11, 19, 47, 97]

#[Swag.NoInline]
func product(a, b: Quad, count: u8)->Quad
{
    return Swag.ror((a & LowWord) * (b & LowWord) + Increment, count)
}

#[Swag.NoInline]
func juggle(source: *const ([4] u64), factor: *const ([4] u64), dest: *[4] u64, count: u8)
{
    let a = cast #bit (Quad, deref source)
    let b = cast #bit (Quad, deref factor)
    deref dest = cast #bit ([4] u64, product(a, b, count) ^ a ^ b)
}

#[Swag.NoInline]
func keepAcrossPair(input: *[4] u64, factor, addend: *const ([4] u64), saved: *[4] u64)
{
    let previous = cast #bit (Quad, deref input) + Increment
    Swag.vecCarrylessMul2XorPair(input, factor, addend, 0, 17)
    deref saved = cast #bit ([4] u64, previous ^ deref cast(*const Quad, input))
}

#[Swag.NoInline]
func keepAcrossQuad(input: *[8] u64, factor, addend: *const ([8] u64), saved: *[4] u64)
{
    let previous = deref cast(*const Quad, input) + Increment
    Swag.vecCarrylessMul2XorQuad(input, factor, addend, 0, 17)
    deref saved = cast #bit ([4] u64, previous ^ deref cast(*const Quad, input))
}

#[Swag.NoInline]
func reorder(value: Quad)->Quad
{
    const Pattern: Octet = [2, 3, 4, 5, 6, 7, 0, 1]
    return cast #bit (Quad, Swag.vecShuffle(cast #bit (Octet, value), Pattern))
}

#test
{
    Swag.require(#sizeof(Quad) == 32)
    var input:  [4] u64 = [0x1_0000_0001, 0xA_1234_5678, 0xD4_EFFE_1328, 0x1234_5678_9ABC_DEF1]
    var factor: [4] u64 = [0x2_0000_0017, 0xB_8765_4321, 0xB2_1ABC_BB44, 0x7ABC_DEFF_FEDC_BA09]
    var actual: [4] u64
    for amount in 256
    {
        juggle(ref input, ref factor, ref actual, cast(u8, amount))
        for lane in 4
        {
            let expected = (input[lane] & 0xFFFF_FFFF) * (factor[lane] & 0xFFFF_FFFF) + Increment[lane]
            Swag.require(actual[lane] == (Swag.ror(expected, cast(u8, amount)) ^ input[lane] ^ factor[lane]))
        }
    }

    let rotated = cast #bit ([4] u64, reorder(cast #bit (Quad, input)))
    for lane in 4
    {
        Swag.require(rotated[lane] == input[(lane + 1) % 4])
    }
}

#test
{
    if Swag.hasCpuFeature(.WideCarrylessMultiply)
    {
        var input:  [4] u64 = [10, 20, 30, 40]
        var factor: [4] u64 = [3, 5, 7, 9]
        var addend: [4] u64 = [13, 17, 23, 29]
        var actual: [4] u64
        keepAcrossPair(ref input, ref factor, ref addend, ref actual)
        Swag.require((actual[0] ^ input[0]) == 21 and (actual[1] ^ input[1]) == 39)
        Swag.require((actual[2] ^ input[2]) == 77 and (actual[3] ^ input[3]) == 137)
        Swag.require(input[0] != 10)
    }

    if Swag.hasCpuFeature(.CarrylessMultiply512)
    {
        var input:  [8] u64 = [10, 20, 30, 40, 50, 60, 70, 80]
        var factor: [8] u64 = [3, 5, 7, 9, 11, 13, 17, 19]
        var addend: [8] u64 = [13, 17, 23, 29, 31, 37, 41, 43]
        var actual: [4] u64
        keepAcrossQuad(ref input, ref factor, ref addend, ref actual)
        Swag.require((actual[0] ^ input[0]) == 21 and (actual[1] ^ input[1]) == 39)
        Swag.require((actual[2] ^ input[2]) == 77 and (actual[3] ^ input[3]) == 137)
        Swag.require(input[0] != 10)
    }
}

alias Half = #simd [4] u32

#[Swag.NoInline]
func accumulateHalves(source: [*] const Octet, dest: [*] Half)
{
    var total = source[0]
    total += source[1]
    let previous = cast #bit([2] Half, total)
    dest[0] = previous[0]
    dest[1] = previous[1]

    total += source[2]
    let current = cast #bit([2] Half, total)
    dest[2] = current[0]
    dest[3] = current[1]
}

#test
{
    var input: [3] Octet = [[5, 11, 17, 29, 101, 103, 109, 113],
                            [1, 2, 3, 4, 10, 20, 30, 40],
                            [100, 200, 300, 400, 5, 7, 9, 11]]
    var actual: [4] Half
    accumulateHalves(input.buffer, actual.buffer)

    const Expected: [4] Half = [[6, 13, 20, 33], [111, 123, 139, 153],
                                [106, 213, 320, 433], [116, 130, 148, 164]]
    for half in 4
    {
        for lane in 4
        {
            Swag.require(actual[half][lane] == Expected[half][lane])
        }
    }
}

#[Swag.NoInline]
func transformBits(source: *const ([2] Half), dest: *[2] Half)
{
    const Mask: Quad = [0x629F6FBED82C07CD, 0xE3E70682C2094CAC, 0x0A5D2F346BAA9455, 0xF728B4FA42485E3A]
    let octet = cast #bit (Octet, deref source)
    let quad  = cast #bit (Quad, octet)
    deref dest = cast #bit ([2] Half, cast #bit (Octet, quad ^ Mask))
}

func alignToOddHalf(bytes: *u8)->*[2] Half
{
    let address = cast(u64, bytes)
    let aligned = (address + 31) & ~31_u64
    return cast(*[2] Half, aligned + 16)
}

#test
{
    var sourceStorage, destStorage: [96] u8
    let source = alignToOddHalf(sourceStorage.buffer)
    let dest   = alignToOddHalf(destStorage.buffer)
    Swag.require((cast(u64, source) & 31) == 16)
    Swag.require((cast(u64, dest) & 31) == 16)

    let typed: [2] Half = [[15, 2539087103, 1432778632, 16711680], [2837523865, 45, 2147483725, 3305111743]]
    deref source = typed
    transformBits(source, dest)
    let octet          = cast #bit (Octet, typed)
    let expected       = cast #bit ([4] u64, octet)
    let found          = cast #bit ([4] u64, cast #bit (Octet, deref dest))
    let masks: [4] u64 = [0x629F6FBED82C07CD, 0xE3E70682C2094CAC, 0x0A5D2F346BAA9455, 0xF728B4FA42485E3A]
    for lane in 4
    {
        Swag.require(found[lane] == (expected[lane] ^ masks[lane]))
    }
}

#[Swag.NoInline]
func shuffled(first, second, pattern: Octet)->Octet
{
    return Swag.vecShuffle2(first, second, pattern)
}

#[Swag.NoInline]
func sumQuads(values: *const ([3] Quad), count: u32)->Quad
{
    var sum: Quad
    let input = cast([*] const Quad, values)
    for i in count
    {
        sum += input[i]
    }
    return sum
}

#[Swag.NoInline]
func applyMask(value: Quad, mask: u64)->Quad
{
    return (~value & mask) | 0x1234_0000_u64
}

#test
{
    var input:    [3] Quad = [[0, 1, 2, 3], [4, 8, 16, 32], [64, 256, 1024, 16384]]
    let sum                = sumQuads(ref input, 3)
    let mask               = 0xF000_0000_0000_0000_u64
    let value              = applyMask(sum, mask)
    let expected: [4] u64  = [68, 265, 1042, 16419]
    for lane in 4
    {
        Swag.require(sum[lane] == expected[lane])
        Swag.require(value[lane] == ((~expected[lane] & mask) | 0x1234_0000))
    }

    let first:   Octet   = [1, 2, 3, 4, 17, 18, 19, 20]
    let second:  Octet   = [33, 34, 35, 36, 65, 66, 67, 68]
    let pattern: Octet   = [22, 2, 35, 15, 31, 11, 51, 102]
    let result           = shuffled(first, second, pattern)
    let lanes:   [8] u32 = [19, 3, 4, 68, 68, 36, 4, 19]
    for lane in 8
    {
        Swag.require(result[lane] == lanes[lane])
    }
}

alias QuadProduct = func(Quad, Quad, u8)->Quad

#[Swag.NoInline]
func callProduct(callback: QuadProduct, value, factor: Quad, count: u8)->Quad
{
    let saved = value ^ Increment
    return callback(value, factor, count) ^ saved
}

#test
{
    let value:  Quad = [0x1_0000_0003, 0x2_0000_0005, 0x3_0000_0007, 0x4_0000_000B]
    let factor: Quad = [0x4_0000_000D, 0x3_0000_0011, 0x2_0000_0013, 0x1_0000_0017]
    let direct       = product(value, factor, 37)
    let indirect     = callProduct(ref product, value, factor, 37)
    for lane in 4
    {
        Swag.require(indirect[lane] == (direct[lane] ^ value[lane] ^ Increment[lane]))
    }
}

const MixedMask: Quad = [0xFFFF_FFFF, 0xFFFF_FFFF, 0x1_FFFF_FFFF, 0x3_FFFF_FFFF]

#[Swag.NoInline]
func multiplyMixedMask(left, right: Quad)->Quad
{
    return (left & MixedMask) * (right & MixedMask)
}

#test
{
    let left:  Quad = [0x1_0000_0003, 0x2_0000_0005, 0x3_0000_0007, 0x4_0000_000B]
    let right: Quad = [0x4_0000_000D, 0x3_0000_0011, 0x1_0000_0013, 0x1_0000_0017]
    let wideProduct = multiplyMixedMask(left, right)
    for lane in 4
    {
        Swag.require(wideProduct[lane] == ((left[lane] & MixedMask[lane]) * (right[lane] & MixedMask[lane])))
    }
}

// Constant two-source patterns that read one source, or keep a source's lanes
// in place, permute only what moves.
#[Swag.NoInline]
func constantShuffles(first, second: Octet)->[6] Octet
{
    var result: #returntype
    result[0] = Swag.vecShuffle2(first, second, cast(Octet, [7, 6, 5, 4, 3, 2, 1, 0]))
    result[1] = Swag.vecShuffle2(first, second, cast(Octet, [9, 8, 11, 10, 13, 12, 15, 14]))
    result[2] = Swag.vecShuffle2(first, second, cast(Octet, [0, 9, 2, 11, 12, 13, 6, 7]))
    result[3] = Swag.vecShuffle2(first, second, cast(Octet, [0, 1, 15, 3, 4, 8, 6, 9]))
    result[4] = Swag.vecShuffle2(first, second, cast(Octet, [8, 9, 10, 11, 12, 13, 14, 15]))
    result[5] = Swag.vecShuffle2(first, second, cast(Octet, [5, 14, 3, 12, 1, 10, 7, 8]))
    return result
}

#test
{
    let first:    Octet      = [1, 2, 3, 4, 5, 6, 7, 8]
    let second:   Octet      = [10, 20, 30, 40, 50, 60, 70, 80]
    let result = constantShuffles(first, second)
    let expected: [6][8] u32 = [
        [8, 7, 6, 5, 4, 3, 2, 1],
        [20, 10, 40, 30, 60, 50, 80, 70],
        [1, 20, 3, 40, 50, 60, 7, 8],
        [1, 2, 80, 4, 5, 10, 7, 20],
        [10, 20, 30, 40, 50, 60, 70, 80],
        [6, 70, 4, 50, 2, 30, 8, 10]]
    for pattern in 6
    {
        for lane in 8
        {
            Swag.require(result[pattern][lane] == expected[pattern][lane])
        }
    }
}
