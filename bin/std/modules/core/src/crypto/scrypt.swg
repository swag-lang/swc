#global public
#global namespace Crypto
#global #[Swag.Safety(.Overflow, false)]

private alias SalsaVector = Math.Simd.U32x4
private alias SalsaBlock  = [4] SalsaVector
private const SalsaChunkSize = #sizeof(SalsaBlock)

private const SalsaShiftOne:   SalsaVector = [1, 2, 3, 0]
private const SalsaShiftTwo:   SalsaVector = [2, 3, 0, 1]
private const SalsaShiftThree: SalsaVector = [3, 0, 1, 2]

// The packed layout makes each vector lane one row, starting at its diagonal
// word. Integerify can still read the first word of the final chunk in place.
#[Swag.Inline]
private func scryptPack(block: *SalsaBlock)
{
    let words = cast([*] u32, &block[][0])
    for word in SalsaChunkSize / #sizeof(u32)
    {
        words[word] = Math.littleEndianToNative(words[word])
    }

    block[][1] = Swag.vecShuffle(block[][1], SalsaShiftOne)
    block[][2] = Swag.vecShuffle(block[][2], SalsaShiftTwo)
    block[][3] = Swag.vecShuffle(block[][3], SalsaShiftThree)
    Math.Simd.transpose4x4(block)
}

#[Swag.Inline]
private func scryptUnpack(block: *SalsaBlock)
{
    Math.Simd.transpose4x4(block)
    block[][1] = Swag.vecShuffle(block[][1], SalsaShiftThree)
    block[][2] = Swag.vecShuffle(block[][2], SalsaShiftTwo)
    block[][3] = Swag.vecShuffle(block[][3], SalsaShiftOne)
    let words = cast([*] u32, &block[][0])
    for word in SalsaChunkSize / #sizeof(u32)
    {
        words[word] = Math.nativeToLittleEndian(words[word])
    }
}

#[Swag.Inline]
private func(Packed: bool, Count: u8) scryptRotate(value: SalsaVector)->SalsaVector
{
    #static if Packed
    {
        return Swag.vecRotateRight(value, 32_u8 - Count)
    }
    else
    {
        return Swag.rol(value, Count)
    }
}

#[Swag.Inline]
private func(Packed: bool) scryptSalsaRound(a, b, c, d: *SalsaVector)
{
    b[] ^= scryptRotate!{Packed, 7_u8}(a[] + d[])
    c[] ^= scryptRotate!{Packed, 9_u8}(b[] + a[])
    d[] ^= scryptRotate!{Packed, 13_u8}(c[] + b[])
    a[] ^= scryptRotate!{Packed, 18_u8}(d[] + c[])
}

#[Swag.Inline]
private func(Packed: bool) scryptSalsa208(target: *SalsaBlock, previous, source: const *SalsaBlock)
{
    var a = previous[][0] ^ source[][0]
    var b = previous[][1] ^ source[][1]
    var c = previous[][2] ^ source[][2]
    var d = previous[][3] ^ source[][3]

    let startA = a
    let startB = b
    let startC = c
    let startD = d
    for 4
    {
        // Rotate the lanes into columns, then restore the row arrangement.
        var columnB = Swag.vecShuffle(d, SalsaShiftOne)
        var columnC = Swag.vecShuffle(c, SalsaShiftTwo)
        var columnD = Swag.vecShuffle(b, SalsaShiftThree)
        scryptSalsaRound!{Packed}(&a, &columnB, &columnC, &columnD)
        b = Swag.vecShuffle(columnD, SalsaShiftOne)
        c = Swag.vecShuffle(columnC, SalsaShiftTwo)
        d = Swag.vecShuffle(columnB, SalsaShiftThree)
        scryptSalsaRound!{Packed}(&a, &b, &c, &d)
    }

    target[][0] = startA + a
    target[][1] = startB + b
    target[][2] = startC + c
    target[][3] = startD + d
}

#[Swag.Inline]
private func(Packed: bool) scryptBlockMix(source: const [*] SalsaBlock, target: [*] SalsaBlock, r: u32)
{
    let blockCount = cast(u64, r) * 2
    var previous   = &source[blockCount - 1]
    for chunk in blockCount
    {
        // BlockMix groups the even chunks before the odd chunks.
        let result = &target[chunk / 2 + (chunk % 2) * r]
        scryptSalsa208!{Packed}(result, previous, &source[chunk])

        // The output block becomes the input state for the next chunk.
        previous = result
    }
}

