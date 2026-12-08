#global #[Swag.Proven(.BoundCheck)]
#global public
#global namespace Crypto

using Core.Errors

#[Swag.Inline]
internal func restoreHmacPrefix!{T}(hmac: *T, prefix: *const T)
{
    hmac.inner       = prefix.inner
    hmac.outer       = prefix.outer
    hmac.initialized = true
}

#[Swag.Inline]
private func pbkdf2Sha2Encode!{DigestWords: u64, Accumulate: bool}(words: [*] const u32, block, result: [*] u32)
{
    const VectorWords = 4
    let low = Math.nativeToBigEndian(Math.Simd.load(words))
    Math.Simd.store(block, low)
    #static if Accumulate
    {
        Math.Simd.store(result, Math.Simd.load(result) ^ low)
    }

    #static if DigestWords == 8
    {
        let high = Math.nativeToBigEndian(Math.Simd.load(words + VectorWords))
        Math.Simd.store(block + VectorWords, high)
        #static if Accumulate
        {
            Math.Simd.store(result + VectorWords, Math.Simd.load(result + VectorWords) ^ high)
        }
    }
    else
    {
        for word in VectorWords until DigestWords
        {
            let value = Math.nativeToBigEndian(words[word])
            block[word] = value
            #static if Accumulate
            {
                result[word] ^= value
            }
        }
    }
}

#[Swag.Inline]
private func pbkdf2Sha2PadHigh!{DigestWords: u64}(digest: Math.Simd.U32x4)->Math.Simd.U32x4
{
    #static if DigestWords == 8
    {
        return digest
    }
    else
    {
        const Keep: Math.Simd.U32x4 = [0xFFFF_FFFF, 0xFFFF_FFFF, 0xFFFF_FFFF, 0]
        const Pad:  Math.Simd.U32x4 = [0, 0, 0, 0x8000_0000]
        return (digest & Keep) | Pad
    }
}

// Keep the accumulator in the explicitly scrubbed scratch across compression.
#[Swag.NoInline]
private func accumulateSha2Digest(resultLow, resultHigh: *Math.Simd.U32x4, digestLow, digestHigh: *const Math.Simd.U32x4)
{
    deref resultLow  ^= deref digestLow
    deref resultHigh ^= deref digestHigh
}

private func repeatPbkdf2ShaInstructions!{DigestSize: u64}(inner, outer: *const ([8] u32), first: *const ([DigestSize] u8), result: *[DigestSize] u8, rounds: u32)
{
    using Math

    const DigestWords        = DigestSize / #sizeof(u32)
    const Abef:   Simd.U32x4 = [5, 4, 1, 0]
    const Cdgh:   Simd.U32x4 = [7, 6, 3, 2]
    const Abcd:   Simd.U32x4 = [3, 2, 7, 6]
    const Efgh:   Simd.U32x4 = [1, 0, 5, 4]
    const Words2: Simd.U32x4 = [DigestWords == 8 ? 0x8000_0000 : 0, 0, 0, 0]
    const Words3: Simd.U32x4 = [0, 0, 0, (64 + DigestSize) * 8]

    var scratch: struct
    {
        innerAbef, innerCdgh, outerAbef, outerCdgh: Simd.U32x4
        digestLow, digestHigh: Simd.U32x4
        resultLow, resultHigh: Simd.U32x4
    }
    defer secureClear(Swag.makeSlice(ref scratch, 1))

    let innerLow  = Simd.load((deref inner).buffer)
    let innerHigh = Simd.load((deref inner).buffer + 4)
    let outerLow  = Simd.load((deref outer).buffer)
    let outerHigh = Simd.load((deref outer).buffer + 4)
    scratch.innerAbef = Simd.permute2(innerLow, innerHigh, Abef)
    scratch.innerCdgh = Simd.permute2(innerLow, innerHigh, Cdgh)
    scratch.outerAbef = Simd.permute2(outerLow, outerHigh, Abef)
    scratch.outerCdgh = Simd.permute2(outerLow, outerHigh, Cdgh)

    let words = cast([*] const u32, (deref first).buffer)
    scratch.digestLow = Math.byteSwap(Simd.load(words))
    #static if DigestWords == 8
    {
        scratch.digestHigh = Math.byteSwap(Simd.load(words + 4))
    }
    else
    {
        // A SHA-224 digest has three words in its second vector.
        let firstHigh: Simd.U32x4 = [words[4], words[5], words[6], 0]
        scratch.digestHigh = Math.byteSwap(firstHigh)
    }

    scratch.resultLow  = scratch.digestLow
    scratch.resultHigh = scratch.digestHigh

    for rounds
    {
        // The round output words already have SHA's native numeric order.
        var abef = scratch.innerAbef
        var cdgh = scratch.innerCdgh
        Hash.Sha256.compressShaWords(ref abef, ref cdgh, scratch.digestLow, pbkdf2Sha2PadHigh!{DigestWords}(scratch.digestHigh), Words2, Words3)
        scratch.digestLow  = Simd.permute2(abef, cdgh, Abcd)
        scratch.digestHigh = Simd.permute2(abef, cdgh, Efgh)

        abef = scratch.outerAbef
        cdgh = scratch.outerCdgh
        Hash.Sha256.compressShaWords(ref abef, ref cdgh, scratch.digestLow, pbkdf2Sha2PadHigh!{DigestWords}(scratch.digestHigh), Words2, Words3)
        scratch.digestLow  = Simd.permute2(abef, cdgh, Abcd)
        scratch.digestHigh = Simd.permute2(abef, cdgh, Efgh)
        accumulateSha2Digest(ref scratch.resultLow, ref scratch.resultHigh, ref scratch.digestLow, ref scratch.digestHigh)
    }

    let output = cast([*] u32, (deref result).buffer)
    let high   = Math.byteSwap(scratch.resultHigh)
    Simd.store(output, Math.byteSwap(scratch.resultLow))
    #static if DigestWords == 8
    {
        Simd.store(output + 4, high)
    }
    else
    {
        output[4] = high[0]
        output[5] = high[1]
        output[6] = high[2]
    }
}

