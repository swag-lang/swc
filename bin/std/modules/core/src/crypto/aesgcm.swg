#global public
#global namespace Crypto
#global #[Swag.Safety(.Overflow, false)]

using Math.Simd

// AES-GCM uses 96-bit nonces and 128-bit authentication tags in this API.
public const AesGcmNonceSize = 12

// AES-GCM authentication tag size in bytes.
public const AesGcmTagSize = 16

private const AesGcmParallelThreshold       = 64 * 1024
private const AesGcmWideGhashThreshold      = 3 * 1024
private const AesGcmWideGhashBytes          = 256
private const AesGcmWideSealThreshold       = 8 * 1024
private const AesGcmWideGhashGroupThreshold = #safety(Swag.SafetyWhat.ValueBorrow) ? 16 * 1024 : 8 * 1024
private const AesGcmTileBytes               = 256 * 1024
private const AesGcmSealTileThreshold       = 4 * 1024 * 1024
private const AesGcmOpenParallelThreshold   = 16 * 1024 * 1024

#[Swag.Inline]
private func aesGcmReverseBytes(value: U8x16)->U8x16
{
    const Order = cast(U8x16, [15_u8, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0])
    return shuffle(value, Order)
}

#[Swag.Inline]
private func aesGcmGhashPrepareKey(hashKey: [16] u8)->U64x2
{
    const Reciprocal = cast(U64x2, [1_u64, 0xC200_0000_0000_0000])
    const Zero       = cast(U64x2, [0_u64, 0])
    const HighLanes  = cast(U64x2, [1_u64, 1])

    // Reversing bytes maps GHASH bit numbering to the reciprocal polynomial.
    // Multiply by x in that field to account for the normalization in reduction.
    let reversed = cast #bit (U64x2, aesGcmReverseBytes(load(ref hashKey[0])))
    let carry    = reversed >> 63
    let mask     = Zero - permute(carry, HighLanes)
    return ((reversed << 1) | align(Zero, carry, 8)) ^ (mask & Reciprocal)
}

#[Swag.Inline]
private func aesGcmGhashReduce(low, high: U64x2)->U64x2
{
    const Polynomial = cast(U64x2, [0xC200_0000_0000_0000_u64, 0])
    const Zero       = cast(U64x2, [0_u64, 0])

    // The reciprocal polynomial is x^128 + x^127 + x^126 + x^121 + 1.
    // Cancel the low words in succession to divide by x^128. The prepared key
    // includes an extra x so the result is still in the reflected representation.
    let correction = clmulLowLow(low, Polynomial)
    let quotient   = low ^ align(Zero, correction, 8)
    let second     = clmulHighLow(quotient, Polynomial)
    return high ^ low ^ align(correction, correction, 8) ^ second
}

#[Swag.Inline]
private func aesGcmGhashReduceProducts(low, high, cross: U64x2)->U64x2
{
    const Zero = cast(U64x2, [0_u64, 0])
    return aesGcmGhashReduce(low ^ align(Zero, cross, 8), high ^ align(cross, Zero, 8))
}

#[Swag.Inline]
private func aesGcmGhashAddProduct(low, high, cross: *U64x2, value, key: U64x2)
{
    deref low   ^= clmulLowLow(value, key)
    deref high  ^= clmulHighHigh(value, key)
    deref cross ^= clmulLowHigh(value, key) ^ clmulHighLow(value, key)
}

#[Swag.Inline]
private func aesGcmGhashMultiply(value, key: U64x2)->U64x2
{
    var low, high, cross: U64x2
    aesGcmGhashAddProduct(ref low, ref high, ref cross, value, key)
    return aesGcmGhashReduceProducts(low, high, cross)
}

#[Swag.Inline]
private func aesGcmGhashWords(value: U8x16)->U64x2
{
    return cast #bit (U64x2, aesGcmReverseBytes(value))
}

#[Swag.Inline]
private func aesGcmGhashLoad(source: [*] const u8)->U64x2
{
    return aesGcmGhashWords(load(source))
}

