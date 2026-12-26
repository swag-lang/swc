#global public
#global namespace Crypto
#global #[Swag.StrictSafety, Swag.NeverLocks]
#global #[Swag.Safety(.Overflow, false)]

using Core.Math, Math.Simd

// AES block size in bytes.
public const AesBlockSize = 16

// Maximum AES key size in bytes.
public const AesMaxKeySize = 32

// Performs AES-128, AES-192, or AES-256 block operations with a key schedule that is cleared on drop.
//
// Software substitution follows a fixed operation path and avoids secret-dependent memory accesses.
// AES supplies no mode, padding, or message authentication; use a separately reviewed construction for complete messages.
#[Swag.NoCopy, Swag.Opaque]
public struct Aes
{
    roundKeys:   [60] u32
    rounds:      u32
    ready:       bool
    useHardware: bool
}

private const AesSoftwareShiftRows = cast(U8x16, [0_u8, 5, 10, 15, 4, 9, 14, 3, 8, 13, 2, 7, 12, 1, 6, 11])

// Doubles a big-endian block with the CMAC and SIV reduction polynomial.
#[Swag.NoInline]
internal func aesDoubleBigEndianBlock(value: *[AesBlockSize] u8)
{
    let high      = Math.readBigEndian!{u64}(deref value, 0)
    let low       = Math.readBigEndian!{u64}(deref value, 8)
    let reduction = 0x87_u64 & (0_u64 - (high >> 63))
    Math.writeBigEndian(deref value, 0, (high << 1) | (low >> 63))
    Math.writeBigEndian(deref value, 8, (low << 1) ^ reduction)
}

#[Swag.Inline]
internal func aesRoundKeyPair!{LastScheduleKey: bool}(schedule: [..] const u32, round: u32)->#simd [8] u32
{
    alias KeyPair = #simd [8] u32
    #static if LastScheduleKey
    {
        const Broadcast: KeyPair = [4, 5, 6, 7, 4, 5, 6, 7]
        let keys = Slice.loadAt!{KeyPair}(schedule, (round - 1) * 4)
        return Swag.vecShuffle(keys, Broadcast)
    }
    else
    {
        const Broadcast: KeyPair = [0, 1, 2, 3, 0, 1, 2, 3]
        let keys = Slice.loadAt!{KeyPair}(schedule, round * 4)
        return Swag.vecShuffle(keys, Broadcast)
    }
}

#[Swag.Inline]
private func aesDouble(value: u8)->u8
{
    let highMask = cast(u8, 0_u8 - (value >> 7))
    return cast(u8, (value << 1) ^ (0x1B_u8 & highMask))
}

#[Swag.Inline]
private func aesNibbleMap(value, lowTable, highTable: U8x16)->U8x16
{
    return shuffle(lowTable, value & 0x0F_u8) ^ shuffle(highTable, value >> 4)
}

#[Swag.Inline]
private func aesTowerEncode(value: U8x16)->U8x16
{
    // The subfield uses t^4 + t + 1. Its generator is 0x5C and z is 0x12 in AES coordinates.
    const Low  = cast(U8x16, [0x00, 0x01, 0x2B, 0x2A, 0x43, 0x42, 0x68, 0x69, 0x49, 0x48, 0x62, 0x63, 0x0A, 0x0B, 0x21, 0x20])
    const High = cast(U8x16, [0x00, 0x3B, 0xD6, 0xED, 0x33, 0x08, 0xE5, 0xDE, 0xE1, 0xDA, 0x37, 0x0C, 0xD2, 0xE9, 0x04, 0x3F])
    return aesNibbleMap(value, Low, High)
}

#[Swag.Inline]
private func aesTowerDecode(value: U8x16)->U8x16
{
    const Low  = cast(U8x16, [0x00, 0x01, 0x5C, 0x5D, 0xE0, 0xE1, 0xBC, 0xBD, 0x50, 0x51, 0x0C, 0x0D, 0xB0, 0xB1, 0xEC, 0xED])
    const High = cast(U8x16, [0x00, 0x12, 0x0F, 0x1D, 0x59, 0x4B, 0x56, 0x44, 0xD7, 0xC5, 0xD8, 0xCA, 0x8E, 0x9C, 0x81, 0x93])
    return aesNibbleMap(value, Low, High)
}

