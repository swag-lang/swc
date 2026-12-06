#global namespace Hash
#global #[Swag.Safety(.Overflow, false)]

// Size in bytes of one BLAKE2b input block.
public const Blake2bBlockSize = 128

// Largest digest BLAKE2b can produce, in bytes.
public const Blake2bMaxDigestSize = 64

// Largest key BLAKE2b accepts in keyed mode, in bytes.
public const Blake2bMaxKeySize = 64

// Initialization vector, identical to the SHA-512 one.
private const Iv: [8] u64 = [
    0x6A09E667F3BCC908, 0xBB67AE8584CAA73B, 0x3C6EF372FE94F82B, 0xA54FF53A5F1D36F1,
    0x510E527FADE682D1, 0x9B05688C2B3E6C1F, 0x1F83D9ABFB41BD6B, 0x5BE0CD19137E2179]

// Message-word schedule, twelve rounds of sixteen indices, stored flat.
private const Sigma: [192] u8 = [
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3,
    11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4,
    7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8,
    9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13,
    2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9,
    12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11,
    13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10,
    6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5,
    10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0,
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3]

private alias Blake2bRow     = #simd [4] u64
private alias Blake2bShuffle = #simd [8] u32

private struct Blake2bWordSelection
{
    indices:      Blake2bShuffle     // Lanes of the source pair each word comes from
    merge:        Blake2bShuffle     // Keeps each word from the lower or the upper pair
    lower, upper: bool     // Whether any word comes from the lower or the upper pair
}

private func planBlake2bSelections()->[48] Blake2bWordSelection
{
    var result: #returntype
    for group in 48
    {
        let round = group / 4
        let slot  = group & 3
        var indices, merge: [8] u32
        for lane in 4
        {
            let ordered   = (lane + (slot >= 2 ? 3_u64 : 0_u64)) & 3
            let word      = cast(u32, Sigma[round * 16 + (slot & 2) * 4 + ordered * 2 + (slot & 1)])
            let localWord = word & 7
            let fromUpper = word >= 8
            let mergeBase = fromUpper ? 8_u32 : 0_u32
            indices[lane * 2]     = localWord * 2
            indices[lane * 2 + 1] = localWord * 2 + 1
            merge[lane * 2]       = mergeBase + cast(u32, lane * 2)
            merge[lane * 2 + 1]   = mergeBase + cast(u32, lane * 2 + 1)
            if fromUpper
            {
                result[group].upper = true
            }
            else
            {
                result[group].lower = true
            }
        }

        result[group].indices = cast #bit(Blake2bShuffle, indices)
        result[group].merge   = cast #bit(Blake2bShuffle, merge)
    }

    return result
}

private const Blake2bSelections = #run planBlake2bSelections()

#[Swag.Inline]
private func loadBlake2bRow(source: [*] const u64)->Blake2bRow => cast([*] const Blake2bRow, source)[0]

#[Swag.Inline]
private func storeBlake2bRow(destination: [*] u64, value: Blake2bRow)
{
    cast([*] Blake2bRow, destination)[0] = value
}

