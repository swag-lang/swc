// Runtime fallbacks for dynamic memory-block intrinsics. Constant sizes are lowered inline by
// the compiler and never reach these functions.

const MemoryWordSize = #sizeof(u64)
alias MemoryVector     = #simd [16] u8
alias MemoryFillVector = #simd [2] u64
const MemoryVectorSize = #sizeof(MemoryVector)

// The bulk loops move 32 bytes per access: the x86-64-v3 baseline has 256-bit registers, and a
// copy is bound by its stores.
alias MemoryWideVector     = #simd [32] u8
const MemoryWideVectorSize = #sizeof(MemoryWideVector)

// Copies up to 31 bytes with two moves of the widest size that fits, the second one ending at
// `size`. Both loads precede both stores, so the copy is also correct for overlapping blocks.
#[Swag.Inline]
func __memoryCopySmall(target: [*] u8, source: [*] const u8, size: u64)
{
    if size >= MemoryVectorSize
    {
        let head = deref cast(*const MemoryVector, source)
        let tail = deref cast(*const MemoryVector, (source + size - MemoryVectorSize))
        deref cast(*MemoryVector, target) = head
        deref cast(*MemoryVector, (target + size - MemoryVectorSize)) = tail
    }
    else if size >= MemoryWordSize
    {
        let head = deref cast(*const u64, source)
        let tail = deref cast(*const u64, (source + size - MemoryWordSize))
        deref cast(*u64, target) = head
        deref cast(*u64, (target + size - MemoryWordSize)) = tail
    }
    else if size >= 4
    {
        let head = deref cast(*const u32, source)
        let tail = deref cast(*const u32, (source + size - 4))
        deref cast(*u32, target) = head
        deref cast(*u32, (target + size - 4)) = tail
    }
    else if size >= 2
    {
        let head = deref cast(*const u16, source)
        let tail = deref cast(*const u16, (source + size - 2))
        deref cast(*u16, target) = head
        deref cast(*u16, (target + size - 2)) = tail
    }
    else if size
    {
        target[0] = source[0]
    }
}

// Copies at least `MemoryWideVectorSize` bytes from the start. The last vector is loaded before
// any store and written last, ending at `size`, so a target below an overlapping source stays
// correct: every group of vectors is loaded before it is stored.
#[Swag.Inline]
func __memoryCopyForward(target: [*] u8, source: [*] const u8, size: u64)
{
    let tail   = deref cast(*const MemoryWideVector, (source + size - MemoryWideVectorSize))
    var offset = 0_u64
    if size >= 4 * MemoryWideVectorSize
    {
        // The offset of the last whole group: the loop then tests its counter alone.
        let lastGroup = size - 4 * MemoryWideVectorSize
        while offset <= lastGroup
        {
            let targetVectors = cast([*] MemoryWideVector, (target + offset))
            let sourceVectors = cast([*] const MemoryWideVector, (source + offset))
            let source0       = sourceVectors[0]
            let source1       = sourceVectors[1]
            let source2       = sourceVectors[2]
            let source3       = sourceVectors[3]
            targetVectors[0] = source0
            targetVectors[1] = source1
            targetVectors[2] = source2
            targetVectors[3] = source3
            offset += 4 * MemoryWideVectorSize
        }
    }

    while size - offset > MemoryWideVectorSize
    {
        let sourceVector = deref cast(*const MemoryWideVector, (source + offset))
        deref cast(*MemoryWideVector, (target + offset)) = sourceVector
        offset += MemoryWideVectorSize
    }

    deref cast(*MemoryWideVector, (target + size - MemoryWideVectorSize)) = tail
}

// Copies at least `MemoryWideVectorSize` bytes from the end. The first vector is loaded before
// any store and written last, so a target above an overlapping source stays correct.
func __memoryCopyBackward(target: [*] u8, source: [*] const u8, size: u64)
{
    let head   = deref cast(*const MemoryWideVector, source)
    var offset = size
    while offset >= 4 * MemoryWideVectorSize
    {
        offset -= 4 * MemoryWideVectorSize
        let targetVectors = cast([*] MemoryWideVector, (target + offset))
        let sourceVectors = cast([*] const MemoryWideVector, (source + offset))
        let source0       = sourceVectors[0]
        let source1       = sourceVectors[1]
        let source2       = sourceVectors[2]
        let source3       = sourceVectors[3]
        targetVectors[3] = source3
        targetVectors[2] = source2
        targetVectors[1] = source1
        targetVectors[0] = source0
    }

    while offset > MemoryWideVectorSize
    {
        offset -= MemoryWideVectorSize
        let sourceVector = deref cast(*const MemoryWideVector, (source + offset))
        deref cast(*MemoryWideVector, (target + offset)) = sourceVector
    }

    deref cast(*MemoryWideVector, target) = head
}