#[Swag.Inline]
private func finishPbkdf2DigestPair(prefix: *const ([2] Math.Simd.U32x4), compressed: *const ([2][2] Math.Simd.U32x4), digest: *[2][2] Math.Simd.U32x4)
{
    using Math

    const Abcd: Simd.U32x4 = [3, 2, 7, 6]
    const Efgh: Simd.U32x4 = [1, 0, 5, 4]
    for index in 2
    {
        let abef = (deref compressed)[index][0] + (deref prefix)[0]
        let cdgh = (deref compressed)[index][1] + (deref prefix)[1]
        (deref digest)[index][0] = Simd.permute2(abef, cdgh, Abcd)
        (deref digest)[index][1] = Simd.permute2(abef, cdgh, Efgh)
    }
}

#[Swag.Inline]
private func pbkdf2CompressDigestPair(prefix: *const ([2] Math.Simd.U32x4), digest: *[2][2] Math.Simd.U32x4, third, fourth: Math.Simd.U32x4)
{
    var compressed = Hash.Sha256.compressShaDigestPair(prefix, digest, third, fourth)
    finishPbkdf2DigestPair(prefix, ref compressed, digest)
    let words = cast([*] u64, ref compressed)
    for index in #sizeof(#typeof(compressed)) / #sizeof(u64)
    {
        Swag.atomicStore(ref words[index], 0)
    }
}

