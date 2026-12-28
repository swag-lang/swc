#global private
using Swag

// Superword-level auto-vectorization regression coverage. Every function is
// forced to the optimizing backend; in build configurations that vectorize,
// the adjacent 32-bit store groups below become packed code, and the asserted
// results must match the scalar semantics either way. The ChaCha20 round structure is the reference
// workload: interleaved add/xor/rotate lanes, store-forwarded reloads, and
// the diagonal rounds that exercise the lane-permutation path.

#[Swag.Inline]
func add32(left, right: u32)->u32 => cast(u32, ((cast(u64, left) + right) & 0xFFFF_FFFF))

#[Swag.Inline]
func quarterRound(state: *[16] u32, a, b, c, d: u32)
{
    (deref state)[a] = add32((deref state)[a], (deref state)[b])
    (deref state)[d] ^= (deref state)[a]
    (deref state)[d] = Swag.rol((deref state)[d], 16)
    (deref state)[c] = add32((deref state)[c], (deref state)[d])
    (deref state)[b] ^= (deref state)[c]
    (deref state)[b] = Swag.rol((deref state)[b], 12)
    (deref state)[a] = add32((deref state)[a], (deref state)[b])
    (deref state)[d] ^= (deref state)[a]
    (deref state)[d] = Swag.rol((deref state)[d], 8)
    (deref state)[c] = add32((deref state)[c], (deref state)[d])
    (deref state)[b] ^= (deref state)[c]
    (deref state)[b] = Swag.rol((deref state)[b], 7)
}

// The state array arrives through a pointer, so the vectorizer sees a
// parameter-rooted store group.
#[Swag.Optimize(true)]
func chachaRounds(state: *[16] u32)
{
    for _ in 10
    {
        quarterRound(state, 0, 4, 8, 12)
        quarterRound(state, 1, 5, 9, 13)
        quarterRound(state, 2, 6, 10, 14)
        quarterRound(state, 3, 7, 11, 15)
        quarterRound(state, 0, 5, 10, 15)
        quarterRound(state, 1, 6, 11, 12)
        quarterRound(state, 2, 7, 8, 13)
        quarterRound(state, 3, 4, 9, 14)
    }
}

// The same rounds over a local array: the store groups sit on the frame.
#[Swag.Optimize(true)]
func chachaRoundsLocal()->u32
{
    var state: [16] u32
    for i in 16
    {
        state[i] = cast(u32, (i * 0x01010101))
    }

    for _ in 10
    {
        quarterRound(ref state, 0, 4, 8, 12)
        quarterRound(ref state, 1, 5, 9, 13)
        quarterRound(ref state, 2, 6, 10, 14)
        quarterRound(ref state, 3, 7, 11, 15)
        quarterRound(ref state, 0, 5, 10, 15)
        quarterRound(ref state, 1, 6, 11, 12)
        quarterRound(ref state, 2, 7, 8, 13)
        quarterRound(ref state, 3, 4, 9, 14)
    }

    var acc = 0_u32
    for i in 16
    {
        acc ^= state[i]
    }
    return acc
}

// A lane group whose stored values are read back immediately with a live
// consumer: whether the group is vectorized or the deletion safety check
// refuses it, the read must see the freshly stored value.
#[Swag.Optimize(true)]
func lanesThenReadBack(values: *[8] u32)->u32
{
    (deref values)[4] = (deref values)[0] + 1
    (deref values)[5] = (deref values)[1] + 1
    (deref values)[6] = (deref values)[2] + 1
    (deref values)[7] = (deref values)[3] + 1
    return (deref values)[5]
}

// A shared scalar immediate is materialized once and broadcast to four lanes.
#[Swag.Optimize(true)]
func lanesAddConstant(values: *[8] u32)
{
    (deref values)[4] = (deref values)[0] + 5
    (deref values)[5] = (deref values)[1] + 5
    (deref values)[6] = (deref values)[2] + 5
    (deref values)[7] = (deref values)[3] + 5
}

