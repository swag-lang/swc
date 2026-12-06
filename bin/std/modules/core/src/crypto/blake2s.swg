#global namespace Hash
#global #[Swag.Safety(.Overflow, false)]

// Size in bytes of one BLAKE2s input block.
public const Blake2sBlockSize = 64

// Largest digest BLAKE2s can produce, in bytes.
public const Blake2sMaxDigestSize = 32

// Largest key BLAKE2s accepts in keyed mode, in bytes.
public const Blake2sMaxKeySize = 32

private const Blake2sIv: [8] u32 = [
    0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
    0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19]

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

private func blake2sRounds!{Packed: bool}(message: [*] const u32, state: *[4] Blake2sVector)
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

    #[Swag.Inline]
    func gatherWords(message: [*] const s32, indexes: Blake2sVector)->Blake2sVector
    {
        return cast #bit(Blake2sVector, Math.Simd.gather(message, indexes))
    }

    let words = cast([*] const s32, message)
    for round in 10
    {
        let schedule = Blake2sSchedule.buffer + round * 4
        mix(gatherWords(words, schedule[0]), gatherWords(words, schedule[1]))

        // Rotate the diagonal lane order so the preceding mix's last result stays in place.
        a = Swag.vecShuffle(a, Right)
        c = Swag.vecShuffle(c, Left)
        d = Swag.vecShuffle(d, Across)
        mix(gatherWords(words, schedule[2]), gatherWords(words, schedule[3]))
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
            Swag.memmove(.buffer.buffer, key.buffer, key.count)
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
        .state      = Blake2sIv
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
                .compress!{Packed}(ref .buffer[0], .bufferCount, false)
                .bufferCount = 0
            }

            if .bufferCount == 0 and data.count - offset > Blake2sBlockSize
            {
                .compress!{Packed}(data.buffer + offset, Blake2sBlockSize, false)
                offset += Blake2sBlockSize
                continue
            }

            let count = Math.min(data.count - offset, Blake2sBlockSize - .bufferCount)
            Swag.memcpy(ref .buffer[.bufferCount], data.buffer + offset, count)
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

        Swag.memset(.buffer.buffer + .bufferCount, 0, Blake2sBlockSize - .bufferCount)
        .compress!{false}(.buffer.buffer, .bufferCount, true)
        .writeDigest(destination)
    }

    #[Swag.Inline]
    private mtd writeDigest(destination: [..] u8)
    {
        #static if BIG_ENDIAN
        {
            var words: [8] u32
            for index in 8
            {
                words[index] = Math.nativeToLittleEndian(.state[index])
            }

            Swag.memcpy(destination.buffer, ref words[0], .digestSize)
            Crypto.secureClear(words)
        }
        else
        {
            Swag.memcpy(destination.buffer, ref .state[0], .digestSize)
        }

        .clear()
    }

    // Clears all state held by this value.
    mtd clear()
    {
        if not .digestSize
        {
            return
        }

        // Every field is zero-initialized and the state contains no owned resources.
        Crypto.secureClear(Swag.makeSlice(me, 1))
    }

    // Computes an unkeyed BLAKE2s digest in one operation.
    //
    // The digest size is `destination.count`, from 1 to 32.
    func compute(data: [..] const u8, destination: [..] u8) fail
    {
        var hash = try Blake2s.create(destination.count)
        if data.count <= Blake2sBlockSize
        {
            hash.computeFinalBlock(data, destination)
            return
        }

        hash.update(data)
        try hash.finalize(destination)
    }

    // Computes a keyed BLAKE2s digest in one operation.
    //
    // The digest size is `destination.count`, from 1 to 32, and `key` holds at most 32 bytes.
    func computeKeyed(key, data: [..] const u8, destination: [..] u8) fail
    {
        var hash = try Blake2s.createKeyed(key, destination.count)
        if data.count <= Blake2sBlockSize
        {
            hash.computeFinalBlock(data, destination)
            return
        }

        hash.update(data)
        try hash.finalize(destination)
    }

    #[Swag.Inline]
    private mtd computeFinalBlock(data: [..] const u8, destination: [..] u8)
    {
        // A pending key block needs its own compression before a nonempty message.
        if .bufferCount
        {
            if not data.count
            {
                .compress!{false}(.buffer.buffer, .bufferCount, true)
                .writeDigest(destination)
                return
            }

            .compress!{false}(.buffer.buffer, .bufferCount, false)
        }

        if data.count == Blake2sBlockSize
        {
            .compress!{false}(data.buffer, data.count, true)
        }
        else
        {
            if data.count
            {
                Swag.memcpy(.buffer.buffer, data.buffer, data.count)
            }

            Swag.memset(.buffer.buffer + data.count, 0, Blake2sBlockSize - data.count)
            .compress!{false}(.buffer.buffer, data.count, true)
        }

        .writeDigest(destination)
    }

    private mtd compress!{Packed: bool}(input: [*] const u8, count: u64, last: bool)
    {
        let words = cast([*] const u32, input)
        #static if BIG_ENDIAN
        {
            var converted: [16] u32
            for index in 16
            {
                converted[index] = Math.littleEndianToNative(words[index])
            }

            .compressWords!{Packed}(converted.buffer, count, last)
            Crypto.secureClear(converted)
        }
        else
        {
            .compressWords!{Packed}(words, count, last)
        }
    }

    #[Swag.Inline]
    private mtd compressWords!{Packed: bool}(message: [*] const u32, count: u64, last: bool)
    {
        using Math

        .counter += count
        let lastFlag = last ? Swag.U32.Max : 0
        let flags    = cast(Blake2sVector, [cast(u32, .counter), cast(u32, .counter >> 32), lastFlag, 0])
        var work     = [
            Simd.load(.state.buffer),
            Simd.load(.state.buffer + 4),
            Simd.load(Blake2sIv.buffer),
            Simd.load(Blake2sIv.buffer + 4) ^ flags]

        blake2sRounds!{Packed}(message, ref work)
        Simd.store(.state.buffer, Simd.load(.state.buffer) ^ work[0] ^ work[2])
        Simd.store(.state.buffer + 4, Simd.load(.state.buffer + 4) ^ work[1] ^ work[3])
        Crypto.secureClear(work)
    }

    // Clears state when this value leaves scope.
    mtd opDrop()
    {
        .clear()
    }
}
