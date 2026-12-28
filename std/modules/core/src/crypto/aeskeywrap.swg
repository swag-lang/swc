#global public
#global namespace Crypto
#global #[Swag.StrictSafety, Swag.NeverLocks]
#global #[Swag.Safety(.Overflow, false)]

using Math.Simd

// AES-KW and AES-KWP integrity check size in bytes.
public const AesKeyWrapIntegritySize = 8_u64

private const AesKeyWrapIv: [AesKeyWrapIntegritySize] u8 = [
    0xA6, 0xA6, 0xA6, 0xA6, 0xA6, 0xA6, 0xA6, 0xA6]

private const AesKeyWrapPaddedIvPrefix: [4] u8 = [0xA6, 0x59, 0x59, 0xA6]
private const AesKeyUnwrapLocalSize = 64

#[Swag.NoInline]
private func aesKeyUnwrapFixedRoundsHardware!{Rounds: u32}(aes: *Aes, a: *[AesKeyWrapIntegritySize] u8, data: [..] u8)
{
    const LowWord:  U64x2 = [Swag.U64.Max, 0]
    const HighWord: U64x2 = [0, Swag.U64.Max]
    let blockCount = data.count / 8
    var packed     = Swag.vecSplat(Slice.loadAt!{u64}(deref a)) & LowWord
    var step       = blockCount * 6
    for _ in 6
    {
        for block in blockCount
        {
            let index     = blockCount - 1 - block
            let counter   = Swag.vecSplat(Swag.byteSwap(step)) & LowWord
            let encrypted = Swag.vecSplat(Slice.loadAt!{u64}(data, index * 8)) & HighWord
            let block     = (packed & LowWord) ^ counter ^ encrypted
            var state     = cast #bit (U8x16, block) ^ aes.roundKey(Rounds)
            for round in 1 until Rounds
            {
                state = Swag.vecAesDecryptRound(state, aes.roundKey(Rounds - round))
            }

            packed = cast #bit (U64x2, Swag.vecAesDecryptLastRound(state, aes.roundKey(0)))
            Slice.storeAt(data, index * 8, packed[1])
            step -= 1
        }
    }

    Slice.storeAt(deref a, 0, packed[0])
}

private func aesKeyUnwrapLargeHardware(aes: *Aes, a: *[AesKeyWrapIntegritySize] u8, data: [..] u8)
{
    aes.prepareHardwareDecryption()
    switch aes.hardwareRoundCount()
    {
    case 10: aesKeyUnwrapFixedRoundsHardware!{10}(aes, a, data)
    case 12: aesKeyUnwrapFixedRoundsHardware!{12}(aes, a, data)
    default: aesKeyUnwrapFixedRoundsHardware!{14}(aes, a, data)
    }
}

private func aesKeyWrapRoundsHardware!{Decrypt: bool}(aes: *Aes, a: *[AesKeyWrapIntegritySize] u8, data: [..] u8)
{
    #static if Decrypt
    {
        aes.prepareHardwareDecryption()
    }

    let blockCount = data.count / 8
    var chain      = Slice.loadAt!{u64}(deref a)
    var packed, counter: U64x2
    packed[0] = chain
    var step = Decrypt ? blockCount * 6 : 1_u64
    for _ in 6
    {
        for block in blockCount
        {
            let index = Decrypt ? blockCount - 1 - block : block
            let mask  = Swag.byteSwap(step)
            #static if Decrypt
            {
                counter[0] = mask
                packed[1]  = Slice.loadAt!{u64}(data, index * 8)
                let block = cast #bit (U8x16, packed ^ counter)
                packed = cast #bit (U64x2, aes.decryptBlockHardware!{true}(block))
                Slice.storeAt(data, index * 8, packed[1])
            }
            else
            {
                var input: U64x2
                input[0] = chain
                input[1] = Slice.loadAt!{u64}(data, index * 8)
                let block  = cast #bit (U8x16, input)
                let result = cast #bit (U64x2, aes.encryptBlockHardware(block))
                chain = result[0] ^ mask
                Slice.storeAt(data, index * 8, result[1])
            }

            step = Decrypt ? step - 1 : step + 1
        }
    }

    #static if Decrypt
    {
        Slice.storeAt(deref a, 0, packed[0])
        Crypto.secureClear(ref packed)
    }
    else
    {
        Slice.storeAt(deref a, 0, chain)
        Crypto.secureClear(ref chain)
    }
}

