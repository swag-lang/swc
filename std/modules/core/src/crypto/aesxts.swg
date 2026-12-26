#global public
#global namespace Crypto
#global #[Swag.StrictSafety, Swag.NeverLocks]
#global #[Swag.Safety(.Overflow, false)]

using Math.Simd

// AES-XTS data-unit tweak size in bytes.
public const AesXtsTweakSize = 16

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
        return aes.decryptBlockHardware!{true}(input ^ tweak) ^ tweak
    }
    else
    {
        return aes.encryptBlockHardware(input ^ tweak) ^ tweak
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
    }
    else
    {
        let reduced = (carry ^ (carry << 1)) ^ ((carry << 2) ^ (carry << 7))
    }

    return (tweak << Bits) ^ (high >> (64_u8 - Bits)) ^ reduced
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
    let first  = cast #bit (U64x2, Slice.loadAt!{U8x16}(deref tweak))
    let second = cast #bit (U64x2, aesXtsMultiplyTweak(cast #bit (U8x16, first)))
    return [first[0], first[1], second[0], second[1]]
}

private alias AesXtsWideRoundKeys = [15 * 8] u32

#[Swag.Inline]
private func aesXtsLoadRoundKeyPair!{Duplicated: bool, Last: bool}(schedule: [..] const u32, round: u32)->AesXtsWordPair
{
    #static if Duplicated
    {
        return Slice.loadAt!{AesXtsWordPair}(schedule, round * 8)
    }
    else
    {
        return aesRoundKeyPair!{Last}(schedule, round)
    }
}

#[Swag.NoInline]
private func aesXtsPrepareWideRoundKeys(schedule: [..] const u32, rounds: u32, keys: *AesXtsWideRoundKeys)
{
    for round in rounds
    {
        Slice.storeAt(deref keys, round * 8, aesRoundKeyPair!{false}(schedule, round))
    }

    Slice.storeAt(deref keys, rounds * 8, aesRoundKeyPair!{true}(schedule, rounds))
}

#[Swag.NoInline]
private func aesXtsCryptPairsHardware!{Decrypt: bool, Duplicated: bool, Carryless: bool}(schedule: [..] const u32, rounds: u32, tweaks: *[4] u64, input: [..] const u8, output: [..] u8, blockCount: u64)
{
    let initial   = aesXtsLoadRoundKeyPair!{Duplicated, Decrypt}(schedule, Decrypt ? rounds : 0)
    let final     = aesXtsLoadRoundKeyPair!{Duplicated, not Decrypt}(schedule, Decrypt ? 0 : rounds)
    var nextTweak = Slice.loadAt!{AesXtsTweakPair}(deref tweaks)
    var offset    = 0_u64
    while offset < blockCount * AesBlockSize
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

        var firstState  = Slice.loadAt!{AesXtsWordPair}(input, offset) ^ first ^ initial
        var secondState = Slice.loadAt!{AesXtsWordPair}(input, offset + 32) ^ second ^ initial
        var thirdState  = Slice.loadAt!{AesXtsWordPair}(input, offset + 64) ^ third ^ initial
        var fourthState = Slice.loadAt!{AesXtsWordPair}(input, offset + 96) ^ fourth ^ initial
        for index in 1 until rounds
        {
            let key = aesXtsLoadRoundKeyPair!{Duplicated, false}(schedule, Decrypt ? rounds - index : index)
            firstState  = aesXtsRoundPair!{Decrypt, false}(firstState, key)
            secondState = aesXtsRoundPair!{Decrypt, false}(secondState, key)
            thirdState  = aesXtsRoundPair!{Decrypt, false}(thirdState, key)
            fourthState = aesXtsRoundPair!{Decrypt, false}(fourthState, key)
        }

        Slice.storeAt(output, offset, aesXtsRoundPair!{Decrypt, true}(firstState, final) ^ first)
        Slice.storeAt(output, offset + 32, aesXtsRoundPair!{Decrypt, true}(secondState, final) ^ second)
        Slice.storeAt(output, offset + 64, aesXtsRoundPair!{Decrypt, true}(thirdState, final) ^ third)
        Slice.storeAt(output, offset + 96, aesXtsRoundPair!{Decrypt, true}(fourthState, final) ^ fourth)
        offset += 4 * #sizeof(AesXtsWordPair)
    }

    Slice.storeAt(deref tweaks, 0, nextTweak)
}

#[Swag.NoInline]
private func aesXtsCryptPairsWithWideRoundKeys!{Decrypt: bool, Carryless: bool}(schedule: [..] const u32, rounds: u32, tweaks: *[4] u64, input: [..] const u8, output: [..] u8, blockCount: u64)
{
    var keys: AesXtsWideRoundKeys
    defer Crypto.secureClear(keys)
    aesXtsPrepareWideRoundKeys(schedule, rounds, ref keys)
    aesXtsCryptPairsHardware!{Decrypt, true, Carryless}(keys, rounds, tweaks, input, output, blockCount)
}