#[Swag.Inline]
private func aesTowerDouble(value: U8x16)->U8x16
{
    const Low  = cast(U8x16, [0x00, 0x2B, 0x45, 0x6E, 0x8A, 0xA1, 0xCF, 0xE4, 0x37, 0x1C, 0x72, 0x59, 0xBD, 0x96, 0xF8, 0xD3])
    const High = cast(U8x16, [0x00, 0x95, 0x1A, 0x8F, 0x27, 0xB2, 0x3D, 0xA8, 0x4E, 0xDB, 0x54, 0xC1, 0x69, 0xFC, 0x73, 0xE6])
    return aesNibbleMap(value, Low, High)
}

#[Swag.Inline]
private func aesGf16PowerIndex(leftLog, rightLog: U8x16)->U8x16
{
    // Reduce exponents modulo 15 by folding the high nibble. Zero has log 0xC0,
    // and the high bit survives addition with any other log and the fold.
    let sum = leftLog + rightLog
    return sum + (sum >> 4)
}

#[Swag.Inline]
private func aesInvertTower(value: U8x16)->U8x16
{
    const Logs           = cast(U8x16, [0xC0, 0x00, 0x01, 0x04, 0x02, 0x08, 0x05, 0x0A, 0x03, 0x0E, 0x09, 0x07, 0x06, 0x0D, 0x0B, 0x0C])
    const Powers         = cast(U8x16, [0x01, 0x02, 0x04, 0x08, 0x03, 0x06, 0x0C, 0x0B, 0x05, 0x0A, 0x07, 0x0E, 0x0F, 0x0D, 0x09, 0x01])
    const HighPowers     = cast(U8x16, [0x10, 0x20, 0x40, 0x80, 0x30, 0x60, 0xC0, 0xB0, 0x50, 0xA0, 0x70, 0xE0, 0xF0, 0xD0, 0x90, 0x10])
    const ReciprocalLogs = cast(U8x16, [0xC0, 0x00, 0x0E, 0x0B, 0x0D, 0x07, 0x0A, 0x05, 0x0C, 0x01, 0x06, 0x08, 0x09, 0x02, 0x04, 0x03])
    const ScaledSquare   = cast(U8x16, [0x00, 0x0B, 0x0A, 0x01, 0x0E, 0x05, 0x04, 0x0F, 0x0D, 0x06, 0x07, 0x0C, 0x03, 0x08, 0x09, 0x02])

    // In the tower basis a*z + b, z^2 + z is the subfield element 0x0B.
    // The norm is b*(a+b) + 0x0B*a^2. The conjugate has coefficients a and a+b.
    let a              = value >> 4
    let b              = value & 0x0F_u8
    let complementLog  = shuffle(Logs, a ^ b)
    let normProduct    = shuffle(Powers, aesGf16PowerIndex(shuffle(Logs, b), complementLog))
    let norm           = normProduct ^ shuffle(ScaledSquare, a)
    let inverseNormLog = shuffle(ReciprocalLogs, norm)
    let high           = shuffle(HighPowers, aesGf16PowerIndex(shuffle(Logs, a), inverseNormLog))
    let low            = shuffle(Powers, aesGf16PowerIndex(complementLog, inverseNormLog))
    return high | low
}

#[Swag.Inline]
private func aesSubstitute(value: U8x16)->U8x16
{
    const DecodeAffineLow  = cast(U8x16, [0x00, 0x1F, 0xB2, 0xAD, 0xAB, 0xB4, 0x19, 0x06, 0x36, 0x29, 0x84, 0x9B, 0x9D, 0x82, 0x2F, 0x30])
    const DecodeAffineHigh = cast(U8x16, [0x00, 0xCF, 0xA5, 0x6A, 0xD1, 0x1E, 0x74, 0xBB, 0xE4, 0x2B, 0x41, 0x8E, 0x35, 0xFA, 0x90, 0x5F])
    let tower = aesTowerEncode(value)
    return aesNibbleMap(aesInvertTower(tower), DecodeAffineLow, DecodeAffineHigh) ^ 0x63_u8
}

