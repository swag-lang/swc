#global export
#global namespace Math

using Swag

// Provides packed 256-bit vector operations over the 32-byte `#simd [N] T` types.
//
// A 32-byte vector carries twice the lanes of its 16-byte counterpart and runs on the
// x86-64-v3 baseline. Every operation of the 16-byte family that computes per lane has
// the same meaning here. Operations that move lanes treat the vector as two 16-byte
// halves side by side: packing, interleaving, widening by half, aligning and byte
// shuffles work within each half, as the hardware does. Reductions, masks, lane
// permutations and gathers cover the whole vector. [[Core.Math.Simd.lowHalf]],
// [[Core.Math.Simd.highHalf]] and [[Core.Math.Simd.join]] move between the two widths
// without going through memory.
namespace Simd
{
    alias U8x32  = #simd [32] u8      // Thirty-two unsigned 8-bit lanes.
    alias S8x32  = #simd [32] s8      // Thirty-two signed 8-bit lanes.
    alias U16x16 = #simd [16] u16     // Sixteen unsigned 16-bit lanes.
    alias S16x16 = #simd [16] s16     // Sixteen signed 16-bit lanes.
    alias U32x8  = #simd [8] u32      // Eight unsigned 32-bit lanes.
    alias S32x8  = #simd [8] s32      // Eight signed 32-bit lanes.
    alias U64x4  = #simd [4] u64      // Four unsigned 64-bit lanes.
    alias S64x4  = #simd [4] s64      // Four signed 64-bit lanes.
    alias F32x8  = #simd [8] f32      // Eight 32-bit float lanes.
    alias F64x4  = #simd [4] f64      // Four 64-bit float lanes.

