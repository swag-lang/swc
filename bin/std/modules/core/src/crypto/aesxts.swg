#global public
#global namespace Crypto
#global #[Swag.Safety(.Overflow, false)]

using Math.Simd

// AES-XTS data-unit tweak size in bytes.
public const AesXtsTweakSize = 16

private func aesXtsMultiplyTweak(tweak: *[AesXtsTweakSize] u8)
{
    var carry = 0_u8
    for index in AesXtsTweakSize
    {
        let next = (deref tweak)[index] >> 7
        (deref tweak)[index] = cast(u8, ((deref tweak)[index] << 1) | carry)
        carry = next
    }

    (deref tweak)[0] ^= 0x87_u8 & cast(u8, 0_u8 - carry)
}

#[Swag.Inline]
private func aesXtsMultiplyTweak(tweak: U8x16)->U8x16
{
    // The top bits of the second and fourth dwords carry into the next word and into reduction.
    const CarryOrder = cast(U32x4, [3_u32, 0, 1, 0])
    const Polynomial = cast(U64x2, [0x87_u64, 1])
    let value     = cast #bit (U64x2, tweak)
    let signBits  = cast #bit (S32x4, tweak) >> 31
    let carryMask = cast #bit (U64x2, permute(signBits, CarryOrder))
    return cast #bit (U8x16, (value << 1) ^ (carryMask & Polynomial))
}

#[Swag.Inline]
private func aesXtsCryptBlockHardware!{Decrypt: bool}(aes: *Aes, tweak, input: U8x16)->U8x16
{
    #static if Decrypt
    {
        return (deref aes).decryptBlockHardware!{true}(input ^ tweak) ^ tweak
    }
    else
    {
        return (deref aes).encryptBlockHardware(input ^ tweak) ^ tweak
    }
}

private alias AesXtsWordPair  = #simd [8] u32
private alias AesXtsTweakPair = #simd [4] u64

#[Swag.Inline]
private func aesXtsAdvanceTweakPair!{Bits: u8, Carryless: bool}(tweak, low, high: AesXtsTweakPair)->AesXtsTweakPair
{
    // Reduce the overflow from each 128-bit lane by x^7 + x^2 + x + 1.
    let carry = low >> (64_u8 - Bits)
    #static if Carryless
    {
        const Polynomial: AesXtsTweakPair = [0x87, 0, 0x87, 0]
        let reduced = Swag.vecCarrylessMul(carry, Polynomial, 0x00)
        return (tweak << Bits) ^ (high >> (64_u8 - Bits)) ^ reduced
    }
    else
    {
        let reduced = (carry ^ (carry << 1)) ^ ((carry << 2) ^ (carry << 7))
        return (tweak << Bits) ^ (high >> (64_u8 - Bits)) ^ reduced
    }
}

#[Swag.Inline]
private func aesXtsAdvanceEightTweaks(tweak: AesXtsTweakPair)->AesXtsTweakPair
{
    alias Bytes = #simd [32] u8
    const Rotate: Bytes = [15, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14,
                           15, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14]
    const LowBytes: AesXtsTweakPair = [0xFF, 0, 0xFF, 0]

    // A one-byte rotation already inserts the constant term of x^7 + x^2 + x + 1.
    let rotated = cast #bit (AesXtsTweakPair, Swag.vecPermute(cast #bit (Bytes, tweak), Rotate))
    let carry   = rotated & LowBytes
    return (rotated ^ (carry << 1)) ^ ((carry << 2) ^ (carry << 7))
}

#[Swag.Inline]
private func aesXtsRoundPair!{Decrypt: bool, Last: bool}(value, key: AesXtsWordPair)->AesXtsWordPair
{
    #static if Decrypt and Last
    {
        return Swag.vecAesDecryptLastRound(value, key)
    }
    else if Decrypt
    {
        return Swag.vecAesDecryptRound(value, key)
    }
    else if Last
    {
        return Swag.vecAesEncryptLastRound(value, key)
    }
    else
    {
        return Swag.vecAesEncryptRound(value, key)
    }
}

#[Swag.NoInline]
private func aesXtsPrepareTweakPair(tweak: *const ([AesXtsTweakSize] u8))->[4] u64
{
    let first  = cast #bit (U64x2, load(ref (deref tweak)[0]))
    let second = cast #bit (U64x2, aesXtsMultiplyTweak(cast #bit (U8x16, first)))
    return [first[0], first[1], second[0], second[1]]
}

private alias AesXtsWideRoundKeys = [15 * 4] u64

#[Swag.Inline]
private func aesXtsLoadRoundKeyPair!{Duplicated: bool, Last: bool}(schedule: [*] const u32, round: u32)->AesXtsWordPair
{
    #static if Duplicated
    {
        return cast([*] const AesXtsWordPair, schedule)[round]
    }
    else
    {
        return aesRoundKeyPair!{Last}(schedule, round)
    }
}