#[Swag.Inline]
private func aesTowerSubstitute(value: U8x16)->U8x16
{
    const Low  = cast(U8x16, [0xCF, 0xD4, 0xE8, 0xF3, 0x9B, 0x80, 0xBC, 0xA7, 0x4A, 0x51, 0x6D, 0x76, 0x1E, 0x05, 0x39, 0x22])
    const High = cast(U8x16, [0x00, 0xF2, 0x75, 0x87, 0xE8, 0x1A, 0x9D, 0x6F, 0x47, 0xB5, 0x32, 0xC0, 0xAF, 0x5D, 0xDA, 0x28])
    return aesNibbleMap(aesInvertTower(value), Low, High)
}

#[Swag.Inline]
private func aesTowerInverseSubstitute(value: U8x16)->U8x16
{
    const Low  = cast(U8x16, [0x42, 0x13, 0x7A, 0x2B, 0x5C, 0x0D, 0x64, 0x35, 0xC7, 0x96, 0xFF, 0xAE, 0xD9, 0x88, 0xE1, 0xB0])
    const High = cast(U8x16, [0x00, 0xED, 0x75, 0x98, 0xF7, 0x1A, 0x82, 0x6F, 0x47, 0xAA, 0x32, 0xDF, 0xB0, 0x5D, 0xC5, 0x28])
    return aesInvertTower(aesNibbleMap(value, Low, High))
}

#[Swag.Inline]
private func aesSubWord(value: u32)->u32
{
    let columns = cast #bit (U8x16, splat(value))
    return cast #bit (U32x4, aesSubstitute(columns))[0]
}

#[Swag.Inline]
private func aesAdvanceHardwareKey(current, substituted: U8x16)->U8x16
{
    const Zero = Swag.vecSplat(0_u8)
    let pairs = current ^ align(Zero, current, 12)
    return pairs ^ align(Zero, pairs, 8) ^ substituted
}

public impl Aes
{
    // Creates an AES cipher from a 16, 24, or 32-byte key.
    func create(key: [..] const u8)->Aes fail
    {
        var result: #returntype
        try result.reset(key)
        return result
    }

    // Replaces the key schedule with AES-128, AES-192, or AES-256 key material.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the key length is not 16, 24, or 32 bytes.
    mtd reset(key: [..] const u8) fail
    {
        if key.count != 16 and key.count != 24 and key.count != 32
        {
            fail Errors.BadParameterError{"AES key must contain 16, 24, or 32 bytes"}
        }

        let keyWords    = key.count / 4
        let rounds      = cast(u32, keyWords + 6)
        let useHardware = Swag.hasCpuFeature(.Aes)
        if useHardware
        {
            .expandHardwareKey(key)

            // Expansion replaces the active schedule before the old suffix is cleared.
            let scheduleWords = 4 * (rounds + 1)
            if scheduleWords < .roundKeys.count
            {
                Crypto.secureClear(.roundKeys[scheduleWords until])
            }

            .rounds      = rounds
            .ready       = true
            .useHardware = true
            return
        }

        var expanded: [60] u32
        Slice.copy(Slice.asMutableBytes(expanded)[until key.count], key)
        #static if BIG_ENDIAN
        {
            for index in keyWords
            {
                expanded[index] = Swag.byteSwap(expanded[index])
            }
        }

        let wordCount     = 4 * (rounds + 1)
        var roundConstant = 1_u8
        var column        = 0_u64
        var previousWord  = expanded[keyWords - 1]
        for index in keyWords until wordCount
        {
            var temp = previousWord
            if column == 0
            {
                temp = aesSubWord(Swag.ror(temp, 8_u8)) ^ roundConstant
                roundConstant = aesDouble(roundConstant)
            }
            else if keyWords > 6 and column == 4
            {
                temp = aesSubWord(temp)
            }

            previousWord    = expanded[index - keyWords] ^ temp
            expanded[index] = previousWord
            column          += 1
            if column == keyWords
            {
                column = 0
            }
        }

        .clear()
        #static if BIG_ENDIAN
        {
            for index in wordCount
            {
                expanded[index] = Swag.byteSwap(expanded[index])
            }
        }

        // Software rounds stay in the tower basis, including AddRoundKey and MixColumns.
        let source = Slice.asBytes(expanded)
        let output = Slice.asMutableBytes(.roundKeys)
        for round in rounds + 1
        {
            let offset = round * AesBlockSize
            Slice.storeAt(output, offset, aesTowerEncode(Slice.loadAt!{U8x16}(source, offset)))
        }

        .rounds = rounds
        .ready  = true
        Crypto.secureClear(expanded)
    }

