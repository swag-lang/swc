#global namespace Hash
#global #[Swag.Safety(.Overflow, false)]
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Size in bytes of one BLAKE2s input block.
public const Blake2sBlockSize = 64

// Largest digest BLAKE2s can produce, in bytes.
public const Blake2sMaxDigestSize = 32

// Largest key BLAKE2s accepts in keyed mode, in bytes.
public const Blake2sMaxKeySize = 32

private alias Blake2sVector = Math.Simd.U32x4

// Each round groups four indexes for both column and diagonal message words.
private const Blake2sSchedule: [40] Blake2sVector = [
    cast(Blake2sVector, [0, 2, 4, 6]),
    cast(Blake2sVector, [1, 3, 5, 7]),
    cast(Blake2sVector, [14, 8, 10, 12]),
    cast(Blake2sVector, [15, 9, 11, 13]),
    cast(Blake2sVector, [14, 4, 9, 13]),
    cast(Blake2sVector, [10, 8, 15, 6]),
    cast(Blake2sVector, [5, 1, 0, 11]),
    cast(Blake2sVector, [3, 12, 2, 7]),
    cast(Blake2sVector, [11, 12, 5, 15]),
    cast(Blake2sVector, [8, 0, 2, 13]),
    cast(Blake2sVector, [9, 10, 3, 7]),
    cast(Blake2sVector, [4, 14, 6, 1]),
    cast(Blake2sVector, [7, 3, 13, 11]),
    cast(Blake2sVector, [9, 1, 12, 14]),
    cast(Blake2sVector, [15, 2, 5, 4]),
    cast(Blake2sVector, [8, 6, 10, 0]),
    cast(Blake2sVector, [9, 5, 2, 10]),
    cast(Blake2sVector, [0, 7, 4, 15]),
    cast(Blake2sVector, [3, 14, 11, 6]),
    cast(Blake2sVector, [13, 1, 12, 8]),
    cast(Blake2sVector, [2, 6, 0, 8]),
    cast(Blake2sVector, [12, 10, 11, 3]),
    cast(Blake2sVector, [1, 4, 7, 15]),
    cast(Blake2sVector, [9, 13, 5, 14]),
    cast(Blake2sVector, [12, 1, 14, 4]),
    cast(Blake2sVector, [5, 15, 13, 10]),
    cast(Blake2sVector, [8, 0, 6, 9]),
    cast(Blake2sVector, [11, 7, 3, 2]),
    cast(Blake2sVector, [13, 7, 12, 3]),
    cast(Blake2sVector, [11, 14, 1, 9]),
    cast(Blake2sVector, [2, 5, 15, 8]),
    cast(Blake2sVector, [10, 0, 4, 6]),
    cast(Blake2sVector, [6, 14, 11, 0]),
    cast(Blake2sVector, [15, 9, 3, 8]),
    cast(Blake2sVector, [10, 12, 13, 1]),
    cast(Blake2sVector, [5, 2, 7, 4]),
    cast(Blake2sVector, [10, 8, 7, 1]),
    cast(Blake2sVector, [2, 4, 6, 5]),
    cast(Blake2sVector, [13, 15, 9, 3]),
    cast(Blake2sVector, [0, 11, 14, 12])]