    #[Inline]
    {
        // Fills every lane of a 32-byte vector with one scalar.
        //
        // The lane type names the vector, so a `u8` fills thirty-two lanes and an `f64`
        // fills four. [[Core.Math.Simd.splat]] fills the 16-byte vector instead.
        func splatWide(value: u8)->U8x32   => Swag.vecSplatWide(value)
        func splatWide(value: s8)->S8x32   => Swag.vecSplatWide(value)
        func splatWide(value: u16)->U16x16 => Swag.vecSplatWide(value)
        func splatWide(value: s16)->S16x16 => Swag.vecSplatWide(value)
        func splatWide(value: u32)->U32x8  => Swag.vecSplatWide(value)
        func splatWide(value: s32)->S32x8  => Swag.vecSplatWide(value)
        func splatWide(value: u64)->U64x4  => Swag.vecSplatWide(value)
        func splatWide(value: s64)->S64x4  => Swag.vecSplatWide(value)
        func splatWide(value: f32)->F32x8  => Swag.vecSplatWide(value)
        func splatWide(value: f64)->F64x4  => Swag.vecSplatWide(value)

        // Reads one 32-byte vector from memory; the pointer needs no particular alignment.
        //
        // The lane type of the pointer selects the vector shape, as with [[Core.Math.Simd.load]].
        func loadWide(source: [*] const u8)->U8x32   => cast([*] const U8x32, source)[0]
        func loadWide(source: [*] const s8)->S8x32   => cast([*] const S8x32, source)[0]
        func loadWide(source: [*] const u16)->U16x16 => cast([*] const U16x16, source)[0]
        func loadWide(source: [*] const s16)->S16x16 => cast([*] const S16x16, source)[0]
        func loadWide(source: [*] const u32)->U32x8  => cast([*] const U32x8, source)[0]
        func loadWide(source: [*] const s32)->S32x8  => cast([*] const S32x8, source)[0]
        func loadWide(source: [*] const u64)->U64x4  => cast([*] const U64x4, source)[0]
        func loadWide(source: [*] const s64)->S64x4  => cast([*] const S64x4, source)[0]
        func loadWide(source: [*] const f32)->F32x8  => cast([*] const F32x8, source)[0]
        func loadWide(source: [*] const f64)->F64x4  => cast([*] const F64x4, source)[0]

        // Writes one 32-byte vector to memory; the pointer needs no particular alignment.
        func store(destination: [*] u8, value: U8x32) { cast([*] U8x32, destination)[0] = value; }
        func store(destination: [*] s8, value: S8x32) { cast([*] S8x32, destination)[0] = value; }
        func store(destination: [*] u16, value: U16x16) { cast([*] U16x16, destination)[0] = value; }
        func store(destination: [*] s16, value: S16x16) { cast([*] S16x16, destination)[0] = value; }
        func store(destination: [*] u32, value: U32x8) { cast([*] U32x8, destination)[0] = value; }
        func store(destination: [*] s32, value: S32x8) { cast([*] S32x8, destination)[0] = value; }
        func store(destination: [*] u64, value: U64x4) { cast([*] U64x4, destination)[0] = value; }
        func store(destination: [*] s64, value: S64x4) { cast([*] S64x4, destination)[0] = value; }
        func store(destination: [*] f32, value: F32x8) { cast([*] F32x8, destination)[0] = value; }
        func store(destination: [*] f64, value: F64x4) { cast([*] F64x4, destination)[0] = value; }

        // Returns the low sixteen bytes of a 32-byte vector.
        func lowHalf(value: U8x32)->U8x16  => Swag.vecHalfLo(value)
        func lowHalf(value: S8x32)->S8x16  => Swag.vecHalfLo(value)
        func lowHalf(value: U16x16)->U16x8 => Swag.vecHalfLo(value)
        func lowHalf(value: S16x16)->S16x8 => Swag.vecHalfLo(value)
        func lowHalf(value: U32x8)->U32x4  => Swag.vecHalfLo(value)
        func lowHalf(value: S32x8)->S32x4  => Swag.vecHalfLo(value)
        func lowHalf(value: U64x4)->U64x2  => Swag.vecHalfLo(value)
        func lowHalf(value: S64x4)->S64x2  => Swag.vecHalfLo(value)
        func lowHalf(value: F32x8)->F32x4  => Swag.vecHalfLo(value)
        func lowHalf(value: F64x4)->F64x2  => Swag.vecHalfLo(value)

        // Returns the high sixteen bytes of a 32-byte vector.
        func highHalf(value: U8x32)->U8x16  => Swag.vecHalfHi(value)
        func highHalf(value: S8x32)->S8x16  => Swag.vecHalfHi(value)
        func highHalf(value: U16x16)->U16x8 => Swag.vecHalfHi(value)
        func highHalf(value: S16x16)->S16x8 => Swag.vecHalfHi(value)
        func highHalf(value: U32x8)->U32x4  => Swag.vecHalfHi(value)
        func highHalf(value: S32x8)->S32x4  => Swag.vecHalfHi(value)
        func highHalf(value: U64x4)->U64x2  => Swag.vecHalfHi(value)
        func highHalf(value: S64x4)->S64x2  => Swag.vecHalfHi(value)
        func highHalf(value: F32x8)->F32x4  => Swag.vecHalfHi(value)
        func highHalf(value: F64x4)->F64x2  => Swag.vecHalfHi(value)

        // Builds a 32-byte vector from its low and high sixteen bytes.
        func join(low, high: U8x16)->U8x32  => Swag.vecJoin(low, high)
        func join(low, high: S8x16)->S8x32  => Swag.vecJoin(low, high)
        func join(low, high: U16x8)->U16x16 => Swag.vecJoin(low, high)
        func join(low, high: S16x8)->S16x16 => Swag.vecJoin(low, high)
        func join(low, high: U32x4)->U32x8  => Swag.vecJoin(low, high)
        func join(low, high: S32x4)->S32x8  => Swag.vecJoin(low, high)
        func join(low, high: U64x2)->U64x4  => Swag.vecJoin(low, high)
        func join(low, high: S64x2)->S64x4  => Swag.vecJoin(low, high)
        func join(low, high: F32x4)->F32x8  => Swag.vecJoin(low, high)
        func join(low, high: F64x2)->F64x4  => Swag.vecJoin(low, high)

        // Extends every lane of a 16-byte vector to double width, in lane order.
        //
        // Unsigned lanes are zero-extended, and signed lanes are sign-extended.
        func widen(value: U8x16)->U16x16 => Swag.vecJoin(Swag.vecWidenLo(value), Swag.vecWidenHi(value))
        func widen(value: S8x16)->S16x16 => Swag.vecJoin(Swag.vecWidenLo(value), Swag.vecWidenHi(value))
        func widen(value: U16x8)->U32x8  => Swag.vecJoin(Swag.vecWidenLo(value), Swag.vecWidenHi(value))
        func widen(value: S16x8)->S32x8  => Swag.vecJoin(Swag.vecWidenLo(value), Swag.vecWidenHi(value))
        func widen(value: U32x4)->U64x4  => Swag.vecJoin(Swag.vecWidenLo(value), Swag.vecWidenHi(value))
        func widen(value: S32x4)->S64x4  => Swag.vecJoin(Swag.vecWidenLo(value), Swag.vecWidenHi(value))

        // Adds per lane with saturation: results clamp to the lane range instead of wrapping.
        func addSaturating(x, y: U8x32)->U8x32   => Swag.vecSatAdd(x, y)
        func addSaturating(x, y: S8x32)->S8x32   => Swag.vecSatAdd(x, y)
        func addSaturating(x, y: U16x16)->U16x16 => Swag.vecSatAdd(x, y)
        func addSaturating(x, y: S16x16)->S16x16 => Swag.vecSatAdd(x, y)

        // Subtracts per lane with saturation: results clamp to the lane range instead of wrapping.
        func subSaturating(x, y: U8x32)->U8x32   => Swag.vecSatSub(x, y)
        func subSaturating(x, y: S8x32)->S8x32   => Swag.vecSatSub(x, y)
        func subSaturating(x, y: U16x16)->U16x16 => Swag.vecSatSub(x, y)
        func subSaturating(x, y: S16x16)->S16x16 => Swag.vecSatSub(x, y)

        // Averages per lane with upward rounding: `(x + y + 1) >> 1` without intermediate overflow.
        func average(x, y: U8x32)->U8x32   => Swag.vecAvgRound(x, y)
        func average(x, y: U16x16)->U16x16 => Swag.vecAvgRound(x, y)

        // Multiplies 16-bit lanes pairwise and adds each pair of adjacent products into a 32-bit lane.
        func mulAddPairs(x, y: S16x16)->S32x8 => Swag.vecMulAddPairs(x, y)

        // Returns the high half of every lane product, the bits above the lane width that `*` drops.
        //
        // With the low half from `*`, the two are the whole product, and
        // [[Core.Math.Simd.mulWidenLow]] puts them back together.
        func mulHigh(x, y: U8x32)->U8x32   => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: S8x32)->S8x32   => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: U16x16)->U16x16 => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: S16x16)->S16x16 => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: U32x8)->U32x8   => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: S32x8)->S32x8   => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: U64x4)->U64x4   => Swag.vecMulHigh(x, y)
        func mulHigh(x, y: S64x4)->S64x4   => Swag.vecMulHigh(x, y)

        // Returns the exact products of the low lanes of each 16-byte half, in lanes twice as wide.
        //
        // Nothing is lost: the low and high halves of each product interleave back
        // into the double-width lane they belong to.
        func mulWidenLow(x, y: U8x32)->U16x16 => cast #bit (U16x16, Swag.vecInterleaveLo(x * y, Swag.vecMulHigh(x, y)))

        func mulWidenLow(x, y: S8x32)->S16x16
        {
            let low  = cast #bit(U8x32, (x * y))
            let high = cast #bit(U8x32, Swag.vecMulHigh(x, y))
            return cast #bit(S16x16, Swag.vecInterleaveLo(low, high))
        }

        func mulWidenLow(x, y: U16x16)->U32x8 => cast #bit (U32x8, Swag.vecInterleaveLo(x * y, Swag.vecMulHigh(x, y)))

        func mulWidenLow(x, y: S16x16)->S32x8
        {
            let low  = cast #bit(U16x16, (x * y))
            let high = cast #bit(U16x16, Swag.vecMulHigh(x, y))
            return cast #bit(S32x8, Swag.vecInterleaveLo(low, high))
        }

        func mulWidenLow(x, y: U32x8)->U64x4 => cast #bit (U64x4, Swag.vecInterleaveLo(x * y, Swag.vecMulHigh(x, y)))

        func mulWidenLow(x, y: S32x8)->S64x4
        {
            let low  = cast #bit(U32x8, (x * y))
            let high = cast #bit(U32x8, Swag.vecMulHigh(x, y))
            return cast #bit(S64x4, Swag.vecInterleaveLo(low, high))
        }

        // Returns the exact products of the high lanes of each 16-byte half, in lanes twice as wide.
        func mulWidenHigh(x, y: U8x32)->U16x16 => cast #bit (U16x16, Swag.vecInterleaveHi(x * y, Swag.vecMulHigh(x, y)))

        func mulWidenHigh(x, y: S8x32)->S16x16
        {
            let low  = cast #bit(U8x32, (x * y))
            let high = cast #bit(U8x32, Swag.vecMulHigh(x, y))
            return cast #bit(S16x16, Swag.vecInterleaveHi(low, high))
        }

        func mulWidenHigh(x, y: U16x16)->U32x8 => cast #bit (U32x8, Swag.vecInterleaveHi(x * y, Swag.vecMulHigh(x, y)))

        func mulWidenHigh(x, y: S16x16)->S32x8
        {
            let low  = cast #bit(U16x16, (x * y))
            let high = cast #bit(U16x16, Swag.vecMulHigh(x, y))
            return cast #bit(S32x8, Swag.vecInterleaveHi(low, high))
        }

        func mulWidenHigh(x, y: U32x8)->U64x4 => cast #bit (U64x4, Swag.vecInterleaveHi(x * y, Swag.vecMulHigh(x, y)))

        func mulWidenHigh(x, y: S32x8)->S64x4
        {
            let low  = cast #bit(U32x8, (x * y))
            let high = cast #bit(U32x8, Swag.vecMulHigh(x, y))
            return cast #bit(S64x4, Swag.vecInterleaveHi(low, high))
        }

        // Adds every lane into one scalar, with wrapping arithmetic for integers.
        //
        // The two 16-byte halves add lane by lane first, then the result reduces like
        // the 16-byte form. That order is what a float sum observes.
        func sum(value: U8x32)->u8   => Swag.vecReduceAdd(value)
        func sum(value: S8x32)->s8   => Swag.vecReduceAdd(value)
        func sum(value: U16x16)->u16 => Swag.vecReduceAdd(value)
        func sum(value: S16x16)->s16 => Swag.vecReduceAdd(value)
        func sum(value: U32x8)->u32  => Swag.vecReduceAdd(value)
        func sum(value: S32x8)->s32  => Swag.vecReduceAdd(value)
        func sum(value: U64x4)->u64  => Swag.vecReduceAdd(value)
        func sum(value: S64x4)->s64  => Swag.vecReduceAdd(value)
        func sum(value: F32x8)->f32  => Swag.vecReduceAdd(value)
        func sum(value: F64x4)->f64  => Swag.vecReduceAdd(value)

        // Returns the smallest lane.
        //
        // Float lanes follow the element-wise [[Math.min]], which answers its second
        // operand when either side is a NaN, so a NaN does not propagate.
        func minimum(value: U8x32)->u8   => Swag.vecReduceMin(value)
        func minimum(value: S8x32)->s8   => Swag.vecReduceMin(value)
        func minimum(value: U16x16)->u16 => Swag.vecReduceMin(value)
        func minimum(value: S16x16)->s16 => Swag.vecReduceMin(value)
        func minimum(value: U32x8)->u32  => Swag.vecReduceMin(value)
        func minimum(value: S32x8)->s32  => Swag.vecReduceMin(value)
        func minimum(value: U64x4)->u64  => Swag.vecReduceMin(value)
        func minimum(value: S64x4)->s64  => Swag.vecReduceMin(value)
        func minimum(value: F32x8)->f32  => Swag.vecReduceMin(value)
        func minimum(value: F64x4)->f64  => Swag.vecReduceMin(value)

        // Returns the largest lane, with the NaN behavior of [[Core.Math.Simd.minimum]].
        func maximum(value: U8x32)->u8   => Swag.vecReduceMax(value)
        func maximum(value: S8x32)->s8   => Swag.vecReduceMax(value)
        func maximum(value: U16x16)->u16 => Swag.vecReduceMax(value)
        func maximum(value: S16x16)->s16 => Swag.vecReduceMax(value)
        func maximum(value: U32x8)->u32  => Swag.vecReduceMax(value)
        func maximum(value: S32x8)->s32  => Swag.vecReduceMax(value)
        func maximum(value: U64x4)->u64  => Swag.vecReduceMax(value)
        func maximum(value: S64x4)->s64  => Swag.vecReduceMax(value)
        func maximum(value: F32x8)->f32  => Swag.vecReduceMax(value)
        func maximum(value: F64x4)->f64  => Swag.vecReduceMax(value)

        // Combines every lane with a bitwise and.
        func bitwiseAnd(value: U8x32)->u8   => Swag.vecReduceAnd(value)
        func bitwiseAnd(value: U16x16)->u16 => Swag.vecReduceAnd(value)
        func bitwiseAnd(value: U32x8)->u32  => Swag.vecReduceAnd(value)
        func bitwiseAnd(value: U64x4)->u64  => Swag.vecReduceAnd(value)

        // Combines every lane with a bitwise or.
        func bitwiseOr(value: U8x32)->u8   => Swag.vecReduceOr(value)
        func bitwiseOr(value: U16x16)->u16 => Swag.vecReduceOr(value)
        func bitwiseOr(value: U32x8)->u32  => Swag.vecReduceOr(value)
        func bitwiseOr(value: U64x4)->u64  => Swag.vecReduceOr(value)

        // Combines every lane with a bitwise exclusive or.
        func bitwiseXor(value: U8x32)->u8   => Swag.vecReduceXor(value)
        func bitwiseXor(value: U16x16)->u16 => Swag.vecReduceXor(value)
        func bitwiseXor(value: U32x8)->u32  => Swag.vecReduceXor(value)
        func bitwiseXor(value: U64x4)->u64  => Swag.vecReduceXor(value)

        // Counts the mask lanes that are all-ones.
        func countTrue(value: U8x32)->u32  => Swag.countOnes(Swag.vecMask(value))
        func countTrue(value: U16x16)->u32 => Swag.countOnes(Swag.vecMask(value))
        func countTrue(value: U32x8)->u32  => Swag.countOnes(Swag.vecMask(value))
        func countTrue(value: U64x4)->u32  => Swag.countOnes(Swag.vecMask(value))

        // Sums the absolute differences of each group of eight bytes into the low word
        // of the matching 64-bit lane.
        //
        // Signed bytes reach the same instruction by biasing both sides, which leaves
        // the differences unchanged.
        func absoluteDifferences(x, y: U8x32)->U64x4 => Swag.vecSumAbsDiff(x, y)
        func absoluteDifferences(x, y: S8x32)->U64x4 => Swag.vecSumAbsDiff(x, y)

        // Sums the absolute differences of all thirty-two bytes.
        func sumAbsoluteDifferences(x, y: U8x32)->u32 => cast(u32, Swag.vecReduceAdd(Swag.vecSumAbsDiff(x, y)))
        func sumAbsoluteDifferences(x, y: S8x32)->u32 => cast(u32, Swag.vecReduceAdd(Swag.vecSumAbsDiff(x, y)))

        // Multiplies unsigned and signed bytes pairwise and adds each pair of adjacent
        // products into a 16-bit lane, saturating the sum.
        func mulAddPairs(x: U8x32, y: S8x32)->S16x16 => Swag.vecMulAddPairsSat(x, y)

        // Sums every lane into a wider accumulator, which no lane width can overflow.
        func sumWide(value: U8x32)->u32  => cast(u32, Swag.vecReduceAdd(Swag.vecSumAbsDiff(value, Swag.vecSplatWide(0_u8))))
        func sumWide(value: S8x32)->s32  => sumWide(Swag.vecWidenLo(value) + Swag.vecWidenHi(value))
        func sumWide(value: S16x16)->s32 => Swag.vecReduceAdd(Swag.vecMulAddPairs(value, Swag.vecSplatWide(1_s16)))
        func sumWide(value: U16x16)->u32 => Swag.vecReduceAdd(Swag.vecWidenLo(value) + Swag.vecWidenHi(value))
        func sumWide(value: U32x8)->u64  => Swag.vecReduceAdd(Swag.vecWidenLo(value) + Swag.vecWidenHi(value))
        func sumWide(value: S32x8)->s64  => Swag.vecReduceAdd(Swag.vecWidenLo(value) + Swag.vecWidenHi(value))

        // Converts float lanes to signed 32-bit integers by truncating toward zero.
        //
        // A NaN or a value outside the `s32` range becomes `s32.Min`.
        func truncateToS32(value: F32x8)->S32x8 => Swag.vecTruncToS32(value)

        // Reads eight signed 32-bit values through eight unsigned indices.
        //
        // Result lane `i` is `base[indices[i]]`. The caller owns the bounds contract:
        // every index must be at most `s32.Max` and designate a readable element of
        // `base`. The supported x86-64-v3 baseline uses an AVX2 hardware gather.
        func gather(base: [*] const s32, indices: U32x8)->S32x8 => Swag.vecGather(base, indices)

        // Narrows two vectors into one with unsigned saturation, in each 16-byte half.
        //
        // Each half of the result takes the matching half of `low`, then the matching half
        // of `high`, each lane clamped to the destination range. The single-vector form
        // narrows one vector in lane order into a 16-byte vector.
        func packUnsigned(low, high: S16x16)->U8x32 => Swag.vecNarrowSatU(low, high)
        func packUnsigned(low, high: S32x8)->U16x16 => Swag.vecNarrowSatU(low, high)
        func packUnsigned(value: S16x16)->U8x16     => Swag.vecNarrowSatU(Swag.vecHalfLo(value), Swag.vecHalfHi(value))
        func packUnsigned(value: S32x8)->U16x8      => Swag.vecNarrowSatU(Swag.vecHalfLo(value), Swag.vecHalfHi(value))

        // Narrows two vectors into one with signed saturation, in each 16-byte half.
        //
        // The lanes are placed as [[Core.Math.Simd.packUnsigned]] places them.
        func packSigned(low, high: S16x16)->S8x32 => Swag.vecNarrowSatS(low, high)
        func packSigned(low, high: S32x8)->S16x16 => Swag.vecNarrowSatS(low, high)
        func packSigned(value: S16x16)->S8x16     => Swag.vecNarrowSatS(Swag.vecHalfLo(value), Swag.vecHalfHi(value))
        func packSigned(value: S32x8)->S16x8      => Swag.vecNarrowSatS(Swag.vecHalfLo(value), Swag.vecHalfHi(value))

        // Alternates lanes from the low lanes of each 16-byte half of two vectors.
        //
        // Each 16-byte half of the result interleaves like the 16-byte form.
        func interleaveLow(x, y: U8x32)->U8x32   => Swag.vecInterleaveLo(x, y)
        func interleaveLow(x, y: U16x16)->U16x16 => Swag.vecInterleaveLo(x, y)
        func interleaveLow(x, y: U32x8)->U32x8   => Swag.vecInterleaveLo(x, y)
        func interleaveLow(x, y: U64x4)->U64x4   => Swag.vecInterleaveLo(x, y)

        // Alternates lanes from the high lanes of each 16-byte half of two vectors.
        func interleaveHigh(x, y: U8x32)->U8x32   => Swag.vecInterleaveHi(x, y)
        func interleaveHigh(x, y: U16x16)->U16x16 => Swag.vecInterleaveHi(x, y)
        func interleaveHigh(x, y: U32x8)->U32x8   => Swag.vecInterleaveHi(x, y)
        func interleaveHigh(x, y: U64x4)->U64x4   => Swag.vecInterleaveHi(x, y)

        // Extends the low lanes of each 16-byte half to double width.
        //
        // Unsigned lanes are zero-extended, and signed lanes are sign-extended.
        // [[Core.Math.Simd.widen]] extends sixteen bytes in lane order instead.
        func widenLow(value: U8x32)->U16x16 => Swag.vecWidenLo(value)
        func widenLow(value: S8x32)->S16x16 => Swag.vecWidenLo(value)
        func widenLow(value: U16x16)->U32x8 => Swag.vecWidenLo(value)
        func widenLow(value: S16x16)->S32x8 => Swag.vecWidenLo(value)
        func widenLow(value: U32x8)->U64x4  => Swag.vecWidenLo(value)
        func widenLow(value: S32x8)->S64x4  => Swag.vecWidenLo(value)

        // Extends the high lanes of each 16-byte half to double width.
        func widenHigh(value: U8x32)->U16x16 => Swag.vecWidenHi(value)
        func widenHigh(value: S8x32)->S16x16 => Swag.vecWidenHi(value)
        func widenHigh(value: U16x16)->U32x8 => Swag.vecWidenHi(value)
        func widenHigh(value: S16x16)->S32x8 => Swag.vecWidenHi(value)
        func widenHigh(value: U32x8)->U64x4  => Swag.vecWidenHi(value)
        func widenHigh(value: S32x8)->S64x4  => Swag.vecWidenHi(value)

        // Permutes bytes through a dynamic table, within each 16-byte half.
        //
        // Every result byte picks the byte of its own half named by the low four bits of the
        // matching table byte, or zero when the table byte's high bit is set.
        func shuffle(value, table: U8x32)->U8x32 => Swag.vecPermute(value, table)

        // Permutes lanes across the whole vector: result lane `i` takes the lane its
        // `pattern` lane names.
        //
        // The index is reduced modulo the lane count, so no pattern is out of range.
        func permute(value, pattern: U32x8)->U32x8        => Swag.vecShuffle(value, pattern)
        func permute(value: S32x8, pattern: U32x8)->S32x8 => Swag.vecShuffle(value, pattern)
        func permute(value, pattern: U64x4)->U64x4        => Swag.vecShuffle(value, pattern)
        func permute(value: S64x4, pattern: U64x4)->S64x4 => Swag.vecShuffle(value, pattern)
        func permute(value: F32x8, pattern: U32x8)->F32x8 => Swag.vecShuffle(value, pattern)
        func permute(value: F64x4, pattern: U64x4)->F64x4 => Swag.vecShuffle(value, pattern)

        // Permutes lanes from two vectors.
        //
        // An index below the lane count reads `x`; otherwise it reads `y` at the index
        // minus the lane count.
        func permute2(x, y, pattern: U32x8)->U32x8        => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y: S32x8, pattern: U32x8)->S32x8 => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y, pattern: U64x4)->U64x4        => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y: S64x4, pattern: U64x4)->S64x4 => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y: F32x8, pattern: U32x8)->F32x8 => Swag.vecShuffle2(x, y, pattern)
        func permute2(x, y: F64x4, pattern: U64x4)->F64x4 => Swag.vecShuffle2(x, y, pattern)

        // Aligns each 16-byte half: takes sixteen bytes of the concatenation of the matching
        // halves of `low` and `high`, starting at byte `count` of it.
        //
        // A byte past the thirty-two is zero, so a count of 32 or more answers zero.
        func align(low, high: U8x32, count: u8)->U8x32   => Swag.vecAlign(low, high, count)
        func align(low, high: U16x16, count: u8)->U16x16 => Swag.vecAlign(low, high, count)
        func align(low, high: U32x8, count: u8)->U32x8   => Swag.vecAlign(low, high, count)
        func align(low, high: U64x4, count: u8)->U64x4   => Swag.vecAlign(low, high, count)
        func align(low, high: F32x8, count: u8)->F32x8   => Swag.vecAlign(low, high, count)

        // Blends two vectors through a mask: lanes of `ifTrue` where the mask lane is
        // all-ones, lanes of `ifFalse` where it is all-zeros.
        //
        // Comparisons produce exactly such masks, in the unsigned geometry of their operands.
        func select(mask, ifTrue, ifFalse: U8x32)->U8x32           => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask: U8x32, ifTrue, ifFalse: S8x32)->S8x32    => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask, ifTrue, ifFalse: U16x16)->U16x16         => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask: U16x16, ifTrue, ifFalse: S16x16)->S16x16 => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask, ifTrue, ifFalse: U32x8)->U32x8           => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask: U32x8, ifTrue, ifFalse: S32x8)->S32x8    => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask: U32x8, ifTrue, ifFalse: F32x8)->F32x8    => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask, ifTrue, ifFalse: U64x4)->U64x4           => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask: U64x4, ifTrue, ifFalse: S64x4)->S64x4    => Swag.vecSelect(mask, ifTrue, ifFalse)
        func select(mask: U64x4, ifTrue, ifFalse: F64x4)->F64x4    => Swag.vecSelect(mask, ifTrue, ifFalse)

        // Gathers the lane sign bits into the low bits of an integer, lane zero in bit zero.
        //
        // On a comparison mask this is one bit per lane, set where the compare held.
        func bitmask(value: U8x32)->u32  => Swag.vecMask(value)
        func bitmask(value: U16x16)->u32 => Swag.vecMask(value)
        func bitmask(value: U32x8)->u32  => Swag.vecMask(value)
        func bitmask(value: U64x4)->u32  => Swag.vecMask(value)

        // Reports whether any mask lane is all-ones.
        func anyTrue(value: U8x32)->bool  => Swag.vecAny(value)
        func anyTrue(value: U16x16)->bool => Swag.vecAny(value)
        func anyTrue(value: U32x8)->bool  => Swag.vecAny(value)
        func anyTrue(value: U64x4)->bool  => Swag.vecAny(value)

        // Reports whether every mask lane is all-ones.
        func allTrue(value: U8x32)->bool  => Swag.vecAll(value)
        func allTrue(value: U16x16)->bool => Swag.vecAll(value)
        func allTrue(value: U32x8)->bool  => Swag.vecAll(value)
        func allTrue(value: U64x4)->bool  => Swag.vecAll(value)
    }
}

