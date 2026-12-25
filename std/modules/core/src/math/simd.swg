#global export
#global namespace Math

using Swag

// Provides packed 128-bit vector operations over the `#simd [N] T` types.
//
// The aliases name every legal 16-byte vector shape and the shorter ones, lane type by lane count, and the
// functions give the packed hardware intrinsics their product spelling: memory transfers,
// saturating arithmetic, narrowing and widening, byte shuffles, and mask handling. Every
// operation maps directly to packed backend operations. Gather uses the AVX2 instruction
// provided by the supported x86-64-v3 baseline.
//
// The rest of the vector vocabulary needs no function at all. Comparisons and the
// arithmetic, bitwise and shift operators are part of the language and compute per lane,
// and a scalar operand of an operator broadcasts over the other side's lanes. A `cast`
// reshapes 16 bytes — an array of the exact shape into a vector and back — while
// `cast #bit` reinterprets one vector shape as another. The element-wise forms of
// [[Math.min]], [[Math.max]], [[Math.abs]], [[Math.sqrt]], [[Math.mulAdd]], [[Math.fma]],
// [[Math.floor]], [[Math.ceil]] and [[Math.trunc]] accept the vector types directly, and so do the bit
// operations [[Math.rol]], [[Math.ror]], [[Math.countOnes]], [[Math.leadingZeros]],
// [[Math.trailingZeros]], [[Math.byteSwap]] and [[Math.reverse]].
namespace Simd
{
    alias U8x16 = #simd [16] u8     // Sixteen unsigned 8-bit lanes.
    alias S8x16 = #simd [16] s8     // Sixteen signed 8-bit lanes.
    alias U16x8 = #simd [8] u16     // Eight unsigned 16-bit lanes.
    alias S16x8 = #simd [8] s16     // Eight signed 16-bit lanes.
    alias U32x4 = #simd [4] u32     // Four unsigned 32-bit lanes.
    alias S32x4 = #simd [4] s32     // Four signed 32-bit lanes.
    alias U64x2 = #simd [2] u64     // Two unsigned 64-bit lanes.
    alias S64x2 = #simd [2] s64     // Two signed 64-bit lanes.
    alias F32x4 = #simd [4] f32     // Four 32-bit float lanes.
    alias F64x2 = #simd [2] f64     // Two 64-bit float lanes.

    alias U32x2 = #simd [2] u32     // Two unsigned 32-bit lanes, in 8 bytes.
    alias U32x3 = #simd [3] u32     // Three unsigned 32-bit lanes, in 12 bytes.
    alias S32x2 = #simd [2] s32     // Two signed 32-bit lanes, in 8 bytes.
    alias S32x3 = #simd [3] s32     // Three signed 32-bit lanes, in 12 bytes.
    alias F32x2 = #simd [2] f32     // Two 32-bit float lanes, in 8 bytes, as in [[Math.Vector2]].
    alias F32x3 = #simd [3] f32     // Three 32-bit float lanes, in 12 bytes, as in [[Math.Vector3]].