private func blake2bRounds(message: [*] const u64, state: *[4] Blake2bRow)
{
    var a = (deref state)[0]
    var b = (deref state)[1]
    var c = (deref state)[2]
    var d = (deref state)[3]

    #[Swag.Mixin]
    func mix(x, y: Blake2bRow)
    {
        a = (a + x) + b
        d = Swag.ror(d ^ a, 32_u8)
        c += d
        b = Swag.ror(b ^ c, 24_u8)
        a = (a + y) + b
        d = Swag.ror(d ^ a, 16_u8)
        c += d
        b = Swag.ror(b ^ c, 63_u8)
    }

    #[Swag.Inline]
    func shuffle(row: Blake2bRow, order: Blake2bShuffle)->Blake2bRow
    {
        return cast #bit(Blake2bRow, Swag.vecShuffle(cast #bit(Blake2bShuffle, row), order))
    }

    let blocks = cast([*] const Blake2bShuffle, message)

    // Each selection plan is a compile-time constant, so a group gathers its words with
    // constant permutations and only the sources it actually reads.
    #[Swag.Inline]
    func loadWords!{Group: u64}(blocks: [*] const Blake2bShuffle)->Blake2bRow
    {
        const Plan = Blake2bSelections[Group]
        #static if not Plan.lower
        {
            return cast #bit(Blake2bRow, Swag.vecShuffle2(blocks[2], blocks[3], Plan.indices))
        }

        #static if not Plan.upper
        {
            return cast #bit(Blake2bRow, Swag.vecShuffle2(blocks[0], blocks[1], Plan.indices))
        }

        let low  = Swag.vecShuffle2(blocks[0], blocks[1], Plan.indices)
        let high = Swag.vecShuffle2(blocks[2], blocks[3], Plan.indices)
        return cast #bit(Blake2bRow, Swag.vecShuffle2(low, high, Plan.merge))
    }

    const Left   = cast(Blake2bShuffle, [2, 3, 4, 5, 6, 7, 0, 1])
    const Across = cast(Blake2bShuffle, [4, 5, 6, 7, 0, 1, 2, 3])
    const Right  = cast(Blake2bShuffle, [6, 7, 0, 1, 2, 3, 4, 5])

    #[Swag.Mixin]
    func runRound!{Round: u64}()
    {
        mix(loadWords!{Round * 4}(blocks), loadWords!{Round * 4 + 1}(blocks))
        a = shuffle(a, Right)
        c = shuffle(c, Left)
        d = shuffle(d, Across)
        mix(loadWords!{Round * 4 + 2}(blocks), loadWords!{Round * 4 + 3}(blocks))
        a = shuffle(a, Left)
        c = shuffle(c, Right)
        d = shuffle(d, Across)
    }

    runRound!{0}()
    runRound!{1}()
    runRound!{2}()
    runRound!{3}()
    runRound!{4}()
    runRound!{5}()
    runRound!{6}()
    runRound!{7}()
    runRound!{8}()
    runRound!{9}()
    runRound!{10}()
    runRound!{11}()

    (deref state)[0] = a
    (deref state)[1] = b
    (deref state)[2] = c
    (deref state)[3] = d
}

// Computes a BLAKE2b digest incrementally, in unkeyed or keyed mode.
//
// The digest length is chosen when the sequence starts and is bound into the
// first state word, so two lengths never share a prefix. Use [[Core.Hash.Blake2b.compute]]
// for a one-shot digest.
#[Swag.NoCopy]
#[Swag.Opaque]
public struct Blake2b
{
    state:       [8] u64
    buffer:      [Blake2bBlockSize] u8
    bufferCount: u64
    counterLow:  u64
    counterHigh: u64
    digestSize:  u64
}

public impl Blake2b
{
    // Creates an unkeyed sequence producing `digestSize` bytes, from 1 to 64.
    func create(digestSize: u64)->Blake2b fail
    {
        var result: #returntype
        try result.reset(digestSize)
        return result
    }

    // Creates a keyed sequence producing `digestSize` bytes, from 1 to 64.
    //
    // `key` holds at most 64 bytes. A keyed sequence prepends one padded key
    // block, which is what separates it from hashing the key and the message.
    func createKeyed(key: [..] const u8, digestSize: u64)->Blake2b fail
    {
        var result: #returntype
        try result.resetKeyed(key, digestSize)
        return result
    }

    // Replaces any previous state and starts a new unkeyed sequence producing `digestSize` bytes, from 1 to 64.
    mtd reset(digestSize: u64) fail
    {
        try .resetState(digestSize, 0)
    }

    // Replaces any previous state and starts a new keyed sequence producing `digestSize` bytes, from 1 to 64.
    //
    // `key` holds at most 64 bytes. Fails with [[Core.Errors.BadParameterError]] for an invalid
    // digest length or key.
    mtd resetKeyed(key: [..] const u8, digestSize: u64) fail
    {
        try .resetState(digestSize, key.count)

        // The key is compressed as one full zero-padded block ahead of the message,
        // as RFC 7693 specifies; its length is already bound into the first state word.
        if key.count
        {
            Swag.memmove(.buffer.buffer, key.buffer, key.count)
            Swag.memset(.buffer.buffer + key.count, 0, Blake2bBlockSize - key.count)
            .bufferCount = Blake2bBlockSize
        }
    }

    #[Swag.Inline]
    private mtd resetState(digestSize, keySize: u64) fail
    {
        if not digestSize or digestSize > Blake2bMaxDigestSize
        {
            fail Errors.BadParameterError{"BLAKE2b needs a digest length of 1 to 64 bytes"}
        }

        if keySize > Blake2bMaxKeySize
        {
            fail Errors.BadParameterError{"BLAKE2b accepts a key of at most 64 bytes"}
        }

        .clear()
        .state      = Iv
        .digestSize = digestSize
        .state[0]   ^= 0x0101_0000 ^ (keySize << 8) ^ digestSize
    }