// Fills sizes below 32 with two stores of the widest size that fits, the second one ending at
// `size`. Larger fills run the vector loops and end with a vector store ending at `size`.
func memset(dst: [*] void, value: u8, size: u64)
{
    let target = cast([*] u8, dst)
    if size < 2 * MemoryVectorSize
    {
        if size >= MemoryVectorSize
        {
            let vector = Swag.vecSplat(cast(u64, value) * 0x0101_0101_0101_0101_u64)
            deref cast(*MemoryFillVector, target) = vector
            deref cast(*MemoryFillVector, (target + size - MemoryVectorSize)) = vector
        }
        else if size >= MemoryWordSize
        {
            let word = cast(u64, value) * 0x0101_0101_0101_0101_u64
            deref cast(*u64, target) = word
            deref cast(*u64, (target + size - MemoryWordSize)) = word
        }
        else if size >= 4
        {
            let word = cast(u32, value) * 0x0101_0101_u32
            deref cast(*u32, target) = word
            deref cast(*u32, (target + size - 4)) = word
        }
        else if size >= 2
        {
            let word = cast(u16, value) * 0x0101_u16
            deref cast(*u16, target) = word
            deref cast(*u16, (target + size - 2)) = word
        }
        else if size
        {
            target[0] = value
        }

        return
    }

    let vector = Swag.vecSplat(cast(u64, value) * 0x0101_0101_0101_0101_u64)
    var offset = 0_u64
    if size >= 4 * MemoryVectorSize
    {
        // The offset of the last whole group: the loop then tests its counter alone.
        let lastGroup = size - 4 * MemoryVectorSize
        while offset <= lastGroup
        {
            let targetVectors = cast([*] MemoryFillVector, (target + offset))
            targetVectors[0] = vector
            targetVectors[1] = vector
            targetVectors[2] = vector
            targetVectors[3] = vector
            offset += 4 * MemoryVectorSize
        }
    }

    while size - offset > MemoryVectorSize
    {
        deref cast(*MemoryFillVector, (target + offset)) = vector
        offset += MemoryVectorSize
    }

    deref cast(*MemoryFillVector, (target + size - MemoryVectorSize)) = vector
}

func memcpy(dst: [*] void, src: [*] const void, size: u64)
{
    let target = cast([*] u8, dst)
    let source = cast([*] const u8, src)
    if size >= MemoryWideVectorSize
    {
        __memoryCopyForward(target, source, size)
    }
    else
    {
        __memoryCopySmall(target, source, size)
    }
}

func memmove(dst: [*] void, src: [*] const void, size: u64)
{
    let target = cast([*] u8, dst)
    let source = cast([*] const u8, src)
    if size < MemoryWideVectorSize
    {
        __memoryCopySmall(target, source, size)
        return
    }

    let targetAddress = cast(u64, target)
    let sourceAddress = cast(u64, source)
    if targetAddress == sourceAddress
    {
        return
    }

    if targetAddress < sourceAddress or targetAddress - sourceAddress >= size
    {
        __memoryCopyForward(target, source, size)
    }
    else
    {
        __memoryCopyBackward(target, source, size)
    }
}

#[Swag.Inline]
private func memcmpDifferenceIndex(difference: u64, width: u32)->u64
{
    discard width
    #static if #gettag("Swag.Endian", string, "little") == "big"
    {
        return cast(u64, Swag.leadingZeros(difference)) / 8 - (8 - cast(u64, width))
    }
    else
    {
        return cast(u64, Swag.trailingZeros(difference)) / 8
    }
}

// Tells whether two blocks of 1 to 32 bytes hold the same bytes. Equality needs no ordering, so
// each size class reads the head and the tail of both blocks, overlapping when `size` is not a
// multiple of the chunk, and tests the combined difference once instead of walking to the first
// differing byte. Both loads of a class precede the test, and nothing outside the blocks is read.
#[Swag.Inline]
func __memoryEqualSmall(left, right: [*] const void, size: u64)->bool
{
    let leftBytes  = cast([*] const u8, left)
    let rightBytes = cast([*] const u8, right)
    if size >= MemoryVectorSize
    {
        let leftHead  = deref cast(*const MemoryVector, leftBytes)
        let rightHead = deref cast(*const MemoryVector, rightBytes)
        let leftTail  = deref cast(*const MemoryVector, (leftBytes + size - MemoryVectorSize))
        let rightTail = deref cast(*const MemoryVector, (rightBytes + size - MemoryVectorSize))
        let headEqual = Swag.vecMask(leftHead == rightHead)
        let tailEqual = Swag.vecMask(leftTail == rightTail)
        return (headEqual & tailEqual) == 0xFFFF
    }

    if size >= MemoryWordSize
    {
        let head = deref cast(*const u64, leftBytes) ^ deref cast(*const u64, rightBytes)
        let tail = deref cast(*const u64, (leftBytes + size - MemoryWordSize)) ^ deref cast(*const u64, (rightBytes + size - MemoryWordSize))
        return (head | tail) == 0
    }

    if size >= 4
    {
        let head = deref cast(*const u32, leftBytes) ^ deref cast(*const u32, rightBytes)
        let tail = deref cast(*const u32, (leftBytes + size - 4)) ^ deref cast(*const u32, (rightBytes + size - 4))
        return (head | tail) == 0
    }

    // One to three bytes: the first, the middle and the last cover every position.
    let middle = size >> 1
    let last   = size - 1
    return ((leftBytes[0] ^ rightBytes[0]) |
            (leftBytes[middle] ^ rightBytes[middle]) |
            (leftBytes[last] ^ rightBytes[last])) == 0
}

