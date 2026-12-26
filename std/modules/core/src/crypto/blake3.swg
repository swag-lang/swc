#global namespace Hash
#global #[Swag.Safety(.Overflow, false)]
#global #[Swag.StrictSafety]

// BLAKE3's block size in bytes.
public const Blake3BlockSize = 64

// BLAKE3's chunk size in bytes.
public const Blake3ChunkSize = 1024

// BLAKE3 key size in bytes.
public const Blake3KeySize = 32

// Size in bytes of the digest that needs no extended output.
private const Blake3DigestSize = 32

private const Blake3Iv = Sha256InitialState

// The chaining value of a chunk or of a subtree.
private alias Blake3Cv = [8] u32

private const Blake3MessageSchedule: [7][16] u8 = [
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
    [2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8],
    [3, 4, 10, 12, 13, 2, 7, 14, 6, 5, 9, 0, 11, 15, 8, 1],
    [10, 7, 12, 9, 14, 3, 13, 15, 4, 0, 11, 2, 5, 8, 1, 6],
    [12, 13, 9, 11, 15, 10, 14, 8, 7, 2, 5, 3, 0, 1, 6, 4],
    [9, 14, 11, 5, 8, 12, 15, 1, 13, 3, 0, 10, 2, 6, 4, 7],
    [11, 15, 5, 0, 1, 9, 8, 6, 14, 10, 2, 12, 3, 4, 7, 13]]

private const Blake3ChunkStart        = 1_u32
private const Blake3ChunkEnd          = 2_u32
private const Blake3Parent            = 4_u32
private const Blake3Root              = 8_u32
private const Blake3KeyedHash         = 16_u32
private const Blake3DeriveKeyContext  = 32_u32
private const Blake3DeriveKeyMaterial = 64_u32

private struct Blake3Output
{
    inputCv:   Blake3Cv
    block:     [16] u32
    counter:   u64
    blockSize: u32
    flags:     u32
}

private alias Blake3Vector = Math.Simd.U32x4

private func blake3CompressTo!{Words: u64, LittleEndianOutput: bool}(inputCv, block: [*] const u32, counter: u64, blockSize, flags: u32, destination: [*] u32)
{
    const Left   = cast(Blake3Vector, [1_u32, 2, 3, 0])
    const Across = cast(Blake3Vector, [2_u32, 3, 0, 1])
    const Right  = cast(Blake3Vector, [3_u32, 0, 1, 2])
    const Rot16  = cast(Math.Simd.U8x16, [2_u8, 3, 0, 1, 6, 7, 4, 5, 10, 11, 8, 9, 14, 15, 12, 13])
    const Rot8   = cast(Math.Simd.U8x16, [1_u8, 2, 3, 0, 5, 6, 7, 4, 9, 10, 11, 8, 13, 14, 15, 12])

    // Keep one state row in each SIMD vector.
    let cvLow  = Math.Simd.load(inputCv)
    let cvHigh = Math.Simd.load(inputCv + 4)
    var a      = cvLow
    var b      = cvHigh
    var c      = Math.Simd.load(Blake3Iv.buffer)
    var d      = cast(Blake3Vector, [cast(u32, counter), cast(u32, (counter >> 32)), blockSize, flags])

    #[Swag.Mixin]
    func mix(x, y: Blake3Vector)
    {
        a += b + x
        d = cast #bit(Blake3Vector, Math.Simd.shuffle(cast #bit(Math.Simd.U8x16, (d ^ a)), Rot16))
        c += d
        b = Math.ror(b ^ c, 12)
        a += b + y
        d = cast #bit(Blake3Vector, Math.Simd.shuffle(cast #bit(Math.Simd.U8x16, (d ^ a)), Rot8))
        c += d
        b = Math.ror(b ^ c, 7)
    }

    #[Swag.Mixin]
    func mixRound(columnX, columnY, diagonalX, diagonalY: Blake3Vector)
    {
        mix(columnX, columnY)
        a = Math.Simd.permute(a, Right)
        c = Math.Simd.permute(c, Left)
        d = Math.Simd.permute(d, Across)
        mix(diagonalX, diagonalY)
        a = Math.Simd.permute(a, Left)
        c = Math.Simd.permute(c, Right)
        d = Math.Simd.permute(d, Across)
    }

    // Start the diagonal message vectors with the last word pair so row b stays in place.
    let block0    = Math.Simd.load(block)
    let block1    = Math.Simd.load(block + 4)
    let block2    = Math.Simd.load(block + 8)
    let block3    = Math.Simd.load(block + 12)
    var columnX   = Math.Simd.deinterleaveEven(block0, block1)
    var columnY   = Math.Simd.deinterleaveOdd(block0, block1)
    var diagonalX = Math.Simd.permute(Math.Simd.deinterleaveEven(block2, block3), Right)
    var diagonalY = Math.Simd.permute(Math.Simd.deinterleaveOdd(block2, block3), Right)

    mixRound(columnX, columnY, diagonalX, diagonalY)
    for 6
    {
        // Apply the BLAKE3 message permutation in each mix's lane order.
        let nextColumnX = Math.Simd.permute(Math.Simd.permute2(columnX, columnY, cast(Blake3Vector, [2_u32, 1, 5, 7])), Left)
        let nextColumnY = Math.Simd.permute2(columnX,
                                             Math.Simd.permute2(diagonalX, diagonalY, cast(Blake3Vector, [2_u32, 2, 7, 7])),
                                             cast(Blake3Vector, [3_u32, 4, 0, 6]))
        let nextDiagonalX = Math.Simd.permute2(diagonalY,
                                               Math.Simd.permute2(columnY, diagonalX, cast(Blake3Vector, [0_u32, 0, 7, 7])),
                                               cast(Blake3Vector, [0_u32, 4, 6, 1]))
        let nextDiagonalY = Math.Simd.permute2(diagonalX,
                                               Math.Simd.permute2(diagonalY, columnY, cast(Blake3Vector, [2_u32, 2, 6, 6])),
                                               cast(Blake3Vector, [1_u32, 4, 6, 0]))

        columnX   = nextColumnX
        columnY   = nextColumnY
        diagonalX = nextDiagonalX
        diagonalY = nextDiagonalY
        mixRound(columnX, columnY, diagonalX, diagonalY)
    }

    blake3StoreWords!{LittleEndianOutput}(destination, a ^ c)
    blake3StoreWords!{LittleEndianOutput}(destination + 4, b ^ d)
    #static if Words == 16
    {
        blake3StoreWords!{LittleEndianOutput}(destination + 8, c ^ cvLow)
        blake3StoreWords!{LittleEndianOutput}(destination + 12, d ^ cvHigh)
    }
}

#[Swag.Inline]
private func blake3StoreWords!{LittleEndian: bool}(destination: [*] u32, value: Blake3Vector)
{
    #static if LittleEndian
    {
        Math.Simd.store(destination, Math.nativeToLittleEndian(value))
    }
    else
    {
        Math.Simd.store(destination, value)
    }
}

