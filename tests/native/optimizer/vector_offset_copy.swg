#global private

// A copy loop that moves whole vectors through `target + offset` and `source + offset` reads
// and writes `[source + offset]` and `[target + offset]` directly, and its `size - offset`
// header test is repeated on the back edge. The copy is checked across lengths that end
// in each loop, with the target below an overlapping source and with disjoint buffers.

alias CopyVector = #simd [16] u8

#[Swag.NoInline]
func copyForward(target: [*] u8, source: [*] const u8, size: u64)
{
    let tail   = deref cast(*const CopyVector, (source + size - 16))
    var offset = 0_u64
    while size - offset >= 64
    {
        let targetVectors = cast([*] CopyVector, (target + offset))
        let sourceVectors = cast([*] const CopyVector, (source + offset))
        let source0       = sourceVectors[0]
        let source1       = sourceVectors[1]
        let source2       = sourceVectors[2]
        let source3       = sourceVectors[3]
        targetVectors[0] = source0
        targetVectors[1] = source1
        targetVectors[2] = source2
        targetVectors[3] = source3
        offset += 64
    }

    while size - offset > 16
    {
        let sourceVector = deref cast(*const CopyVector, (source + offset))
        deref cast(*CopyVector, (target + offset)) = sourceVector
        offset += 16
    }

    deref cast(*CopyVector, (target + size - 16)) = tail
}

// Scalar fields read beside their shared address keep it: the sum is the counterexample
// where the address stays in a register.
#[Swag.NoInline]
func sumTriples(values: [*] u32, count: u64)->u64
{
    var total  = 0_u64
    var offset = 0_u64
    while count - offset >= 3
    {
        let cell = values + offset
        total  += cell[0] + cell[1] * 2 + cell[2] * 3
        offset += 3
    }

    return total
}

func fillPattern(bytes: [*] u8, count: u64, seed: u8)
{
    for i in count
    {
        bytes[i] = cast(u8, ((i * 7 + seed) & 0xFF))
    }
}

#test
{
    var source: [300] u8
    var target: [300] u8
    for size in [16_u64, 17, 31, 32, 63, 64, 65, 127, 128, 200, 255]
    {
        fillPattern(ref source[0], 300, 3)
        fillPattern(ref target[0], 300, 91)
        copyForward(ref target[1], ref source[2], size)
        Swag.require(target[0] == 91)
        for i in size
        {
            Swag.require(target[1 + i] == source[2 + i])
        }

        Swag.require(target[1 + size] == cast(u8, (((1 + size) * 7 + 91) & 0xFF)))
    }

    // The target lies two bytes below its source in the same buffer.
    var shared: [300] u8
    for size in [16_u64, 47, 64, 100, 250]
    {
        fillPattern(ref shared[0], 300, 5)
        copyForward(ref shared[4], ref shared[6], size)
        for i in size
        {
            Swag.require(shared[4 + i] == cast(u8, (((6 + i) * 7 + 5) & 0xFF)))
        }
    }

    var cells: [10] u32 = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    Swag.require(sumTriples(ref cells[0], 10) == (1 + 4 + 9) + (4 + 10 + 18) + (7 + 16 + 27))
    Swag.require(sumTriples(ref cells[0], 2) == 0)
}