// Two groups share the same broadcast instead of each materializing it.
#[Swag.Optimize(true)]
func lanesAddConstantTwice(values: *[16] u32)
{
    (deref values)[8]  = (deref values)[0] + 5
    (deref values)[9]  = (deref values)[1] + 5
    (deref values)[10] = (deref values)[2] + 5
    (deref values)[11] = (deref values)[3] + 5
    (deref values)[12] = (deref values)[4] + 5
    (deref values)[13] = (deref values)[5] + 5
    (deref values)[14] = (deref values)[6] + 5
    (deref values)[15] = (deref values)[7] + 5
}

#[Swag.Optimize(true)]
func lanesXorMask(values: *[8] u32)
{
    (deref values)[4] = (deref values)[0] ^ 0x00FF00FF
    (deref values)[5] = (deref values)[1] ^ 0x00FF00FF
    (deref values)[6] = (deref values)[2] ^ 0x00FF00FF
    (deref values)[7] = (deref values)[3] ^ 0x00FF00FF
}

// Distinct words ensure a byte permutation cannot accidentally reuse another lane.
#[Swag.Optimize(true)]
func lanesRotate8(values: *[8] u32)
{
    (deref values)[4] = Swag.rol((deref values)[0], 8)
    (deref values)[5] = Swag.rol((deref values)[1], 8)
    (deref values)[6] = Swag.rol((deref values)[2], 8)
    (deref values)[7] = Swag.rol((deref values)[3], 8)
}

#[Swag.Optimize(true)]
func lanesRotate24(values: *[8] u32)
{
    (deref values)[4] = Swag.rol((deref values)[0], 24)
    (deref values)[5] = Swag.rol((deref values)[1], 24)
    (deref values)[6] = Swag.rol((deref values)[2], 24)
    (deref values)[7] = Swag.rol((deref values)[3], 24)
}

// The second store group builds a rotate subtree, then cannot pack its popcount.
// Its abandoned rotate must not make the first group's mask look shared.
#[Swag.Optimize(true)]
func lanesRotate16WithRejectedGroup(values: *[16] u32)
{
    (deref values)[4]  = Swag.rol((deref values)[0], 16)
    (deref values)[5]  = Swag.rol((deref values)[1], 16)
    (deref values)[6]  = Swag.rol((deref values)[2], 16)
    (deref values)[7]  = Swag.rol((deref values)[3], 16)
    (deref values)[8]  = Swag.rol((deref values)[12], 16) - Swag.countOnes((deref values)[12])
    (deref values)[9]  = Swag.rol((deref values)[13], 16) - Swag.countOnes((deref values)[13])
    (deref values)[10] = Swag.rol((deref values)[14], 16) - Swag.countOnes((deref values)[14])
    (deref values)[11] = Swag.rol((deref values)[15], 16) - Swag.countOnes((deref values)[15])
}

// The output parameter cannot alias this function's own frame. Keep the four
// load/XOR/store triples visible until the vectorizer has checked the group.
#[Swag.Optimize(true)]
func lanesXorOutputFromFrame(output: *[4] u32, seed: u32)
{
    var state: [4] u32
    if seed != 0
    {
        state = [seed + 1, seed + 10, seed + 20, seed + 30]
    }
    else
    {
        state = [1, 10, 20, 30]
    }
    (deref output)[0] ^= state[0] + 7
    (deref output)[1] ^= state[1] + 7
    (deref output)[2] ^= state[2] + 7
    (deref output)[3] ^= state[3] + 7
}

// Two incoming pointers can overlap. Later reads must observe earlier writes.
#[Swag.Optimize(true)]
func lanesXorOverlappingOutput(output: [*] u32, source: [*] u32)
{
    output[0] ^= source[0] + 7
    output[1] ^= source[1] + 7
    output[2] ^= source[2] + 7
    output[3] ^= source[3] + 7
}

// An incomplete chunk: three adjacent stores never form a packed group and
// must stay scalar.
#[Swag.Optimize(true)]
func threeLanes(values: *[8] u32)
{
    (deref values)[4] = (deref values)[0] + 1
    (deref values)[5] = (deref values)[1] + 1
    (deref values)[6] = (deref values)[2] + 1
}