#[Swag.NoInline]
private func aesXtsPrepareWideRoundKeys(schedule: [*] const u32, rounds: u32, keys: *AesXtsWideRoundKeys)
{
    let pairs = cast([*] AesXtsWordPair, keys)
    for round in rounds
    {
        pairs[round] = aesRoundKeyPair!{false}(schedule, round)
    }

    pairs[rounds] = aesRoundKeyPair!{true}(schedule, rounds)
}

#[Swag.NoInline]
private func aesXtsCryptPairsHardware!{Decrypt: bool, Duplicated: bool, Carryless: bool}(schedule: [*] const u32, rounds: u32, tweaks: *[4] u64, input: [*] const u8, output: [*] u8, blockCount: u64)
{
    let initial     = aesXtsLoadRoundKeyPair!{Duplicated, Decrypt}(schedule, Decrypt ? rounds : 0)
    let final       = aesXtsLoadRoundKeyPair!{Duplicated, not Decrypt}(schedule, Decrypt ? 0 : rounds)
    let source      = cast([*] const AesXtsWordPair, input)
    let destination = cast([*] AesXtsWordPair, output)
    let tweakPair   = cast(*AesXtsTweakPair, tweaks)
    var nextTweak   = deref tweakPair
    var offset      = 0_u64
    while offset < blockCount / 2
    {
        const SwapWords: AesXtsWordPair  = [2, 3, 0, 1, 6, 7, 4, 5]
        const LowWords:  AesXtsTweakPair = [Swag.U64.Max, 0, Swag.U64.Max, 0]
        const HighWords: AesXtsTweakPair = [0, Swag.U64.Max, 0, Swag.U64.Max]
        let words  = cast #bit (AesXtsWordPair, nextTweak)
        let swap   = cast #bit (AesXtsTweakPair, Swag.vecShuffle(words, SwapWords))
        let low    = swap & LowWords
        let high   = swap & HighWords
        let first  = cast #bit (AesXtsWordPair, nextTweak)
        let second = cast #bit (AesXtsWordPair, aesXtsAdvanceTweakPair!{2, Carryless}(nextTweak, low, high))
        let third  = cast #bit (AesXtsWordPair, aesXtsAdvanceTweakPair!{4, Carryless}(nextTweak, low, high))
        let fourth = cast #bit (AesXtsWordPair, aesXtsAdvanceTweakPair!{6, Carryless}(nextTweak, low, high))
        nextTweak = aesXtsAdvanceEightTweaks(nextTweak)

        var firstState  = source[offset] ^ first ^ initial
        var secondState = source[offset + 1] ^ second ^ initial
        var thirdState  = source[offset + 2] ^ third ^ initial
        var fourthState = source[offset + 3] ^ fourth ^ initial
        for index in 1 until rounds
        {
            let key = aesXtsLoadRoundKeyPair!{Duplicated, false}(schedule, Decrypt ? rounds - index : index)
            firstState  = aesXtsRoundPair!{Decrypt, false}(firstState, key)
            secondState = aesXtsRoundPair!{Decrypt, false}(secondState, key)
            thirdState  = aesXtsRoundPair!{Decrypt, false}(thirdState, key)
            fourthState = aesXtsRoundPair!{Decrypt, false}(fourthState, key)
        }

        destination[offset]     = aesXtsRoundPair!{Decrypt, true}(firstState, final) ^ first
        destination[offset + 1] = aesXtsRoundPair!{Decrypt, true}(secondState, final) ^ second
        destination[offset + 2] = aesXtsRoundPair!{Decrypt, true}(thirdState, final) ^ third
        destination[offset + 3] = aesXtsRoundPair!{Decrypt, true}(fourthState, final) ^ fourth
        offset += 4
    }

    deref tweakPair = nextTweak
}

#[Swag.NoInline]
private func aesXtsCryptPairsWithWideRoundKeys!{Decrypt: bool, Carryless: bool}(schedule: [*] const u32, rounds: u32, tweaks: *[4] u64, input: [*] const u8, output: [*] u8, blockCount: u64)
{
    var keys: AesXtsWideRoundKeys
    aesXtsPrepareWideRoundKeys(schedule, rounds, ref keys)
    aesXtsCryptPairsHardware!{Decrypt, true, Carryless}(cast([*] const u32, ref keys[0]), rounds, tweaks, input, output, blockCount)
    for index in keys.count
    {
        Swag.atomicStore(ref keys[index], 0_u64)
    }
}