    // Encrypts exactly one 16-byte block. Source and destination may be the same range.
    //
    // Fails with [[Core.Errors.BadParameterError]] when no key is initialized or either slice is not 16 bytes.
    mtd const encryptBlock(source: [..] const u8, destination: [..] u8) fail
    {
        try .validateBlockRanges(source, destination)
        let block = Slice.loadAt!{U8x16}(source)
        Slice.storeAt(destination, 0, .useHardware ? .encryptBlockHardware(block) : .encryptBlockSoftware(block))
    }

    // Decrypts exactly one 16-byte block. Source and destination may be the same range.
    //
    // Fails with [[Core.Errors.BadParameterError]] when no key is initialized or either slice is not 16 bytes.
    mtd decryptBlock(source: [..] const u8, destination: [..] u8) fail
    {
        try .validateBlockRanges(source, destination)
        let block = Slice.loadAt!{U8x16}(source)
        Slice.storeAt(destination, 0, .useHardware ? .decryptBlockHardware!{false}(block) : .decryptBlockSoftware(block))
    }

    // Clears the expanded key schedule.
    mtd clear()
    {
        Crypto.secureClear(.roundKeys)
        .rounds      = 0
        .ready       = false
        .useHardware = false
    }

    private mtd const validateBlockRanges(source: [..] const u8, destination: [..] u8) fail
    {
        if not .ready
        {
            fail Errors.BadParameterError{"AES needs an initialized key"}
        }

        if source.count != AesBlockSize or destination.count != AesBlockSize
        {
            fail Errors.BadParameterError{"AES block operations need exactly 16 input and output bytes"}
        }
    }

