#global private

// Constant lane reads of register-resident vectors: lane zero of a 32- or
// 64-bit lane is one move out of the vector register, the other lanes slide
// there through a four-lane permute, and an 8- or 16-bit lane slides down by
// bytes and is extended from its own width. A constant lane written into a
// vector local is an insertion into the register. Every access is checked
// against the array view of the same vector.

#[Swag.Optimize(true)]
func readU32Lanes(a, b: u32)->u64
{
    let v = cast(#simd [4] u32, [a, b, a + b, a ^ b])
    let w = v + Swag.vecSplat(1_u32)
    return cast(u64, w[0]) + cast(u64, w[1]) * 3 + cast(u64, w[2]) * 5 + cast(u64, w[3]) * 7
}

#[Swag.Optimize(true)]
func readS64Lanes(a, b: s64)->s64
{
    let v = cast(#simd [2] s64, [a, b])
    let w = v - Swag.vecSplat(2_s64)
    return w[0] * 11 - w[1]
}

#[Swag.Optimize(true)]
func readF32Lanes(a, b: f32)->f32
{
    let v = cast(#simd [4] f32, [a, b, a * b, a - b])
    let w = v * Swag.vecSplat(2.0_f32)
    return w[0] + w[1] * 10 + w[2] * 100 + w[3] * 1000
}

#[Swag.Optimize(true)]
func readF64Lanes(a, b: f64)->f64
{
    let v = cast(#simd [2] f64, [a, b])
    let w = v + Swag.vecSplat(0.5_f64)
    return w[1] * 4 - w[0]
}

#[Swag.Optimize(true)]
func readU8Lanes(seed: u8)->u32
{
    let base: #simd [16] u8 = Swag.vecSplat(seed)
    let v = base + cast(#simd [16] u8, [0_u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
    return cast(u32, v[0]) + cast(u32, v[9]) * 256 + cast(u32, v[15]) * 65536
}

#[Swag.Optimize(true)]
func lowLanesThroughBitcast(bytes: #simd [16] u8)->u64
{
    let low32  = cast #bit(#simd [4] u32, bytes)[0]
    let low64  = cast #bit(#simd [2] u64, bytes)[0]
    let high64 = cast #bit(#simd [2] u64, bytes)[1]
    return cast(u64, low32) + low64 + high64
}

// Signed narrow lanes extend their sign from the lane width, not from the dword they leave in.
#[Swag.Optimize(true)]
func readSignedNarrowLanes(seed: s8)->s64
{
    let bytes: #simd [16] s8 = Swag.vecSplat(seed)
    let words: #simd [8] s16 = Swag.vecSplat(cast(s16, seed) * 300)
    let v                    = bytes - cast(#simd [16] s8, [0_s8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
    let w                    = words + cast(#simd [8] s16, [0_s16, 1, 2, 3, 4, 5, 6, 7])
    return cast(s64, v[0]) + cast(s64, v[7]) * 1000 + cast(s64, v[15]) * 1000000 + cast(s64, w[0]) + cast(s64, w[3]) + cast(s64, w[7])
}

#[Swag.Optimize(true)]
func readU16Lanes(seed: u16)->u64
{
    let base: #simd [8] u16 = Swag.vecSplat(seed)
    let v = base + cast(#simd [8] u16, [0_u16, 1, 2, 3, 4, 5, 6, 7])
    return cast(u64, v[0]) + (cast(u64, v[5]) << 16) + (cast(u64, v[7]) << 32)
}

#[Swag.Optimize(true)]
func writeByteLanes(v: #simd [16] u8, first, last: u8)->#simd [16] u8
{
    var result = v
    result[0]  = first
    result[9]  = 0xAB
    result[15] = last
    return result
}

#[Swag.Optimize(true)]
func writeWordLane(v: #simd [8] u16, value: u16)->#simd [8] u16
{
    var result = v
    result[6] = value
    return result
}

#[Swag.Optimize(true)]
func writeDwordLane(v: #simd [4] u32, value: u32)->#simd [4] u32
{
    var result = v
    result[2] = value
    return result
}

#[Swag.Optimize(true)]
func writeQwordLanes(v: #simd [2] u64, low, high: u64)->#simd [2] u64
{
    var result = v
    result[0] = low
    result[1] = high
    return result
}

#[Swag.Optimize(true)]
func writeLowQwordLane(v: #simd [2] u64, low: u64)->#simd [2] u64
{
    var result = v
    result[0] = low
    return result
}

#[Swag.Optimize(true)]
func writeHighQwordLane(v: #simd [2] u64, high: u64)->#simd [2] u64
{
    var result = v
    result[1] = high
    return result
}

// A dynamic index has no insertion form: the lane goes through the frame.
#[Swag.Optimize(true)]
func writeDynamicLane(v: #simd [4] u32, lane: u64, value: u32)->#simd [4] u32
{
    var result = v
    result[lane] = value
    return result
}

#test
{
    // (a+1) + 3(b+1) + 5(a+b+1) + 7((a^b)+1)
    Swag.require(readU32Lanes(10, 20) == 11 + 63 + 155 + 7 * 31)
    Swag.require(readS64Lanes(100, 7) == 98 * 11 - 5)
    Swag.require(readF32Lanes(1.5, 2.0) == 3.0 + 40.0 + 600.0 - 1000.0)
    Swag.require(readF64Lanes(1.0, 3.0) == 14.0 - 1.5)
    Swag.require(readU8Lanes(3) == 3 + 12 * 256 + 18 * 65536)

    let bytes = cast(#simd [16] u8, [1_u8, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 4])
    Swag.require(lowLanesThroughBitcast(bytes) == 1 + 0x0000_0002_0000_0001 + 0x0400_0000_0000_0003)
}

#test
{
    // -5, -12, -20 as bytes; -1500, -1497, -1493 as words.
    Swag.require(readSignedNarrowLanes(-5) == -5 - 12000 - 20000000 - 1500 - 1497 - 1493)
    Swag.require(readSignedNarrowLanes(100) == 100 + 93000 + 85000000 + 30000 + 30003 + 30007)
    Swag.require(readU16Lanes(0xFFF0) == 0xFFF0 + (0xFFF5 << 16) + (0xFFF7 << 32))
}

#test
{
    let bytes   = cast(#simd [16] u8, [0_u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
    let written = cast([16] u8, writeByteLanes(bytes, 200, 100))
    for i in 16
    {
        let expected = i == 0 ? 200_u8 : i == 9 ? 0xAB_u8 : i == 15 ? 100_u8 : cast(u8, i)
        Swag.require(written[i] == expected)
    }

    let words = cast([8] u16, writeWordLane(cast(#simd [8] u16, [10_u16, 11, 12, 13, 14, 15, 16, 17]), 0xBEEF))
    Swag.require(words == [10, 11, 12, 13, 14, 15, 0xBEEF, 17])

    let pairs = cast(#simd [2] u64, [0x0123456789ABCDEF_u64, 0xFEDCBA9876543210])
    Swag.require(cast([2] u64, writeLowQwordLane(pairs, 0x80000000FFFFFFFF)) == [0x80000000FFFFFFFF, 0xFEDCBA9876543210])
    Swag.require(cast([2] u64, writeHighQwordLane(pairs, 0x80000000FFFFFFFF)) == [0x0123456789ABCDEF, 0x80000000FFFFFFFF])
    Swag.require(cast([2] u64, writeQwordLanes(pairs, 0xFFFFFFFF00000001, 0x1234567887654321)) == [0xFFFFFFFF00000001, 0x1234567887654321])
    Swag.require(cast([2] u64, pairs) == [0x0123456789ABCDEF, 0xFEDCBA9876543210])

    let source = cast(#simd [4] u32, [1_u32, 2, 3, 4])
    Swag.require(cast([4] u32, writeDwordLane(source, 0xDEAD_BEEF)) == [1, 2, 0xDEAD_BEEF, 4])
    Swag.require(cast([4] u32, writeDynamicLane(source, 3, 9)) == [1, 2, 3, 9])
    Swag.require(cast([4] u32, source) == [1, 2, 3, 4])
}

alias WideLanes = #simd [8] s32

#[Swag.NoInline]
func extractComputedWideLane(left, right: WideLanes, index: u32)->s32
{
    return (left + right)[index & 7]
}

#[Swag.NoInline]
func extractBackedWideLane(vector: WideLanes, index: u32)->s32
{
    return vector[index & 7]
}

#[Swag.NoInline]
func readBorrowedWideLane(lane: *const s32)->s32
{
    return deref lane
}

#[Swag.NoInline]
func extractBorrowedWideLane(left, right: WideLanes, index: u32)->s32
{
    return readBorrowedWideLane(ref (left + right)[index & 7])
}

#test
{
    var left:  WideLanes = [1, 2, 3, 4, 5, 6, 7, 8]
    var right: WideLanes = [1, 4, 9, 16, 25, 36, 49, 64]

    const Expected = [2, 6, 12, 20, 30, 42, 56, 72]
    for value, lane in Expected
    {
        let index = cast(u32, lane)
        Swag.require(extractComputedWideLane(left, right, index) == value)
        Swag.require(extractBackedWideLane(left, index) == cast(s32, index + 1))
        Swag.require(extractBorrowedWideLane(left, right, index) == value)
    }
}

alias QwordPair = #simd [2] u64

#[Swag.NoInline]
func buildQwordPair(first, second: u64)->QwordPair
{
    return cast(QwordPair, [first, second])
}

struct TaggedQwordPair
{
    tag:   u64
    words: [2] u64
}

#[Swag.NoInline]
func readTaggedQwordPair(pair: *const TaggedQwordPair)->u64
{
    return pair.tag ^ pair.words[0] ^ pair.words[1]
}

#[Swag.NoInline]
func buildBorrowedQwordPair(first, second: u64)->QwordPair
{
    var pair   = TaggedQwordPair{tag: 0xABCD, words: [first, second]}
    let vector = cast(QwordPair, pair.words)
    return vector ^ Swag.vecSplat(readTaggedQwordPair(ref pair))
}

#[Swag.NoInline]
func readBorrowedSlice(source: *[..] const u64)->u64
{
    let values = deref source
    return values[0] ^ values[1] ^ values.count
}

#[Swag.NoInline]
func packBorrowedSliceStorage(values: [..] const u64)->QwordPair
{
    var tail = values[1 until values.count]
    // The pointer and count are read together before the same slice is borrowed.
    let words  = cast(*[2] u64, cast(*void, ref tail))
    let vector = cast(QwordPair, deref words)
    return vector ^ Swag.vecSplat(readBorrowedSlice(ref tail))
}

#test
{
    const LowWord  = 0x0123_4567_89AB_CDEF_u64
    const HighWord = 0xFEDC_BA98_7654_3210_u64

    let pair = cast([2] u64, buildQwordPair(LowWord, HighWord))
    Swag.require(pair[0] == LowWord)
    Swag.require(pair[1] == HighWord)

    let tagged    = cast([2] u64, buildBorrowedQwordPair(LowWord, HighWord))
    let aggregate = LowWord ^ HighWord ^ 0xABCD
    Swag.require(tagged[0] == (LowWord ^ aggregate))
    Swag.require(tagged[1] == (HighWord ^ aggregate))

    var words: [3] u64 = [0, LowWord, HighWord]
    let view           = words[0 until 3]
    let slice          = cast([2] u64, packBorrowedSliceStorage(view))
    let observed       = LowWord ^ HighWord ^ 2
    Swag.require(slice[0] == (cast(u64, ref view[1]) ^ observed))
    Swag.require(slice[1] == (2 ^ observed))
}