internal func aesGcmGhashBlockClmul(state: *[16] u8, hashKey: [16] u8, block: [*] const u8)
{
    let value   = cast #bit (U64x2, aesGcmReverseBytes(load(ref (deref state)[0]) ^ load(block)))
    let product = aesGcmGhashMultiply(value, aesGcmGhashPrepareKey(hashKey))
    store(ref (deref state)[0], aesGcmReverseBytes(cast #bit (U8x16, product)))
}

#[Swag.Inline]
private func aesGcmPolynomialMultiply64(x, y: u64)->{low: u64, high: u64}
{
    const Mask = 0x1111_1111_1111_1111_u64

    // Dropping one coefficient from each residue leaves at most fifteen terms
    // in a column, so each ordinary product preserves parity across four-bit slots.
    let upper = x & ~15_u64
    let x0    = upper & (Mask << 0)
    let y0    = y & (Mask << 0)
    let x1    = upper & (Mask << 1)
    let y1    = y & (Mask << 1)
    let x2    = upper & (Mask << 2)
    let y2    = y & (Mask << 2)
    let x3    = upper & (Mask << 3)
    let y3    = y & (Mask << 3)

    var low  = 0_u64
    var high = 0_u64
    scope {
        let p0 = Math.mulU64(x0, y0)
        let p1 = Math.mulU64(x1, y3)
        let p2 = Math.mulU64(x2, y2)
        let p3 = Math.mulU64(x3, y1)
        low  |= (p0.lo ^ p1.lo ^ p2.lo ^ p3.lo) & (Mask << 0)
        high |= (p0.hi ^ p1.hi ^ p2.hi ^ p3.hi) & (Mask << 0)
    }

    scope {
        let p0 = Math.mulU64(x0, y1)
        let p1 = Math.mulU64(x1, y0)
        let p2 = Math.mulU64(x2, y3)
        let p3 = Math.mulU64(x3, y2)
        low  |= (p0.lo ^ p1.lo ^ p2.lo ^ p3.lo) & (Mask << 1)
        high |= (p0.hi ^ p1.hi ^ p2.hi ^ p3.hi) & (Mask << 1)
    }

    scope {
        let p0 = Math.mulU64(x0, y2)
        let p1 = Math.mulU64(x1, y1)
        let p2 = Math.mulU64(x2, y0)
        let p3 = Math.mulU64(x3, y3)
        low  |= (p0.lo ^ p1.lo ^ p2.lo ^ p3.lo) & (Mask << 2)
        high |= (p0.hi ^ p1.hi ^ p2.hi ^ p3.hi) & (Mask << 2)
    }

    scope {
        let p0 = Math.mulU64(x0, y3)
        let p1 = Math.mulU64(x1, y2)
        let p2 = Math.mulU64(x2, y1)
        let p3 = Math.mulU64(x3, y0)
        low  |= (p0.lo ^ p1.lo ^ p2.lo ^ p3.lo) & (Mask << 3)
        high |= (p0.hi ^ p1.hi ^ p2.hi ^ p3.hi) & (Mask << 3)
    }

    // Restore the dropped low nibble with four fixed carry-less products.
    low ^= y & (0_u64 - (x & 1))
    for shift in 1 until 4
    {
        let selected = 0_u64 - ((x >> shift) & 1)
        low  ^= (y << shift) & selected
        high ^= (y >> (64 - shift)) & selected
    }

    return {low, high}
}

#[Swag.Inline]
private func aesGcmPolynomialFold(low, high: u64)->{low: u64, high: u64}
{
    let carryLow  = (low >> 63) ^ (low >> 62) ^ (low >> 57)
    let carryHigh = (high >> 63) ^ (high >> 62) ^ (high >> 57)
    let combined  = low ^ carryHigh
    return {combined ^ (combined << 1) ^ (combined << 2) ^ (combined << 7),
            high ^ (high << 1) ^ (high << 2) ^ (high << 7) ^ carryLow}
}

#[Swag.Inline]
private func aesGcmPolynomialWords(bytes: U8x16)->U64x2
{
    let words = cast #bit (U64x2, Math.reverse(bytes))
    #static if BIG_ENDIAN
    {
        return Swag.byteSwap(words)
    }
    else
    {
        return words
    }
}

#[Swag.Inline]
private func aesGcmPolynomialBytes(words: U64x2)->U8x16
{
    #static if BIG_ENDIAN
    {
        return Math.reverse(cast #bit (U8x16, Swag.byteSwap(words)))
    }
    else
    {
        return Math.reverse(cast #bit (U8x16, words))
    }
}

private func aesGcmGhashMultiplyScalar(value, key: U64x2)->U64x2
{
    let low       = aesGcmPolynomialMultiply64(value[0], key[0])
    let high      = aesGcmPolynomialMultiply64(value[1], key[1])
    let middle    = aesGcmPolynomialMultiply64(value[0] ^ value[1], key[0] ^ key[1])
    let crossLow  = middle.low ^ low.low ^ high.low
    let crossHigh = middle.high ^ low.high ^ high.high

    // The high half folds through x^128 = x^7 + x^2 + x + 1.
    let folded = aesGcmPolynomialFold(high.low ^ crossHigh, high.high)
    var product: U64x2
    product[0] = low.low ^ folded.low
    product[1] = low.high ^ crossLow ^ folded.high
    return product
}

internal func aesGcmGhashBlockScalar(state: *[16] u8, hashKey: [16] u8, block: [*] const u8)
{
    var value = aesGcmPolynomialWords(load(ref (deref state)[0]) ^ load(block))
    var key   = aesGcmPolynomialWords(load(ref hashKey[0]))
    store(ref (deref state)[0], aesGcmPolynomialBytes(aesGcmGhashMultiplyScalar(value, key)))
    Crypto.secureClear(Swag.makeSlice(ref key, 1))
    Crypto.secureClear(Swag.makeSlice(ref value, 1))
}

private func aesGcmGhashBlock(state: *[16] u8, hashKey: [16] u8, block: [*] const u8)
{
    #static if not BIG_ENDIAN
    {
        if Swag.hasCpuFeature(.CarrylessMultiply)
        {
            aesGcmGhashBlockClmul(state, hashKey, block)
            return
        }
    }

    aesGcmGhashBlockScalar(state, hashKey, block)
}

#[Swag.Inline]
private func aesGcmGhashPrepareWideFactors!{Words: u64}(factors: *[Words] u64, key: U64x2)
{
    #static if #safety(Swag.SafetyWhat.ValueBorrow)
    {
        var power = key
        for index in Words / 2 - 1
        {
            store(ref (deref factors)[Words - (index + 1) * 2], power)
            power = aesGcmGhashMultiply(power, key)
        }

        store(ref (deref factors)[0], power)
    }
    else
    {
        // Four independent recurrences advance by H^4 and store the same descending powers.
        var first  = key
        var second = aesGcmGhashMultiply(key, key)
        var third  = aesGcmGhashMultiply(second, key)
        var fourth = aesGcmGhashMultiply(second, second)
        let step   = fourth
        store(ref (deref factors)[Words - 8], fourth)
        store(ref (deref factors)[Words - 6], third)
        store(ref (deref factors)[Words - 4], second)
        store(ref (deref factors)[Words - 2], first)
        for group in 1 until Words / 8
        {
            first  = aesGcmGhashMultiply(first, step)
            second = aesGcmGhashMultiply(second, step)
            third  = aesGcmGhashMultiply(third, step)
            fourth = aesGcmGhashMultiply(fourth, step)
            let offset = Words - (group + 1) * 8
            store(ref (deref factors)[offset], fourth)
            store(ref (deref factors)[offset + 2], third)
            store(ref (deref factors)[offset + 4], second)
            store(ref (deref factors)[offset + 6], first)
        }
    }
}

#[Swag.NoInline]
private func aesGcmGhashWideBlocks(accumulator, key: U64x2, source: [*] const u8, byteCount: u64)->U64x2
{
    const Reverse = cast(U8x16, [15_u8, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0])

    var factors: [32] u64
    var product: [4] u64

    // H^16 through H are the weights for sixteen consecutive blocks.
    aesGcmGhashPrepareWideFactors(ref factors, key)

    var wideAccumulator = accumulator
    var wideOffset      = 0_u64
    while wideOffset < byteCount
    {
        store(ref product[0], wideAccumulator)
        Swag.vecCarrylessProductSum16(ref product, cast(*const ([AesGcmWideGhashBytes] u8), source + wideOffset), ref factors, Reverse)
        wideAccumulator = aesGcmGhashReduce(load(ref product[0]), load(ref product[2]))
        wideOffset      += AesGcmWideGhashBytes
    }

    #static if #safety(Swag.SafetyWhat.ValueBorrow)
    {
        Crypto.secureClear(product)
        Crypto.secureClear(factors)
    }
    else
    {
        // Keep the result and schedule in registers through the wipe.
        for index in factors.count
        {
            Swag.atomicStore(ref factors[index], 0_u64)
        }

        for index in product.count
        {
            Swag.atomicStore(ref product[index], 0_u64)
        }
    }

    return wideAccumulator
}

#[Swag.NoInline]
private func aesGcmGhashGroupedWideBlocks(accumulator, key: U64x2, source: [*] const u8, byteCount: u64)->U64x2
{
    const Reverse      = cast(U8x16, [15_u8, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0])
    const Zero         = cast(U64x2, [0_u64, 0])
    const GroupedBytes = AesGcmWideGhashBytes * 2
    var factors:       [64] u64
    var first, second: [4] u64

    // Each input block is weighted by its distance from the end of the group.
    aesGcmGhashPrepareWideFactors(ref factors, key)
    let firstFactors    = cast(*const ([32] u64), ref factors[0])
    let lastFactors     = cast(*const ([32] u64), ref factors[32])
    var wideAccumulator = accumulator
    var wideOffset      = 0_u64
    while wideOffset + GroupedBytes <= byteCount
    {
        // Evaluate the independent blocks first and reduce both products together.
        store(ref second[0], Zero)
        Swag.vecCarrylessProductSum16(ref second, cast(*const ([AesGcmWideGhashBytes] u8), source + wideOffset + AesGcmWideGhashBytes), lastFactors, Reverse)
        let secondLow  = load(ref second[0])
        let secondHigh = load(ref second[2])
        store(ref first[0], wideAccumulator)
        Swag.vecCarrylessProductSum16(ref first, cast(*const ([AesGcmWideGhashBytes] u8), source + wideOffset), firstFactors, Reverse)
        wideAccumulator = aesGcmGhashReduce(load(ref first[0]) ^ secondLow, load(ref first[2]) ^ secondHigh)
        wideOffset      += GroupedBytes
    }

    if wideOffset < byteCount
    {
        store(ref first[0], wideAccumulator)
        Swag.vecCarrylessProductSum16(ref first, cast(*const ([AesGcmWideGhashBytes] u8), source + wideOffset), lastFactors, Reverse)
        wideAccumulator = aesGcmGhashReduce(load(ref first[0]), load(ref first[2]))
    }

    // Clear the aligned scratch words without a call that saves vector registers on the stack.
    for index in factors.count
    {
        Swag.atomicStore(ref factors[index], 0)
    }

    for index in first.count
    {
        Swag.atomicStore(ref first[index], 0)
        Swag.atomicStore(ref second[index], 0)
    }

    return wideAccumulator
}

private func aesGcmGhashData(state: *[16] u8, hashKey: [16] u8, data: [..] const u8)
{
    if data.count == 0
    {
        return
    }

    let fullBlockBytes = data.count & ~15_u64
    let tailBytes      = data.count - fullBlockBytes
    let source         = data.buffer
    var tail: [16] u8
    if tailBytes != 0
    {
        Swag.memcpy(ref tail[0], source + fullBlockBytes, tailBytes)
    }

    #static if not BIG_ENDIAN
    {
        if Swag.hasCpuFeature(.CarrylessMultiply)
        {
            let key         = aesGcmGhashPrepareKey(hashKey)
            var accumulator = aesGcmGhashLoad(ref (deref state)[0])
            var offset      = 0_u64
            if fullBlockBytes >= AesGcmWideGhashThreshold and Swag.hasCpuFeature(.CarrylessMultiply512)
            {
                offset      = fullBlockBytes & ~cast(u64, AesGcmWideGhashBytes - 1)
                accumulator = offset >= AesGcmWideGhashGroupThreshold ?
                              aesGcmGhashGroupedWideBlocks(accumulator, key, source, offset) :
                              aesGcmGhashWideBlocks(accumulator, key, source, offset)
            }

            if fullBlockBytes - offset >= 128
            {
                // Expand four steps of the recurrence so the products share one reduction.
                let key2 = aesGcmGhashMultiply(key, key)
                let key3 = aesGcmGhashMultiply(key2, key)
                let key4 = aesGcmGhashMultiply(key2, key2)
                while offset + 64 <= fullBlockBytes
                {
                    var low, high, cross: U64x2
                    aesGcmGhashAddProduct(ref low, ref high, ref cross, accumulator ^ aesGcmGhashLoad(source + offset), key4)
                    aesGcmGhashAddProduct(ref low, ref high, ref cross, aesGcmGhashLoad(source + offset + 16), key3)
                    aesGcmGhashAddProduct(ref low, ref high, ref cross, aesGcmGhashLoad(source + offset + 32), key2)
                    aesGcmGhashAddProduct(ref low, ref high, ref cross, aesGcmGhashLoad(source + offset + 48), key)
                    accumulator = aesGcmGhashReduceProducts(low, high, cross)
                    offset      += 64
                }
            }

            while offset < fullBlockBytes
            {
                accumulator = aesGcmGhashMultiply(accumulator ^ aesGcmGhashLoad(source + offset), key)
                offset      += 16
            }

            if tailBytes != 0
            {
                let value = cast #bit (U64x2, aesGcmReverseBytes(load(ref tail[0])))
                accumulator = aesGcmGhashMultiply(accumulator ^ value, key)
            }

            store(ref (deref state)[0], aesGcmReverseBytes(cast #bit (U8x16, accumulator)))
            return
        }
    }

    var polynomialKey     = aesGcmPolynomialWords(load(ref hashKey[0]))
    var scalarAccumulator = aesGcmPolynomialWords(load(ref (deref state)[0]))
    for block in fullBlockBytes / 16
    {
        let value = aesGcmPolynomialWords(load(source + block * 16))
        scalarAccumulator = aesGcmGhashMultiplyScalar(scalarAccumulator ^ value, polynomialKey)
    }

    if tailBytes != 0
    {
        let value = aesGcmPolynomialWords(load(ref tail[0]))
        scalarAccumulator = aesGcmGhashMultiplyScalar(scalarAccumulator ^ value, polynomialKey)
    }

    store(ref (deref state)[0], aesGcmPolynomialBytes(scalarAccumulator))
    Crypto.secureClear(Swag.makeSlice(ref polynomialKey, 1))
    Crypto.secureClear(Swag.makeSlice(ref scalarAccumulator, 1))
}

private func aesGcmWriteU64(destination: [*] u8, value: u64)
{
    for index in 8
    {
        destination[index] = cast(u8, (value >> cast(u32, (7 - index) * 8)) & 0xFF)
    }
}

#[Swag.Inline]
private func aesGcmLoadNoncePrefix(nonce: [*] const u8)->U64x2
{
    let first  = cast([*] const u64, nonce)[0]
    var second = cast(u64, cast([*] const u32, nonce + 8)[0])
    #static if BIG_ENDIAN
    {
        second <<= 32
    }

    return interleaveLow(splat(first), splat(second))
}

private func aesGcmDeriveMasks(aes: *Aes, prefix: U64x2, hashKey, tagMask: *[16] u8) fail
{
    const CounterOne = cast(U8x16, [0_u8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])
    let counter = cast #bit (U8x16, prefix) | CounterOne

    if (deref aes).usesHardwareRounds()
    {
        let rounds  = (deref aes).hardwareRoundCount()
        let initial = (deref aes).roundKey(0)
        var hash    = initial
        var mask    = initial ^ counter
        for round in 1 until rounds
        {
            let roundKey = (deref aes).roundKey(round)
            hash = Swag.vecAesEncryptRound(hash, roundKey)
            mask = Swag.vecAesEncryptRound(mask, roundKey)
        }

        let final = (deref aes).roundKey(rounds)
        store(ref (deref hashKey)[0], Swag.vecAesEncryptLastRound(hash, final))
        store(ref (deref tagMask)[0], Swag.vecAesEncryptLastRound(mask, final))
        return
    }

    var zero, tagCounter: [16] u8
    defer Crypto.secureClear(tagCounter)
    store(ref tagCounter[0], counter)
    try (deref aes).encryptBlock(zero, deref hashKey)
    try (deref aes).encryptBlock(tagCounter, deref tagMask)
}

private struct AesGcmAuthenticator
{
    hashKey: [16] u8
    tagMask: [16] u8
    hash:    [16] u8
}

private func aesGcmInitialHash(state: *[16] u8, hashKey: [16] u8, associatedData: [..] const u8) fail
{
    if associatedData.count > Swag.U64.Max / 8
    {
        fail Errors.BadParameterError{"AES-GCM associated data is too large"}
    }

    aesGcmGhashData(state, hashKey, associatedData)
}

private func aesGcmTag!{ParallelHash: bool}(tagMask: *const ([16] u8), associatedData: [..] const u8, hashKey: [16] u8, state: *[16] u8, ciphertext: [..] const u8) fail
{
    if ciphertext.count > Swag.U64.Max / 8
    {
        fail Errors.BadParameterError{"AES-GCM input is too large"}
    }

    #static if ParallelHash
    {
        aesGcmGhashOpenRecord(state, hashKey, ciphertext)
    }
    else
    {
        aesGcmGhashData(state, hashKey, ciphertext)
    }

    aesGcmFinishTag(tagMask, associatedData.count, ciphertext.count, hashKey, state)
}

#[Swag.Inline]
private func aesGcmFinishTag(tagMask: *const ([16] u8), associatedSize, ciphertextSize: u64, hashKey: [16] u8, state: *[16] u8)
{
    var lengths: [16] u8
    aesGcmWriteU64(ref lengths[0], associatedSize * 8)
    aesGcmWriteU64(ref lengths[8], ciphertextSize * 8)
    aesGcmGhashBlock(state, hashKey, ref lengths[0])

    Crypto.secureClear(lengths)
    #static if #safety(Swag.SafetyWhat.ValueBorrow)
    {
        let output = cast(*[2] u64, state)
        let mask   = cast(*const ([2] u64), tagMask)
        (deref output)[0] ^= (deref mask)[0]
        (deref output)[1] ^= (deref mask)[1]
    }
    else
    {
        store(ref (deref state)[0], load(ref (deref state)[0]) ^ load(ref (deref tagMask)[0]))
    }
}

private func aesGcmCryptAndHashHardware(aes: *Aes, prefix: U64x2, source: [..] const u8, destination: [..] u8, hashKey: [16] u8, state: *[16] u8)
{
    let key           = aesGcmGhashPrepareKey(hashKey)
    let key2          = aesGcmGhashMultiply(key, key)
    let key3          = aesGcmGhashMultiply(key2, key)
    let key4          = aesGcmGhashMultiply(key2, key2)
    var authenticator = aesGcmGhashLoad(ref (deref state)[0])
    let numRounds     = (deref aes).hardwareRoundCount()
    let initial       = (deref aes).roundKey(0)
    let final         = (deref aes).roundKey(numRounds)

    var first  = aesGcmCounterBlock(prefix, 0) ^ initial
    var second = aesGcmCounterBlock(prefix, 1) ^ initial
    var third  = aesGcmCounterBlock(prefix, 2) ^ initial
    var fourth = aesGcmCounterBlock(prefix, 3) ^ initial

    #[Swag.Mixin]
    func applyRound(index: u32)
    {
        scope
        {
            let roundKey = (deref aes).roundKey(index)
            first  = Swag.vecAesEncryptRound(first, roundKey)
            second = Swag.vecAesEncryptRound(second, roundKey)
            third  = Swag.vecAesEncryptRound(third, roundKey)
            fourth = Swag.vecAesEncryptRound(fourth, roundKey)
        }
    }

    #[Swag.Mixin]
    func writeCiphertext(offset: u64)
    {
        scope
        {
            let input  = source.buffer + offset
            let output = destination.buffer + offset
            first  = Swag.vecAesEncryptLastRound(first, final) ^ load(input)
            second = Swag.vecAesEncryptLastRound(second, final) ^ load(input + 16)
            third  = Swag.vecAesEncryptLastRound(third, final) ^ load(input + 32)
            fourth = Swag.vecAesEncryptLastRound(fourth, final) ^ load(input + 48)
            store(output, first)
            store(output + 16, second)
            store(output + 32, third)
            store(output + 48, fourth)
        }
    }

    for round in 1 until numRounds
    {
        applyRound(round)
    }

    writeCiphertext(0)
    let fullBatchBytes = source.count & ~63_u64
    for batch in 1 until fullBatchBytes / 64
    {
        let offset         = batch * 64
        let block          = batch * 4
        let previousFirst  = first
        let previousSecond = second
        let previousThird  = third
        let previousFourth = fourth
        first  = aesGcmCounterBlock(prefix, block) ^ initial
        second = aesGcmCounterBlock(prefix, block + 1) ^ initial
        third  = aesGcmCounterBlock(prefix, block + 2) ^ initial
        fourth = aesGcmCounterBlock(prefix, block + 3) ^ initial
        var low, high, cross: U64x2

        // Carry-less products for the previous ciphertext can issue between the next AES rounds.
        applyRound(1)
        aesGcmGhashAddProduct(ref low, ref high, ref cross, authenticator ^ aesGcmGhashWords(previousFirst), key4)
        applyRound(2)
        applyRound(3)
        aesGcmGhashAddProduct(ref low, ref high, ref cross, aesGcmGhashWords(previousSecond), key3)
        applyRound(4)
        applyRound(5)
        aesGcmGhashAddProduct(ref low, ref high, ref cross, aesGcmGhashWords(previousThird), key2)
        applyRound(6)
        applyRound(7)
        aesGcmGhashAddProduct(ref low, ref high, ref cross, aesGcmGhashWords(previousFourth), key)
        for round in 8 until numRounds
        {
            applyRound(round)
        }

        authenticator = aesGcmGhashReduceProducts(low, high, cross)
        writeCiphertext(offset)
    }

    var low, high, cross: U64x2
    aesGcmGhashAddProduct(ref low, ref high, ref cross, authenticator ^ aesGcmGhashWords(first), key4)
    aesGcmGhashAddProduct(ref low, ref high, ref cross, aesGcmGhashWords(second), key3)
    aesGcmGhashAddProduct(ref low, ref high, ref cross, aesGcmGhashWords(third), key2)
    aesGcmGhashAddProduct(ref low, ref high, ref cross, aesGcmGhashWords(fourth), key)
    authenticator = aesGcmGhashReduceProducts(low, high, cross)
    store(ref (deref state)[0], aesGcmReverseBytes(cast #bit (U8x16, authenticator)))
    let tailBytes = source.count - fullBatchBytes
    if tailBytes
    {
        aesXorCounterBlocksHardware!{32}(aes, prefix, source, destination, fullBatchBytes / 16, (tailBytes + 15) / 16)
        aesGcmGhashData(state, hashKey, destination[fullBatchBytes until])
    }
}

private func aesGcmCryptBlocks(aes: *Aes, prefix: U64x2, source: [..] const u8, destination: [..] u8, firstBlock, blockCount: u64) fail
{
    if (deref aes).usesHardwareRounds()
    {
        aesXorCounterBlocksHardware!{32}(aes, prefix, source, destination, firstBlock, blockCount)
        return
    }

    var block    = aesXorCounterPairsSoftware!{32}(aes, prefix, source, destination, firstBlock, blockCount)
    let endBlock = firstBlock + blockCount
    while block < endBlock
    {
        var counter: [16] u8
        store(ref counter[0], aesGcmCounterBlock(prefix, block))

        var keyStream: [16] u8
        try (deref aes).encryptBlock(counter, keyStream)
        let offset = block * 16
        let count  = Math.min(source.count - offset, 16)
        for index in count
        {
            destination[offset + index] = source[offset + index] ^ keyStream[index]
        }

        Crypto.secureClear(counter)
        Crypto.secureClear(keyStream)
        block += 1
    }
}

private func aesGcmCrypt(aes: *Aes, prefix: U64x2, source: [..] const u8, destination: [..] u8) fail
{
    if source.count == 0
    {
        return
    }

    #static if not #safety(Swag.SafetyWhat.ValueBorrow) and
               not #safety(Swag.SafetyWhat.BoundCheck) and
               not #safety(Swag.SafetyWhat.Null)
    {
        if source.count <= AesBlockSize and (deref aes).usesHardwareRounds()
        {
            aesXorOneBlockHardware(aes, aesGcmCounterBlock(prefix, 0), source.buffer, destination.buffer, source.count)
            return
        }
    }

    const BatchBlocks = 1024
    let blockCount = source.count / 16 + cast(u64, (source.count % 16) != 0)
    if source.count < AesGcmParallelThreshold or Swag.workerCount() <= 1
    {
        try aesGcmCryptBlocks(aes, prefix, source, destination, 0, blockCount)
        return
    }

    let batchCount = blockCount / BatchBlocks + cast(u64, (blockCount % BatchBlocks) != 0)
    catch parallel for |ref aes, ref prefix, ref source, ref destination, blockCount| batch in batchCount
    {
        let firstBlock = batch * BatchBlocks
        let count      = Math.min(blockCount - firstBlock, BatchBlocks)
        try aesGcmCryptBlocks(aes, prefix, source, destination, firstBlock, count)
    } as e
    {
        fail e
    }
}

#[Swag.NoInline]
private func aesGcmPrepareTilePowers(hashKey: [16] u8)->[4] u64
{
    let key     = aesGcmGhashPrepareKey(hashKey)
    var advance = key

    // Squaring recovers the power that advances the running hash by one full tile.
    for 14
    {
        advance = aesGcmGhashMultiply(advance, advance)
    }

    return [key[0], key[1], advance[0], advance[1]]
}

#[Swag.NoInline]
private func aesGcmMergeTiles(state: *const ([16] u8), powers: *const ([4] u64), partials: [*] const u64, tileCount: u64)->[2] u64
{
    let advance     = load(ref (deref powers)[2])
    var accumulator = aesGcmGhashLoad(ref (deref state)[0])
    for tile in tileCount
    {
        accumulator = aesGcmGhashMultiply(accumulator, advance) ^ load(partials + tile * 2)
    }

    let result = cast #bit (U64x2, aesGcmReverseBytes(cast #bit (U8x16, accumulator)))
    return [result[0], result[1]]
}

#[Swag.NoInline]
private func aesGcmGhashTile(powers: *const ([4] u64), source: [*] const u8)->[2] u64
{
    const Zero = cast(U64x2, [0_u64, 0])
    let hash = aesGcmGhashGroupedWideBlocks(Zero, load(ref (deref powers)[0]), source, AesGcmTileBytes)
    return [hash[0], hash[1]]
}

#[Swag.NoInline]
private func aesGcmCryptAndHashTiles(aes: *Aes, prefix: U64x2, source: [..] const u8, destination: [..] u8, hashKey: [16] u8, state: *[16] u8)
{
    const MaxTiles   = 64
    const TileBlocks = AesGcmTileBytes / AesBlockSize
    var powers = aesGcmPrepareTilePowers(hashKey)

    let tileCount     = source.count / AesGcmTileBytes
    let fullTileBytes = tileCount * AesGcmTileBytes
    var firstTile     = 0_u64
    var partials: [MaxTiles * 2] u64
    while firstTile < tileCount
    {
        let batchTiles = Math.min(tileCount - firstTile, MaxTiles)
        parallel for |ref aes, ref prefix, ref source, ref destination, firstTile, ref partials, ref powers| index in batchTiles
        {
            let start = (firstTile + index) * AesGcmTileBytes
            aesXorCounterBlocksHardware!{32}(aes, prefix, source, destination, start / AesBlockSize, TileBlocks)
            var partial = aesGcmGhashTile(ref powers, destination.buffer + start)
            partials[index * 2]     = partial[0]
            partials[index * 2 + 1] = partial[1]
            Swag.atomicStore(ref partial[0], 0)
            Swag.atomicStore(ref partial[1], 0)
        }

        // Merge partials in ciphertext order before handling the final incomplete tile.
        var merged = aesGcmMergeTiles(state, ref powers, ref partials[0], batchTiles)
        Swag.memcpy(ref (deref state)[0], ref merged[0], AesBlockSize)
        Swag.atomicStore(ref merged[0], 0)
        Swag.atomicStore(ref merged[1], 0)
        firstTile += batchTiles
    }

    for index in powers.count
    {
        Swag.atomicStore(ref powers[index], 0)
    }

    for index in partials.count
    {
        Swag.atomicStore(ref partials[index], 0)
    }

    let tailBytes = source.count - fullTileBytes
    if tailBytes != 0
    {
        let tailBlocks = tailBytes / AesBlockSize + cast(u64, tailBytes % AesBlockSize != 0)
        aesXorCounterBlocksHardware!{32}(aes, prefix, source, destination, fullTileBytes / AesBlockSize, tailBlocks)
        aesGcmGhashData(state, hashKey, destination[fullTileBytes until])
    }
}

#[Swag.NoInline]
private func aesGcmGhashTiles(state: *[16] u8, hashKey: [16] u8, data: [..] const u8)
{
    const MaxTiles = 64
    var powers = aesGcmPrepareTilePowers(hashKey)

    let tileCount = data.count / AesGcmTileBytes
    var firstTile = 0_u64
    var partials: [MaxTiles * 2] u64
    while firstTile < tileCount
    {
        let batchTiles = Math.min(tileCount - firstTile, MaxTiles)
        parallel for |ref data, firstTile, ref partials, ref powers| index in batchTiles
        {
            let start   = (firstTile + index) * AesGcmTileBytes
            var partial = aesGcmGhashTile(ref powers, data.buffer + start)
            partials[index * 2]     = partial[0]
            partials[index * 2 + 1] = partial[1]
            Swag.atomicStore(ref partial[0], 0)
            Swag.atomicStore(ref partial[1], 0)
        }

        // Merge each tile in message order to extend the existing hash.
        var merged = aesGcmMergeTiles(state, ref powers, ref partials[0], batchTiles)
        Swag.memcpy(ref (deref state)[0], ref merged[0], AesBlockSize)
        Swag.atomicStore(ref merged[0], 0)
        Swag.atomicStore(ref merged[1], 0)
        firstTile += batchTiles
    }

    for index in powers.count
    {
        Swag.atomicStore(ref powers[index], 0)
    }

    for index in partials.count
    {
        Swag.atomicStore(ref partials[index], 0)
    }
}

#[Swag.Inline]
private func aesGcmGhashOpenRecord(state: *[16] u8, hashKey: [16] u8, data: [..] const u8)
{
    if data.count >= AesGcmOpenParallelThreshold and
       Swag.hasCpuFeature(.CarrylessMultiply) and
       Swag.hasCpuFeature(.CarrylessMultiply512) and
       not Swag.jit() and
       Swag.workerCount() >= 4
    {
        let tiledBytes = data.count & ~cast(u64, AesGcmTileBytes - 1)
        aesGcmGhashTiles(state, hashKey, data[until tiledBytes])
        aesGcmGhashData(state, hashKey, data[tiledBytes until])
        return
    }

    aesGcmGhashData(state, hashKey, data)
}

// Encrypts with AES-GCM using a 16, 24, or 32-byte key, a 12-byte nonce, and a 16-byte tag.
//
// Never reuse a nonce with the same key. The ciphertext output must match the plaintext length;
// plaintext and ciphertext may be the same slice or disjoint, and tag output must be disjoint from
// ciphertext. Fails with [[Core.Errors.BadParameterError]] for invalid sizes or an impractically
// large payload; no authentication tag is truncated.
func aesGcmEncrypt(key, nonce, associatedData, plaintext: [..] const u8, ciphertext: [..] u8, tag: [..] u8) fail
{
    if nonce.count != AesGcmNonceSize or
       ciphertext.count != plaintext.count or
       tag.count != AesGcmTagSize
    {
        fail Errors.BadParameterError{"AES-GCM needs a 12-byte nonce, matching ciphertext, and a 16-byte tag"}
    }

    if plaintext.count > (0xFFFF_FFFE_u64 * 16)
    {
        fail Errors.BadParameterError{"AES-GCM payload exceeds the counter limit"}
    }

    var aes    = try Aes.create(key)
    let prefix = aesGcmLoadNoncePrefix(nonce.buffer)
    var auth: AesGcmAuthenticator
    defer Crypto.secureClear(Swag.makeSlice(ref auth, 1))
    try aesGcmDeriveMasks(ref aes, prefix, ref auth.hashKey, ref auth.tagMask)
    try aesGcmInitialHash(ref auth.hash, auth.hashKey, associatedData)
    if plaintext.count >= AesGcmSealTileThreshold and
       aes.usesHardwareRounds() and
       Swag.hasCpuFeature(.CarrylessMultiply) and
       Swag.hasCpuFeature(.CarrylessMultiply512) and
       not Swag.jit() and
       Swag.workerCount() > 1
    {
        aesGcmCryptAndHashTiles(ref aes, prefix, plaintext, ciphertext, auth.hashKey, ref auth.hash)
        aesGcmFinishTag(ref auth.tagMask, associatedData.count, ciphertext.count, auth.hashKey, ref auth.hash)
    }
    else if plaintext.count >= 128 and
            aes.usesHardwareRounds() and
            Swag.hasCpuFeature(.CarrylessMultiply) and
            (plaintext.count < AesGcmParallelThreshold or Swag.workerCount() <= 1) and
            (plaintext.count < AesGcmWideSealThreshold or not Swag.hasCpuFeature(.CarrylessMultiply512))
    {
        aesGcmCryptAndHashHardware(ref aes, prefix, plaintext, ciphertext, auth.hashKey, ref auth.hash)
        aesGcmFinishTag(ref auth.tagMask, associatedData.count, ciphertext.count, auth.hashKey, ref auth.hash)
    }
    else
    {
        try aesGcmCrypt(ref aes, prefix, plaintext, ciphertext)
        try aesGcmTag!{false}(ref auth.tagMask, associatedData, auth.hashKey, ref auth.hash, ciphertext)
    }

    Swag.memcpy(tag.buffer, ref auth.hash[0], AesGcmTagSize)
}

// Authenticates and decrypts AES-GCM ciphertext without exposing plaintext before tag validation.
//
// Buffers must use a 16, 24, or 32-byte key, a 12-byte nonce, a 16-byte tag, and equal-length
// ciphertext and plaintext. Ciphertext and plaintext may be the same slice or disjoint; partial
// overlap is unsupported. Fails with [[Core.Errors.BadParameterError]] for invalid sizes,
// oversized payloads, or an invalid authentication tag; destination bytes are untouched on tag failure.
func aesGcmDecrypt(key, nonce, associatedData, ciphertext: [..] const u8, tag: [..] const u8, plaintext: [..] u8) fail
{
    if nonce.count != AesGcmNonceSize or
       tag.count != AesGcmTagSize or
       plaintext.count != ciphertext.count
    {
        fail Errors.BadParameterError{"AES-GCM needs a 12-byte nonce, a 16-byte tag, and matching plaintext"}
    }

    if ciphertext.count > (0xFFFF_FFFE_u64 * 16)
    {
        fail Errors.BadParameterError{"AES-GCM payload exceeds the counter limit"}
    }

    var aes    = try Aes.create(key)
    let prefix = aesGcmLoadNoncePrefix(nonce.buffer)
    var auth: AesGcmAuthenticator
    defer Crypto.secureClear(Swag.makeSlice(ref auth, 1))
    try aesGcmDeriveMasks(ref aes, prefix, ref auth.hashKey, ref auth.tagMask)
    try aesGcmInitialHash(ref auth.hash, auth.hashKey, associatedData)
    try aesGcmTag!{true}(ref auth.tagMask, associatedData, auth.hashKey, ref auth.hash, ciphertext)
    if not Crypto.constantTimeEqual(auth.hash, tag)
    {
        fail Errors.BadParameterError{"AES-GCM authentication failed"}
    }

    try aesGcmCrypt(ref aes, prefix, ciphertext, plaintext)
}