#test
{
    var state: [16] u32
    for i in 16
    {
        state[i] = cast(u32, (i * 0x01010101))
    }
    chachaRounds(ref state)

    // Reference values from an independent scalar implementation of the same
    // 20 ChaCha rounds over this seed pattern.
    const Expected: [16] u32 = [
        0xFE5B380F, 0x0E67C12B, 0xCB991485, 0x0F7CDEF6,
        0x3D381414, 0x7C02A81A, 0x67490CA5, 0xEC264FC3,
        0x2A598CB0, 0xBCDF0F50, 0xA0FF67B6, 0x1E1813E1,
        0x6E6F2414, 0x3611BE53, 0x90B57CBF, 0x885F04F2]
    for i in 16
    {
        Swag.require(state[i] == Expected[i])
    }
}

#test
{
    Swag.require(chachaRoundsLocal() == 0x9679D982)
}

#test
{
    var values: [8] u32 = [10, 20, 30, 40, 0, 0, 0, 0]
    Swag.require(lanesThenReadBack(ref values) == 21)
    Swag.require(values[4] == 11 and values[5] == 21 and values[6] == 31 and values[7] == 41)
}

#test
{
    var values: [8] u32 = [10, 20, 30, 40, 0, 0, 0, 0]
    lanesAddConstant(ref values)
    Swag.require(values[4] == 15 and values[5] == 25 and values[6] == 35 and values[7] == 45)
}

#test
{
    var values: [8] u32 = [0x01234567, 0x89ABCDEF, 0x10203040, 0xFFEEDDCC, 0, 0, 0, 0]
    lanesRotate8(ref values)
    Swag.require(values[4] == 0x23456701 and values[5] == 0xABCDEF89)
    Swag.require(values[6] == 0x20304010 and values[7] == 0xEEDDCCFF)
}

#test
{
    var values: [8] u32 = [0x01234567, 0x89ABCDEF, 0x10203040, 0xFFEEDDCC, 0, 0, 0, 0]
    lanesRotate24(ref values)
    Swag.require(values[4] == 0x67012345 and values[5] == 0xEF89ABCD)
    Swag.require(values[6] == 0x40102030 and values[7] == 0xCCFFEEDD)
}

#test
{
    var values: [16] u32 = [0x01234567, 0x89ABCDEF, 0x10203040, 0xFFEEDDCC,
                            0, 0, 0, 0, 0, 0, 0, 0,
                            0xAABBCCDD, 0x11223344, 0x55667788, 0x99AABBCC]
    lanesRotate16WithRejectedGroup(ref values)
    for i in 4
    {
        Swag.require(values[4 + i] == Swag.rol(values[i], 16))
        Swag.require(values[8 + i] == Swag.rol(values[12 + i], 16) - Swag.countOnes(values[12 + i]))
    }
}

#test
{
    var output: [4] u32 = [100, 200, 300, 400]
    lanesXorOutputFromFrame(ref output, 10)
    Swag.require(output == [100 ^ 18, 200 ^ 27, 300 ^ 37, 400 ^ 47])

    var overlapping: [5] u32 = [1, 2, 3, 4, 5]
    lanesXorOverlappingOutput(cast([*] u32, ref overlapping[1]), cast([*] u32, ref overlapping[0]))
    Swag.require(overlapping == [1, 10, 18, 29, 33])
}

#[Swag.Optimize(true)]
func lanesAddFloatPairs(values: *[12] f32)
{
    (deref values)[8]  = (deref values)[0] + (deref values)[4]
    (deref values)[9]  = (deref values)[1] + (deref values)[5]
    (deref values)[10] = (deref values)[2] + (deref values)[6]
    (deref values)[11] = (deref values)[3] + (deref values)[7]
}

#[Swag.Optimize(true)]
func lanesMulFloatPairs(values: *[12] f32)
{
    (deref values)[8]  = (deref values)[0] * (deref values)[4]
    (deref values)[9]  = (deref values)[1] * (deref values)[5]
    (deref values)[10] = (deref values)[2] * (deref values)[6]
    (deref values)[11] = (deref values)[3] * (deref values)[7]
}