private func aesXtsCryptBlocksHardware!{Decrypt: bool}(aes: *Aes, initialTweak: U8x16, input: [*] const u8, output: [*] u8, blockCount: u64)->U8x16
{
    var tweak  = initialTweak
    var offset = 0_u64
    while offset + 4 <= blockCount
    {
        let second = aesXtsMultiplyTweak(tweak)
        let third  = aesXtsMultiplyTweak(second)
        let fourth = aesXtsMultiplyTweak(third)
        let bytes  = offset * AesBlockSize
        (deref aes).xorFourHardware!{true, Decrypt}(tweak, second, third, fourth, input + bytes, output + bytes)
        tweak  = aesXtsMultiplyTweak(fourth)
        offset += 4
    }

    while offset < blockCount
    {
        let bytes = offset * AesBlockSize
        store(output + bytes, aesXtsCryptBlockHardware!{Decrypt}(aes, tweak, load(input + bytes)))
        tweak  = aesXtsMultiplyTweak(tweak)
        offset += 1
    }

    return tweak
}

#[Swag.NoInline]
private func aesXtsCryptBlocksWideHardware!{Decrypt: bool, Carryless: bool}(aes: *Aes, tweak: *[AesXtsTweakSize] u8, input: [*] const u8, output: [*] u8, blockCount: u64)
{
    let wideBlocks = blockCount & ~7_u64
    let schedule   = (deref aes).hardwareRoundKeyWords()
    let rounds     = cast(u32, schedule.count / 4) - 1
    var tweaks     = aesXtsPrepareTweakPair(tweak)
    if wideBlocks >= 1024
    {
        aesXtsCryptPairsWithWideRoundKeys!{Decrypt, Carryless}(schedule.buffer, rounds, ref tweaks, input, output, wideBlocks)
    }
    else
    {
        aesXtsCryptPairsHardware!{Decrypt, false, Carryless}(schedule.buffer, rounds, ref tweaks, input, output, wideBlocks)
    }

    if wideBlocks == blockCount
    {
        Swag.memcpy(ref (deref tweak)[0], ref tweaks[0], AesXtsTweakSize)
    }
    else
    {
        let offset = wideBlocks * AesBlockSize
        let last   = aesXtsCryptBlocksHardware!{Decrypt}(aes, load(cast([*] const u8, ref tweaks[0])), input + offset, output + offset, blockCount - wideBlocks)
        store(ref (deref tweak)[0], last)
    }

    for index in tweaks.count
    {
        Swag.atomicStore(ref tweaks[index], 0_u64)
    }
}

#[Swag.Inline]
private func aesXtsDispatchHardware!{Decrypt: bool}(aes: *Aes, tweak: *[AesXtsTweakSize] u8, input: [*] const u8, output: [*] u8, blockCount: u64)
{
    // Keep instrumented stores on the four-block path so borrow checks cannot spill wide round state.
    #static if not #safety(Swag.SafetyWhat.ValueBorrow)
    {
        if blockCount >= 32 and Swag.hasCpuFeature(.WideAes)
        {
            if Swag.hasCpuFeature(.WideCarrylessMultiply)
            {
                aesXtsCryptBlocksWideHardware!{Decrypt, true}(aes, tweak, input, output, blockCount)
            }
            else
            {
                aesXtsCryptBlocksWideHardware!{Decrypt, false}(aes, tweak, input, output, blockCount)
            }

            return
        }
    }

    let initial = load(ref (deref tweak)[0])
    let next    = aesXtsCryptBlocksHardware!{Decrypt}(aes, initial, input, output, blockCount)
    store(ref (deref tweak)[0], next)
}

private func aesXtsCryptBlockSoftware(aes: *Aes, tweak: U8x16, input: [*] const u8, output: [*] u8, decrypt: bool) fail
{
    var block: [AesXtsTweakSize] u8
    defer Crypto.secureClear(block)
    store(ref block[0], load(input) ^ tweak)
    let result = Swag.makeSlice(output, AesXtsTweakSize)
    if decrypt
    {
        try (deref aes).decryptBlock(block, result)
    }
    else
    {
        try (deref aes).encryptBlock(block, result)
    }

    store(output, load(output) ^ tweak)
}

private func aesXtsCryptBlock(aes: *Aes, tweak: [AesXtsTweakSize] u8, input: *[AesXtsTweakSize] u8, output: *[AesXtsTweakSize] u8, decrypt: bool) fail
{
    if (deref aes).usesHardwareRounds()
    {
        let data      = load(ref (deref input)[0])
        let whitening = load(ref tweak[0])
        let result    = decrypt ? aesXtsCryptBlockHardware!{true}(aes, whitening, data) : aesXtsCryptBlockHardware!{false}(aes, whitening, data)
        store(ref (deref output)[0], result)
        return
    }

    try aesXtsCryptBlockSoftware(aes, load(ref tweak[0]), ref (deref input)[0], ref (deref output)[0], decrypt)
}

