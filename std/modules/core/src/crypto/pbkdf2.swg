#global public
#global namespace Crypto
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Core.Errors

private alias Sha256State = [8] u32
private alias ShaHalves   = [2] Math.Simd.U32x4

private const Pbkdf2HashedPadSize = cast(u64, Hash.ShaBlockSize)

// Arranges a chaining state as the ABEF and CDGH halves of the SHA instructions.
#[Swag.Inline]
private func loadShaPrefix(state: *const Sha256State)->ShaHalves
{
    using Math

    const Abef: Simd.U32x4 = [5, 4, 1, 0]
    const Cdgh: Simd.U32x4 = [7, 6, 3, 2]
    let low  = Slice.loadAt!{Simd.U32x4}(deref state, 0)
    let high = Slice.loadAt!{Simd.U32x4}(deref state, 4)
    return [Simd.permute2(low, high, Abef), Simd.permute2(low, high, Cdgh)]
}

// Returns the eight digest words held by the ABEF and CDGH halves.
#[Swag.Inline]
private func shaDigestWords(abef, cdgh: Math.Simd.U32x4)->ShaHalves
{
    using Math

    const Abcd: Simd.U32x4 = [3, 2, 7, 6]
    const Efgh: Simd.U32x4 = [1, 0, 5, 4]
    return [Simd.permute2(abef, cdgh, Abcd), Simd.permute2(abef, cdgh, Efgh)]
}