private func repeatPbkdf2DigestPair!{DigestSize: u64}(inner, outer: *const ([8] u32), first, second: *[DigestSize] u8, rounds: u32)
{
    using Math

    const DigestWords        = DigestSize / #sizeof(u32)
    const Abef:   Simd.U32x4 = [5, 4, 1, 0]
    const Cdgh:   Simd.U32x4 = [7, 6, 3, 2]
    const Third:  Simd.U32x4 = [DigestWords == 8 ? 0x8000_0000 : 0, 0, 0, 0]
    const Fourth: Simd.U32x4 = [0, 0, 0, (64 + DigestSize) * 8]

    var scratch: struct
    {
        inner, outer: [2] Simd.U32x4
        digest, sum:  [2][2] Simd.U32x4
    }
    defer
    {
        let words = cast([*] u64, ref scratch)
        for index in #sizeof(#typeof(scratch)) / #sizeof(u64)
        {
            Swag.atomicStore(ref words[index], 0)
        }
    }

    let innerLow  = Simd.load((deref inner).buffer)
    let innerHigh = Simd.load((deref inner).buffer + 4)
    let outerLow  = Simd.load((deref outer).buffer)
    let outerHigh = Simd.load((deref outer).buffer + 4)
    scratch.inner[0] = Simd.permute2(innerLow, innerHigh, Abef)
    scratch.inner[1] = Simd.permute2(innerLow, innerHigh, Cdgh)
    scratch.outer[0] = Simd.permute2(outerLow, outerHigh, Abef)
    scratch.outer[1] = Simd.permute2(outerLow, outerHigh, Cdgh)

    let outputs = [first, second]
    for index in outputs.count
    {
        let words = cast([*] const u32, (deref outputs[index]).buffer)
        scratch.digest[index][0] = Math.byteSwap(Simd.load(words))
        #static if DigestWords == 8
        {
            scratch.digest[index][1] = Math.byteSwap(Simd.load(words + 4))
        }
        else
        {
            let high: Simd.U32x4 = [words[4], words[5], words[6], 0]
            scratch.digest[index][1] = Math.byteSwap(high)
        }
    }

    scratch.sum = scratch.digest

    for rounds
    {
        scratch.digest[0][1] = pbkdf2Sha2PadHigh!{DigestWords}(scratch.digest[0][1])
        scratch.digest[1][1] = pbkdf2Sha2PadHigh!{DigestWords}(scratch.digest[1][1])
        pbkdf2CompressDigestPair(ref scratch.inner, ref scratch.digest, Third, Fourth)

        scratch.digest[0][1] = pbkdf2Sha2PadHigh!{DigestWords}(scratch.digest[0][1])
        scratch.digest[1][1] = pbkdf2Sha2PadHigh!{DigestWords}(scratch.digest[1][1])
        pbkdf2CompressDigestPair(ref scratch.outer, ref scratch.digest, Third, Fourth)
        for index in 2
        {
            scratch.sum[index][0] ^= scratch.digest[index][0]
            scratch.sum[index][1] ^= scratch.digest[index][1]
        }
    }

    for index in 2
    {
        let output = cast([*] u32, (deref outputs[index]).buffer)
        Simd.store(output, Math.byteSwap(scratch.sum[index][0]))
        let high = Math.byteSwap(scratch.sum[index][1])
        #static if DigestWords == 8
        {
            Simd.store(output + 4, high)
        }
        else
        {
            output[4] = high[0]
            output[5] = high[1]
            output[6] = high[2]
        }
    }
}

// Each inner and outer MAC after the first PBKDF2 iteration hashes one
// digest after a precomputed key pad. The final block length is fixed.
private func repeatPbkdf2Sha2!{DigestSize: u64}(inner, outer: *const ([8] u32), first: *const ([DigestSize] u8), result: *[DigestSize] u8, rounds: u32)
{
    if Swag.hasCpuFeature(.Sha)
    {
        repeatPbkdf2ShaInstructions!{DigestSize}(inner, outer, first, result, rounds)
        return
    }

    const ShaBlockSize = 64_u64
    const DigestWords  = DigestSize / #sizeof(u32)
    const FinalLength  = (ShaBlockSize + DigestSize) * 8_u64

    var block: [ShaBlockSize] u8
    defer secureClear(block)
    Swag.memcpy(block.buffer, (deref first).buffer, DigestSize)
    block[DigestSize] = 0x80
    cast([*] u64, block.buffer)[7] = Math.nativeToBigEndian(FinalLength)

    var hash: Hash.Sha256
    defer secureClear(hash.state)
    let words  = cast([*] u32, block.buffer)
    let output = cast([*] u32, (deref result).buffer)
    for rounds
    {
        hash.state = deref inner
        hash.transformBlocks(block, 1)
        pbkdf2Sha2Encode!{DigestWords, false}(hash.state.buffer, words, output)

        hash.state = deref outer
        hash.transformBlocks(block, 1)
        pbkdf2Sha2Encode!{DigestWords, true}(hash.state.buffer, words, output)
    }
}

#[Swag.Inline]
private func pbkdf2Sha512Encode!{DigestSize: u64, Accumulate: bool}(words: [*] const u64, block, result: [*] u64)
{
    const PairCount = DigestSize / #sizeof(Math.Simd.U64x2)
    for pair in PairCount
    {
        let word   = pair * 2
        let digest = Math.nativeToBigEndian(Math.Simd.load(words + word))
        Math.Simd.store(block + word, digest)
        #static if Accumulate
        {
            Math.Simd.store(result + word, Math.Simd.load(result + word) ^ digest)
        }
    }
}