private func aesXtsCryptBlocksHardware!{Decrypt: bool}(aes: *Aes, initialTweak: U8x16, input: [..] const u8, output: [..] u8, blockCount: u64)->U8x16
{
    var tweak  = initialTweak
    var offset = 0_u64
    while offset + 4 <= blockCount
    {
        let second = aesXtsMultiplyTweak(tweak)
        let third  = aesXtsMultiplyTweak(second)
        let fourth = aesXtsMultiplyTweak(third)
        let bytes  = offset * AesBlockSize
        aes.xorFourHardware!{true, Decrypt}(tweak, second, third, fourth, input[bytes until], output[bytes until])
        tweak  = aesXtsMultiplyTweak(fourth)
        offset += 4
    }

    while offset < blockCount
    {
        let bytes = offset * AesBlockSize
        Slice.storeAt(output, bytes, aesXtsCryptBlockHardware!{Decrypt}(aes, tweak, Slice.loadAt!{U8x16}(input, bytes)))
        tweak  = aesXtsMultiplyTweak(tweak)
        offset += 1
    }

    return tweak
}

#[Swag.NoInline]
private func aesXtsCryptBlocksWideHardware!{Decrypt: bool, Carryless: bool}(aes: *Aes, tweak: *[AesXtsTweakSize] u8, input: [..] const u8, output: [..] u8, blockCount: u64)
{
    let wideBlocks = blockCount & ~7_u64
    let schedule   = aes.hardwareRoundKeyWords()
    let rounds     = cast(u32, schedule.count / 4) - 1
    var tweaks     = aesXtsPrepareTweakPair(tweak)
    defer Crypto.secureClear(tweaks)
    if wideBlocks >= 432
    {
        aesXtsCryptPairsWithWideRoundKeys!{Decrypt, Carryless}(schedule, rounds, ref tweaks, input, output, wideBlocks)
    }
    else
    {
        aesXtsCryptPairsHardware!{Decrypt, false, Carryless}(schedule, rounds, ref tweaks, input, output, wideBlocks)
    }

    if wideBlocks == blockCount
    {
        Slice.storeAt(deref tweak, 0, Slice.loadAt!{U8x16}(tweaks))
    }
    else
    {
        let offset = wideBlocks * AesBlockSize
        let last   = aesXtsCryptBlocksHardware!{Decrypt}(aes, Slice.loadAt!{U8x16}(tweaks), input[offset until], output[offset until], blockCount - wideBlocks)
        Slice.storeAt(deref tweak, 0, last)
    }
}

#[Swag.Inline]
private func aesXtsDispatchHardware!{Decrypt: bool}(aes: *Aes, tweak: *[AesXtsTweakSize] u8, input: [..] const u8, output: [..] u8, blockCount: u64)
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

    let initial = Slice.loadAt!{U8x16}(deref tweak)
    let next    = aesXtsCryptBlocksHardware!{Decrypt}(aes, initial, input, output, blockCount)
    Slice.storeAt(deref tweak, 0, next)
}

private func aesXtsCryptBlock(aes: *Aes, tweak, input: U8x16, decrypt: bool)->U8x16
{
    if aes.usesHardwareRounds()
    {
        return decrypt ? aesXtsCryptBlockHardware!{true}(aes, tweak, input) : aesXtsCryptBlockHardware!{false}(aes, tweak, input)
    }

    let whitened = input ^ tweak
    return (decrypt ? aes.decryptBlockSoftware(whitened) : aes.encryptBlockSoftware(whitened)) ^ tweak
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
    var dataAes  = try Aes.create(key[until keySize])
    var tweakAes = try Aes.create(key[keySize to])

    var tweak: [AesXtsTweakSize] u8
    defer Crypto.secureClear(tweak)
    try tweakAes.encryptBlock(dataUnitNumber, tweak)
    let fullBlocks     = input.count / AesBlockSize
    let remainder      = input.count % AesBlockSize
    let ordinaryBlocks = fullBlocks - cast(u64, remainder != 0)
    if dataAes.usesHardwareRounds()
    {
        if decrypt
        {
            dataAes.prepareHardwareDecryption()
            aesXtsDispatchHardware!{true}(ref dataAes, ref tweak, input, output, ordinaryBlocks)
        }
        else
        {
            aesXtsDispatchHardware!{false}(ref dataAes, ref tweak, input, output, ordinaryBlocks)
        }
    }
    else
    {
        var whitening = Slice.loadAt!{U8x16}(tweak)
        for block in ordinaryBlocks
        {
            let offset = block * AesBlockSize
            Slice.storeAt(output, offset, aesXtsCryptBlock(ref dataAes, whitening, Slice.loadAt!{U8x16}(input, offset), decrypt))
            whitening = aesXtsMultiplyTweak(whitening)
        }

        Slice.storeAt(tweak, 0, whitening)
    }

    if remainder
    {
        // The partial block completes itself with the end of the last full result, which it
        // replaces. Decryption takes the two last tweaks in the opposite order.
        let current = Slice.loadAt!{U8x16}(tweak)
        let next    = aesXtsMultiplyTweak(current)
        let first   = decrypt ? next : current
        let last    = decrypt ? current : next

        let fullOffset    = ordinaryBlocks * AesBlockSize
        let partialOffset = fullOffset + AesBlockSize
        var intermediate: [AesBlockSize] u8
        defer Crypto.secureClear(intermediate)
        Slice.storeAt(intermediate, 0, aesXtsCryptBlock(ref dataAes, first, Slice.loadAt!{U8x16}(input, fullOffset), decrypt))
        var stolen = intermediate
        defer Crypto.secureClear(stolen)
        Slice.copy(stolen[until remainder], input[partialOffset until])
        Slice.copy(output[partialOffset until], intermediate[until remainder])
        Slice.storeAt(output, fullOffset, aesXtsCryptBlock(ref dataAes, last, Slice.loadAt!{U8x16}(stolen), decrypt))
    }
}