#[Swag.NoInline]
private func blake3HashPartialBlock(data: [..] const u8, destination: [*] u32)
{
    const Flags = Blake3ChunkStart | Blake3ChunkEnd | Blake3Root
    var block: [Blake3BlockSize / #sizeof(u32)] u32
    if data.count
    {
        #[Swag.Trusted("The words are read as the bytes that they are")]
        {
            Slice.copy(cast([..] u8, block)[until data.count], data)
        }
    }

    blake3CompressTo!{8, true}(Blake3Iv.buffer, block.buffer, 0, cast(u32, data.count), Flags, destination)
    Crypto.secureClear(block)
}

private func blake3ReadWords!{Count: u64}(block: [*] const u8)->[Count] u32
{
    var words: #returntype
    for index in Count
    {
        words[index] = Math.readLittleEndian!{u32}(block + index * #sizeof(u32))
    }

    return words
}

// The compressor reads both halves of the current CV before writing the next CV in place.
#[Swag.Inline]
private func blake3CompressBlock(cv: [*] u32, bytes: [*] const u8, counter: u64, flags: u32)
{
    #static if BIG_ENDIAN
    {
        let words = blake3ReadWords!{16}(bytes)
        blake3CompressTo!{8, false}(cv, ref words[0], counter, Blake3BlockSize, flags, cv)
    }
    else
    {
        blake3CompressTo!{8, false}(cv, cast([*] const u32, bytes), counter, Blake3BlockSize, flags, cv)
    }
}

#[Swag.NoInline]
private func blake3HashChunkDigest(data: [..] const u8, destination: [*] u32)
{
    const Flags = Blake3ChunkEnd | Blake3Root
    var cv = Blake3Iv
    blake3CompressBlock(cv.buffer, data.buffer, 0, Blake3ChunkStart)

    var offset = cast(u64, Blake3BlockSize)
    while data.count - offset > Blake3BlockSize
    {
        blake3CompressBlock(cv.buffer, data.buffer + offset, 0, 0)
        offset += Blake3BlockSize
    }

    let remaining = data.count - offset
    if remaining == Blake3BlockSize
    {
        blake3CompressTo!{8, true}(cv.buffer, cast([*] const u32, data.buffer + offset), 0,
                                   Blake3BlockSize, Flags, destination)
    }
    else
    {
        var block: [Blake3BlockSize / #sizeof(u32)] u32

        #[Swag.Trusted("The words are read as the bytes that they are")]
        {
            Slice.copy(cast([..] u8, block)[until remaining], data[offset until])
        }

        blake3CompressTo!{8, true}(cv.buffer, block.buffer, 0, cast(u32, remaining), Flags, destination)
        Crypto.secureClear(block)
    }

    Crypto.secureClear(cv)
}

private func blake3OutputCv(output: *const Blake3Output)->Blake3Cv
{
    var cv: #returntype
    blake3CompressTo!{8, false}(output.inputCv.buffer, output.block.buffer, output.counter, output.blockSize, output.flags, ref cv[0])
    return cv
}

private func blake3ParentOutput(key, left, right: Blake3Cv, flags: u32)->Blake3Output
{
    var result: #returntype
    result.inputCv = key
    for index in 8
    {
        result.block[index]     = left[index]
        result.block[index + 8] = right[index]
    }

    result.blockSize = Blake3BlockSize
    result.flags     = flags | Blake3Parent
    return result
}

private func blake3ChunkOutput(data: [..] const u8, counter: u64, key: Blake3Cv, flags: u32)->Blake3Output
{
    var output: #returntype
    output.inputCv   = key
    output.counter   = counter
    output.flags     = flags | Blake3ChunkStart
    output.blockSize = Blake3BlockSize

    var offset = 0_u64
    while data.count - offset > Blake3BlockSize
    {
        blake3CompressBlock(output.inputCv.buffer, data.buffer + offset, counter, output.flags)
        output.flags = flags
        offset       += Blake3BlockSize
    }

    let remaining = data.count - offset
    output.blockSize = cast(u32, remaining)
    output.flags     |= Blake3ChunkEnd
    if remaining == Blake3BlockSize
    {
        output.block = blake3ReadWords!{16}(data.buffer + offset)
    }
    else
    {
        var tail: [Blake3BlockSize] u8
        if remaining
        {
            Slice.copy(tail[until remaining], data[offset until])
        }

        output.block = blake3ReadWords!{16}(ref tail[0])
        Crypto.secureClear(tail)
    }

    return output
}

private const Blake3ChunksPerBatch = 4

// Large updates can amortize worker scheduling across several complete batches.
private const Blake3ParallelBytes  = 64 * 1024
private const Blake3BlocksPerChunk = Blake3ChunkSize / Blake3BlockSize

#[Swag.Inline]
private func blake3Rotate!{Packed: bool, Count: u8, Vector}(value: Vector)->Vector
{
    #static if Packed
    {
        return Swag.vecRotateRight(value, Count)
    }
    else
    {
        return Swag.ror(value, Count)
    }
}

// The flags of block `blockIndex` of a complete chunk.
#[Swag.Inline]
private func blake3LeafFlags(flags: u32, blockIndex: u64)->u32
{
    var result = flags
    if blockIndex == 0
    {
        result |= Blake3ChunkStart
    }

    if blockIndex == Blake3BlocksPerChunk - 1
    {
        result |= Blake3ChunkEnd
    }

    return result
}

// Interleave independent columns to hide the latency of each rotation.
#[Swag.Mixin]
private func blake3MixColumns!{Vector, Round: u64, Offset: u64, PackedRotate: bool}(a0, a1, a2, a3, b0, b1, b2, b3, c0, c1, c2, c3, d0, d1, d2, d3: *Vector, message: *const ([16] Vector))
{
    scope
    {
        const Schedule = Blake3MessageSchedule[Round]
        deref a0 = (deref a0 + (deref message)[Schedule[Offset + 0]]) + deref b0
        deref a1 = (deref a1 + (deref message)[Schedule[Offset + 2]]) + deref b1
        deref a2 = (deref a2 + (deref message)[Schedule[Offset + 4]]) + deref b2
        deref a3 = (deref a3 + (deref message)[Schedule[Offset + 6]]) + deref b3
        deref d0 = blake3Rotate!{PackedRotate, 16}(deref d0 ^ deref a0)
        deref d1 = blake3Rotate!{PackedRotate, 16}(deref d1 ^ deref a1)
        deref d2 = blake3Rotate!{PackedRotate, 16}(deref d2 ^ deref a2)
        deref d3 = blake3Rotate!{PackedRotate, 16}(deref d3 ^ deref a3)

        deref c0 += deref d0
        deref c1 += deref d1
        deref c2 += deref d2
        deref c3 += deref d3
        deref b0 = blake3Rotate!{PackedRotate, 12}(deref b0 ^ deref c0)
        deref b1 = blake3Rotate!{PackedRotate, 12}(deref b1 ^ deref c1)
        deref b2 = blake3Rotate!{PackedRotate, 12}(deref b2 ^ deref c2)
        deref b3 = blake3Rotate!{PackedRotate, 12}(deref b3 ^ deref c3)

        deref a0 = (deref a0 + (deref message)[Schedule[Offset + 1]]) + deref b0
        deref a1 = (deref a1 + (deref message)[Schedule[Offset + 3]]) + deref b1
        deref a2 = (deref a2 + (deref message)[Schedule[Offset + 5]]) + deref b2
        deref a3 = (deref a3 + (deref message)[Schedule[Offset + 7]]) + deref b3
        deref d0 = blake3Rotate!{PackedRotate, 8}(deref d0 ^ deref a0)
        deref d1 = blake3Rotate!{PackedRotate, 8}(deref d1 ^ deref a1)
        deref d2 = blake3Rotate!{PackedRotate, 8}(deref d2 ^ deref a2)
        deref d3 = blake3Rotate!{PackedRotate, 8}(deref d3 ^ deref a3)

        deref c0 += deref d0
        deref c1 += deref d1
        deref c2 += deref d2
        deref c3 += deref d3
        deref b0 = blake3Rotate!{PackedRotate, 7}(deref b0 ^ deref c0)
        deref b1 = blake3Rotate!{PackedRotate, 7}(deref b1 ^ deref c1)
        deref b2 = blake3Rotate!{PackedRotate, 7}(deref b2 ^ deref c2)
        deref b3 = blake3Rotate!{PackedRotate, 7}(deref b3 ^ deref c3)
    }
}

#[Swag.Mixin]
private func blake3MixChunkRound!{Vector, Round: u64, PackedRotate: bool}(a0, a1, a2, a3, b0, b1, b2, b3, c0, c1, c2, c3, d0, d1, d2, d3: *Vector, message: *const ([16] Vector))
{
    scope
    {
        blake3MixColumns!{Vector, Round, 0, PackedRotate}(a0, a1, a2, a3, b0, b1, b2, b3,
                                                          c0, c1, c2, c3, d0, d1, d2, d3, message)
        blake3MixColumns!{Vector, Round, 8, PackedRotate}(a0, a1, a2, a3, b1, b2, b3, b0,
                                                          c2, c3, c0, c1, d3, d0, d1, d2, message)
    }
}

#[Swag.Mixin]
private func blake3MixChunkRounds!{Vector, PackedRotate: bool = false}(a0, a1, a2, a3, b0, b1, b2, b3, c0, c1, c2, c3, d0, d1, d2, d3: *Vector, message: *const ([16] Vector))
{
    blake3MixChunkRound!{Vector, 0, PackedRotate}(a0, a1, a2, a3, b0, b1, b2, b3, c0, c1, c2, c3, d0, d1, d2, d3, message)
    blake3MixChunkRound!{Vector, 1, PackedRotate}(a0, a1, a2, a3, b0, b1, b2, b3, c0, c1, c2, c3, d0, d1, d2, d3, message)
    blake3MixChunkRound!{Vector, 2, PackedRotate}(a0, a1, a2, a3, b0, b1, b2, b3, c0, c1, c2, c3, d0, d1, d2, d3, message)
    blake3MixChunkRound!{Vector, 3, PackedRotate}(a0, a1, a2, a3, b0, b1, b2, b3, c0, c1, c2, c3, d0, d1, d2, d3, message)
    blake3MixChunkRound!{Vector, 4, PackedRotate}(a0, a1, a2, a3, b0, b1, b2, b3, c0, c1, c2, c3, d0, d1, d2, d3, message)
    blake3MixChunkRound!{Vector, 5, PackedRotate}(a0, a1, a2, a3, b0, b1, b2, b3, c0, c1, c2, c3, d0, d1, d2, d3, message)
    blake3MixChunkRound!{Vector, 6, PackedRotate}(a0, a1, a2, a3, b0, b1, b2, b3, c0, c1, c2, c3, d0, d1, d2, d3, message)
}

// When the final block stays buffered, return the last lane's chaining value before it.
private func blake3BatchCvs!{Parent: bool, Chunks: u64}(input: [*] const u8, firstChunk: u64, key: Blake3Cv, flags: u32, keepLastInput = false)->[Chunks] Blake3Cv
{
    // A leaf lane covers sixteen message blocks, while a parent combines two native chaining values.
    const Blocks        = Parent ? 1 : Blake3BlocksPerChunk
    const CounterStride = Parent ? 0_u64 : 1
    const InputStride   = Parent ? Blake3BlockSize : Blake3ChunkSize
    var cv: [8] Blake3Vector
    for index in 8
    {
        cv[index] = Math.Simd.splat(key[index])
    }

    let low = cast(Blake3Vector, [cast(u32, firstChunk), cast(u32, (firstChunk + 1 * CounterStride)),
                                  cast(u32, (firstChunk + 2 * CounterStride)), cast(u32, (firstChunk + 3 * CounterStride))])
    let high = cast(Blake3Vector, [cast(u32, (firstChunk >> 32)), cast(u32, ((firstChunk + 1 * CounterStride) >> 32)),
                                   cast(u32, ((firstChunk + 2 * CounterStride) >> 32)), cast(u32, ((firstChunk + 3 * CounterStride) >> 32))])
    let blockSize = Math.Simd.splat(cast(u32, Blake3BlockSize))
    for blockIndex in Blocks
    {
        let base = input + blockIndex * Blake3BlockSize
        var message: [16] Blake3Vector
        for group in 4
        {
            let bytes = cast([*] const u32, base + group * #sizeof(Blake3Vector))
            const WordStride = InputStride / #sizeof(u32)
            const LastChunk  = Chunks - 1
            const ThirdChunk = Chunks == 2 ? LastChunk : 2

            // Unused lanes load the last complete chunk and their outputs are discarded.
            var rows: [4] Blake3Vector = [
                Math.Simd.load(bytes), Math.Simd.load(bytes + WordStride),
                Math.Simd.load(bytes + WordStride * ThirdChunk), Math.Simd.load(bytes + WordStride * LastChunk)]
            Math.Simd.transpose4x4(ref rows)
            for index in 4
            {
                #static if Parent
                {
                    message[group * 4 + index] = rows[index]
                }
                else
                {
                    message[group * 4 + index] = Math.littleEndianToNative(rows[index])
                }
            }
        }

        let blockFlags = Parent ? flags | Blake3Parent : blake3LeafFlags(flags, blockIndex)

        // Keep the round state in separate vector locals so mixes can reuse registers.
        var a0 = cv[0]
        var a1 = cv[1]
        var a2 = cv[2]
        var a3 = cv[3]
        var b0 = cv[4]
        var b1 = cv[5]
        var b2 = cv[6]
        var b3 = cv[7]
        var c0 = Math.Simd.splat(Blake3Iv[0])
        var c1 = Math.Simd.splat(Blake3Iv[1])
        var c2 = Math.Simd.splat(Blake3Iv[2])
        var c3 = Math.Simd.splat(Blake3Iv[3])
        var d0 = low
        var d1 = high
        var d2 = blockSize
        var d3 = Math.Simd.splat(blockFlags)

        blake3MixChunkRounds(ref a0, ref a1, ref a2, ref a3, ref b0, ref b1, ref b2, ref b3, ref c0, ref c1, ref c2, ref c3, ref d0, ref d1, ref d2, ref d3, ref message)

        var next: [8] Blake3Vector = [a0 ^ c0, a1 ^ c1, a2 ^ c2, a3 ^ c3,
                                      b0 ^ d0, b1 ^ d1, b2 ^ d2, b3 ^ d3]
        if not Parent and keepLastInput and blockIndex == Blake3BlocksPerChunk - 1
        {
            const RetainLast = cast(Blake3Vector, [0_u32, Chunks == 2 ? Swag.U32.Max : 0,
                                                   Chunks == 3 ? Swag.U32.Max : 0,
                                                   Chunks == 4 ? Swag.U32.Max : 0])
            for index in 8
            {
                next[index] = Math.Simd.select(RetainLast, cv[index], next[index])
            }
        }

        cv = next
    }

    var result: #returntype
    for offset in [0_u64, 4]
    {
        var words: [4] Blake3Vector = [cv[offset], cv[offset + 1], cv[offset + 2], cv[offset + 3]]
        Math.Simd.transpose4x4(ref words)
        for chunk in Chunks
        {
            Math.Simd.store(ref result[chunk][offset], words[chunk])
        }
    }

    return result
}

#[Swag.Mixin]
private func blake3StoreRootRows(destination: [*] u8, first, second, third, fourth: Blake3Vector)
{
    scope
    {
        var rows = [first, second, third, fourth]
        Math.Simd.transpose4x4(ref rows)
        Math.Simd.store(cast([*] u32, destination), Math.nativeToLittleEndian(rows[0]))
        Math.Simd.store(cast([*] u32, destination + Blake3BlockSize), Math.nativeToLittleEndian(rows[1]))
        Math.Simd.store(cast([*] u32, destination + 2 * Blake3BlockSize), Math.nativeToLittleEndian(rows[2]))
        Math.Simd.store(cast([*] u32, destination + 3 * Blake3BlockSize), Math.nativeToLittleEndian(rows[3]))
    }
}

#[Swag.Inline]
private func blake3RootSplat!{Vector}(value: u32)->Vector
{
    #static if #sizeof(Vector) == #sizeof(Blake3Vector)
    {
        return Math.Simd.splat(value)
    }
    else
    {
        return blake3WideSplat(value)
    }
}

private const Blake3RootBatchBytes = 4 * Blake3BlockSize

private func blake3OutputCounterOffsets!{Vector}()->Vector
{
    var result: #returntype
    for lane in #sizeof(Vector) / #sizeof(u32)
    {
        result[lane] = cast(u32, lane)
    }

    return result
}

#[Swag.NoInline]
private func blake3WriteRootBatches!{Vector, PackedRotate: bool}(output: *const Blake3Output, destination: [*] u8, batches, firstBatch: u64)
{
    const Lanes   = #sizeof(Vector) / #sizeof(u32)
    const Offsets = #run blake3OutputCounterOffsets!{Vector}()

    var message: [16] Vector
    for index in 16
    {
        message[index] = blake3RootSplat!{Vector}(output.block[index])
    }

    let cv0       = blake3RootSplat!{Vector}(output.inputCv[0])
    let cv1       = blake3RootSplat!{Vector}(output.inputCv[1])
    let cv2       = blake3RootSplat!{Vector}(output.inputCv[2])
    let cv3       = blake3RootSplat!{Vector}(output.inputCv[3])
    let cv4       = blake3RootSplat!{Vector}(output.inputCv[4])
    let cv5       = blake3RootSplat!{Vector}(output.inputCv[5])
    let cv6       = blake3RootSplat!{Vector}(output.inputCv[6])
    let cv7       = blake3RootSplat!{Vector}(output.inputCv[7])
    let blockSize = blake3RootSplat!{Vector}(output.blockSize)
    let flags     = blake3RootSplat!{Vector}(output.flags | Blake3Root)
    for batch in batches
    {
        let counter = Lanes * (firstBatch + batch)
        var a0      = cv0
        var a1      = cv1
        var a2      = cv2
        var a3      = cv3
        var b0      = cv4
        var b1      = cv5
        var b2      = cv6
        var b3      = cv7
        var c0      = blake3RootSplat!{Vector}(Blake3Iv[0])
        var c1      = blake3RootSplat!{Vector}(Blake3Iv[1])
        var c2      = blake3RootSplat!{Vector}(Blake3Iv[2])
        var c3      = blake3RootSplat!{Vector}(Blake3Iv[3])

        // The aligned batch cannot straddle the low counter word.
        var d0 = blake3RootSplat!{Vector}(cast(u32, counter)) + Offsets
        var d1 = blake3RootSplat!{Vector}(cast(u32, counter >> 32))
        var d2 = blockSize
        var d3 = flags

        blake3MixChunkRounds!{Vector, PackedRotate}(ref a0, ref a1, ref a2, ref a3, ref b0, ref b1, ref b2, ref b3, ref c0, ref c1, ref c2, ref c3, ref d0, ref d1, ref d2, ref d3, ref message)

        let bytes = destination + counter * Blake3BlockSize
        #static if Lanes == 4
        {
            blake3StoreRootRows(bytes, a0 ^ c0, a1 ^ c1, a2 ^ c2, a3 ^ c3)
            blake3StoreRootRows(bytes + 16, b0 ^ d0, b1 ^ d1, b2 ^ d2, b3 ^ d3)
            blake3StoreRootRows(bytes + 32, c0 ^ cv0, c1 ^ cv1, c2 ^ cv2, c3 ^ cv3)
            blake3StoreRootRows(bytes + 48, d0 ^ cv4, d1 ^ cv5, d2 ^ cv6, d3 ^ cv7)
        }
        else
        {
            let rows = cast([*] Blake3WideVector, bytes)
            blake3TransposeWide!{2}(a0 ^ c0, a1 ^ c1, a2 ^ c2, a3 ^ c3, b0 ^ d0, b1 ^ d1, b2 ^ d2, b3 ^ d3, rows)
            blake3TransposeWide!{2}(c0 ^ cv0, c1 ^ cv1, c2 ^ cv2, c3 ^ cv3, d0 ^ cv4, d1 ^ cv5, d2 ^ cv6, d3 ^ cv7, rows + 1)
        }
    }
}

#[Swag.NoInline]
private func blake3HashCompleteTreeDigest!{Chunks: u64}(input: [*] const u8, destination: [*] u32)
{
    const RootFlags = Blake3Parent | Blake3Root
    var leaves = blake3BatchCvs!{false, Chunks}(input, 0, Blake3Iv, 0)
    #static if Chunks == 2
    {
        blake3CompressTo!{8, true}(Blake3Iv.buffer, ref leaves[0][0], 0, Blake3BlockSize, RootFlags, destination)
    }
    else
    {
        var parents: [2] Blake3Cv
        for index in 2
        {
            blake3CompressTo!{8, false}(Blake3Iv.buffer, ref leaves[index * 2][0], 0, Blake3BlockSize, Blake3Parent, ref parents[index][0])
        }

        blake3CompressTo!{8, true}(Blake3Iv.buffer, ref parents[0][0], 0, Blake3BlockSize, RootFlags, destination)
        Crypto.secureClear(parents)
    }

    Crypto.secureClear(leaves)
}

private const Blake3SubtreeChunks = 2 * Blake3ChunksPerBatch

private func blake3EightChunkSubtreeCv!{Root: bool = false}(children: [*] const u32, key: Blake3Cv, flags: u32)->Blake3Cv
{
    let parents     = blake3BatchCvs!{true, Blake3ChunksPerBatch}(cast([*] const u8, children), 0, key, flags)
    let leftParent  = blake3ParentOutput(key, parents[0], parents[1], flags)
    let rightParent = blake3ParentOutput(key, parents[2], parents[3], flags)
    let parent      = blake3ParentOutput(key, blake3OutputCv(ref leftParent), blake3OutputCv(ref rightParent), flags)
    #static if Root
    {
        var digest: #returntype
        blake3CompressTo!{8, true}(parent.inputCv.buffer, parent.block.buffer, 0, parent.blockSize,
                                   parent.flags | Blake3Root, digest.buffer)
        return digest
    }
    else
    {
        return blake3OutputCv(ref parent)
    }
}

private alias Blake3WideVector = #simd [8] u32

#[Swag.Inline]
private func blake3WideSplat(value: u32)->Blake3WideVector
{
    const Zero = cast(Blake3WideVector, [0_u32, 0, 0, 0, 0, 0, 0, 0])
    return Zero + value
}

// Transpose each 128-bit half in two unpack stages, then exchange pairs of halves.
#[Swag.Trusted("Each caller gives room for 8 vectors, 'Stride' apart: 8 leaves, 8 words of a message, or 8 blocks of the output")]
#[Swag.Mixin]
private func blake3TransposeWide!{Stride: u64 = 1}(row0, row1, row2, row3, row4, row5, row6, row7: Blake3WideVector, destination: [*] Blake3WideVector)
{
    scope
    {
        const LowWords   = cast(Blake3WideVector, [0_u32, 8, 1, 9, 4, 12, 5, 13])
        const HighWords  = cast(Blake3WideVector, [2_u32, 10, 3, 11, 6, 14, 7, 15])
        const LowPairs   = cast(Blake3WideVector, [0_u32, 1, 8, 9, 4, 5, 12, 13])
        const HighPairs  = cast(Blake3WideVector, [2_u32, 3, 10, 11, 6, 7, 14, 15])
        const LowHalves  = cast(Blake3WideVector, [0_u32, 1, 2, 3, 8, 9, 10, 11])
        const HighHalves = cast(Blake3WideVector, [4_u32, 5, 6, 7, 12, 13, 14, 15])

        let word0 = Swag.vecShuffle2(row0, row1, LowWords)
        let word1 = Swag.vecShuffle2(row0, row1, HighWords)
        let word2 = Swag.vecShuffle2(row2, row3, LowWords)
        let word3 = Swag.vecShuffle2(row2, row3, HighWords)
        let word4 = Swag.vecShuffle2(row4, row5, LowWords)
        let word5 = Swag.vecShuffle2(row4, row5, HighWords)
        let word6 = Swag.vecShuffle2(row6, row7, LowWords)
        let word7 = Swag.vecShuffle2(row6, row7, HighWords)

        let pair0 = Swag.vecShuffle2(word0, word2, LowPairs)
        let pair1 = Swag.vecShuffle2(word0, word2, HighPairs)
        let pair2 = Swag.vecShuffle2(word1, word3, LowPairs)
        let pair3 = Swag.vecShuffle2(word1, word3, HighPairs)
        let pair4 = Swag.vecShuffle2(word4, word6, LowPairs)
        let pair5 = Swag.vecShuffle2(word4, word6, HighPairs)
        let pair6 = Swag.vecShuffle2(word5, word7, LowPairs)
        let pair7 = Swag.vecShuffle2(word5, word7, HighPairs)

        destination[0] = Swag.vecShuffle2(pair0, pair4, LowHalves)
        destination[1 * Stride] = Swag.vecShuffle2(pair1, pair5, LowHalves)
        destination[2 * Stride] = Swag.vecShuffle2(pair2, pair6, LowHalves)
        destination[3 * Stride] = Swag.vecShuffle2(pair3, pair7, LowHalves)
        destination[4 * Stride] = Swag.vecShuffle2(pair0, pair4, HighHalves)
        destination[5 * Stride] = Swag.vecShuffle2(pair1, pair5, HighHalves)
        destination[6 * Stride] = Swag.vecShuffle2(pair2, pair6, HighHalves)
        destination[7 * Stride] = Swag.vecShuffle2(pair3, pair7, HighHalves)
    }
}

private struct Blake3WideScratch
{
    cv:      [8] Blake3WideVector
    message: [16] Blake3WideVector
    leaves:  [Blake3SubtreeChunks] Blake3Cv
}

#[Swag.Trusted("Each caller gives the input of 'Blake3SubtreeChunks' whole chunks, which is 8. The offset of a block and its half stays in its chunk")]
#[Swag.NoInline]
private func blake3WideChunkCvs!{PackedRotate: bool, RetainLast: bool = false}(input: [*] const u8, counter: u64, key: *const Blake3Cv, flags: u32, scratch: *Blake3WideScratch)
{
    const ChunkVectors = Blake3ChunkSize / #sizeof(Blake3WideVector)
    for index in 8
    {
        scratch.cv[index] = blake3WideSplat((deref key)[index])
    }

    var low, high: Blake3WideVector
    for chunk in 8
    {
        let position = counter + chunk
        low[chunk]  = cast(u32, position)
        high[chunk] = cast(u32, position >> 32)
    }

    let blockSize = blake3WideSplat(cast(u32, Blake3BlockSize))
    for blockIndex in Blake3BlocksPerChunk
    {
        let base = cast([*] const Blake3WideVector, input + blockIndex * Blake3BlockSize)
        for half in 2
        {
            let chunk = base + half
            blake3TransposeWide(chunk[0],
                                chunk[ChunkVectors],
                                chunk[2 * ChunkVectors],
                                chunk[3 * ChunkVectors],
                                chunk[4 * ChunkVectors],
                                chunk[5 * ChunkVectors],
                                chunk[6 * ChunkVectors],
                                chunk[7 * ChunkVectors],
                                ref scratch.message[half * 8])
        }

        // Keep the round state in separate vector locals so mixes can reuse registers.
        var a0 = scratch.cv[0]
        var a1 = scratch.cv[1]
        var a2 = scratch.cv[2]
        var a3 = scratch.cv[3]
        var b0 = scratch.cv[4]
        var b1 = scratch.cv[5]
        var b2 = scratch.cv[6]
        var b3 = scratch.cv[7]
        var c0 = blake3WideSplat(Blake3Iv[0])
        var c1 = blake3WideSplat(Blake3Iv[1])
        var c2 = blake3WideSplat(Blake3Iv[2])
        var c3 = blake3WideSplat(Blake3Iv[3])
        var d0 = low
        var d1 = high
        var d2 = blockSize
        var d3 = blake3WideSplat(blake3LeafFlags(flags, blockIndex))

        blake3MixChunkRounds!{Blake3WideVector, PackedRotate}(ref a0, ref a1, ref a2, ref a3, ref b0, ref b1, ref b2, ref b3, ref c0, ref c1, ref c2, ref c3, ref d0, ref d1, ref d2, ref d3, ref scratch.message)

        #static if RetainLast
        {
            if blockIndex == Blake3BlocksPerChunk - 1
            {
                // Commit the first seven leaves and preserve the last lane's block input.
                const RetainLastLane = cast(Blake3WideVector, [0_u32, 1, 2, 3, 4, 5, 6, 15])
                scratch.cv[0] = Swag.vecShuffle2(a0 ^ c0, scratch.cv[0], RetainLastLane)
                scratch.cv[1] = Swag.vecShuffle2(a1 ^ c1, scratch.cv[1], RetainLastLane)
                scratch.cv[2] = Swag.vecShuffle2(a2 ^ c2, scratch.cv[2], RetainLastLane)
                scratch.cv[3] = Swag.vecShuffle2(a3 ^ c3, scratch.cv[3], RetainLastLane)
                scratch.cv[4] = Swag.vecShuffle2(b0 ^ d0, scratch.cv[4], RetainLastLane)
                scratch.cv[5] = Swag.vecShuffle2(b1 ^ d1, scratch.cv[5], RetainLastLane)
                scratch.cv[6] = Swag.vecShuffle2(b2 ^ d2, scratch.cv[6], RetainLastLane)
                scratch.cv[7] = Swag.vecShuffle2(b3 ^ d3, scratch.cv[7], RetainLastLane)
                break
            }
        }

        scratch.cv[0] = a0 ^ c0
        scratch.cv[1] = a1 ^ c1
        scratch.cv[2] = a2 ^ c2
        scratch.cv[3] = a3 ^ c3
        scratch.cv[4] = b0 ^ d0
        scratch.cv[5] = b1 ^ d1
        scratch.cv[6] = b2 ^ d2
        scratch.cv[7] = b3 ^ d3
    }

    let output = cast([*] Blake3WideVector, ref scratch.leaves[0][0])
    blake3TransposeWide(scratch.cv[0], scratch.cv[1], scratch.cv[2], scratch.cv[3], scratch.cv[4], scratch.cv[5], scratch.cv[6], scratch.cv[7], output)
}

private func blake3HashCompleteSubtree!{Root: bool = false}(input: [*] const u8, firstChunk: u64, key: Blake3Cv, flags: u32)->Blake3Cv
{
    #static if not BIG_ENDIAN
    {
        var scratch: Blake3WideScratch
        if Root or Swag.hasCpuFeature(.PackedRotate)
        {
            blake3WideChunkCvs!{true}(input, firstChunk, ref key, flags, ref scratch)
        }
        else
        {
            blake3WideChunkCvs!{false}(input, firstChunk, ref key, flags, ref scratch)
        }

        let result = blake3EightChunkSubtreeCv!{Root}(ref scratch.leaves[0][0], key, flags)

        // The fold has consumed the leaves and their temporary keyed state.
        if Root or flags
        {
            Crypto.secureClear(ref scratch)
        }

        return result
    }
    else
    {
        const BatchSize = Blake3ChunksPerBatch * Blake3ChunkSize
        var leaves: [Blake3SubtreeChunks] Blake3Cv
        for batch in 2
        {
            let cvs = blake3BatchCvs!{false, Blake3ChunksPerBatch}(input + batch * BatchSize,
                                                                   firstChunk + batch * Blake3ChunksPerBatch, key, flags)
            Swag.memcpy(leaves.buffer + batch * Blake3ChunksPerBatch, cvs.buffer, #sizeof(cvs))
        }

        return blake3EightChunkSubtreeCv!{Root}(ref leaves[0][0], key, flags)
    }
}

private func blake3HashBatches(input: [*] const u8, output: [*] Blake3Cv, batches, firstChunk: u64, key: Blake3Cv, flags: u32)
{
    parallel for |input, output, firstChunk, key, flags| batch in batches
    {
        let chunk = batch * Blake3ChunksPerBatch
        let cvs   = blake3BatchCvs!{false, Blake3ChunksPerBatch}(input + chunk * Blake3ChunkSize, firstChunk + chunk, key, flags)

        #[Swag.Trusted("The caller gives storage for 'batches' batches, and each turn writes its own one")]
        {
            Swag.memcpy(output + chunk, cvs.buffer, #sizeof(cvs))
        }
    }
}

#[Swag.Trusted("'pushParallelBatches' gives 'subtrees' whole subtrees of input, and storage for as many outputs. Each turn writes its own one")]
private func blake3HashSubtrees(input: [*] const u8, output: [*] Blake3Cv, subtrees, firstChunk: u64, key: Blake3Cv, flags: u32)
{
    parallel for |input, output, firstChunk, key, flags| subtree in subtrees
    {
        let chunk = subtree * Blake3SubtreeChunks
        output[subtree] = blake3HashCompleteSubtree(input + chunk * Blake3ChunkSize, firstChunk + chunk, key, flags)
    }
}

// Stores an incremental BLAKE3 sequence with unkeyed, keyed, or context-derived key state.
#[Swag.NoCopy, Swag.Opaque]
public struct Blake3
{
    key:              Blake3Cv
    chunkCv:          Blake3Cv
    chunkCounter:     u64
    block:            [Blake3BlockSize] u8
    blockSize:        u64
    blocksCompressed: u32
    flags:            u32
    cvStack:          [54] Blake3Cv
    stackSize:        u64
    initialized:      bool
}

public impl Blake3
{
    // Creates an unkeyed BLAKE3 sequence.
    func create()->Blake3
    {
        var result: #returntype
        result.reset()
        return result
    }

    // Creates a keyed BLAKE3 sequence from exactly 32 key bytes.
    func createKeyed(key: [..] const u8)->Blake3 fail
    {
        var result: #returntype
        try result.resetKeyed(key)
        return result
    }

    // Replaces any previous state and starts an unkeyed sequence.
    mtd reset()
    {
        .resetWithKey(Blake3Iv, 0)
    }

    // Replaces any previous state and starts a keyed sequence from exactly 32 bytes.
    mtd resetKeyed(key: [..] const u8) fail
    {
        if key.count != Blake3KeySize
        {
            fail Errors.BadParameterError{"BLAKE3 keyed hashing needs exactly 32 key bytes"}
        }

        let keyWords = blake3ReadWords!{8}(key.buffer)
        .resetWithKey(keyWords, Blake3KeyedHash)
    }

    // Includes `data` in the running BLAKE3 sequence.
    mtd update(data: [..] const u8)
    {
        let useWorkers = data.count >= Blake3ParallelBytes and Swag.workerCount() > 1
        .updateChunks(data, useWorkers)
    }

    private mtd updateChunks(data: [..] const u8, useWorkers: bool)
    {
        Swag.assert(.initialized, "BLAKE3 needs an initialized sequence")
        let input  = data.buffer
        var offset = 0_u64
        while offset < data.count
        {
            if .blockSize == Blake3BlockSize
            {
                .commitBlock()
            }

            if .blockSize == 0 and
               .blocksCompressed == 0 and
               data.count - offset >= 2 * Blake3ChunkSize
            {
                offset += .pushWholeChunks(data[offset to], useWorkers)
                continue
            }

            // A following byte proves this complete block cannot be the chunk's root block.
            if .blockSize == 0 and
               .blocksCompressed < Blake3BlocksPerChunk - 1 and
               data.count - offset > Blake3BlockSize
            {
                .compressBlock(input + offset)
                offset += Blake3BlockSize
                continue
            }

            let count = Math.min(data.count - offset, Blake3BlockSize - .blockSize)
            Slice.copy(.block[.blockSize until .blockSize + count], data[offset until offset + count])
            .blockSize += count
            offset     += count
        }
    }

    // Compresses the full pending block, which more input is known to follow.
    #[Swag.Inline]
    private mtd commitBlock()
    {
        if .blocksCompressed == Blake3BlocksPerChunk - 1
        {
            let output = .chunkOutput()
            .pushCv(blake3OutputCv(ref output), 1)
            .chunkCv = .key
            .blocksCompressed = 0
        }
        else
        {
            .compressBlock(.block.buffer)
        }

        .blockSize = 0
        Crypto.secureClear(.block)
    }

    // Hashes complete chunks at the start of `data`, which holds at least two, and returns the number
    // of bytes taken. The last block of the last chunk stays pending, because it may be the root.
    private mtd pushWholeChunks(data: [..] const u8, useWorkers: bool)->u64
    {
        const BatchBytes   = Blake3ChunksPerBatch * Blake3ChunkSize
        const SubtreeBytes = Blake3SubtreeChunks * Blake3ChunkSize
        let input     = data.buffer
        let alignment = .chunkCounter % Blake3SubtreeChunks
        if useWorkers and data.count >= Blake3ParallelBytes
        {
            if alignment
            {
                let prefix = (Blake3SubtreeChunks - alignment) * Blake3ChunkSize
                if data.count - prefix >= Blake3ParallelBytes
                {
                    // Reuse serial buffering for the short prefix. The next step commits its final chunk.
                    .updateChunks(data[until prefix], false)
                    return prefix
                }
            }

            let batches = (data.count - 1) / BatchBytes
            .pushParallelBatches(input, batches)
            return batches * BatchBytes
        }

        if data.count > SubtreeBytes and not alignment
        {
            .pushCv(blake3HashCompleteSubtree(input, .chunkCounter, .key, .flags), Blake3SubtreeChunks)
            return SubtreeBytes
        }

        #static if not BIG_ENDIAN
        {
            if data.count == SubtreeBytes and
               not .flags and
               not alignment and
               Swag.hasCpuFeature(.PackedRotate)
            {
                .retainWideFinalChunk(input)
                return SubtreeBytes
            }
        }

        if data.count >= BatchBytes
        {
            return .pushLeafBatch!{Blake3ChunksPerBatch}(data)
        }

        if data.count >= 3 * Blake3ChunkSize
        {
            return .pushLeafBatch!{3}(data)
        }

        return .pushLeafBatch!{2}(data)
    }

    // Finalizes the sequence into an extendable output of any requested length, then clears state.
    mtd finalize(destination: [..] u8) fail
    {
        if not .initialized
        {
            fail Errors.BadParameterError{"BLAKE3 needs an initialized sequence"}
        }

        var output     = .chunkOutput()
        var stackIndex = .stackSize
        while stackIndex
        {
            stackIndex -= 1
            output     = blake3ParentOutput(.key, .cvStack[stackIndex], blake3OutputCv(ref output), .flags)
        }

        writeRootOutput(ref output, destination)
        .clear()
    }

    // Clears the chaining state and any buffered input.
    mtd clear()
    {
        if not .initialized
        {
            return
        }

        Crypto.secureClear(me)
    }

    // Computes an unkeyed BLAKE3 output in one operation. The destination length selects the XOF length.
    func compute(data: [..] const u8, destination: [..] u8) fail
    {
        #static if not BIG_ENDIAN
        {
            if destination.count == Blake3DigestSize and computeShortDigest(data, cast([*] u32, destination.buffer))
            {
                return
            }
        }

        try Blake3.computeWithKeyAndFlags(data, Blake3Iv, 0, destination)
    }

    // Hashes the message sizes that need no sequence. Returns false for any other size.
    #static if not BIG_ENDIAN
    {
        #[Swag.Inline]
        private func computeShortDigest(data: [..] const u8, destination: [*] u32)->bool
        {
            if data.count < Blake3BlockSize
            {
                blake3HashPartialBlock(data, destination)
                return true
            }

            if data.count == Blake3BlockSize
            {
                const Flags = Blake3ChunkStart | Blake3ChunkEnd | Blake3Root
                blake3CompressTo!{8, true}(Blake3Iv.buffer, cast([*] const u32, data.buffer), 0, Blake3BlockSize, Flags, destination)
                return true
            }

            if data.count <= Blake3ChunkSize
            {
                blake3HashChunkDigest(data, destination)
                return true
            }

            if data.count == 2 * Blake3ChunkSize
            {
                blake3HashCompleteTreeDigest!{2}(data.buffer, destination)
                return true
            }

            if data.count == 4 * Blake3ChunkSize
            {
                blake3HashCompleteTreeDigest!{4}(data.buffer, destination)
                return true
            }

            if data.count == 8 * Blake3ChunkSize and Swag.hasCpuFeature(.PackedRotate)
            {
                let digest = blake3HashCompleteSubtree!{true}(data.buffer, 0, Blake3Iv, 0)

                #[Swag.Trusted("The caller gives storage for the 8 words of a digest")]
                {
                    Swag.memcpy(destination, digest.buffer, #sizeof(digest))
                }

                return true
            }

            return false
        }
    }

    // Computes a keyed BLAKE3 output in one operation. `key` must contain exactly 32 bytes.
    func computeKeyed(key, data: [..] const u8, destination: [..] u8) fail
    {
        if key.count != Blake3KeySize
        {
            fail Errors.BadParameterError{"BLAKE3 keyed hashing needs exactly 32 key bytes"}
        }

        let keyWords = blake3ReadWords!{8}(key.buffer)
        try Blake3.computeWithKeyAndFlags(data, keyWords, Blake3KeyedHash, destination)
    }

    // Derives key material from a context string and input material as specified by BLAKE3.
    func deriveKey(context, inputKeyMaterial: [..] const u8, destination: [..] u8) fail
    {
        var contextHasher = Blake3.createWithKeyAndFlags(Blake3Iv, Blake3DeriveKeyContext)
        contextHasher.update(context)
        var contextOutput: [Blake3KeySize] u8
        try contextHasher.finalize(contextOutput)
        var contextKey = blake3ReadWords!{8}(contextOutput.buffer)
        defer Crypto.secureClear(contextKey)
        Crypto.secureClear(contextOutput)
        var materialHasher = Blake3.createWithKeyAndFlags(contextKey, Blake3DeriveKeyMaterial)
        materialHasher.update(inputKeyMaterial)
        try materialHasher.finalize(destination)
    }

    private func createWithKeyAndFlags(key: Blake3Cv, flags: u32)->Blake3
    {
        var result: #returntype
        result.resetWithKey(key, flags)
        return result
    }

    private mtd resetWithKey(key: Blake3Cv, flags: u32)
    {
        .clear()
        .key         = key
        .chunkCv     = key
        .flags       = flags
        .initialized = true
    }

    private func computeWithKeyAndFlags(data: [..] const u8, key: Blake3Cv, flags: u32, destination: [..] u8) fail
    {
        if data.count <= Blake3ChunkSize
        {
            var output = blake3ChunkOutput(data, 0, key, flags)
            writeRootOutput(ref output, destination)
            Crypto.secureClear(ref output)
            return
        }

        let chunkCount = (data.count - 1) / Blake3ChunkSize + 1
        let workers    = Swag.workerCount()

        // Give larger worker pools at least five complete subtrees before dispatching.
        let minimumSubtrees = workers > 2 ? 5_u64 : 4_u64
        var hash   = Blake3.createWithKeyAndFlags(key, flags)
        var hashed = 0_u64
        if workers > 1 and
           chunkCount > minimumSubtrees * Blake3SubtreeChunks and
           chunkCount >= cast(u64, workers) * 2
        {
            let batches = (chunkCount - 1) / Blake3ChunksPerBatch
            hash.pushParallelBatches(data.buffer, batches)
            hashed = batches * Blake3ChunksPerBatch * Blake3ChunkSize
        }

        hash.updateChunks(data[hashed to], false)
        try hash.finalize(destination)
    }

    // Hashes `Chunks` complete chunks and returns their size in bytes.
    #[Swag.Inline]
    private mtd pushLeafBatch!{Chunks: u64}(data: [..] const u8)->u64
    {
        const BatchBytes = Chunks * Blake3ChunkSize
        let retainLast = data.count == BatchBytes
        let cvs        = blake3BatchCvs!{false, Chunks}(data.buffer, .chunkCounter, .key, .flags, retainLast)
        .pushCvs(cvs[until retainLast ? Chunks - 1 : Chunks], 1)
        if retainLast
        {
            .retainLastBlock(cvs[Chunks - 1], data.buffer + BatchBytes)
        }

        return BatchBytes
    }

    // Leaves the last block of a complete chunk pending. `cv` is the chunk's value before that block,
    // which ends at `end`.
    #[Swag.Inline]
    private mtd retainLastBlock(cv: Blake3Cv, end: [*] const u8)
    {
        .chunkCv          = cv
        .blocksCompressed = Blake3BlocksPerChunk - 1
        .blockSize        = Blake3BlockSize

        #[Swag.Trusted("The caller gives the end of a whole chunk, which is longer than a block")]
        {
            Swag.memcpy(.block.buffer, end - Blake3BlockSize, Blake3BlockSize)
        }
    }

    #[Swag.NoInline]
    private mtd retainWideFinalChunk(input: [*] const u8)
    {
        var scratch: Blake3WideScratch
        blake3WideChunkCvs!{true, true}(input, .chunkCounter, ref .key, .flags, ref scratch)
        .pushCvs(scratch.leaves[until Blake3SubtreeChunks - 1], 1)
        .retainLastBlock(scratch.leaves[Blake3SubtreeChunks - 1], input + Blake3SubtreeChunks * Blake3ChunkSize)
    }

    private mtd pushParallelBatches(input: [*] const u8, batches: u64)
    {
        var chainingValues: Array!{Blake3Cv}
        if batches < 2 or .chunkCounter % Blake3SubtreeChunks
        {
            chainingValues.resize(batches * Blake3ChunksPerBatch)
            blake3HashBatches(input, chainingValues.storage(), batches, .chunkCounter, .key, .flags)
            .pushCvs(chainingValues.toSlice(), 1)
            return
        }

        let subtrees = batches / 2
        chainingValues.resize(subtrees)
        blake3HashSubtrees(input, chainingValues.storage(), subtrees, .chunkCounter, .key, .flags)
        .pushCvs(chainingValues.toSlice(), Blake3SubtreeChunks)
        if batches % 2 != 0
        {
            let last = input + subtrees * Blake3SubtreeChunks * Blake3ChunkSize
            .pushCvs(blake3BatchCvs!{false, Blake3ChunksPerBatch}(last, .chunkCounter, .key, .flags), 1)
        }
    }

    #[Swag.Inline]
    private mtd pushCvs(cvs: [..] const Blake3Cv, chunks: u64)
    {
        for ref cv in cvs
        {
            .pushCv(deref cv, chunks)
        }
    }

    // Adds the chaining value of the next `chunks` chunks, a power of two that divides the counter.
    // Every completed pair of subtrees of the same size merges into their parent.
    private mtd pushCv(cv: Blake3Cv, chunks: u64)
    {
        .chunkCounter += chunks
        var subtrees = .chunkCounter / chunks
        var merged   = cv
        while (subtrees & 1) == 0
        {
            Swag.assert(.stackSize, "BLAKE3 chaining value stack underflow")
            .stackSize -= 1
            let parent = blake3ParentOutput(.key, .cvStack[.stackSize], merged, .flags)
            merged   = blake3OutputCv(ref parent)
            subtrees >>= 1
        }

        Swag.assert(.stackSize < .cvStack.count, "BLAKE3 input exceeds the tree stack capacity")
        .cvStack[.stackSize] = merged
        .stackSize += 1
    }

    private mtd compressBlock(block: [*] const u8)
    {
        var blockFlags = .flags
        if not .blocksCompressed
        {
            blockFlags |= Blake3ChunkStart
        }

        blake3CompressBlock(.chunkCv.buffer, block, .chunkCounter, blockFlags)

        .blocksCompressed += 1
    }

    private mtd chunkOutput()->Blake3Output
    {
        var flags = .flags | Blake3ChunkEnd
        if not .blocksCompressed
        {
            flags |= Blake3ChunkStart
        }

        var result: #returntype
        result.inputCv   = .chunkCv
        result.block     = blake3ReadWords!{16}(.block.buffer)
        result.counter   = .chunkCounter
        result.blockSize = cast(u32, .blockSize)
        result.flags     = flags
        return result
    }

    private func writeRootOutput(output: *const Blake3Output, destination: [..] u8)
    {
        let flags = output.flags | Blake3Root
        if destination.count == #sizeof(output.inputCv)
        {
            blake3CompressTo!{8, true}(output.inputCv.buffer, output.block.buffer, 0, output.blockSize, flags, cast([*] u32, destination.buffer))
            return
        }

        writeExtendedRootOutput(output, destination, flags)
    }

    #[Swag.NoInline]
    private func writeRootBatchPrefix(output: *const Blake3Output, destination: [..] u8)->u64
    {
        if (output.flags & Blake3KeyedHash and destination.count < 1024) or not Swag.hasCpuFeature(.PackedRotate)
        {
            let batches = destination.count / Blake3RootBatchBytes
            blake3WriteRootBatches!{Blake3Vector, false}(output, destination.buffer, batches, 0)
            return batches * Blake3RootBatchBytes
        }

        const WideBytes = 2 * Blake3RootBatchBytes
        let wideBatches = destination.count / WideBytes
        if wideBatches
        {
            blake3WriteRootBatches!{Blake3WideVector, true}(output, destination.buffer, wideBatches, 0)
        }

        let written = wideBatches * WideBytes
        let batches = (destination.count - written) / Blake3RootBatchBytes
        if batches
        {
            blake3WriteRootBatches!{Blake3Vector, true}(output, destination.buffer, batches, written / Blake3RootBatchBytes)
        }

        return written + batches * Blake3RootBatchBytes
    }

    #[Swag.NoInline]
    private func writeExtendedRootOutput(output: *const Blake3Output, destination: [..] u8, flags: u32)
    {
        var written = 0_u64
        if destination.count >= Blake3RootBatchBytes
        {
            written = writeRootBatchPrefix(output, destination)
        }

        var outputCounter = written / Blake3BlockSize

        while destination.count - written >= Blake3BlockSize
        {
            let words = cast([*] u32, destination.buffer + written)
            blake3CompressTo!{16, true}(output.inputCv.buffer, output.block.buffer, outputCounter, output.blockSize, flags, words)
            written       += Blake3BlockSize
            outputCounter += 1
        }

        if written < destination.count
        {
            var words: [16] u32
            blake3CompressTo!{16, true}(output.inputCv.buffer, output.block.buffer, outputCounter, output.blockSize, flags, ref words[0])

            #[Swag.Trusted("The words are read as the bytes that they are")]
            {
                Slice.copy(destination[written until], cast([..] const u8, words)[until destination.count - written])
            }
        }
    }

    // Clears keyed state when this value leaves scope.
    mtd opDrop()
    {
        .clear()
    }
}