#[Swag.Optimize(true)]
func lanesDivFloatPairs(values: *[12] f32)
{
    (deref values)[8]  = (deref values)[0] / (deref values)[4]
    (deref values)[9]  = (deref values)[1] / (deref values)[5]
    (deref values)[10] = (deref values)[2] / (deref values)[6]
    (deref values)[11] = (deref values)[3] / (deref values)[7]
}

#[Swag.Optimize(true)]
func lanesMinFloatPairs(values: *[12] f32)
{
    (deref values)[8]  = Swag.min((deref values)[0], (deref values)[4])
    (deref values)[9]  = Swag.min((deref values)[1], (deref values)[5])
    (deref values)[10] = Swag.min((deref values)[2], (deref values)[6])
    (deref values)[11] = Swag.min((deref values)[3], (deref values)[7])
}

#[Swag.Optimize(true)]
func lanesMaxFloatPairs(values: *[12] f32)
{
    (deref values)[8]  = Swag.max((deref values)[0], (deref values)[4])
    (deref values)[9]  = Swag.max((deref values)[1], (deref values)[5])
    (deref values)[10] = Swag.max((deref values)[2], (deref values)[6])
    (deref values)[11] = Swag.max((deref values)[3], (deref values)[7])
}

#[Swag.Optimize(true)]
func lanesSqrtFloat(values: *[8] f32)
{
    (deref values)[4] = Swag.sqrt((deref values)[0])
    (deref values)[5] = Swag.sqrt((deref values)[1])
    (deref values)[6] = Swag.sqrt((deref values)[2])
    (deref values)[7] = Swag.sqrt((deref values)[3])
}

#[Swag.Optimize(true)]
func lanesAbsFloat(values: *[8] f32)
{
    (deref values)[4] = Swag.abs((deref values)[0])
    (deref values)[5] = Swag.abs((deref values)[1])
    (deref values)[6] = Swag.abs((deref values)[2])
    (deref values)[7] = Swag.abs((deref values)[3])
}

#[Swag.Optimize(true)]
func lanesAddFloatConstant(values: *[8] f32)
{
    (deref values)[4] = (deref values)[0] + 1.5_f32
    (deref values)[5] = (deref values)[1] + 1.5_f32
    (deref values)[6] = (deref values)[2] + 1.5_f32
    (deref values)[7] = (deref values)[3] + 1.5_f32
}

struct FloatToIntLanes
{
    input:  [4] f32
    output: [4] s32
}

#[Swag.Optimize(true)]
func lanesTruncFloatToS32(values: *FloatToIntLanes)
{
    values.output[0] = cast(s32, values.input[0])
    values.output[1] = cast(s32, values.input[1])
    values.output[2] = cast(s32, values.input[2])
    values.output[3] = cast(s32, values.input[3])
}

#[Swag.Optimize(true)]
func lanesFloorFloat(values: *[8] f32)
{
    (deref values)[4] = Swag.floor((deref values)[0])
    (deref values)[5] = Swag.floor((deref values)[1])
    (deref values)[6] = Swag.floor((deref values)[2])
    (deref values)[7] = Swag.floor((deref values)[3])
}

#test
{
    var values: [16] u32 = [0, 1, 2, 3, 4, 5, 6, 7, 0, 0, 0, 0, 0, 0, 0, 0]
    lanesAddConstantTwice(ref values)
    for i in 8
    {
        Swag.require(values[i + 8] == i + 5)
    }
}

#test
{
    var values: [8] u32 = [0, 1, 0xFF00FF, 0xFFFF_FFFF, 0, 0, 0, 0]
    lanesXorMask(ref values)
    Swag.require(values[4] == 0xFF00FF and values[5] == 0xFF00FE and values[6] == 0 and values[7] == 0xFF00FF00)
}