// Both SHA-384 and SHA-512 fit their repeated HMAC digest in one final block.
private func repeatPbkdf2Sha512!{DigestSize: u64}(inner, outer: *const ([8] u64), first: *const ([DigestSize] u8), result: *[DigestSize] u8, rounds: u32)
{
    const FinalLength = (cast(u64, Hash.Sha512BlockSize) + DigestSize) * 8_u64
    var block: [Hash.Sha512BlockSize] u8
    defer secureClear(block)
    Swag.memcpy(block.buffer, (deref first).buffer, DigestSize)
    block[DigestSize] = 0x80
    cast([*] u64, block.buffer)[15] = Math.nativeToBigEndian(FinalLength)

    var hash: Hash.Sha512
    defer hash.clear()
    let words  = cast([*] u64, block.buffer)
    let output = cast([*] u64, (deref result).buffer)
    for rounds
    {
        let innerDigest = hash.compressHmacDigestBlock(inner, block)
        pbkdf2Sha512Encode!{DigestSize, false}(innerDigest, words, output)
        let outerDigest = hash.compressHmacDigestBlock(outer, block)
        pbkdf2Sha512Encode!{DigestSize, true}(outerDigest, words, output)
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

    let blockCount = ((destination.count - 1) / DigestSize) + 1
    if blockCount > Swag.U32.Max
    {
        fail OverflowError{"PBKDF2 output exceeds its maximum length"}

        // Capture both inputs before any output write. Later iterations only need
        // the keyed pads, while each output block starts with the salted prefix.
    }

    let keyed = Hmac.create(password)
    var salted: Hmac
    restoreHmacPrefix(ref salted, ref keyed)
    salted.update(salt)

    #[Swag.Inline]
    func startBlock(hmac: *Hmac, salted: *const Hmac, block: u64)
    {
        let suffix = Math.nativeToBigEndian(cast(u32, block))
        restoreHmacPrefix(hmac, salted)
        hmac.update(Swag.makeSlice(cast([*] const u8, ref suffix), #sizeof(u32)))
    }

    var hmac: Hmac
    var outputOffset = 0_u64
    var nextBlock    = 1_u64
    #static if Hmac == HmacSha224 or Hmac == HmacSha256
    {
        if blockCount > 1 and iterations > 1 and Swag.hasCpuFeature(.Sha)
        {
            while nextBlock < blockCount
            {
                startBlock(ref hmac, ref salted, nextBlock)
                var first = hmac.finalize()
                startBlock(ref hmac, ref salted, nextBlock + 1)
                var second = hmac.finalize()
                defer
                {
                    for index in DigestSize
                    {
                        Swag.atomicStore(ref first[index], 0)
                        Swag.atomicStore(ref second[index], 0)
                    }
                }

                #static if Hmac == HmacSha224
                {
                    repeatPbkdf2DigestPair!{DigestSize}(keyed.inner.hmacPrefixState(),
                                                        keyed.outer.hmacPrefixState(), ref first, ref second, iterations - 1)
                }
                else
                {
                    repeatPbkdf2DigestPair!{DigestSize}(ref keyed.inner.state,
                                                        ref keyed.outer.state, ref first, ref second, iterations - 1)
                }

                let count = Math.min(destination.count - outputOffset - DigestSize, DigestSize)
                Swag.memcpy(destination.buffer + outputOffset, first.buffer, DigestSize)
                Swag.memcpy(destination.buffer + outputOffset + DigestSize, second.buffer, count)
                outputOffset += DigestSize + count
                nextBlock    += 2
            }
        }
    }

    for block in nextBlock to blockCount
    {
        startBlock(ref hmac, ref salted, block)
        var current = hmac.finalize()
        var result  = current
        if iterations > 1
        {
            #static if Hmac == HmacSha224
            {
                repeatPbkdf2Sha2!{DigestSize}(keyed.inner.hmacPrefixState(), keyed.outer.hmacPrefixState(), ref current, ref result, iterations - 1)
            }
            else if Hmac == HmacSha256
            {
                repeatPbkdf2Sha2!{DigestSize}(ref keyed.inner.state, ref keyed.outer.state, ref current, ref result, iterations - 1)
            }
            else
            {
                repeatPbkdf2Sha512!{DigestSize}(keyed.inner.hmacPrefixState(), keyed.outer.hmacPrefixState(), ref current, ref result, iterations - 1)
            }
        }

        let count = Math.min(destination.count - outputOffset, DigestSize)
        Swag.memcpy(destination.buffer + outputOffset, result.buffer, count)
        outputOffset += count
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