    // Includes `data` in the running digest.
    mtd update(data: [..] const u8)
    {
        var offset = 0_u64
        while offset < data.count
        {
            // A full buffer is only compressed once more input is known to
            // follow, because the last block takes the finalization flag.
            if .bufferCount == Blake2bBlockSize
            {
                .compress(ref .buffer[0], .bufferCount, false)
                .bufferCount = 0
            }

            if .bufferCount == 0 and data.count - offset > Blake2bBlockSize
            {
                .compress(data.buffer + offset, Blake2bBlockSize, false)
                offset += Blake2bBlockSize
                continue
            }

            let count = Math.min(data.count - offset, Blake2bBlockSize - .bufferCount)
            Swag.memcpy(ref .buffer[.bufferCount], data.buffer + offset, count)
            .bufferCount += count
            offset       += count
        }
    }

    // Finalizes the sequence into `destination` and clears all state.
    //
    // `destination` holds exactly the digest length the sequence was created
    // with. Call [[Core.Hash.Blake2b.reset]] before reusing this value.
    mtd finalize(destination: [..] u8) fail
    {
        if not .digestSize
        {
            fail Errors.BadParameterError{"BLAKE2b needs an initialized sequence"}
        }

        if destination.count != .digestSize
        {
            fail Errors.BadParameterError{"BLAKE2b needs a destination of the declared digest length"}

            // A sequence ending on a block boundary leaves the buffer full: the final compression
            // takes it as it is, and there is no element at `bufferCount` to address.
        }

        Swag.memset(.buffer.buffer + .bufferCount, 0, Blake2bBlockSize - .bufferCount)
        .compress(.buffer.buffer, .bufferCount, true)
        .writeDigest(destination)
    }

    #[Swag.Inline]
    private mtd writeDigest(destination: [..] u8)
    {
        #static if BIG_ENDIAN
        {
            var words: [8] u64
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

    // Clears state when this value leaves scope.
    mtd opDrop()
    {
        .clear()
    }

    // Computes an unkeyed BLAKE2b digest of `data` in one operation.
    //
    // The digest length is `destination.count`, from 1 to 64 bytes.
    func compute(data: [..] const u8, destination: [..] u8) fail
    {
        var hash = try Blake2b.create(destination.count)
        if data.count <= Blake2bBlockSize
        {
            hash.computeFinalBlock(data, destination)
            return
        }

        hash.update(data)
        try hash.finalize(destination)
    }

    // Computes a keyed BLAKE2b digest of `data` in one operation.
    //
    // The digest length is `destination.count`, from 1 to 64 bytes.
    func computeKeyed(key, data: [..] const u8, destination: [..] u8) fail
    {
        var hash = try Blake2b.createKeyed(key, destination.count)
        if data.count <= Blake2bBlockSize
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
                .compress(.buffer.buffer, .bufferCount, true)
                .writeDigest(destination)
                return
            }

            .compress(.buffer.buffer, .bufferCount, false)
        }

        if data.count == Blake2bBlockSize
        {
            .compress(data.buffer, data.count, true)
        }
        else
        {
            if data.count
            {
                Swag.memcpy(.buffer.buffer, data.buffer, data.count)
            }

            Swag.memset(.buffer.buffer + data.count, 0, Blake2bBlockSize - data.count)
            .compress(.buffer.buffer, data.count, true)
        }

        .writeDigest(destination)
    }

    private mtd compress(input: [*] const u8, count: u64, last: bool)
    {
        let words = cast([*] const u64, input)
        #static if BIG_ENDIAN
        {
            var converted: [16] u64
            for index in 16
            {
                converted[index] = Math.littleEndianToNative(words[index])
            }

            .compressWords(converted.buffer, count, last)
            Crypto.secureClear(converted)
        }
        else
        {
            .compressWords(words, count, last)
        }
    }

    #[Swag.Inline]
    private mtd compressWords(m: [*] const u64, count: u64, last: bool)
    {
        .counterLow += count
        if .counterLow < count
        {
            .counterHigh += 1
        }

        let lastFlag = last ? Swag.U64.Max : 0
        let flags    = cast(Blake2bRow, [.counterLow, .counterHigh, lastFlag, 0_u64])
        var work     = [
            loadBlake2bRow(.state.buffer),
            loadBlake2bRow(.state.buffer + 4),
            loadBlake2bRow(Iv.buffer),
            loadBlake2bRow(Iv.buffer + 4) ^ flags]

        blake2bRounds(m, ref work)
        storeBlake2bRow(.state.buffer, loadBlake2bRow(.state.buffer) ^ work[0] ^ work[2])
        storeBlake2bRow(.state.buffer + 4, loadBlake2bRow(.state.buffer + 4) ^ work[1] ^ work[3])
        Crypto.secureClear(work)
    }
}