#test
{
    var values: [12] f32 = [1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32, 10.0_f32, 20.0_f32, 30.0_f32, 40.0_f32, 0, 0, 0, 0]
    lanesAddFloatPairs(ref values)
    Swag.require(values[8] == 11.0_f32 and
                 values[9] == 22.0_f32 and
                 values[10] == 33.0_f32 and
                 values[11] == 44.0_f32)
}

#test
{
    var values: [12] f32 = [1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32, 10.0_f32, 20.0_f32, 30.0_f32, 40.0_f32, 0, 0, 0, 0]
    lanesMulFloatPairs(ref values)
    Swag.require(values[8] == 10.0_f32 and
                 values[9] == 40.0_f32 and
                 values[10] == 90.0_f32 and
                 values[11] == 160.0_f32)
}

#test
{
    var values: [12] f32 = [10.0_f32, 20.0_f32, 30.0_f32, 40.0_f32, 2.0_f32, 4.0_f32, 5.0_f32, 8.0_f32, 0, 0, 0, 0]
    lanesDivFloatPairs(ref values)
    Swag.require(values[8] == 5.0_f32 and
                 values[9] == 5.0_f32 and
                 values[10] == 6.0_f32 and
                 values[11] == 5.0_f32)
}

#test
{
    var values: [12] f32 = [10.0_f32, 2.0_f32, 30.0_f32, 4.0_f32, 1.0_f32, 20.0_f32, 3.0_f32, 40.0_f32, 0, 0, 0, 0]
    lanesMinFloatPairs(ref values)
    Swag.require(values[8] == 1.0_f32 and
                 values[9] == 2.0_f32 and
                 values[10] == 3.0_f32 and
                 values[11] == 4.0_f32)
}

#test
{
    var values: [12] f32 = [10.0_f32, 2.0_f32, 30.0_f32, 4.0_f32, 1.0_f32, 20.0_f32, 3.0_f32, 40.0_f32, 0, 0, 0, 0]
    lanesMaxFloatPairs(ref values)
    Swag.require(values[8] == 10.0_f32 and
                 values[9] == 20.0_f32 and
                 values[10] == 30.0_f32 and
                 values[11] == 40.0_f32)
}

#test
{
    var values: [8] f32 = [1.0_f32, 4.0_f32, 9.0_f32, 16.0_f32, 0, 0, 0, 0]
    lanesSqrtFloat(ref values)
    Swag.require(values[4] == 1.0_f32 and values[5] == 2.0_f32 and values[6] == 3.0_f32 and values[7] == 4.0_f32)
}

#test
{
    var values: [8] f32 = [-1.5_f32, 0.0_f32, 2.25_f32, -4.0_f32, 0, 0, 0, 0]
    lanesAbsFloat(ref values)
    Swag.require(values[4] == 1.5_f32 and values[5] == 0.0_f32 and values[6] == 2.25_f32 and values[7] == 4.0_f32)
}

#test
{
    var values: [8] f32 = [-1.5_f32, 0.0_f32, 2.25_f32, -4.0_f32, 0, 0, 0, 0]
    lanesAddFloatConstant(ref values)
    Swag.require(values[4] == 0.0_f32 and
                 values[5] == 1.5_f32 and
                 values[6] == 3.75_f32 and
                 values[7] == -2.5_f32)
}

#test
{
    var values: FloatToIntLanes
    values.input = [-1.5_f32, 0.0_f32, 2.25_f32, -4.0_f32]
    lanesTruncFloatToS32(ref values)
    Swag.require(values.output == [-1, 0, 2, -4])
}

#test
{
    var values: [8] f32 = [-1.5_f32, 0.0_f32, 2.75_f32, -4.0_f32, 0, 0, 0, 0]
    lanesFloorFloat(ref values)
    Swag.require(values[4] == -2.0_f32 and
                 values[5] == 0.0_f32 and
                 values[6] == 2.0_f32 and
                 values[7] == -4.0_f32)
}

#test
{
    var values: [8] u32 = [10, 20, 30, 40, 0, 0, 0, 99]
    threeLanes(ref values)
    Swag.require(values[4] == 11 and values[5] == 21 and values[6] == 31 and values[7] == 99)
}