    #[Swag.NoInline]
    private mtd expandHardwareKey(key: [..] const u8)
    {
        const RoundConstants: [10] u32 = [1, 2, 4, 8, 0x10, 0x20, 0x40, 0x80, 0x1B, 0x36]
        const Zero        = Swag.vecSplat(0_u8)
        const RotatedWord = cast(U8x16, [13_u8, 14, 15, 12, 13, 14, 15, 12, 13, 14, 15, 12, 13, 14, 15, 12])
        const LastWord    = cast(U8x16, [12_u8, 13, 14, 15, 12, 13, 14, 15, 12, 13, 14, 15, 12, 13, 14, 15])

        var left   = Slice.loadAt!{U8x16}(key)
        let output = Slice.asMutableBytes(.roundKeys)
        if key.count == 16
        {
            Slice.storeAt(output, 0, left)
            for round in 1 until 11
            {
                let roundConstant = cast #bit (U8x16, splat(RoundConstants[round - 1]))
                let substituted   = Swag.vecAesEncryptLastRound(shuffle(left, RotatedWord), roundConstant)
                left = aesAdvanceHardwareKey(left, substituted)
                Slice.storeAt(output, round * AesBlockSize, left)
            }

            return
        }

        if key.count == 24
        {
            const RotateLast192Word = cast(U8x16, [5_u8, 6, 7, 4, 5, 6, 7, 4, 5, 6, 7, 4, 5, 6, 7, 4])
            let tail = Slice.loadAt!{u64}(key, AesBlockSize)
            const LowerWord: U64x2 = [Swag.U64.Max, 0]
            var right = cast #bit (U8x16, Swag.vecSplat(tail) & LowerWord)
            Slice.storeAt(output, 0, left)
            Slice.storeAt(output, AesBlockSize, tail)

            // An AES-192 step emits six words. The last step needs only the first four.
            for group in 1 until 9
            {
                let roundConstant = cast #bit (U8x16, splat(RoundConstants[group - 1]))
                let substituted   = Swag.vecAesEncryptLastRound(shuffle(right, RotateLast192Word), roundConstant)
                left = aesAdvanceHardwareKey(left, substituted)
                let block = group * 24
                Slice.storeAt(output, block, left)
                if group == 8
                {
                    break
                }

                right ^= align(Zero, right, 12) ^ shuffle(left, LastWord)
                Slice.storeAt(output, block + AesBlockSize, cast #bit (U64x2, right)[0])
            }

            return
        }

        var right = Slice.loadAt!{U8x16}(key, AesBlockSize)
        Slice.storeAt(output, 0, left)
        Slice.storeAt(output, AesBlockSize, right)
        for pair in 1 until 8
        {
            let round         = pair * 2
            let roundConstant = cast #bit (U8x16, splat(RoundConstants[pair - 1]))
            let substituted   = Swag.vecAesEncryptLastRound(shuffle(right, RotatedWord), roundConstant)
            left = aesAdvanceHardwareKey(left, substituted)
            Slice.storeAt(output, round * AesBlockSize, left)
            if pair == 7
            {
                break
            }

            right = aesAdvanceHardwareKey(right, Swag.vecAesEncryptLastRound(shuffle(left, LastWord), Zero))
            Slice.storeAt(output, (round + 1) * AesBlockSize, right)
        }
    }

    #[Swag.Inline]
    internal mtd const roundKey(round: u32)->U8x16
    {
        return Slice.loadAt!{U8x16}(.roundKeys, round * 4)
    }

    #[Swag.Inline]
    internal mtd const hardwareRoundKeyWords()->[..] const u32
    {
        return .roundKeys[until 4 * (cast(u64, .rounds) + 1)]
    }

    #[Swag.Inline]
    internal mtd const encryptBlockHardware(value: U8x16)->U8x16
    {
        var state = value ^ .roundKey(0)
        for round in 1 until .rounds
        {
            state = Swag.vecAesEncryptRound(state, .roundKey(round))
        }

        return Swag.vecAesEncryptLastRound(state, .roundKey(.rounds))
    }

    #[Swag.NoInline]
    internal mtd const encryptCbcMacBlocksHardware(state: *[AesBlockSize] u8, data: [..] const u8)
    {
        var chained = Slice.loadAt!{U8x16}(deref state)
        for block in data.count / AesBlockSize
        {
            chained = .encryptBlockHardware(chained ^ Slice.loadAt!{U8x16}(data, block * AesBlockSize))
        }

        Slice.storeAt(deref state, 0, chained)
    }

    #[Swag.Inline]
    internal mtd const hardwareRoundCount() => .rounds

    #[Swag.Inline]
    internal mtd const usesHardwareRounds() => .useHardware

    // Converts the intermediate hardware round keys for use by the decryption rounds.
    internal mtd prepareHardwareDecryption()
    {
        let bytes = Slice.asMutableBytes(.roundKeys)
        for round in 1 until .rounds
        {
            Slice.storeAt(bytes, round * AesBlockSize, Swag.vecAesInverseMixColumns(.roundKey(round)))
        }
    }

    // The caller provides four complete blocks and has selected the hardware rounds.
    // Decryption uses a schedule prepared by prepareHardwareDecryption.
    #[Swag.Inline]
    internal mtd const xorFourHardware!{Xts: bool, Decrypt: bool}(first, second, third, fourth: U8x16, source: [..] const u8, destination: [..] u8)
    {
        #[Swag.Inline]
        func round(value, key: U8x16)->U8x16
        {
            #static if Decrypt
            {
                return Swag.vecAesDecryptRound(value, key)
            }
            else
            {
                return Swag.vecAesEncryptRound(value, key)
            }
        }

        #[Swag.Inline]
        func finalRound(value, key: U8x16)->U8x16
        {
            #static if Decrypt
            {
                return Swag.vecAesDecryptLastRound(value, key)
            }
            else
            {
                return Swag.vecAesEncryptLastRound(value, key)
            }
        }

        let initial     = .roundKey(Decrypt ? .rounds : 0)
        var firstState  = first ^ initial
        var secondState = second ^ initial
        var thirdState  = third ^ initial
        var fourthState = fourth ^ initial
        #static if Xts
        {
            firstState  ^= Slice.loadAt!{U8x16}(source)
            secondState ^= Slice.loadAt!{U8x16}(source, AesBlockSize)
            thirdState  ^= Slice.loadAt!{U8x16}(source, 2 * AesBlockSize)
            fourthState ^= Slice.loadAt!{U8x16}(source, 3 * AesBlockSize)
        }

        for index in 1 until .rounds
        {
            let key = .roundKey(Decrypt ? .rounds - index : index)
            firstState  = round(firstState, key)
            secondState = round(secondState, key)
            thirdState  = round(thirdState, key)
            fourthState = round(fourthState, key)
        }

        let final = .roundKey(Decrypt ? 0 : .rounds)
        #static if Xts
        {
            Slice.storeAt(destination, 0, finalRound(firstState, final) ^ first)
            Slice.storeAt(destination, AesBlockSize, finalRound(secondState, final) ^ second)
            Slice.storeAt(destination, 2 * AesBlockSize, finalRound(thirdState, final) ^ third)
            Slice.storeAt(destination, 3 * AesBlockSize, finalRound(fourthState, final) ^ fourth)
        }
        else
        {
            Slice.storeAt(destination, 0, finalRound(firstState, final) ^ Slice.loadAt!{U8x16}(source))
            Slice.storeAt(destination, AesBlockSize, finalRound(secondState, final) ^ Slice.loadAt!{U8x16}(source, AesBlockSize))
            Slice.storeAt(destination, 2 * AesBlockSize, finalRound(thirdState, final) ^ Slice.loadAt!{U8x16}(source, 2 * AesBlockSize))
            Slice.storeAt(destination, 3 * AesBlockSize, finalRound(fourthState, final) ^ Slice.loadAt!{U8x16}(source, 3 * AesBlockSize))
        }
    }

    // The caller provides a complete batch of independent counter blocks.
    #[Swag.Inline]
    internal mtd const xorEightCountersHardware(first, second, third, fourth, fifth, sixth, seventh, eighth: U8x16, source: [..] const u8, destination: [..] u8)
    {
        let initial      = .roundKey(0)
        var firstState   = first ^ initial
        var secondState  = second ^ initial
        var thirdState   = third ^ initial
        var fourthState  = fourth ^ initial
        var fifthState   = fifth ^ initial
        var sixthState   = sixth ^ initial
        var seventhState = seventh ^ initial
        var eighthState  = eighth ^ initial

        for index in 1 until .rounds
        {
            let key = .roundKey(index)
            firstState   = Swag.vecAesEncryptRound(firstState, key)
            secondState  = Swag.vecAesEncryptRound(secondState, key)
            thirdState   = Swag.vecAesEncryptRound(thirdState, key)
            fourthState  = Swag.vecAesEncryptRound(fourthState, key)
            fifthState   = Swag.vecAesEncryptRound(fifthState, key)
            sixthState   = Swag.vecAesEncryptRound(sixthState, key)
            seventhState = Swag.vecAesEncryptRound(seventhState, key)
            eighthState  = Swag.vecAesEncryptRound(eighthState, key)
        }

        let final = .roundKey(.rounds)
        Slice.storeAt(destination, 0, Swag.vecAesEncryptLastRound(firstState, final) ^ Slice.loadAt!{U8x16}(source))
        Slice.storeAt(destination, AesBlockSize, Swag.vecAesEncryptLastRound(secondState, final) ^ Slice.loadAt!{U8x16}(source, AesBlockSize))
        Slice.storeAt(destination, 2 * AesBlockSize, Swag.vecAesEncryptLastRound(thirdState, final) ^ Slice.loadAt!{U8x16}(source, 2 * AesBlockSize))
        Slice.storeAt(destination, 3 * AesBlockSize, Swag.vecAesEncryptLastRound(fourthState, final) ^ Slice.loadAt!{U8x16}(source, 3 * AesBlockSize))
        Slice.storeAt(destination, 4 * AesBlockSize, Swag.vecAesEncryptLastRound(fifthState, final) ^ Slice.loadAt!{U8x16}(source, 4 * AesBlockSize))
        Slice.storeAt(destination, 5 * AesBlockSize, Swag.vecAesEncryptLastRound(sixthState, final) ^ Slice.loadAt!{U8x16}(source, 5 * AesBlockSize))
        Slice.storeAt(destination, 6 * AesBlockSize, Swag.vecAesEncryptLastRound(seventhState, final) ^ Slice.loadAt!{U8x16}(source, 6 * AesBlockSize))
        Slice.storeAt(destination, 7 * AesBlockSize, Swag.vecAesEncryptLastRound(eighthState, final) ^ Slice.loadAt!{U8x16}(source, 7 * AesBlockSize))
    }

    #[Swag.Inline]
    private mtd const encryptSoftwareRound(state, key: U8x16)->U8x16
    {
        return .mixColumns(shuffle(aesTowerSubstitute(state), AesSoftwareShiftRows)) ^ key
    }

    #[Swag.Inline]
    private mtd const encryptLastSoftwareRound(state: U8x16)->U8x16
    {
        return aesTowerDecode(shuffle(aesTowerSubstitute(state), AesSoftwareShiftRows) ^ .roundKey(.rounds))
    }

    internal mtd const encryptBlockSoftware(value: U8x16)->U8x16
    {
        var state = [aesTowerEncode(value) ^ .roundKey(0)]
        defer Crypto.secureClear(state)
        for round in 1 until .rounds
        {
            state[0] = .encryptSoftwareRound(state[0], .roundKey(round))
        }

        return .encryptLastSoftwareRound(state[0])
    }

    internal mtd decryptBlockSoftware(value: U8x16)->U8x16
    {
        const ShiftRows = cast(U8x16, [0_u8, 13, 10, 7, 4, 1, 14, 11, 8, 5, 2, 15, 12, 9, 6, 3])
        var state = [aesTowerEncode(value) ^ .roundKey(.rounds)]
        defer Crypto.secureClear(state)
        for round in 1 until .rounds
        {
            let substituted = aesTowerInverseSubstitute(shuffle(state[0], ShiftRows))
            state[0] = .inverseMixColumns(substituted ^ .roundKey(.rounds - round))
        }

        return aesTowerDecode(aesTowerInverseSubstitute(shuffle(state[0], ShiftRows)) ^ .roundKey(0))
    }

    // Encrypts two complete counters with the software key schedule.
    #[Swag.Inline]
    internal mtd const xorTwoCountersSoftware(first, second: U8x16, source: [..] const u8, destination: [..] u8)
    {
        let initial = .roundKey(0)
        var state   = [aesTowerEncode(first) ^ initial, aesTowerEncode(second) ^ initial]
        defer Crypto.secureClear(state)
        for round in 1 until .rounds
        {
            let key = .roundKey(round)
            state[0] = .encryptSoftwareRound(state[0], key)
            state[1] = .encryptSoftwareRound(state[1], key)
        }

        Slice.storeAt(destination, 0, .encryptLastSoftwareRound(state[0]) ^ Slice.loadAt!{U8x16}(source))
        Slice.storeAt(destination, AesBlockSize, .encryptLastSoftwareRound(state[1]) ^ Slice.loadAt!{U8x16}(source, AesBlockSize))
    }

    #[Swag.Inline]
    internal mtd decryptBlockHardware!{Prepared: bool}(value: U8x16)->U8x16
    {
        var state = value ^ .roundKey(.rounds)
        for round in 1 until .rounds
        {
            let key = .roundKey(.rounds - round)
            state = Swag.vecAesDecryptRound(state, Prepared ? key : Swag.vecAesInverseMixColumns(key))
        }

        return Swag.vecAesDecryptLastRound(state, .roundKey(0))
    }

    #[Swag.Inline]
    private mtd const mixColumns(state: U8x16)->U8x16
    {
        const Adjacent = cast(U8x16, [1_u8, 2, 3, 0, 5, 6, 7, 4, 9, 10, 11, 8, 13, 14, 15, 12])
        const Opposite = cast(U8x16, [2_u8, 3, 0, 1, 6, 7, 4, 5, 10, 11, 8, 9, 14, 15, 12, 13])
        let difference = state ^ shuffle(state, Adjacent)
        let sum        = difference ^ shuffle(difference, Opposite)
        return state ^ sum ^ aesTowerDouble(difference)
    }

    #[Swag.Inline]
    private mtd inverseMixColumns(state: U8x16)->U8x16
    {
        const Opposite = cast(U8x16, [2_u8, 3, 0, 1, 6, 7, 4, 5, 10, 11, 8, 9, 14, 15, 12, 13])
        let correction = aesTowerDouble(aesTowerDouble(state ^ shuffle(state, Opposite)))
        return .mixColumns(state ^ correction)
    }

    // Clears the expanded key schedule when this value leaves scope.
    mtd opDrop()
    {
        .clear()
    }
}