private func aesKeyWrapWrapCore(aes: *Aes, initialA: [AesKeyWrapIntegritySize] u8, output: [..] u8) fail
{
    let blockCount = (output.count - AesKeyWrapIntegritySize) / 8
    var a = initialA
    Slice.copy(output[until 8], a)
    if aes.usesHardwareRounds()
    {
        aesKeyWrapRoundsHardware!{false}(aes, ref a, output[8 until])
        Slice.copy(output[until 8], a)
        Crypto.secureClear(a)
        return
    }

    var round = 0_u64
    while round < 6
    {
        var index = 0_u64
        while index < blockCount
        {
            var block:     [16] u8
            var encrypted: [16] u8
            Slice.copy(block[until 8], a)
            Slice.copy(block[8 until 16], output[8 + index * 8 until 8 + index * 8 + 8])
            try aes.encryptBlock(block, encrypted)
            let roundNumber = blockCount * round + index + 1
            Math.writeBigEndian!{u64}(block, 0, roundNumber)
            for byte in 8
            {
                a[byte] = encrypted[byte] ^ block[byte]
            }

            Slice.copy(output[8 + index * 8 until 8 + index * 8 + 8], encrypted[8 until 16])
            Crypto.secureClear(block)
            Crypto.secureClear(encrypted)
            index += 1
        }

        round += 1
    }

    Slice.copy(output[until 8], a)
    Crypto.secureClear(a)
}

private func aesKeyWrapUnwrapCore(aes: *Aes, input: [..] const u8, a: *[AesKeyWrapIntegritySize] u8, output: [..] u8) fail
{
    let blockCount = output.count / 8
    Slice.copy(deref a, input[until 8])
    Slice.copy(output, input[8 until])
    if aes.usesHardwareRounds()
    {
        #static if not #safety(Swag.SafetyWhat.ValueBorrow)
        {
            if output.count >= 64
            {
                aesKeyUnwrapLargeHardware(aes, a, output)
                return
            }
        }

        aesKeyWrapRoundsHardware!{true}(aes, a, output)
        return
    }

    var round = 6_u64
    while round > 0
    {
        round -= 1
        var index = blockCount
        while index > 0
        {
            index -= 1
            var block:     [16] u8
            var decrypted: [16] u8
            let roundNumber = blockCount * round + index + 1
            for byte in 8
            {
                block[byte] = (deref a)[byte]
            }

            Math.writeBigEndian!{u64}(block, 0, roundNumber)
            for byte in 8
            {
                block[byte] ^= (deref a)[byte]
            }

            Slice.copy(block[8 until 16], output[index * 8 until index * 8 + 8])
            try aes.decryptBlock(block, decrypted)
            Slice.copy(deref a, decrypted[until 8])
            Slice.copy(output[index * 8 until index * 8 + 8], decrypted[8 until 16])
            Crypto.secureClear(block)
            Crypto.secureClear(decrypted)
        }
    }
}

// Wraps key material with AES-KW (RFC 3394).
//
// `wrappingKey` must be a 16, 24, or 32-byte AES key. `keyData` must contain at least two
// 64-bit blocks, and `wrapped` must be exactly eight bytes longer. The output is authenticated
// by the standard 64-bit integrity value; input and output must be disjoint.
func aesKeyWrap(wrappingKey, keyData: [..] const u8, wrapped: [..] u8) fail
{
    if keyData.count < 16 or
       keyData.count % 8 or
       keyData.count > Swag.U64.Max - AesKeyWrapIntegritySize or
       wrapped.count != keyData.count + AesKeyWrapIntegritySize
    {
        fail Errors.BadParameterError{"AES-KW needs at least 16 bytes of 64-bit aligned key data and an output eight bytes longer"}
    }

    var aes = try Aes.create(wrappingKey)
    defer aes.clear()
    Slice.copy(wrapped[AesKeyWrapIntegritySize until], keyData)
    try aesKeyWrapWrapCore(ref aes, AesKeyWrapIv, wrapped)
}

// Unwraps key material with AES-KW (RFC 3394), failing on an invalid integrity value.
//
// `wrapped` must contain at least 24 bytes and be 64-bit aligned. `keyData` must be exactly
// eight bytes shorter; it is left untouched when integrity verification fails.
func aesKeyUnwrap(wrappingKey, wrapped: [..] const u8, keyData: [..] u8) fail
{
    if wrapped.count < 24 or wrapped.count % 8 or keyData.count != wrapped.count - 8
    {
        fail Errors.BadParameterError{"AES-KW needs at least 24 bytes of wrapped data and an output eight bytes shorter"}
    }

    var aes = try Aes.create(wrappingKey)
    defer aes.clear()
    var local:      [AesKeyUnwrapLocalSize] u8
    var allocation: Array!{u8}
    var temporary:  [..] u8
    if keyData.count <= local.count
    {
        temporary = local[until keyData.count]
    }
    else
    {
        allocation.resize(keyData.count)
        temporary = allocation.toSlice()
    }

    defer Crypto.secureClear(temporary)
    var a: [AesKeyWrapIntegritySize] u8
    try aesKeyWrapUnwrapCore(ref aes, wrapped, ref a, temporary)
    let valid = Crypto.constantTimeEqual(a, AesKeyWrapIv)
    Crypto.secureClear(a)
    if not valid
    {
        fail Errors.BadParameterError{"AES-KW integrity check failed"}
    }

    Slice.copy(keyData, temporary)
}