private func blake2sRounds!{Packed: bool}(block: [..] const u8, state: *[4] Blake2sVector)
{
    var a = (deref state)[0]
    var b = (deref state)[1]
    var c = (deref state)[2]
    var d = (deref state)[3]

    #[Swag.Inline]
    func rotate!{Count: u8}(value: Blake2sVector)->Blake2sVector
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

    #[Swag.Mixin]
    func mix(x, y: Blake2sVector)
    {
        a = (a + x) + b
        d = rotate!{16}(d ^ a)
        c += d
        b = rotate!{12}(b ^ c)
        a = (a + y) + b
        d = rotate!{8}(d ^ a)
        c += d
        b = rotate!{7}(b ^ c)
    }

    const Left   = cast(Blake2sVector, [1, 2, 3, 0])
    const Across = cast(Blake2sVector, [2, 3, 0, 1])
    const Right  = cast(Blake2sVector, [3, 0, 1, 2])

    // Returns the four words of `block` that a vector of the schedule names.
    #[Swag.Inline, Swag.Trusted("The slice has the 16 words of a block, and the schedule names only the words 0 to 15")]
    func gatherWords(block: [..] const u8, indexes: Blake2sVector)->Blake2sVector
    {
        let words = cast([*] const s32, block[until Blake2sBlockSize].buffer)
        return cast #bit(Blake2sVector, Math.Simd.gather(words, indexes))
    }

    for round in 10
    {
        let schedule = Blake2sSchedule[round * 4 until round * 4 + 4]
        mix(gatherWords(block, schedule[0]), gatherWords(block, schedule[1]))

        // Rotate the diagonal lane order so the preceding mix's last result stays in place.
        a = Swag.vecShuffle(a, Right)
        c = Swag.vecShuffle(c, Left)
        d = Swag.vecShuffle(d, Across)
        mix(gatherWords(block, schedule[2]), gatherWords(block, schedule[3]))
        a = Swag.vecShuffle(a, Left)
        c = Swag.vecShuffle(c, Right)
        d = Swag.vecShuffle(d, Across)
    }

    (deref state)[0] = a
    (deref state)[1] = b
    (deref state)[2] = c
    (deref state)[3] = d
}

// Computes a BLAKE2s digest incrementally, in unkeyed or keyed mode.
//
// The digest size is selected when the sequence starts and bound into the state.
#[Swag.NoCopy, Swag.Opaque]
public struct Blake2s
{
    state:       [8] u32
    buffer:      [Blake2sBlockSize] u8
    bufferCount: u64
    counter:     u64
    digestSize:  u64
}

public impl Blake2s
{
    // Creates an unkeyed sequence producing `digestSize` bytes, from 1 to 32.
    func create(digestSize: u64)->Blake2s fail
    {
        var result: #returntype
        try result.reset(digestSize)
        return result
    }

    // Creates a keyed sequence producing `digestSize` bytes, from 1 to 32.
    //
    // `key` holds at most 32 bytes.
    func createKeyed(key: [..] const u8, digestSize: u64)->Blake2s fail
    {
        var result: #returntype
        try result.resetKeyed(key, digestSize)
        return result
    }

    // Replaces any previous state and starts a new unkeyed sequence.
    mtd reset(digestSize: u64) fail
    {
        try .resetState(digestSize, 0)
    }

    // Replaces any previous state and starts a keyed sequence. `key` holds at most 32 bytes.
    mtd resetKeyed(key: [..] const u8, digestSize: u64) fail
    {
        try .resetState(digestSize, key.count)

        // The padded key starts as a pending final block until a message arrives.
        if key.count
        {
            // resetState erased the pending block before staging its key bytes.
            Slice.copyOverlapping(.buffer[until key.count], key)
            .bufferCount = Blake2sBlockSize
        }
    }

    #[Swag.Inline]
    private mtd resetState(digestSize, keySize: u64) fail
    {
        if not digestSize or digestSize > Blake2sMaxDigestSize
        {
            fail Errors.BadParameterError{"BLAKE2s needs a digest length of 1 to 32 bytes"}
        }

        if keySize > Blake2sMaxKeySize
        {
            fail Errors.BadParameterError{"BLAKE2s accepts a key of at most 32 bytes"}
        }

        .clear()
        .state      = Sha256InitialState
        .digestSize = digestSize
        .state[0]   ^= 0x0101_0000 ^ (cast(u32, keySize) << 8) ^ cast(u32, digestSize)
    }

    // Includes `data` in the running digest.
    mtd update(data: [..] const u8)
    {
        Swag.assert(.digestSize != 0, "BLAKE2s needs an initialized sequence")
        if data.count >= 1024 and Swag.hasCpuFeature(.PackedRotate)
        {
            .updateBlocks!{true}(data)
        }
        else
        {
            .updateBlocks!{false}(data)
        }
    }