private func(Packed: bool) scryptRomix(block: [..] u8, costN: u32, blockR: u32, blockSize: u64)
{
    let vectorSize  = blockSize * costN
    let scratchSize = vectorSize + blockSize

    // Keep each Salsa chunk within its own cache line.
    let storage = cast([*] u8, Memory.alloc(scratchSize, alignment: 64))
    defer
    {
        Crypto.secureClear(Swag.makeSlice(storage, scratchSize))
        Memory.free(storage, scratchSize)
    }

    let chunks = blockSize / SalsaChunkSize
    let blocks = cast([*] SalsaBlock, block.buffer)
    for chunk in chunks
    {
        scryptPack(&blocks[chunk])
    }

    var current = blocks
    var next    = cast([*] SalsaBlock, storage + vectorSize)
    for index in costN
    {
        Swag.memcpy(storage + (cast(u64, index) * blockSize), current, blockSize)
        scryptBlockMix!{Packed}(current, next, blockR)
        let completed = next
        next    = current
        current = completed
    }

    const VectorSize = #sizeof(SalsaVector)
    let mask = costN - 1
    for costN
    {
        // N fits in 32 bits, so Integerify needs only the low word.
        let integer  = current[chunks - 1][0][0]
        let selected = cast(const [*] SalsaVector, storage + (cast(u64, integer & mask) * blockSize))
        let active   = cast([*] SalsaVector, current)
        for group in blockSize / VectorSize
        {
            active[group] ^= selected[group]
        }

        scryptBlockMix!{Packed}(current, next, blockR)
        let completed = next
        next    = current
        current = completed
    }

    // The two N-step loops leave the final block in the caller's buffer.
    for chunk in chunks
    {
        scryptUnpack(&blocks[chunk])
    }
}

private func scryptRomixDispatch(block: [..] u8, costN: u32, blockR: u32, blockSize: u64)
{
    if Swag.hasCpuFeature(.PackedRotate)
    {
        scryptRomix!{true}(block, costN, blockR, blockSize)
    }
    else
    {
        scryptRomix!{false}(block, costN, blockR, blockSize)
    }
}

// Derives a key with scrypt (RFC 7914) and an explicit upper bound on temporary memory.
//
// `costN` must be a power of two greater than one; `blockR` and `parallelP` must be positive.
// `maxMemoryBytes` bounds the ROMix vectors and working buffers before allocation. The output
// may be empty. Fails with [[Core.Errors.BadParameterError]] for invalid cost parameters or when
// the requested working set exceeds the memory bound.
func scrypt(password, salt: const [..] u8, costN, blockR, parallelP: u32, maxMemoryBytes: u64, destination: [..] u8) fail
{
    if costN < 2 or (costN & (costN - 1)) != 0 or not blockR or not parallelP
    {
        fail Errors.BadParameterError{"scrypt needs a power-of-two cost above one and positive r and p"}
    }

    if cast(u64, blockR) * parallelP >= (1_u64 << 30)
    {
        fail Errors.BadParameterError{"scrypt r times p exceeds the parameter limit"}
    }

    const SalsaBlockSize = 128_u64
    let blockSize = cast(u64, blockR) * SalsaBlockSize
    let laneCount = cast(u64, parallelP)
    if blockSize > Swag.U64.Max / laneCount
    {
        fail Errors.BadParameterError{"scrypt working set size overflows"}
    }

    let initialSize = blockSize * laneCount
    if cast(u64, costN) + 3 > Swag.U64.Max / initialSize
    {
        fail Errors.BadParameterError{"scrypt working set size overflows"}
    }

    let requiredMemory = initialSize * (cast(u64, costN) + 3)
    if requiredMemory > maxMemoryBytes
    {
        fail Errors.BadParameterError{"scrypt working set exceeds the memory limit"}
    }

    if not destination.count
    {
        return
    }

    var blocks: Array!{u8}
    blocks.resize(initialSize)
    defer Crypto.secureClear(blocks.toSlice())
    try pbkdf2HmacSha256(password, salt, 1, blocks.toSlice())

    // ROMix lanes are independent; each worker owns its block and its N-block vector.
    if parallelP > 1
    {
        catch parallel for |&blocks, costN, blockR, blockSize| lane in parallelP
        {
            let offset = cast(u64, lane) * blockSize
            scryptRomixDispatch(blocks.toSlice()[offset until offset + blockSize], costN, blockR, blockSize)
        }
        {
            fail Swag.err
        }
    }
    else
    {
        scryptRomixDispatch(blocks.toSlice(), costN, blockR, blockSize)
    }

    try pbkdf2HmacSha256(password, blocks.toSlice(), 1, destination)
}