// Wraps 1 to 2^32-1 bytes with AES-KWP (RFC 5649), adding zero padding and an encoded length.
//
// `wrapped` must have the RFC 5649 output length: 16 bytes for key data up to eight bytes,
// otherwise the next multiple of eight bytes plus the eight-byte integrity value. Input and
// output must be disjoint.
func aesKeyWrapWithPadding(wrappingKey, keyData: [..] const u8, wrapped: [..] u8) fail
{
    if keyData.count == 0 or keyData.count > Swag.U32.Max
    {
        fail Errors.BadParameterError{"AES-KWP key data must contain between 1 and 2^32-1 bytes"}
    }

    let paddedLength  = (keyData.count + 7) & ~7_u64
    let wrappedLength = Math.max(16, paddedLength + 8)
    if wrapped.count != wrappedLength
    {
        fail Errors.BadParameterError{"AES-KWP output has the wrong length"}
    }

    var aes = try Aes.create(wrappingKey)
    defer aes.clear()
    var initialA: [AesKeyWrapIntegritySize] u8
    Slice.copy(initialA[until 4], AesKeyWrapPaddedIvPrefix)
    Math.writeBigEndian!{u32}(initialA, 4, cast(u32, keyData.count))

    if paddedLength == 8
    {
        var block: [16] u8
        Slice.copy(block[until 8], initialA)
        defer Crypto.secureClear(block)
        Slice.copy(block[8 until 8 + keyData.count], keyData)
        try aes.encryptBlock(block, wrapped)
    }
    else
    {
        let data = wrapped[AesKeyWrapIntegritySize until]
        Slice.copy(data[until keyData.count], keyData)
        Slice.clear(data[keyData.count until])
        try aesKeyWrapWrapCore(ref aes, initialA, wrapped)
    }

    Crypto.secureClear(initialA)
}

// Unwraps AES-KWP data, checking the encoded length and every padding byte before writing output.
//
// `keyData` needs capacity for at least `wrapped.count - 8` bytes. Returns the actual key-data
// length and leaves the destination untouched if the integrity value, length, or padding is invalid.
func aesKeyUnwrapWithPadding(wrappingKey, wrapped: [..] const u8, keyData: [..] u8)->u64 fail
{
    if wrapped.count < 16 or wrapped.count % 8 or keyData.count < wrapped.count - 8
    {
        fail Errors.BadParameterError{"AES-KWP needs at least 16 bytes of wrapped data and sufficient output capacity"}
    }

    var aes = try Aes.create(wrappingKey)
    defer aes.clear()
    let paddedLength = wrapped.count - 8
    var local:      [AesKeyUnwrapLocalSize] u8
    var allocation: Array!{u8}
    var temporary:  [..] u8
    if paddedLength <= local.count
    {
        temporary = local[until paddedLength]
    }
    else
    {
        allocation.resize(paddedLength)
        temporary = allocation.toSlice()
    }

    defer Crypto.secureClear(temporary)
    var a: [AesKeyWrapIntegritySize] u8
    if wrapped.count == 16
    {
        var block: [16] u8
        try aes.decryptBlock(wrapped, block)
        Slice.copy(a, block[until 8])
        Slice.copy(temporary[until 8], block[8 until 16])
        Crypto.secureClear(block)
    }
    else
    {
        try aesKeyWrapUnwrapCore(ref aes, wrapped, ref a, temporary)
    }

    var invalid = 0_u8
    for index in 4
    {
        invalid |= a[index] ^ AesKeyWrapPaddedIvPrefix[index]
    }

    let messageLength = Math.readBigEndian!{u32}(a, 4)
    let validLength   = messageLength > paddedLength - 8 and messageLength <= paddedLength
    if not validLength
    {
        invalid |= 1
    }

    let safeLength   = Math.min(cast(u64, messageLength), paddedLength)
    var paddingIndex = safeLength
    while paddingIndex < paddedLength
    {
        invalid      |= temporary[paddingIndex]
        paddingIndex += 1
    }

    Crypto.secureClear(a)
    if invalid
    {
        fail Errors.BadParameterError{"AES-KWP integrity, length, or padding check failed"}
    }

    Slice.copy(keyData[until messageLength], temporary[until messageLength])
    return messageLength
}