    #[Swag.Inline]
    private mtd updateBlocks!{Packed: bool}(data: [..] const u8)
    {
        var offset = 0_u64
        while offset < data.count
        {
            if .bufferCount == Blake2sBlockSize
            {
                .compressBlock!{Packed}(.buffer, .bufferCount, false)
                .bufferCount = 0
            }

            if .bufferCount == 0 and data.count - offset > Blake2sBlockSize
            {
                .compressBlock!{Packed}(data[offset until offset + Blake2sBlockSize], Blake2sBlockSize, false)
                offset += Blake2sBlockSize
                continue
            }

            let count = Math.min(data.count - offset, Blake2sBlockSize - .bufferCount)
            Slice.copy(.buffer[.bufferCount until .bufferCount + count], data[offset until offset + count])
            .bufferCount += count
            offset       += count
        }
    }

    // Finalizes the sequence into a destination of the configured digest length and clears state.
    mtd finalize(destination: [..] u8) fail
    {
        if not .digestSize
        {
            fail Errors.BadParameterError{"BLAKE2s needs an initialized sequence"}
        }

        if destination.count != .digestSize
        {
            fail Errors.BadParameterError{"BLAKE2s destination must match the configured digest length"}
        }

        finishBlake2(me, destination)
    }

    // Clears all state held by this value.
    mtd clear()
    {
        if not .digestSize
        {
            return
        }

        // Every field is zero-initialized and the state contains no owned resources.
        Crypto.secureClear(me)
    }

    // Computes an unkeyed BLAKE2s digest in one operation.
    //
    // The digest size is `destination.count`, from 1 to 32.
    func compute(data: [..] const u8, destination: [..] u8) fail
    {
        var hash = try Blake2s.create(destination.count)
        computeBlake2(ref hash, data, destination)
    }

    // Computes a keyed BLAKE2s digest in one operation.
    //
    // The digest size is `destination.count`, from 1 to 32, and `key` holds at most 32 bytes.
    func computeKeyed(key, data: [..] const u8, destination: [..] u8) fail
    {
        var hash = try Blake2s.createKeyed(key, destination.count)
        computeBlake2(ref hash, data, destination)
    }

    #[Swag.Inline]
    internal mtd compress(input: [..] const u8, count: u64, last: bool)
    {
        .compressBlock!{false}(input, count, last)
    }

    private mtd compressBlock!{Packed: bool}(input: [..] const u8, count: u64, last: bool)
    {
        #static if BIG_ENDIAN
        {
            var converted: [16] u32
            for index in 16
            {
                converted[index] = Math.readLittleEndian!{u32}(input, index * #sizeof(u32))
            }

            .compressWords!{Packed}(Slice.asBytes(converted[until converted.count]), count, last)
            Crypto.secureClear(converted)
        }
        else
        {
            .compressWords!{Packed}(input, count, last)
        }
    }

    #[Swag.Inline]
    private mtd compressWords!{Packed: bool}(block: [..] const u8, count: u64, last: bool)
    {
        using Math

        .counter += count
        let lastFlag = last ? Swag.U32.Max : 0
        let flags    = cast(Blake2sVector, [cast(u32, .counter), cast(u32, .counter >> 32), lastFlag, 0])
        var work     = [
            Slice.loadAt!{Blake2sVector}(.state, 0),
            Slice.loadAt!{Blake2sVector}(.state, 4),
            Slice.loadAt!{Blake2sVector}(Sha256InitialState, 0),
            Slice.loadAt!{Blake2sVector}(Sha256InitialState, 4) ^ flags]

        blake2sRounds!{Packed}(block, ref work)
        Slice.storeAt(.state, 0, Slice.loadAt!{Blake2sVector}(.state, 0) ^ work[0] ^ work[2])
        Slice.storeAt(.state, 4, Slice.loadAt!{Blake2sVector}(.state, 4) ^ work[1] ^ work[3])
        Crypto.secureClear(work)
    }

    // Clears state when this value leaves scope.
    mtd opDrop()
    {
        .clear()
    }
}