// Encrypts or decrypts one XTS-AES data unit with a 32 or 64-byte combined key.
//
// `key` contains two equal AES keys, first the data key and then the tweak key. `dataUnitNumber`
// is the 16-byte tweak input. Data units contain 1 to 2^20 AES blocks; a partial final block is
// handled with ciphertext stealing. Input and output lengths must match; exact in-place operation
// and disjoint slices are supported, while partial overlap is unsupported. XTS provides no
// authentication and is intended for storage sectors, not general message encryption.
func aesXtsCrypt(key, dataUnitNumber, input: [..] const u8, output: [..] u8, decrypt: bool) fail
{
    if (key.count != 32 and key.count != 64) or
       dataUnitNumber.count != AesXtsTweakSize or
       input.count < AesBlockSize or
       output.count != input.count
    {
        fail Errors.BadParameterError{"AES-XTS needs a 32 or 64-byte key, a 16-byte data unit number, and matching data of at least 16 bytes"}
    }

    if input.count > (1_u64 << 24)
    {
        fail Errors.BadParameterError{"AES-XTS data units cannot exceed 2^20 AES blocks"}
    }

    let keySize  = key.count / 2
    var dataAes  = try Aes.create(key[0 until keySize])
    var tweakAes = try Aes.create(key[keySize until key.count])

    var tweak: [AesXtsTweakSize] u8
    try tweakAes.encryptBlock(dataUnitNumber, tweak)
    let fullBlocks     = input.count / AesBlockSize
    let remainder      = input.count % AesBlockSize
    let ordinaryBlocks = fullBlocks - cast(u64, remainder != 0)
    if dataAes.usesHardwareRounds()
    {
        if decrypt
        {
            dataAes.prepareHardwareDecryption()
            aesXtsDispatchHardware!{true}(ref dataAes, ref tweak, input.buffer, output.buffer, ordinaryBlocks)
        }
        else
        {
            aesXtsDispatchHardware!{false}(ref dataAes, ref tweak, input.buffer, output.buffer, ordinaryBlocks)
        }
    }
    else
    {
        var whitening = load(ref tweak[0])
        for block in ordinaryBlocks
        {
            let byteOffset = block * AesBlockSize
            try aesXtsCryptBlockSoftware(ref dataAes, whitening, input.buffer + byteOffset, output.buffer + byteOffset, decrypt)
            whitening = aesXtsMultiplyTweak(whitening)
        }

        store(ref tweak[0], whitening)
    }

    if remainder
    {
        let lastFullOffset = ordinaryBlocks * AesBlockSize
        let partialOffset  = lastFullOffset + AesBlockSize
        var sourceFull:    [AesXtsTweakSize] u8
        var sourcePartial: [AesXtsTweakSize] u8
        var intermediate:  [AesXtsTweakSize] u8
        var resultFull:    [AesXtsTweakSize] u8
        var nextTweak      = tweak
        Swag.memcpy(ref sourceFull[0], input.buffer + lastFullOffset, AesXtsTweakSize)
        Swag.memcpy(ref sourcePartial[0], input.buffer + partialOffset, remainder)
        aesXtsMultiplyTweak(ref nextTweak)

        if decrypt
        {
            try aesXtsCryptBlock(ref dataAes, nextTweak, ref sourceFull, ref intermediate, true)
            var stolen: [AesXtsTweakSize] u8
            for index in remainder
            {
                stolen[index] = sourcePartial[index]
            }

            for index in remainder until AesXtsTweakSize
            {
                stolen[index] = intermediate[index]
            }

            try aesXtsCryptBlock(ref dataAes, tweak, ref stolen, ref resultFull, true)
            Swag.memcpy(output.buffer + lastFullOffset, ref resultFull[0], AesXtsTweakSize)
            Swag.memcpy(output.buffer + partialOffset, ref intermediate[0], remainder)
            Crypto.secureClear(stolen)
        }
        else
        {
            try aesXtsCryptBlock(ref dataAes, tweak, ref sourceFull, ref intermediate, false)
            var stolen: [AesXtsTweakSize] u8
            for index in remainder
            {
                stolen[index] = sourcePartial[index]
            }

            for index in remainder until AesXtsTweakSize
            {
                stolen[index] = intermediate[index]
            }

            try aesXtsCryptBlock(ref dataAes, nextTweak, ref stolen, ref resultFull, false)
            Swag.memcpy(output.buffer + lastFullOffset, ref resultFull[0], AesXtsTweakSize)
            Swag.memcpy(output.buffer + partialOffset, ref intermediate[0], remainder)
            Crypto.secureClear(stolen)
        }

        Crypto.secureClear(sourceFull)
        Crypto.secureClear(sourcePartial)
        Crypto.secureClear(intermediate)
        Crypto.secureClear(resultFull)
        Crypto.secureClear(nextTweak)
    }

    Crypto.secureClear(tweak)
}
