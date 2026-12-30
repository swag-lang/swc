#global public
#global namespace Crypto
#global #[Swag.StrictSafety]
#global #[Swag.Safety(.Overflow, false)]

private alias SalsaVector = Math.Simd.U32x4
private alias SalsaBlock  = [4] SalsaVector
private const SalsaChunkSize = #sizeof(SalsaBlock)

// One Salsa chunk, which stays within its own cache line.
#[Swag.Align(64)]
private struct SalsaLine
{
    rows: SalsaBlock
}

private const SalsaShiftOne:   SalsaVector = [1, 2, 3, 0]
private const SalsaShiftTwo:   SalsaVector = [2, 3, 0, 1]
private const SalsaShiftThree: SalsaVector = [3, 0, 1, 2]

// The packed layout makes each vector lane one row, starting at its diagonal
// word. Integerify can still read the first word of the final chunk in place.
#[Swag.Inline]
private func scryptPack(bytes: [..] const u8)->SalsaBlock
{
    var words: [SalsaChunkSize / #sizeof(u32)] u32
    for word in words.count
    {
        words[word] = Math.readLittleEndian!{u32}(bytes, word * #sizeof(u32))
    }

    var block = Slice.loadAt!{SalsaBlock}(words)
    block[1] = Swag.vecShuffle(block[1], SalsaShiftOne)
    block[2] = Swag.vecShuffle(block[2], SalsaShiftTwo)
    block[3] = Swag.vecShuffle(block[3], SalsaShiftThree)
    Math.Simd.transpose4x4(ref block)
    Crypto.secureClear(words)
    return block
}

#[Swag.Inline]
private func scryptUnpack(packed: SalsaBlock, bytes: [..] u8)
{
    var block = packed
    Math.Simd.transpose4x4(ref block)
    block[1] = Swag.vecShuffle(block[1], SalsaShiftThree)
    block[2] = Swag.vecShuffle(block[2], SalsaShiftTwo)
    block[3] = Swag.vecShuffle(block[3], SalsaShiftOne)
    for row, index in block
    {
        Slice.storeAt(bytes, index * #sizeof(SalsaVector), Math.nativeToLittleEndian(row))
    }
}

#[Swag.Inline]
private func scryptRotate!{Packed: bool, Count: u8}(value: SalsaVector)->SalsaVector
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
private func scryptSalsaRound!{Packed: bool}(a, b, c, d: *SalsaVector)
{
    deref b ^= scryptRotate!{Packed, 7_u8}(deref a + deref d)
    deref c ^= scryptRotate!{Packed, 9_u8}(deref b + deref a)
    deref d ^= scryptRotate!{Packed, 13_u8}(deref c + deref b)
    deref a ^= scryptRotate!{Packed, 18_u8}(deref d + deref c)
}

#[Swag.Inline]
private func scryptSalsa208!{Packed: bool}(target: *SalsaBlock, previous, source: *const SalsaBlock)
{
    var a = (deref previous)[0] ^ (deref source)[0]
    var b = (deref previous)[1] ^ (deref source)[1]
    var c = (deref previous)[2] ^ (deref source)[2]
    var d = (deref previous)[3] ^ (deref source)[3]

    let startA = a
    let startB = b
    let startC = c
    let startD = d
    for _ in 4
    {
        // Rotate the lanes into columns, then restore the row arrangement.
        var columnB = Swag.vecShuffle(d, SalsaShiftOne)
        var columnC = Swag.vecShuffle(c, SalsaShiftTwo)
        var columnD = Swag.vecShuffle(b, SalsaShiftThree)
        scryptSalsaRound!{Packed}(ref a, ref columnB, ref columnC, ref columnD)
        b = Swag.vecShuffle(columnD, SalsaShiftOne)
        c = Swag.vecShuffle(columnC, SalsaShiftTwo)
        d = Swag.vecShuffle(columnB, SalsaShiftThree)
        scryptSalsaRound!{Packed}(ref a, ref b, ref c, ref d)
    }

    (deref target)[0] = startA + a
    (deref target)[1] = startB + b
    (deref target)[2] = startC + c
    (deref target)[3] = startD + d
}

#[Swag.Inline]
private func scryptBlockMix!{Packed: bool}(source: [..] const SalsaLine, target: [..] SalsaLine, r: u32)
{
    let blockCount = cast(u64, r) * 2
    scryptSalsa208!{Packed}(ref target[0].rows, ref source[blockCount - 1].rows, ref source[0].rows)

    var previous = 0_u64
    for chunk in 1 until blockCount
    {
        // BlockMix groups the even chunks before the odd chunks.
        let result = chunk / 2 + (chunk % 2) * r
        scryptSalsa208!{Packed}(ref target[result].rows, ref target[previous].rows, ref source[chunk].rows)

        // The output block becomes the input state for the next chunk.
        previous = result
    }
}

private func scryptRomix!{Packed: bool}(block: [..] u8, costN: u32, blockR: u32)
{
    // N blocks, then the two blocks that each step reads and writes in turn.
    let chunks       = block.count / SalsaChunkSize
    let vectorChunks = chunks * costN
    var storage: Array!{SalsaLine}
    storage.reserve(vectorChunks + 2 * chunks)
    #[Swag.Trusted("The two first loops write every line before anything reads it")]
    {
        discard storage.emplaceSlice(vectorChunks + 2 * chunks)
    }

    let lines = storage.toSlice()
    defer Crypto.secureClear(lines)

    let vector  = lines[until vectorChunks]
    var current = lines[vectorChunks until vectorChunks + chunks]
    var next    = lines[vectorChunks + chunks until]
    for chunk in chunks
    {
        current[chunk].rows = scryptPack(block[chunk * SalsaChunkSize until (chunk + 1) * SalsaChunkSize])
    }

    for index in costN
    {
        let first = cast(u64, index) * chunks
        Slice.copy(vector[first until first + chunks], current)
        scryptBlockMix!{Packed}(current, next, blockR)
        let completed = next
        next    = current
        current = completed
    }

    let mask = costN - 1
    for _ in costN
    {
        // N fits in 32 bits, so Integerify needs only the low word.
        let integer  = current[chunks - 1].rows[0][0]
        let first    = cast(u64, integer & mask) * chunks
        let selected = vector[first until first + chunks]
        for ref line, index in selected
        {
            for row in 4
            {
                current[index].rows[row] ^= line.rows[row]
            }
        }

        scryptBlockMix!{Packed}(current, next, blockR)
        let completed = next
        next    = current
        current = completed
    }

    for ref line, index in current
    {
        scryptUnpack(line.rows, block[index * SalsaChunkSize until (index + 1) * SalsaChunkSize])
    }
}

private func scryptRomixDispatch(block: [..] u8, costN: u32, blockR: u32)
{
    if Swag.hasCpuFeature(.PackedRotate)
    {
        scryptRomix!{true}(block, costN, blockR)
    }
    else
    {
        scryptRomix!{false}(block, costN, blockR)
    }
}

// Derives a key with scrypt (RFC 7914) and an explicit upper bound on temporary memory.
//
// `costN` must be a power of two greater than one and lower than 2^(16 * `blockR`); `blockR` and
// `parallelP` must be positive.
// `maxMemoryBytes` bounds the ROMix vectors and working buffers before allocation. The output
// may be empty. Fails with [[Core.Errors.BadParameterError]] for invalid cost parameters or when
// the requested working set exceeds the memory bound.
func scrypt(password, salt: [..] const u8, costN, blockR, parallelP: u32, maxMemoryBytes: u64, destination: [..] u8) fail
{
    if costN < 2 or (costN & (costN - 1)) != 0 or not blockR or not parallelP
    {
        fail Errors.BadParameterError{"scrypt needs a power-of-two cost above one and positive r and p"}
    }

    // A larger block size allows every power of two that fits in 32 bits.
    if blockR == 1 and costN >= 1 << 16
    {
        fail Errors.BadParameterError{"scrypt needs a cost below 2^(16 * r)"}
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
    let lanes = Swag.partsOf(blocks.toSlice(), blockSize)
    parallel for |lanes, costN, blockR| lane in lanes.count()
    {
        scryptRomixDispatch(lanes[lane], costN, blockR)
    }

    try pbkdf2HmacSha256(password, blocks.toSlice(), 1, destination)
}