// Returns whether two byte ranges hold the same bytes. A compare that answers its short cases
// itself ends with this call, which can then leave as a tail call: the short cases keep no stack
// frame of their own.
#[Swag.NoInline, Swag.ReadOnly]
func __memoryEqualLarge(left, right: [*] const void, size: u64)->bool
{
    return not Swag.memcmp(left, right, size)
}

#[Swag.ReadOnly]
func memcmp(left, right: [*] const void, size: u64)->s32
{
    if not size
    {
        return 0
    }

    let leftBytes  = cast([*] const u8, left)
    let rightBytes = cast([*] const u8, right)
    var offset     = 0_u64
    if size >= MemoryVectorSize
    {
        // The offset of the last whole vector: the loop then tests its counter alone.
        let lastVector = size - MemoryVectorSize
        while offset <= lastVector
        {
            let leftVector  = deref cast(*const MemoryVector, (leftBytes + offset))
            let rightVector = deref cast(*const MemoryVector, (rightBytes + offset))
            let equalMask   = Swag.vecMask(leftVector == rightVector)
            if equalMask != 0xFFFF
            {
                // The lowest clear mask bit is the first byte that differs.
                let index = cast(u64, Swag.trailingZeros((~equalMask) & 0xFFFF))
                return cast(s32, leftBytes[offset + index]) - cast(s32, rightBytes[offset + index])
            }

            offset += MemoryVectorSize
        }
    }

    // After the vector loop, compare the head and tail of the remaining range.
    // Their overlap stays inside the range and avoids a separate test per tail bit.
    let remaining = size - offset
    if remaining >= MemoryWordSize
    {
        let leftWord   = deref cast(*const u64, (leftBytes + offset))
        let rightWord  = deref cast(*const u64, (rightBytes + offset))
        let difference = leftWord ^ rightWord
        if difference
        {
            let index = memcmpDifferenceIndex(difference, 8)
            return cast(s32, leftBytes[offset + index]) - cast(s32, rightBytes[offset + index])
        }

        offset += MemoryWordSize
        if offset == size
        {
            return 0
        }

        offset = size - MemoryWordSize
        let leftTail       = deref cast(*const u64, (leftBytes + offset))
        let rightTail      = deref cast(*const u64, (rightBytes + offset))
        let tailDifference = leftTail ^ rightTail
        if tailDifference
        {
            let index = memcmpDifferenceIndex(tailDifference, 8)
            return cast(s32, leftBytes[offset + index]) - cast(s32, rightBytes[offset + index])
        }

        return 0
    }

    if remaining >= 4
    {
        let leftPart   = deref cast(*const u32, (leftBytes + offset))
        let rightPart  = deref cast(*const u32, (rightBytes + offset))
        let difference = leftPart ^ rightPart
        if difference
        {
            let index = memcmpDifferenceIndex(cast(u64, difference), 4)
            return cast(s32, leftBytes[offset + index]) - cast(s32, rightBytes[offset + index])
        }

        offset += 4
        if offset == size
        {
            return 0
        }

        offset = size - 4
        let leftTail       = deref cast(*const u32, (leftBytes + offset))
        let rightTail      = deref cast(*const u32, (rightBytes + offset))
        let tailDifference = leftTail ^ rightTail
        if tailDifference
        {
            let index = memcmpDifferenceIndex(cast(u64, tailDifference), 4)
            return cast(s32, leftBytes[offset + index]) - cast(s32, rightBytes[offset + index])
        }

        return 0
    }

    if remaining >= 2
    {
        let leftPart   = deref cast(*const u16, (leftBytes + offset))
        let rightPart  = deref cast(*const u16, (rightBytes + offset))
        let difference = leftPart ^ rightPart
        if difference
        {
            let index = memcmpDifferenceIndex(cast(u64, difference), 2)
            return cast(s32, leftBytes[offset + index]) - cast(s32, rightBytes[offset + index])
        }

        offset += 2
        if offset == size
        {
            return 0
        }

        return cast(s32, leftBytes[size - 1]) - cast(s32, rightBytes[size - 1])
    }

    if remaining
    {
        return cast(s32, leftBytes[offset]) - cast(s32, rightBytes[offset])
    }

    return 0
}