// Loads a digest as native words. SHA-224 fills three words of the second vector.
#[Swag.Inline]
private func loadSha2Digest!{DigestSize: u64}(digest: *const ([DigestSize] u8))->ShaHalves
{
    using Math

    #static if DigestSize == #sizeof(Sha256State)
    {
        let high = Slice.loadAt!{Simd.U32x4}(deref digest, 16)
    }
    else
    {
        let last = Slice.loadAt!{#type [3] u32}(deref digest, 16)
        let high: Simd.U32x4 = [last[0], last[1], last[2], 0]
    }

    return [Math.bigEndianToNative(Slice.loadAt!{Simd.U32x4}(deref digest, 0)), Math.bigEndianToNative(high)]
}

#[Swag.Inline]
private func storeSha2Digest!{DigestSize: u64}(words: *const ShaHalves, digest: *[DigestSize] u8)
{
    let low  = Math.nativeToBigEndian((deref words)[0])
    let high = Math.nativeToBigEndian((deref words)[1])
    Slice.storeAt(deref digest, 0, low)
    #static if DigestSize == #sizeof(Sha256State)
    {
        Slice.storeAt(deref digest, 16, high)
    }
    else
    {
        Slice.storeAt(deref digest, 12, Math.Simd.align(low, high, 12))
    }
}

// Returns the second quarter of a digest block. The padding of SHA-224 starts in its last word.
#[Swag.Inline]
private func padSha2DigestHigh!{DigestSize: u64}(high: Math.Simd.U32x4)->Math.Simd.U32x4
{
    #static if DigestSize == #sizeof(Sha256State)
    {
        return high
    }
    else
    {
        const Keep: Math.Simd.U32x4 = [0xFFFF_FFFF, 0xFFFF_FFFF, 0xFFFF_FFFF, 0]
        const Pad:  Math.Simd.U32x4 = [0, 0, 0, 0x8000_0000]
        return (high & Keep) | Pad
    }
}

// Returns the third quarter of a digest block, where the padding of SHA-256 starts.
#[Swag.Inline]
private func sha2DigestPadding!{DigestSize: u64}()->Math.Simd.U32x4
{
    return [DigestSize == #sizeof(Sha256State) ? 0x8000_0000 : 0, 0, 0, 0]
}

// Returns the last quarter of a digest block: the length in bits, with the keyed block before it.
#[Swag.Inline]
private func sha2DigestLength!{DigestSize: u64}()->Math.Simd.U32x4
{
    return [0, 0, 0, (Pbkdf2HashedPadSize + DigestSize) * 8]
}

// Keep the accumulator in the explicitly scrubbed scratch across compression.
#[Swag.NoInline]
private func accumulateSha2Digest(result: *ShaHalves, digest: *const ShaHalves)
{
    (deref result)[0] ^= (deref digest)[0]
    (deref result)[1] ^= (deref digest)[1]
}

#[Swag.Inline]
private func compressSha2Digest!{DigestSize: u64}(prefix: *const ShaHalves, digest: *ShaHalves)
{
    var abef = (deref prefix)[0]
    var cdgh = (deref prefix)[1]
    Hash.Sha256.compressShaWords(ref abef,
                                 ref cdgh,
                                 (deref digest)[0],
                                 padSha2DigestHigh!{DigestSize}((deref digest)[1]),
                                 sha2DigestPadding!{DigestSize}(),
                                 sha2DigestLength!{DigestSize}())
    deref digest = shaDigestWords(abef, cdgh)
}

private func repeatPbkdf2ShaInstructions!{DigestSize: u64}(inner, outer: *const Sha256State, first: *const ([DigestSize] u8), result: *[DigestSize] u8, rounds: u32)
{
    var scratch: struct
    {
        inner, outer, digest, result: ShaHalves
    }
    defer secureClear(ref scratch)

    scratch.inner  = loadShaPrefix(inner)
    scratch.outer  = loadShaPrefix(outer)
    scratch.digest = loadSha2Digest!{DigestSize}(first)
    scratch.result = scratch.digest
    for _ in rounds
    {
        // The round output words already have SHA's native numeric order.
        compressSha2Digest!{DigestSize}(ref scratch.inner, ref scratch.digest)
        compressSha2Digest!{DigestSize}(ref scratch.outer, ref scratch.digest)
        accumulateSha2Digest(ref scratch.result, ref scratch.digest)
    }

    storeSha2Digest!{DigestSize}(ref scratch.result, result)
}

#[Swag.Inline]
private func compressSha2DigestPair!{DigestSize: u64}(prefix: *const ShaHalves, digests, compressed: *[2] ShaHalves)
{
    for index in 2
    {
        let high = ref (deref digests)[index][1]
        deref high = padSha2DigestHigh!{DigestSize}(deref high)
    }

    deref compressed = Hash.Sha256.compressShaDigestPair(prefix, digests, sha2DigestPadding!{DigestSize}(), sha2DigestLength!{DigestSize}())
    for index in 2
    {
        let abef = (deref compressed)[index][0] + (deref prefix)[0]
        let cdgh = (deref compressed)[index][1] + (deref prefix)[1]
        (deref digests)[index] = shaDigestWords(abef, cdgh)
    }
}

private func repeatPbkdf2DigestPair!{DigestSize: u64}(inner, outer: *const Sha256State, first, second: *[DigestSize] u8, rounds: u32)
{
    var scratch: struct
    {
        inner, outer: ShaHalves
        digests, compressed, results: [2] ShaHalves
    }
    defer secureClear(ref scratch)

    scratch.inner      = loadShaPrefix(inner)
    scratch.outer      = loadShaPrefix(outer)
    scratch.digests[0] = loadSha2Digest!{DigestSize}(first)
    scratch.digests[1] = loadSha2Digest!{DigestSize}(second)
    scratch.results    = scratch.digests
    for _ in rounds
    {
        compressSha2DigestPair!{DigestSize}(ref scratch.inner, ref scratch.digests, ref scratch.compressed)
        compressSha2DigestPair!{DigestSize}(ref scratch.outer, ref scratch.digests, ref scratch.compressed)
        for index in 2
        {
            scratch.results[index][0] ^= scratch.digests[index][0]
            scratch.results[index][1] ^= scratch.digests[index][1]
        }
    }

    storeSha2Digest!{DigestSize}(ref scratch.results[0], first)
    storeSha2Digest!{DigestSize}(ref scratch.results[1], second)
}

// Each inner and outer MAC after the first PBKDF2 iteration hashes one digest after a precomputed
// key pad, so the padding and the length of its only block are fixed.
private func repeatPbkdf2!{Hasher, Word, DigestSize: u64, BlockSize: u64}(inner, outer: *const ([8] Word), first: *const ([DigestSize] u8), result: *[DigestSize] u8, rounds: u32)
{
    const DigestWords = DigestSize / #sizeof(Word)

    var block: [BlockSize] u8
    defer secureClear(block)
    Slice.copy(block[until DigestSize], deref first)
    block[DigestSize] = 0x80
    Math.writeBigEndian!{u64}(block, BlockSize - #sizeof(u64), (BlockSize + DigestSize) * 8)

    var hash: Hasher
    defer secureClear(ref hash)
    for _ in rounds
    {
        writeSha2Digest!{Word, DigestWords}(hash.compressHmacDigestBlock(inner, block), block)
        let digest = hash.compressHmacDigestBlock(outer, block)
        writeSha2Digest!{Word, DigestWords}(digest, block)
        writeSha2Digest!{Word, DigestWords, true}(digest, deref result)
    }
}

private func derivePbkdf2!{Hmac, DigestSize: u64}(password, salt: [..] const u8, iterations: u32, destination: [..] u8) fail
{
    if not iterations
    {
        fail BadParameterError{"PBKDF2 needs at least one iteration"}
    }

    if not destination.count
    {
        return
    }

    if salt.count > Swag.U64.Max - 4
    {
        fail OverflowError{"PBKDF2 salt is too large"}
    }

    let blockCount = (destination.count - 1) / DigestSize + 1
    if blockCount > Swag.U32.Max
    {
        fail OverflowError{"PBKDF2 output exceeds its maximum length"}
    }

    // Capture both inputs before any output write. Later iterations only need
    // the keyed pads, while each output block starts with the salted prefix.
    let keyed = Hmac.create(password)
    let inner = keyed.inner.hmacPrefixState()
    let outer = keyed.outer.hmacPrefixState()
    var salted: Hmac
    restoreHmacPrefix(ref salted, ref keyed)
    salted.update(salt)

    #[Swag.Inline]
    func firstDigest(hmac: *Hmac, salted: *const Hmac, block: u64)->[DigestSize] u8
    {
        var suffix: [#sizeof(u32)] u8
        Math.writeBigEndian!{u32}(suffix, 0, cast(u32, block))
        restoreHmacPrefix(hmac, salted)
        hmac.update(suffix)
        return hmac.finalize()
    }

    const UsesSha256 = Hmac == HmacSha224 or Hmac == HmacSha256

    var hmac: Hmac
    var remaining = destination
    var nextBlock = 1_u64
    #static if UsesSha256
    {
        let hasShaInstructions = Swag.hasCpuFeature(.Sha)
        if iterations > 1 and hasShaInstructions
        {
            while nextBlock < blockCount
            {
                var first  = firstDigest(ref hmac, ref salted, nextBlock)
                var second = firstDigest(ref hmac, ref salted, nextBlock + 1)
                repeatPbkdf2DigestPair!{DigestSize}(inner, outer, ref first, ref second, iterations - 1)

                let count = Math.min(remaining.count - DigestSize, DigestSize)
                Slice.copy(remaining[until DigestSize], first)
                Slice.copy(remaining[DigestSize until DigestSize + count], second[until count])
                secureClear(first)
                secureClear(second)
                remaining = remaining[DigestSize + count to]
                nextBlock += 2
            }
        }
    }

    for block in nextBlock to blockCount
    {
        var current = firstDigest(ref hmac, ref salted, block)
        var result  = current
        #static if UsesSha256
        {
            if hasShaInstructions
            {
                repeatPbkdf2ShaInstructions!{DigestSize}(inner, outer, ref current, ref result, iterations - 1)
            }
            else
            {
                repeatPbkdf2!{Hash.Sha256, u32, DigestSize, Hash.ShaBlockSize}(inner, outer, ref current, ref result, iterations - 1)
            }
        }
        else
        {
            repeatPbkdf2!{Hash.Sha512, u64, DigestSize, Hash.Sha512BlockSize}(inner, outer, ref current, ref result, iterations - 1)
        }

        let count = Math.min(remaining.count, DigestSize)
        Slice.copy(remaining[until count], result[until count])
        remaining = remaining[count to]
        secureClear(current)
        secureClear(result)
    }
}

// Derives a key from `password` and `salt` with PBKDF2-HMAC-SHA-256 and fills `destination` with it.
//
// `iterations` must be at least 1; zero fails with [[Core.Errors.BadParameterError]]. An empty
// `destination` succeeds without writing. Intermediate digests are cleared before returning.
// `password` may overlap `destination`; its original bytes are preserved for every output block.
func pbkdf2HmacSha256(password, salt: [..] const u8, iterations: u32, destination: [..] u8) fail
{
    try derivePbkdf2!{HmacSha256, #sizeof(HmacSha256Digest)}(password, salt, iterations, destination)
}

// Derives a key from `password` and `salt` with PBKDF2-HMAC-SHA-224 and fills `destination` with it.
//
// `iterations` must be at least 1; zero fails with [[Core.Errors.BadParameterError]]. An empty
// `destination` succeeds without writing. Intermediate digests are cleared before returning.
func pbkdf2HmacSha224(password, salt: [..] const u8, iterations: u32, destination: [..] u8) fail
{
    try derivePbkdf2!{HmacSha224, #sizeof(HmacSha224Digest)}(password, salt, iterations, destination)
}

// Derives a key from `password` and `salt` with PBKDF2-HMAC-SHA-384 and fills `destination` with it.
//
// `iterations` must be at least 1; zero fails with [[Core.Errors.BadParameterError]]. An empty
// `destination` succeeds without writing. Intermediate digests are cleared before returning.
func pbkdf2HmacSha384(password, salt: [..] const u8, iterations: u32, destination: [..] u8) fail
{
    try derivePbkdf2!{HmacSha384, #sizeof(HmacSha384Digest)}(password, salt, iterations, destination)
}

// Derives a key from `password` and `salt` with PBKDF2-HMAC-SHA-512 and fills `destination` with it.
//
// `iterations` must be at least 1; zero fails with [[Core.Errors.BadParameterError]]. An empty
// `destination` succeeds without writing. Intermediate digests are cleared before returning.
func pbkdf2HmacSha512(password, salt: [..] const u8, iterations: u32, destination: [..] u8) fail
{
    try derivePbkdf2!{HmacSha512, #sizeof(HmacSha512Digest)}(password, salt, iterations, destination)
}