    #[Inline]
    {
        // Fills every lane with one scalar.
        //
        // The lane type names the vector, so a `u8` fills sixteen lanes and an `f64` fills
        // two. A vector is never built by conversion: `cast` reshapes 16 bytes, and this
        // copies one value across them.
        func splat(value: u8)->U8x16  => Swag.vecSplat(value)
        func splat(value: s8)->S8x16  => Swag.vecSplat(value)
        func splat(value: u16)->U16x8 => Swag.vecSplat(value)
        func splat(value: s16)->S16x8 => Swag.vecSplat(value)
        func splat(value: u32)->U32x4 => Swag.vecSplat(value)
        func splat(value: s32)->S32x4 => Swag.vecSplat(value)
        func splat(value: u64)->U64x2 => Swag.vecSplat(value)
        func splat(value: s64)->S64x2 => Swag.vecSplat(value)
        func splat(value: f32)->F32x4 => Swag.vecSplat(value)
        func splat(value: f64)->F64x2 => Swag.vecSplat(value)

        // Reads one vector from memory; the pointer needs no particular alignment.
        //
        // The lane type of the pointer selects the vector shape, so a byte pointer
        // reads a [[Simd.U8x16]], a `s16` pointer a [[Simd.S16x8]], and so on.
        func load(source: [*] const u8)->U8x16  => cast([*] const U8x16, source)[0]
        func load(source: [*] const s8)->S8x16  => cast([*] const S8x16, source)[0]
        func load(source: [*] const u16)->U16x8 => cast([*] const U16x8, source)[0]
        func load(source: [*] const s16)->S16x8 => cast([*] const S16x8, source)[0]
        func load(source: [*] const u32)->U32x4 => cast([*] const U32x4, source)[0]
        func load(source: [*] const s32)->S32x4 => cast([*] const S32x4, source)[0]
        func load(source: [*] const u64)->U64x2 => cast([*] const U64x2, source)[0]
        func load(source: [*] const s64)->S64x2 => cast([*] const S64x2, source)[0]
        func load(source: [*] const f32)->F32x4 => cast([*] const F32x4, source)[0]
        func load(source: [*] const f64)->F64x2 => cast([*] const F64x2, source)[0]

        // Writes one vector to memory; the pointer needs no particular alignment.
        func store(destination: [*] u8, value: U8x16) { cast([*] U8x16, destination)[0] = value; }
        func store(destination: [*] s8, value: S8x16) { cast([*] S8x16, destination)[0] = value; }
        func store(destination: [*] u16, value: U16x8) { cast([*] U16x8, destination)[0] = value; }
        func store(destination: [*] s16, value: S16x8) { cast([*] S16x8, destination)[0] = value; }
        func store(destination: [*] u32, value: U32x4) { cast([*] U32x4, destination)[0] = value; }
        func store(destination: [*] s32, value: S32x4) { cast([*] S32x4, destination)[0] = value; }
        func store(destination: [*] u64, value: U64x2) { cast([*] U64x2, destination)[0] = value; }
        func store(destination: [*] s64, value: S64x2) { cast([*] S64x2, destination)[0] = value; }
        func store(destination: [*] f32, value: F32x4) { cast([*] F32x4, destination)[0] = value; }
        func store(destination: [*] f64, value: F64x2) { cast([*] F64x2, destination)[0] = value; }

        // Writes the low eight bytes of a byte vector to memory, as one 64-bit move.
        func storeLow8(destination: [*] u8, value: U8x16)
        {
            cast([*] u64, destination)[0] = cast #bit(U64x2, value)[0]
        }

        // Writes the low four bytes of a byte vector to memory, as one 32-bit move.
        func storeLow4(destination: [*] u8, value: U8x16)
        {
            cast([*] u32, destination)[0] = cast #bit(U32x4, value)[0]
        }

        // Adds per lane with saturation: results clamp to the lane range instead of wrapping.
        func addSaturating(x, y: U8x16)->U8x16 => Swag.vecSatAdd(x, y)
        func addSaturating(x, y: S8x16)->S8x16 => Swag.vecSatAdd(x, y)
        func addSaturating(x, y: U16x8)->U16x8 => Swag.vecSatAdd(x, y)
        func addSaturating(x, y: S16x8)->S16x8 => Swag.vecSatAdd(x, y)

        // Subtracts per lane with saturation: results clamp to the lane range instead of wrapping.
        func subSaturating(x, y: U8x16)->U8x16 => Swag.vecSatSub(x, y)
        func subSaturating(x, y: S8x16)->S8x16 => Swag.vecSatSub(x, y)
        func subSaturating(x, y: U16x8)->U16x8 => Swag.vecSatSub(x, y)
        func subSaturating(x, y: S16x8)->S16x8 => Swag.vecSatSub(x, y)

        // Averages per lane with upward rounding: `(x + y + 1) >> 1` without intermediate overflow.
        func average(x, y: U8x16)->U8x16 => Swag.vecAvgRound(x, y)
        func average(x, y: U16x8)->U16x8 => Swag.vecAvgRound(x, y)

        // Multiplies 16-bit lanes pairwise and adds each pair of adjacent products into a 32-bit lane.
        func mulAddPairs(x, y: S16x8)->S32x4 => Swag.vecMulAddPairs(x, y)

        // Returns the high half of every lane product, the bits above the lane width that `*` drops.
        //
        // With the low half from `*`, the two are the whole product, and
        // [[Core.Math.Simd.mulWidenLow]] puts them back together.
        func mulHigh(x, y: U8x16)->U8x16 => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: S8x16)->S8x16 => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: U16x8)->U16x8 => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: S16x8)->S16x8 => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: U32x4)->U32x4 => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: S32x4)->S32x4 => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: U64x2)->U64x2 => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: S64x2)->S64x2 => Swag.vecMulHigh(x, y)

        // Returns the exact products of the low half of the lanes, in lanes twice as wide.
        //
        // Nothing is lost: the low and high halves of each product interleave back
        // into the double-width lane they belong to.
        func mulWidenLow(x, y: U8x16)->U16x8 => cast #bit (U16x8, Swag.vecInterleaveLo(x * y, Swag.vecMulHigh(x, y)))

        func mulWidenLow(x, y: S8x16)->S16x8
        {
            let low  = cast #bit(U8x16, (x * y))
            let high = cast #bit(U8x16, Swag.vecMulHigh(x, y))
            return cast #bit(S16x8, Swag.vecInterleaveLo(low, high))
        }

        func mulWidenLow(x, y: U16x8)->U32x4 => cast #bit (U32x4, Swag.vecInterleaveLo(x * y, Swag.vecMulHigh(x, y)))

        func mulWidenLow(x, y: S16x8)->S32x4
        {
            let low  = cast #bit(U16x8, (x * y))
            let high = cast #bit(U16x8, Swag.vecMulHigh(x, y))
            return cast #bit(S32x4, Swag.vecInterleaveLo(low, high))
        }

        func mulWidenLow(x, y: U32x4)->U64x2 => cast #bit (U64x2, Swag.vecInterleaveLo(x * y, Swag.vecMulHigh(x, y)))

        func mulWidenLow(x, y: S32x4)->S64x2
        {
            let low  = cast #bit(U32x4, (x * y))
            let high = cast #bit(U32x4, Swag.vecMulHigh(x, y))
            return cast #bit(S64x2, Swag.vecInterleaveLo(low, high))
        }

        // Returns the exact products of the high half of the lanes, in lanes twice as wide.
        func mulWidenHigh(x, y: U8x16)->U16x8 => cast #bit (U16x8, Swag.vecInterleaveHi(x * y, Swag.vecMulHigh(x, y)))

        func mulWidenHigh(x, y: S8x16)->S16x8
        {
            let low  = cast #bit(U8x16, (x * y))
            let high = cast #bit(U8x16, Swag.vecMulHigh(x, y))
            return cast #bit(S16x8, Swag.vecInterleaveHi(low, high))
        }

        func mulWidenHigh(x, y: U16x8)->U32x4 => cast #bit (U32x4, Swag.vecInterleaveHi(x * y, Swag.vecMulHigh(x, y)))

        func mulWidenHigh(x, y: S16x8)->S32x4
        {
            let low  = cast #bit(U16x8, (x * y))
            let high = cast #bit(U16x8, Swag.vecMulHigh(x, y))
            return cast #bit(S32x4, Swag.vecInterleaveHi(low, high))
        }

        func mulWidenHigh(x, y: U32x4)->U64x2 => cast #bit (U64x2, Swag.vecInterleaveHi(x * y, Swag.vecMulHigh(x, y)))

        func mulWidenHigh(x, y: S32x4)->S64x2
        {
            let low  = cast #bit(U32x4, (x * y))
            let high = cast #bit(U32x4, Swag.vecMulHigh(x, y))
            return cast #bit(S64x2, Swag.vecInterleaveHi(low, high))
        }

        // Adds every lane into one scalar, with wrapping arithmetic for integers.
        //
        // Adjacent lanes combine first and their results after, so the order is a
        // balanced tree over the lane index. That order is what a float sum observes.
        func sum(value: U8x16)->u8  => Swag.vecReduceAdd(value)
        func sum(value: S8x16)->s8  => Swag.vecReduceAdd(value)
        func sum(value: U16x8)->u16 => Swag.vecReduceAdd(value)
        func sum(value: S16x8)->s16 => Swag.vecReduceAdd(value)
        func sum(value: U32x4)->u32 => Swag.vecReduceAdd(value)
        func sum(value: S32x4)->s32 => Swag.vecReduceAdd(value)
        func sum(value: U64x2)->u64 => Swag.vecReduceAdd(value)
        func sum(value: S64x2)->s64 => Swag.vecReduceAdd(value)
        func sum(value: F32x4)->f32 => Swag.vecReduceAdd(value)
        func sum(value: F64x2)->f64 => Swag.vecReduceAdd(value)

        // Returns the smallest lane.
        //
        // Float lanes follow the element-wise [[Math.min]], which answers its second
        // operand when either side is a NaN, so a NaN does not propagate.
        func minimum(value: U8x16)->u8  => Swag.vecReduceMin(value)
        func minimum(value: S8x16)->s8  => Swag.vecReduceMin(value)
        func minimum(value: U16x8)->u16 => Swag.vecReduceMin(value)
        func minimum(value: S16x8)->s16 => Swag.vecReduceMin(value)
        func minimum(value: U32x4)->u32 => Swag.vecReduceMin(value)
        func minimum(value: S32x4)->s32 => Swag.vecReduceMin(value)
        func minimum(value: U64x2)->u64 => Swag.vecReduceMin(value)
        func minimum(value: S64x2)->s64 => Swag.vecReduceMin(value)
        func minimum(value: F32x4)->f32 => Swag.vecReduceMin(value)
        func minimum(value: F64x2)->f64 => Swag.vecReduceMin(value)

        // Returns the largest lane, with the NaN behavior of [[Core.Math.Simd.minimum]].
        func maximum(value: U8x16)->u8  => Swag.vecReduceMax(value)
        func maximum(value: S8x16)->s8  => Swag.vecReduceMax(value)
        func maximum(value: U16x8)->u16 => Swag.vecReduceMax(value)
        func maximum(value: S16x8)->s16 => Swag.vecReduceMax(value)
        func maximum(value: U32x4)->u32 => Swag.vecReduceMax(value)
        func maximum(value: S32x4)->s32 => Swag.vecReduceMax(value)
        func maximum(value: U64x2)->u64 => Swag.vecReduceMax(value)
        func maximum(value: S64x2)->s64 => Swag.vecReduceMax(value)
        func maximum(value: F32x4)->f32 => Swag.vecReduceMax(value)
        func maximum(value: F64x2)->f64 => Swag.vecReduceMax(value)

        // Combines every lane with a bitwise and.
        func bitwiseAnd(value: U8x16)->u8  => Swag.vecReduceAnd(value)
        func bitwiseAnd(value: U16x8)->u16 => Swag.vecReduceAnd(value)
        func bitwiseAnd(value: U32x4)->u32 => Swag.vecReduceAnd(value)
        func bitwiseAnd(value: U64x2)->u64 => Swag.vecReduceAnd(value)

        // Combines every lane with a bitwise or.
        func bitwiseOr(value: U8x16)->u8  => Swag.vecReduceOr(value)
        func bitwiseOr(value: U16x8)->u16 => Swag.vecReduceOr(value)
        func bitwiseOr(value: U32x4)->u32 => Swag.vecReduceOr(value)
        func bitwiseOr(value: U64x2)->u64 => Swag.vecReduceOr(value)

        // Combines every lane with a bitwise exclusive or.
        func bitwiseXor(value: U8x16)->u8  => Swag.vecReduceXor(value)
        func bitwiseXor(value: U16x8)->u16 => Swag.vecReduceXor(value)
        func bitwiseXor(value: U32x4)->u32 => Swag.vecReduceXor(value)
        func bitwiseXor(value: U64x2)->u64 => Swag.vecReduceXor(value)

        // Counts the mask lanes that are all-ones.
        func countTrue(value: U8x16)->u32 => Swag.countOnes(Swag.vecMask(value))
        func countTrue(value: U16x8)->u32 => Swag.countOnes(Swag.vecMask(value))
        func countTrue(value: U32x4)->u32 => Swag.countOnes(Swag.vecMask(value))
        func countTrue(value: U64x2)->u32 => Swag.countOnes(Swag.vecMask(value))

        // Sums the absolute differences of the bytes of each half into the low word
        // of the matching 64-bit lane.
        //
        // Signed bytes reach the same instruction by biasing both sides, which leaves
        // the differences unchanged.
        func absoluteDifferences(x, y: U8x16)->U64x2 => Swag.vecSumAbsDiff(x, y)
        func absoluteDifferences(x, y: S8x16)->U64x2 => Swag.vecSumAbsDiff(x, y)

        // Sums the absolute differences of all sixteen bytes.
        func sumAbsoluteDifferences(x, y: U8x16)->u32 => cast(u32, Swag.vecReduceAdd(Swag.vecSumAbsDiff(x, y)))
        func sumAbsoluteDifferences(x, y: S8x16)->u32 => cast(u32, Swag.vecReduceAdd(Swag.vecSumAbsDiff(x, y)))

        // Multiplies unsigned and signed bytes pairwise and adds each pair of adjacent
        // products into a 16-bit lane, saturating the sum.
        func mulAddPairs(x: U8x16, y: S8x16)->S16x8 => Swag.vecMulAddPairsSat(x, y)

        // Sums every lane into a wider accumulator, which no lane width can overflow.
        func sumWide(value: U8x16)->u32 => cast(u32, Swag.vecReduceAdd(Swag.vecSumAbsDiff(value, Swag.vecSplat(0_u8))))
        func sumWide(value: S8x16)->s32 => sumWide(Swag.vecWidenLo(value) + Swag.vecWidenHi(value))
        func sumWide(value: S16x8)->s32 => Swag.vecReduceAdd(Swag.vecMulAddPairs(value, Swag.vecSplat(1_s16)))
        func sumWide(value: U16x8)->u32 => Swag.vecReduceAdd(Swag.vecWidenLo(value) + Swag.vecWidenHi(value))
        func sumWide(value: U32x4)->u64 => Swag.vecReduceAdd(Swag.vecWidenLo(value) + Swag.vecWidenHi(value))
        func sumWide(value: S32x4)->s64 => Swag.vecReduceAdd(Swag.vecWidenLo(value) + Swag.vecWidenHi(value))

        // Converts float lanes to signed 32-bit integers by truncating toward zero.
        //
        // A NaN or a value outside the `s32` range becomes `s32.Min`.
        func truncateToS32(value: F32x4)->S32x4 => Swag.vecTruncToS32(value)

        // Reads four signed 32-bit values through four unsigned indices.
        //
        // Result lane `i` is `base[indices[i]]`. The caller owns the bounds contract:
        // every index must be at most `s32.Max` and designate a readable element of
        // `base`. The supported x86-64-v3 baseline uses an AVX2 hardware gather.
        func gather(base: [*] const s32, indices: U32x4)->S32x4 => Swag.vecGather(base, indices)

        // Narrows two vectors into one with unsigned saturation.
        //
        // The lanes of `low` land in the low half of the result and the lanes of `high` in
        // the high half, each clamped to the destination range.
        func packUnsigned(low, high: S16x8)->U8x16 => Swag.vecNarrowSatU(low, high)
        func packUnsigned(low, high: S32x4)->U16x8 => Swag.vecNarrowSatU(low, high)

        // Narrows two vectors into one with signed saturation.
        //
        // The lanes of `low` land in the low half of the result and the lanes of `high` in
        // the high half, each clamped to the destination range.
        func packSigned(low, high: S16x8)->S8x16 => Swag.vecNarrowSatS(low, high)
        func packSigned(low, high: S32x4)->S16x8 => Swag.vecNarrowSatS(low, high)

        // Alternates lanes from the low halves of two vectors.
        //
        // The result is `x[0], y[0], x[1], y[1], ...` and discards both high halves.
        func interleaveLow(x, y: U8x16)->U8x16 => Swag.vecInterleaveLo(x, y)
        func interleaveLow(x, y: U16x8)->U16x8 => Swag.vecInterleaveLo(x, y)
        func interleaveLow(x, y: U32x4)->U32x4 => Swag.vecInterleaveLo(x, y)
        func interleaveLow(x, y: U64x2)->U64x2 => Swag.vecInterleaveLo(x, y)

        // Alternates lanes from the high halves of two vectors.
        //
        // The result starts at the midpoint of each input and alternates in the same order
        // as [[Core.Math.Simd.interleaveLow]].
        func interleaveHigh(x, y: U8x16)->U8x16 => Swag.vecInterleaveHi(x, y)
        func interleaveHigh(x, y: U16x8)->U16x8 => Swag.vecInterleaveHi(x, y)
        func interleaveHigh(x, y: U32x4)->U32x4 => Swag.vecInterleaveHi(x, y)
        func interleaveHigh(x, y: U64x2)->U64x2 => Swag.vecInterleaveHi(x, y)

        // Extends the low half of the lanes to double width.
        //
        // Unsigned lanes are zero-extended, and signed lanes are sign-extended.
        func widenLow(value: U8x16)->U16x8 => Swag.vecWidenLo(value)
        func widenLow(value: S8x16)->S16x8 => Swag.vecWidenLo(value)
        func widenLow(value: U16x8)->U32x4 => Swag.vecWidenLo(value)
        func widenLow(value: S16x8)->S32x4 => Swag.vecWidenLo(value)
        func widenLow(value: U32x4)->U64x2 => Swag.vecWidenLo(value)
        func widenLow(value: S32x4)->S64x2 => Swag.vecWidenLo(value)

        // Extends the high half of the lanes to double width.
        //
        // Unsigned lanes are zero-extended, and signed lanes are sign-extended.
        func widenHigh(value: U8x16)->U16x8 => Swag.vecWidenHi(value)
        func widenHigh(value: S8x16)->S16x8 => Swag.vecWidenHi(value)
        func widenHigh(value: U16x8)->U32x4 => Swag.vecWidenHi(value)
        func widenHigh(value: S16x8)->S32x4 => Swag.vecWidenHi(value)
        func widenHigh(value: U32x4)->U64x2 => Swag.vecWidenHi(value)
        func widenHigh(value: S32x4)->S64x2 => Swag.vecWidenHi(value)

        // Permutes bytes through a dynamic table.
        //
        // Every result byte picks the source byte named by the low four bits of the matching
        // table byte, or zero when the table byte's high bit is set.
        func shuffle(value, table: U8x16)->U8x16 => Swag.vecPermute(value, table)

        // Permutes lanes: result lane `i` takes the lane its `pattern` lane names.
        //
        // The index is reduced modulo the lane count, so no pattern is out of range.
        // A pattern known at compile time selects an immediate form where the target
        // has one; one built at run time goes through the dynamic byte permute.
        // [[Core.Math.Simd.shuffle]] is the byte-level form of the same idea.
        func permute(value, pattern: U8x16)->U8x16        => Swag.vecShuffle(value, pattern)
        func permute(value: S8x16, pattern: U8x16)->S8x16 => Swag.vecShuffle(value, pattern)
        func permute(value, pattern: U16x8)->U16x8        => Swag.vecShuffle(value, pattern)
        func permute(value: S16x8, pattern: U16x8)->S16x8 => Swag.vecShuffle(value, pattern)
        func permute(value, pattern: U32x4)->U32x4        => Swag.vecShuffle(value, pattern)
        func permute(value: S32x4, pattern: U32x4)->S32x4 => Swag.vecShuffle(value, pattern)
        func permute(value, pattern: U64x2)->U64x2        => Swag.vecShuffle(value, pattern)
        func permute(value: S64x2, pattern: U64x2)->S64x2 => Swag.vecShuffle(value, pattern)
        func permute(value: F32x4, pattern: U32x4)->F32x4 => Swag.vecShuffle(value, pattern)
        func permute(value: F64x2, pattern: U64x2)->F64x2 => Swag.vecShuffle(value, pattern)

        // Permutes lanes from two vectors.
        //
        // An index below the lane count reads `x`; otherwise it reads `y` at the index
        // minus the lane count.
        func permute2(x, y, pattern: U8x16)->U8x16        => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y: S8x16, pattern: U8x16)->S8x16 => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y, pattern: U16x8)->U16x8        => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y: S16x8, pattern: U16x8)->S16x8 => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y, pattern: U32x4)->U32x4        => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y: S32x4, pattern: U32x4)->S32x4 => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y, pattern: U64x2)->U64x2        => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y: S64x2, pattern: U64x2)->S64x2 => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y: F32x4, pattern: U32x4)->F32x4 => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y: F64x2, pattern: U64x2)->F64x2 => Swag.vecShuffle2(x, y, pattern)

        // Takes sixteen bytes of the concatenation of `low` and `high`, starting at
        // byte `count` of it.
        //
        // A byte past the thirty-two is zero, so a count of 32 or more answers zero.
        func align(low, high: U8x16, count: u8)->U8x16 => Swag.vecAlign(low, high, count)
        func align(low, high: U16x8, count: u8)->U16x8 => Swag.vecAlign(low, high, count)
        func align(low, high: U32x4, count: u8)->U32x4 => Swag.vecAlign(low, high, count)
        func align(low, high: U64x2, count: u8)->U64x2 => Swag.vecAlign(low, high, count)
        func align(low, high: F32x4, count: u8)->F32x4 => Swag.vecAlign(low, high, count)

        // Collects the even lanes of `x` then those of `y`, undoing one interleave.
        func deinterleaveEven(x, y: U8x16)->U8x16 => Swag.vecShuffle2(x, y, cast(U8x16, [0_u8, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 30]))
        func deinterleaveEven(x, y: U16x8)->U16x8 => Swag.vecShuffle2(x, y, cast(U16x8, [0_u16, 2, 4, 6, 8, 10, 12, 14]))
        func deinterleaveEven(x, y: U32x4)->U32x4 => Swag.vecShuffle2(x, y, cast(U32x4, [0_u32, 2, 4, 6]))

        // Collects the odd lanes of `x` then those of `y`.
        func deinterleaveOdd(x, y: U8x16)->U8x16 => Swag.vecShuffle2(x, y, cast(U8x16, [1_u8, 3, 5, 7, 9, 11, 13, 15, 17, 19, 21, 23, 25, 27, 29, 31]))
        func deinterleaveOdd(x, y: U16x8)->U16x8 => Swag.vecShuffle2(x, y, cast(U16x8, [1_u16, 3, 5, 7, 9, 11, 13, 15]))
        func deinterleaveOdd(x, y: U32x4)->U32x4 => Swag.vecShuffle2(x, y, cast(U32x4, [1_u32, 3, 5, 7]))

        // Blends two vectors through a mask: lanes of `ifTrue` where the mask lane is
        // all-ones, lanes of `ifFalse` where it is all-zeros.
        //
        // Comparisons produce exactly such masks, in the unsigned geometry of their operands.
        func select(mask, ifTrue, ifFalse: U8x16)->U8x16        => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask: U8x16, ifTrue, ifFalse: S8x16)->S8x16 => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask, ifTrue, ifFalse: U16x8)->U16x8        => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask: U16x8, ifTrue, ifFalse: S16x8)->S16x8 => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask, ifTrue, ifFalse: U32x4)->U32x4        => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask: U32x4, ifTrue, ifFalse: S32x4)->S32x4 => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask: U32x4, ifTrue, ifFalse: F32x4)->F32x4 => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask, ifTrue, ifFalse: U64x2)->U64x2        => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask: U64x2, ifTrue, ifFalse: S64x2)->S64x2 => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask: U64x2, ifTrue, ifFalse: F64x2)->F64x2 => Swag.vecSelect(mask, ifTrue, ifFalse)

        // Multiplies the low lanes of `x` and `y` without carries, into a full 128-bit product.
        //
        // In every `clmul` form, the suffix names the lane taken from `x`, then the one taken from
        // `y`. Carry-less multiplication is the primitive CRC folding is made of.
        func clmulLowLow(x, y: U64x2)->U64x2 => Swag.vecCarrylessMul(x, y, 0x00)

        // Multiplies the high lane of `x` by the low lane of `y` without carries, into a full 128-bit product.
        func clmulHighLow(x, y: U64x2)->U64x2 => Swag.vecCarrylessMul(x, y, 0x01)

        // Multiplies the low lane of `x` by the high lane of `y` without carries, into a full 128-bit product.
        func clmulLowHigh(x, y: U64x2)->U64x2 => Swag.vecCarrylessMul(x, y, 0x10)

        // Multiplies the high lanes of `x` and `y` without carries, into a full 128-bit product.
        func clmulHighHigh(x, y: U64x2)->U64x2 => Swag.vecCarrylessMul(x, y, 0x11)

        // Gathers the lane sign bits into the low bits of an integer, lane zero in bit zero.
        //
        // On a comparison mask this is one bit per lane, set where the compare held.
        func bitmask(value: U8x16)->u32 => Swag.vecMask(value)
        func bitmask(value: U16x8)->u32 => Swag.vecMask(value)
        func bitmask(value: U32x4)->u32 => Swag.vecMask(value)
        func bitmask(value: U64x2)->u32 => Swag.vecMask(value)

        // Reports whether any mask lane is all-ones.
        func anyTrue(value: U8x16)->bool => Swag.vecAny(value)
        func anyTrue(value: U16x8)->bool => Swag.vecAny(value)
        func anyTrue(value: U32x4)->bool => Swag.vecAny(value)
        func anyTrue(value: U64x2)->bool => Swag.vecAny(value)

        // Reports whether every mask lane is all-ones.
        func allTrue(value: U8x16)->bool => Swag.vecAll(value)
        func allTrue(value: U16x8)->bool => Swag.vecAll(value)
        func allTrue(value: U32x4)->bool => Swag.vecAll(value)
        func allTrue(value: U64x2)->bool => Swag.vecAll(value)
    }

    // Transposes four rows of four 32-bit lanes in place, through the interleave
    // tree and nothing else: no lane is read or written on its own.
    //
    // The rows are taken in place because an array crosses a call boundary through
    // memory: a form returning a new array would copy the block twice around the
    // eight instructions that do the work.
    #[Inline]
    func transpose4x4(rows: *[4] U32x4)
    {
        // Adjacent rows first, which pairs the lanes.
        let low0  = Swag.vecInterleaveLo((deref rows)[0], (deref rows)[1])
        let low1  = Swag.vecInterleaveLo((deref rows)[2], (deref rows)[3])
        let high0 = Swag.vecInterleaveHi((deref rows)[0], (deref rows)[1])
        let high1 = Swag.vecInterleaveHi((deref rows)[2], (deref rows)[3])

        // Then the same in 64-bit halves, which finishes the transposition.
        let pair0 = cast #bit (U64x2, low0)
        let pair1 = cast #bit (U64x2, low1)
        let pair2 = cast #bit (U64x2, high0)
        let pair3 = cast #bit (U64x2, high1)

        (deref rows)[0] = cast #bit (U32x4, Swag.vecInterleaveLo(pair0, pair1))
        (deref rows)[1] = cast #bit (U32x4, Swag.vecInterleaveHi(pair0, pair1))
        (deref rows)[2] = cast #bit (U32x4, Swag.vecInterleaveLo(pair2, pair3))
        (deref rows)[3] = cast #bit (U32x4, Swag.vecInterleaveHi(pair2, pair3))
    }

    // Transposes eight rows of eight 16-bit lanes in place, through three
    // interleave rounds and nothing else.
    //
    // The rounds are written out rather than looped: an indexed local array would
    // put every intermediate back in memory, which is what the interleave tree
    // exists to avoid. [[Core.Math.Simd.transpose4x4]] takes its rows in place for
    // the same reason.
    #[Inline]
    func transpose8x8(rows: *[8] U16x8)
    {
        // Adjacent rows first, which pairs the lanes.
        let word0 = Swag.vecInterleaveLo((deref rows)[0], (deref rows)[1])
        let word1 = Swag.vecInterleaveLo((deref rows)[2], (deref rows)[3])
        let word2 = Swag.vecInterleaveLo((deref rows)[4], (deref rows)[5])
        let word3 = Swag.vecInterleaveLo((deref rows)[6], (deref rows)[7])
        let word4 = Swag.vecInterleaveHi((deref rows)[0], (deref rows)[1])
        let word5 = Swag.vecInterleaveHi((deref rows)[2], (deref rows)[3])
        let word6 = Swag.vecInterleaveHi((deref rows)[4], (deref rows)[5])
        let word7 = Swag.vecInterleaveHi((deref rows)[6], (deref rows)[7])

        // Then in 32-bit groups, which brings the lanes together four by four.
        let quad0 = Swag.vecInterleaveLo(cast #bit (U32x4, word0), cast #bit (U32x4, word1))
        let quad1 = Swag.vecInterleaveHi(cast #bit (U32x4, word0), cast #bit (U32x4, word1))
        let quad2 = Swag.vecInterleaveLo(cast #bit (U32x4, word2), cast #bit (U32x4, word3))
        let quad3 = Swag.vecInterleaveHi(cast #bit (U32x4, word2), cast #bit (U32x4, word3))
        let quad4 = Swag.vecInterleaveLo(cast #bit (U32x4, word4), cast #bit (U32x4, word5))
        let quad5 = Swag.vecInterleaveHi(cast #bit (U32x4, word4), cast #bit (U32x4, word5))
        let quad6 = Swag.vecInterleaveLo(cast #bit (U32x4, word6), cast #bit (U32x4, word7))
        let quad7 = Swag.vecInterleaveHi(cast #bit (U32x4, word6), cast #bit (U32x4, word7))

        // And a last round in 64-bit halves.
        (deref rows)[0] = cast #bit (U16x8, Swag.vecInterleaveLo(cast #bit (U64x2, quad0), cast #bit (U64x2, quad2)))
        (deref rows)[1] = cast #bit (U16x8, Swag.vecInterleaveHi(cast #bit (U64x2, quad0), cast #bit (U64x2, quad2)))
        (deref rows)[2] = cast #bit (U16x8, Swag.vecInterleaveLo(cast #bit (U64x2, quad1), cast #bit (U64x2, quad3)))
        (deref rows)[3] = cast #bit (U16x8, Swag.vecInterleaveHi(cast #bit (U64x2, quad1), cast #bit (U64x2, quad3)))
        (deref rows)[4] = cast #bit (U16x8, Swag.vecInterleaveLo(cast #bit (U64x2, quad4), cast #bit (U64x2, quad6)))
        (deref rows)[5] = cast #bit (U16x8, Swag.vecInterleaveHi(cast #bit (U64x2, quad4), cast #bit (U64x2, quad6)))
        (deref rows)[6] = cast #bit (U16x8, Swag.vecInterleaveLo(cast #bit (U64x2, quad5), cast #bit (U64x2, quad7)))
        (deref rows)[7] = cast #bit (U16x8, Swag.vecInterleaveHi(cast #bit (U64x2, quad5), cast #bit (U64x2, quad7)))
    }
}

// The element-wise vector forms of the scalar functions of this namespace. [[Math.min]]
// and [[Math.max]] need no dedicated overloads: their generic forms accept the vector
// types directly.
#[Inline]
{
    // Returns the absolute value, per lane.
    func abs(x: Simd.S8x16)->Simd.S8x16 => Swag.abs(x)
    func abs(x: Simd.S16x8)->Simd.S16x8 => Swag.abs(x)
    func abs(x: Simd.S32x4)->Simd.S32x4 => Swag.abs(x)
    func abs(x: Simd.S64x2)->Simd.S64x2 => Swag.abs(x)

    // Returns the absolute value, per lane, by clearing the sign bit.
    //
    // A NaN keeps its payload and a negative zero becomes a positive one.
    func abs(x: Simd.F32x4)->Simd.F32x4 => Swag.abs(x)
    func abs(x: Simd.F64x2)->Simd.F64x2 => Swag.abs(x)

    // Returns the square root, per lane.
    func sqrt(x: Simd.F32x4)->Simd.F32x4 => Swag.sqrt(x)
    func sqrt(x: Simd.F64x2)->Simd.F64x2 => Swag.sqrt(x)

    // Multiplies two values and adds a third, per lane.
    //
    // Each lane rounds its product to the element type before the addition, keeping the
    // two rounding steps even when the build enables floating-point contraction.
    func mulAdd(x, y, z: Simd.F32x4)->Simd.F32x4 => Swag.mulAdd(x, y, z)
    func mulAdd(x, y, z: Simd.F64x2)->Simd.F64x2 => Swag.mulAdd(x, y, z)

    // Multiplies two values and adds a third with one rounding, per lane.
    func fma(x, y, z: Simd.F32x4)->Simd.F32x4 => Swag.fusedMulAdd(x, y, z)
    func fma(x, y, z: Simd.F64x2)->Simd.F64x2 => Swag.fusedMulAdd(x, y, z)

    // Rounds downward to an integer-valued number, per lane.
    func floor(x: Simd.F32x4)->Simd.F32x4 => Swag.floor(x)
    func floor(x: Simd.F64x2)->Simd.F64x2 => Swag.floor(x)

    // Rounds upward to an integer-valued number, per lane.
    func ceil(x: Simd.F32x4)->Simd.F32x4 => Swag.ceil(x)
    func ceil(x: Simd.F64x2)->Simd.F64x2 => Swag.ceil(x)

    // Removes the fractional part, per lane.
    func trunc(x: Simd.F32x4)->Simd.F32x4 => Swag.trunc(x)
    func trunc(x: Simd.F64x2)->Simd.F64x2 => Swag.trunc(x)

    // Rounds each lane to the nearest integer, with halfway cases away from zero.
    func round(x: Simd.F32x4)->Simd.F32x4 => copysign(floor(abs(x) + Swag.vecSplat(0.5_f32)), x)
    func round(x: Simd.F64x2)->Simd.F64x2 => copysign(floor(abs(x) + Swag.vecSplat(0.5_f64)), x)

    // Rotates the bits of every lane left by `y`, taken modulo the lane width.
    func rol(x: Simd.U8x16, y: u8)->Simd.U8x16 => Swag.rol(x, y)
    func rol(x: Simd.U16x8, y: u8)->Simd.U16x8 => Swag.rol(x, y)
    func rol(x: Simd.U32x4, y: u8)->Simd.U32x4 => Swag.rol(x, y)
    func rol(x: Simd.U64x2, y: u8)->Simd.U64x2 => Swag.rol(x, y)

    // Rotates the bits of every lane right by `y`, taken modulo the lane width.
    func ror(x: Simd.U8x16, y: u8)->Simd.U8x16 => Swag.ror(x, y)
    func ror(x: Simd.U16x8, y: u8)->Simd.U16x8 => Swag.ror(x, y)
    func ror(x: Simd.U32x4, y: u8)->Simd.U32x4 => Swag.ror(x, y)
    func ror(x: Simd.U64x2, y: u8)->Simd.U64x2 => Swag.ror(x, y)

    // Returns the number of bits set to one, per lane.
    func countOnes(x: Simd.U8x16)->Simd.U8x16 => Swag.countOnes(x)
    func countOnes(x: Simd.U16x8)->Simd.U16x8 => Swag.countOnes(x)
    func countOnes(x: Simd.U32x4)->Simd.U32x4 => Swag.countOnes(x)
    func countOnes(x: Simd.U64x2)->Simd.U64x2 => Swag.countOnes(x)

    // Returns the number of zero bits above the highest set bit, per lane.
    //
    // An all-zero lane answers the lane width.
    func leadingZeros(x: Simd.U8x16)->Simd.U8x16 => Swag.leadingZeros(x)
    func leadingZeros(x: Simd.U16x8)->Simd.U16x8 => Swag.leadingZeros(x)
    func leadingZeros(x: Simd.U32x4)->Simd.U32x4 => Swag.leadingZeros(x)
    func leadingZeros(x: Simd.U64x2)->Simd.U64x2 => Swag.leadingZeros(x)

    // Returns the number of zero bits below the lowest set bit, per lane.
    //
    // An all-zero lane answers the lane width.
    func trailingZeros(x: Simd.U8x16)->Simd.U8x16 => Swag.trailingZeros(x)
    func trailingZeros(x: Simd.U16x8)->Simd.U16x8 => Swag.trailingZeros(x)
    func trailingZeros(x: Simd.U32x4)->Simd.U32x4 => Swag.trailingZeros(x)
    func trailingZeros(x: Simd.U64x2)->Simd.U64x2 => Swag.trailingZeros(x)

    // Reverses the bytes inside every lane.
    func byteSwap(x: Simd.U16x8)->Simd.U16x8 => Swag.byteSwap(x)
    func byteSwap(x: Simd.U32x4)->Simd.U32x4 => Swag.byteSwap(x)
    func byteSwap(x: Simd.U64x2)->Simd.U64x2 => Swag.byteSwap(x)

    // Returns the magnitude of `x` carrying the sign of `y`, per lane.
    //
    // Only the sign bit moves, so a NaN keeps its payload and a zero takes the
    // sign it is given.
    func copysign(x, y: Simd.F32x4)->Simd.F32x4
    {
        const Magnitude = Swag.vecSplat(0x7FFF_FFFF_u32)
        const Sign      = Swag.vecSplat(0x8000_0000_u32)
        return cast #bit (Simd.F32x4, ((cast #bit (Simd.U32x4, x) & Magnitude) | (cast #bit (Simd.U32x4, y) & Sign)))
    }

    func copysign(x, y: Simd.F64x2)->Simd.F64x2
    {
        const Magnitude = Swag.vecSplat(0x7FFF_FFFF_FFFF_FFFF_u64)
        const Sign      = Swag.vecSplat(0x8000_0000_0000_0000_u64)
        return cast #bit (Simd.F64x2, ((cast #bit (Simd.U64x2, x) & Magnitude) | (cast #bit (Simd.U64x2, y) & Sign)))
    }

    // Returns the sign of every lane.
    //
    // A lane below zero answers -1 and a lane above it 1; zero and a NaN both
    // answer 0.
    func sign(x: Simd.F32x4)->Simd.F32x4
    {
        let zero     = Swag.vecSplat(0_f32)
        let one      = Swag.vecSplat(1_f32)
        let positive = Simd.select(x > zero, one, zero)
        let negative = Simd.select(x < zero, one, zero)
        return positive - negative
    }

    func sign(x: Simd.F64x2)->Simd.F64x2
    {
        let zero     = Swag.vecSplat(0_f64)
        let one      = Swag.vecSplat(1_f64)
        let positive = Simd.select(x > zero, one, zero)
        let negative = Simd.select(x < zero, one, zero)
        return positive - negative
    }

    // Clamps every lane between zero and one.
    func saturate(x: Simd.F32x4)->Simd.F32x4 => clamp(x, Swag.vecSplat(0_f32), Swag.vecSplat(1_f32))
    func saturate(x: Simd.F64x2)->Simd.F64x2 => clamp(x, Swag.vecSplat(0_f64), Swag.vecSplat(1_f64))

    // Interpolates linearly between `x` and `y`, per lane.
    func lerp(x, y, factor: Simd.F32x4)->Simd.F32x4 => x + factor * (y - x)
    func lerp(x, y, factor: Simd.F64x2)->Simd.F64x2 => x + factor * (y - x)

    // Returns the fractional part of each lane, in [0, 1) for finite values.
    func fract(x: Simd.F32x4)->Simd.F32x4 => x - floor(x)
    func fract(x: Simd.F64x2)->Simd.F64x2 => x - floor(x)

    // Interpolates each lane between `b` and `c`, shaped by the outer samples `a` and `d`.
    //
    // A `t` of zero gives `b` and one gives `c`; `a` precedes `b` and `d` follows `c` in the
    // sampled sequence.
    func cubicLerp(a, b, c, d, t: Simd.F32x4)->Simd.F32x4
    {
        let p = (d - c) - (a - b)
        return t * t * t * p + t * t * ((a - b) - p) + t * (c - a) + b
    }

    func cubicLerp(a, b, c, d, t: Simd.F64x2)->Simd.F64x2
    {
        let p = (d - c) - (a - b)
        return t * t * t * p + t * t * ((a - b) - p) + t * (c - a) + b
    }

    // Returns the smooth Hermite easing `3t² - 2t³` per lane; the factor is not clamped.
    func interpHermite(t: Simd.F32x4)->Simd.F32x4 => t * t * (3 - 2 * t)
    func interpHermite(t: Simd.F64x2)->Simd.F64x2 => t * t * (3 - 2 * t)

    // Returns the quintic easing `6t⁵ - 15t⁴ + 10t³` per lane; the factor is not clamped.
    func interpQuintic(t: Simd.F32x4)->Simd.F32x4 => t * t * t * (t * (t * 6 - 15) + 10)
    func interpQuintic(t: Simd.F64x2)->Simd.F64x2 => t * t * t * (t * (t * 6 - 15) + 10)

    // Returns the normalized position of each value between matching endpoints.
    func inverseLerp(start, end, value: Simd.F32x4)->Simd.F32x4 => (value - start) / (end - start)
    func inverseLerp(start, end, value: Simd.F64x2)->Simd.F64x2 => (value - start) / (end - start)

    // Wraps each lane into its matching half-open interval.
    //
    // Every interval must have positive width.
    func wrap(value, minimum, maximum: Simd.F32x4)->Simd.F32x4
    {
        let width = maximum - minimum
        return value - floor((value - minimum) / width) * width
    }

    func wrap(value, minimum, maximum: Simd.F64x2)->Simd.F64x2
    {
        let width = maximum - minimum
        return value - floor((value - minimum) / width) * width
    }

    // Returns the signed shortest turn between matching angles, per lane, in [-π, π).
    func deltaAngle(start, end: Simd.F32x4)->Simd.F32x4
    {
        let pi    = Swag.vecSplat(ConstF32.Pi)
        let twoPi = Swag.vecSplat(ConstF32.TwoPi)
        return wrap(end - start + pi, Swag.vecSplat(0_f32), twoPi) - pi
    }

    func deltaAngle(start, end: Simd.F64x2)->Simd.F64x2
    {
        let pi    = Swag.vecSplat(ConstF64.Pi)
        let twoPi = Swag.vecSplat(ConstF64.TwoPi)
        return wrap(end - start + pi, Swag.vecSplat(0_f64), twoPi) - pi
    }

    // Interpolates angles along their shortest path, per lane, in radians.
    func lerpAngle(start, end, factor: Simd.F32x4)->Simd.F32x4 => start + deltaAngle(start, end) * factor
    func lerpAngle(start, end, factor: Simd.F64x2)->Simd.F64x2 => start + deltaAngle(start, end) * factor

    // Repeats each lane as a triangle wave between zero and its matching positive length.
    func pingPong(value, length: Simd.F32x4)->Simd.F32x4
    {
        let phase = wrap(value, Swag.vecSplat(0_f32), length * 2)
        return length - abs(phase - length)
    }

    func pingPong(value, length: Simd.F64x2)->Simd.F64x2
    {
        let phase = wrap(value, Swag.vecSplat(0_f64), length * 2)
        return length - abs(phase - length)
    }

    // Maps each lane from its source range into its destination range without clamping.
    // Every source endpoint pair must differ.
    func map(value, sourceMinimum, sourceMaximum, destinationMinimum, destinationMaximum: Simd.F32x4)->Simd.F32x4
        => destinationMinimum + inverseLerp(sourceMinimum, sourceMaximum, value) * (destinationMaximum - destinationMinimum)

    func map(value, sourceMinimum, sourceMaximum, destinationMinimum, destinationMaximum: Simd.F64x2)->Simd.F64x2
        => destinationMinimum + inverseLerp(sourceMinimum, sourceMaximum, value) * (destinationMaximum - destinationMinimum)

    // Returns the smooth Hermite step between per-lane edge pairs, clamped to [0, 1]. Edges must differ.
    func smoothstep(edge0, edge1, value: Simd.F32x4)->Simd.F32x4
    {
        let t = saturate((value - edge0) / (edge1 - edge0))
        return interpHermite(t)
    }

    func smoothstep(edge0, edge1, value: Simd.F64x2)->Simd.F64x2
    {
        let t = saturate((value - edge0) / (edge1 - edge0))
        return interpHermite(t)
    }
}