// The element-wise forms of the scalar functions of this namespace over 32-byte vectors.
// Each lane computes exactly as in the 16-byte forms.
#[Inline]
{
    // Returns the absolute value, per lane.
    func abs(x: Simd.S8x32)->Simd.S8x32   => Swag.abs(x)
    func abs(x: Simd.S16x16)->Simd.S16x16 => Swag.abs(x)
    func abs(x: Simd.S32x8)->Simd.S32x8   => Swag.abs(x)
    func abs(x: Simd.S64x4)->Simd.S64x4   => Swag.abs(x)

    // Returns the absolute value, per lane, by clearing the sign bit.
    //
    // A NaN keeps its payload and a negative zero becomes a positive one.
    func abs(x: Simd.F32x8)->Simd.F32x8 => Swag.abs(x)
    func abs(x: Simd.F64x4)->Simd.F64x4 => Swag.abs(x)

    // Returns the square root, per lane.
    func sqrt(x: Simd.F32x8)->Simd.F32x8 => Swag.sqrt(x)
    func sqrt(x: Simd.F64x4)->Simd.F64x4 => Swag.sqrt(x)

    // Multiplies two values and adds a third, per lane.
    //
    // Each lane rounds its product to the element type before the addition, keeping the
    // two rounding steps even when the build enables floating-point contraction.
    func mulAdd(x, y, z: Simd.F32x8)->Simd.F32x8 => Swag.mulAdd(x, y, z)
    func mulAdd(x, y, z: Simd.F64x4)->Simd.F64x4 => Swag.mulAdd(x, y, z)

    // Multiplies two values and adds a third with one rounding, per lane.
    func fma(x, y, z: Simd.F32x8)->Simd.F32x8 => Swag.fusedMulAdd(x, y, z)
    func fma(x, y, z: Simd.F64x4)->Simd.F64x4 => Swag.fusedMulAdd(x, y, z)

    // Rounds downward to an integer-valued number, per lane.
    func floor(x: Simd.F32x8)->Simd.F32x8 => Swag.floor(x)
    func floor(x: Simd.F64x4)->Simd.F64x4 => Swag.floor(x)

    // Rounds upward to an integer-valued number, per lane.
    func ceil(x: Simd.F32x8)->Simd.F32x8 => Swag.ceil(x)
    func ceil(x: Simd.F64x4)->Simd.F64x4 => Swag.ceil(x)

    // Removes the fractional part, per lane.
    func trunc(x: Simd.F32x8)->Simd.F32x8 => Swag.trunc(x)
    func trunc(x: Simd.F64x4)->Simd.F64x4 => Swag.trunc(x)

    // Rounds each lane to the nearest integer, with halfway cases away from zero.
    func round(x: Simd.F32x8)->Simd.F32x8 => copysign(floor(abs(x) + Swag.vecSplatWide(0.5_f32)), x)
    func round(x: Simd.F64x4)->Simd.F64x4 => copysign(floor(abs(x) + Swag.vecSplatWide(0.5_f64)), x)

    // Rotates the bits of every lane left by `y`, taken modulo the lane width.
    func rol(x: Simd.U8x32, y: u8)->Simd.U8x32   => Swag.rol(x, y)
    func rol(x: Simd.U16x16, y: u8)->Simd.U16x16 => Swag.rol(x, y)
    func rol(x: Simd.U32x8, y: u8)->Simd.U32x8   => Swag.rol(x, y)
    func rol(x: Simd.U64x4, y: u8)->Simd.U64x4   => Swag.rol(x, y)

    // Rotates the bits of every lane right by `y`, taken modulo the lane width.
    func ror(x: Simd.U8x32, y: u8)->Simd.U8x32   => Swag.ror(x, y)
    func ror(x: Simd.U16x16, y: u8)->Simd.U16x16 => Swag.ror(x, y)
    func ror(x: Simd.U32x8, y: u8)->Simd.U32x8   => Swag.ror(x, y)
    func ror(x: Simd.U64x4, y: u8)->Simd.U64x4   => Swag.ror(x, y)

    // Returns the number of bits set to one, per lane.
    func countOnes(x: Simd.U8x32)->Simd.U8x32   => Swag.countOnes(x)
    func countOnes(x: Simd.U16x16)->Simd.U16x16 => Swag.countOnes(x)
    func countOnes(x: Simd.U32x8)->Simd.U32x8   => Swag.countOnes(x)
    func countOnes(x: Simd.U64x4)->Simd.U64x4   => Swag.countOnes(x)

    // Returns the number of zero bits above the highest set bit, per lane.
    //
    // An all-zero lane answers the lane width.
    func leadingZeros(x: Simd.U8x32)->Simd.U8x32   => Swag.leadingZeros(x)
    func leadingZeros(x: Simd.U16x16)->Simd.U16x16 => Swag.leadingZeros(x)
    func leadingZeros(x: Simd.U32x8)->Simd.U32x8   => Swag.leadingZeros(x)
    func leadingZeros(x: Simd.U64x4)->Simd.U64x4   => Swag.leadingZeros(x)

    // Returns the number of zero bits below the lowest set bit, per lane.
    //
    // An all-zero lane answers the lane width.
    func trailingZeros(x: Simd.U8x32)->Simd.U8x32   => Swag.trailingZeros(x)
    func trailingZeros(x: Simd.U16x16)->Simd.U16x16 => Swag.trailingZeros(x)
    func trailingZeros(x: Simd.U32x8)->Simd.U32x8   => Swag.trailingZeros(x)
    func trailingZeros(x: Simd.U64x4)->Simd.U64x4   => Swag.trailingZeros(x)

    // Reverses the bytes inside every lane.
    func byteSwap(x: Simd.U16x16)->Simd.U16x16 => Swag.byteSwap(x)
    func byteSwap(x: Simd.U32x8)->Simd.U32x8   => Swag.byteSwap(x)
    func byteSwap(x: Simd.U64x4)->Simd.U64x4   => Swag.byteSwap(x)

    // Returns the magnitude of `x` carrying the sign of `y`, per lane.
    //
    // Only the sign bit moves, so a NaN keeps its payload and a zero takes the
    // sign it is given.
    func copysign(x, y: Simd.F32x8)->Simd.F32x8
    {
        const Magnitude = Swag.vecSplatWide(0x7FFF_FFFF_u32)
        const Sign      = Swag.vecSplatWide(0x8000_0000_u32)
        return cast #bit (Simd.F32x8, ((cast #bit (Simd.U32x8, x) & Magnitude) | (cast #bit (Simd.U32x8, y) & Sign)))
    }

    func copysign(x, y: Simd.F64x4)->Simd.F64x4
    {
        const Magnitude = Swag.vecSplatWide(0x7FFF_FFFF_FFFF_FFFF_u64)
        const Sign      = Swag.vecSplatWide(0x8000_0000_0000_0000_u64)
        return cast #bit (Simd.F64x4, ((cast #bit (Simd.U64x4, x) & Magnitude) | (cast #bit (Simd.U64x4, y) & Sign)))
    }

    // Returns the sign of every lane.
    //
    // A lane below zero answers -1 and a lane above it 1; zero and a NaN both
    // answer 0.
    func sign(x: Simd.F32x8)->Simd.F32x8
    {
        let zero     = Swag.vecSplatWide(0_f32)
        let one      = Swag.vecSplatWide(1_f32)
        let positive = Simd.select(x > zero, one, zero)
        let negative = Simd.select(x < zero, one, zero)
        return positive - negative
    }

    func sign(x: Simd.F64x4)->Simd.F64x4
    {
        let zero     = Swag.vecSplatWide(0_f64)
        let one      = Swag.vecSplatWide(1_f64)
        let positive = Simd.select(x > zero, one, zero)
        let negative = Simd.select(x < zero, one, zero)
        return positive - negative
    }

    // Clamps every lane between zero and one.
    func saturate(x: Simd.F32x8)->Simd.F32x8 => clamp(x, Swag.vecSplatWide(0_f32), Swag.vecSplatWide(1_f32))
    func saturate(x: Simd.F64x4)->Simd.F64x4 => clamp(x, Swag.vecSplatWide(0_f64), Swag.vecSplatWide(1_f64))

    // Interpolates linearly between `x` and `y`, per lane.
    func lerp(x, y, factor: Simd.F32x8)->Simd.F32x8 => x + factor * (y - x)
    func lerp(x, y, factor: Simd.F64x4)->Simd.F64x4 => x + factor * (y - x)

    // Returns the fractional part of each lane, in [0, 1) for finite values.
    func fract(x: Simd.F32x8)->Simd.F32x8 => x - floor(x)
    func fract(x: Simd.F64x4)->Simd.F64x4 => x - floor(x)

    // Interpolates each lane between `b` and `c`, shaped by the outer samples `a` and `d`.
    //
    // A `t` of zero gives `b` and one gives `c`; `a` precedes `b` and `d` follows `c` in the
    // sampled sequence.
    func cubicLerp(a, b, c, d, t: Simd.F32x8)->Simd.F32x8
    {
        let p = (d - c) - (a - b)
        return t * t * t * p + t * t * ((a - b) - p) + t * (c - a) + b
    }

    func cubicLerp(a, b, c, d, t: Simd.F64x4)->Simd.F64x4
    {
        let p = (d - c) - (a - b)
        return t * t * t * p + t * t * ((a - b) - p) + t * (c - a) + b
    }

    // Returns the smooth Hermite easing `3t² - 2t³` per lane; the factor is not clamped.
    func interpHermite(t: Simd.F32x8)->Simd.F32x8 => t * t * (3 - 2 * t)
    func interpHermite(t: Simd.F64x4)->Simd.F64x4 => t * t * (3 - 2 * t)

    // Returns the quintic easing `6t⁵ - 15t⁴ + 10t³` per lane; the factor is not clamped.
    func interpQuintic(t: Simd.F32x8)->Simd.F32x8 => t * t * t * (t * (t * 6 - 15) + 10)
    func interpQuintic(t: Simd.F64x4)->Simd.F64x4 => t * t * t * (t * (t * 6 - 15) + 10)

    // Returns the normalized position of each value between matching endpoints.
    func inverseLerp(start, end, value: Simd.F32x8)->Simd.F32x8 => (value - start) / (end - start)
    func inverseLerp(start, end, value: Simd.F64x4)->Simd.F64x4 => (value - start) / (end - start)

    // Wraps each lane into its matching half-open interval.
    //
    // Every interval must have positive width.
    func wrap(value, minimum, maximum: Simd.F32x8)->Simd.F32x8
    {
        let width = maximum - minimum
        return value - floor((value - minimum) / width) * width
    }

    func wrap(value, minimum, maximum: Simd.F64x4)->Simd.F64x4
    {
        let width = maximum - minimum
        return value - floor((value - minimum) / width) * width
    }

    // Returns the signed shortest turn between matching angles, per lane, in [-π, π).
    func deltaAngle(start, end: Simd.F32x8)->Simd.F32x8
    {
        let pi    = Swag.vecSplatWide(ConstF32.Pi)
        let twoPi = Swag.vecSplatWide(ConstF32.TwoPi)
        return wrap(end - start + pi, Swag.vecSplatWide(0_f32), twoPi) - pi
    }

    func deltaAngle(start, end: Simd.F64x4)->Simd.F64x4
    {
        let pi    = Swag.vecSplatWide(ConstF64.Pi)
        let twoPi = Swag.vecSplatWide(ConstF64.TwoPi)
        return wrap(end - start + pi, Swag.vecSplatWide(0_f64), twoPi) - pi
    }

    // Interpolates angles along their shortest path, per lane, in radians.
    func lerpAngle(start, end, factor: Simd.F32x8)->Simd.F32x8 => start + deltaAngle(start, end) * factor
    func lerpAngle(start, end, factor: Simd.F64x4)->Simd.F64x4 => start + deltaAngle(start, end) * factor

    // Repeats each lane as a triangle wave between zero and its matching positive length.
    func pingPong(value, length: Simd.F32x8)->Simd.F32x8
    {
        let phase = wrap(value, Swag.vecSplatWide(0_f32), length * 2)
        return length - abs(phase - length)
    }

    func pingPong(value, length: Simd.F64x4)->Simd.F64x4
    {
        let phase = wrap(value, Swag.vecSplatWide(0_f64), length * 2)
        return length - abs(phase - length)
    }

    // Maps each lane from its source range into its destination range without clamping.
    // Every source endpoint pair must differ.
    func map(value, sourceMinimum, sourceMaximum, destinationMinimum, destinationMaximum: Simd.F32x8)->Simd.F32x8
        => destinationMinimum + inverseLerp(sourceMinimum, sourceMaximum, value) * (destinationMaximum - destinationMinimum)

    func map(value, sourceMinimum, sourceMaximum, destinationMinimum, destinationMaximum: Simd.F64x4)->Simd.F64x4
        => destinationMinimum + inverseLerp(sourceMinimum, sourceMaximum, value) * (destinationMaximum - destinationMinimum)

    // Returns the smooth Hermite step between per-lane edge pairs, clamped to [0, 1]. Edges must differ.
    func smoothstep(edge0, edge1, value: Simd.F32x8)->Simd.F32x8
    {
        let t = saturate((value - edge0) / (edge1 - edge0))
        return interpHermite(t)
    }

    func smoothstep(edge0, edge1, value: Simd.F64x4)->Simd.F64x4
    {
        let t = saturate((value - edge0) / (edge1 - edge0))
        return interpHermite(t)
    }
}
