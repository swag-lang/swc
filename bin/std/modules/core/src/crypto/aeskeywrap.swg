#global public
#global namespace Crypto
#global #[Swag.Safety(.Overflow, false)]

using Math.Simd

// AES-KW and AES-KWP integrity check size in bytes.
public const AesKeyWrapIntegritySize = 8_u64

private const AesKeyWrapIv: [AesKeyWrapIntegritySize] u8 = [
    0xA6, 0xA6, 0xA6, 0xA6, 0xA6, 0xA6, 0xA6, 0xA6]

private const AesKeyWrapPaddedIvPrefix: [4] u8 = [0xA6, 0x59, 0x59, 0xA6]
private const AesKeyUnwrapLocalSize = 64

private func aesKeyWrapWriteRound(value: u64, destination: [*] u8)
{
    for index in 8
    {
        destination[index] = cast(u8, (value >> cast(u32, (7 - index) * 8)) & 0xFF)
    }
}

private func aesKeyWrapWriteLength(value: u32, destination: [*] u8)
{
    for index in 4
    {
        destination[index] = Math.byteAt(value, 3 - index)
    }
}

private func aesKeyWrapReadLength(source: [*] const u8)->u32
{
    var value = 0_u32
    for index in 4
    {
        value = (value << 8) | cast(u32, source[index])
    }

    return value
}

#[Swag.NoInline]
private func aesKeyUnwrapFixedRoundsHardware!{Rounds: u32}(aes: *Aes, a: *[AesKeyWrapIntegritySize] u8, data: [..] u8)
{
    const LowWord:  U64x2 = [Swag.U64.Max, 0]
    const HighWord: U64x2 = [0, Swag.U64.Max]
    let words      = cast([*] u64, data.buffer)
    let blockCount = data.count / 8
    let saved      = cast(*u64, a)
    var packed     = Swag.vecSplat(deref saved) & LowWord
    var step       = blockCount * 6
    for 6
    {
        for block in blockCount
        {
            let index     = blockCount - 1 - block
            let counter   = Swag.vecSplat(Swag.byteSwap(step)) & LowWord
            let encrypted = Swag.vecSplat(words[index]) & HighWord
            let block     = (packed & LowWord) ^ counter ^ encrypted
            var state     = cast #bit (U8x16, block) ^ (deref aes).roundKey(Rounds)
            for round in 1 until Rounds
            {
                state = Swag.vecAesDecryptRound(state, (deref aes).roundKey(Rounds - round))
            }

            packed       = cast #bit (U64x2, Swag.vecAesDecryptLastRound(state, (deref aes).roundKey(0)))
            words[index] = packed[1]
            step         -= 1
        }
    }

    deref saved = packed[0]
}

private func aesKeyUnwrapLargeHardware(aes: *Aes, a: *[AesKeyWrapIntegritySize] u8, data: [..] u8)
{
    (deref aes).prepareHardwareDecryption()
    switch (deref aes).hardwareRoundCount()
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
        (deref aes).prepareHardwareDecryption()
    }

    let words      = cast([*] u64, data.buffer)
    let blockCount = data.count / 8
    let saved      = cast(*u64, a)
    var chain      = deref saved
    var packed, counter: U64x2
    packed[0] = chain
    var step = Decrypt ? blockCount * 6 : 1_u64
    for 6
    {
        for block in blockCount
        {
            let index = Decrypt ? blockCount - 1 - block : block
            let mask  = Swag.byteSwap(step)
            #static if Decrypt
            {
                counter[0] = mask
                packed[1]  = words[index]
                let block = cast #bit (U8x16, packed ^ counter)
                packed       = cast #bit (U64x2, (deref aes).decryptBlockHardware!{true}(block))
                words[index] = packed[1]
            }
            else
            {
                var input: U64x2
                input[0] = chain
                input[1] = words[index]
                let block  = cast #bit (U8x16, input)
                let result = cast #bit (U64x2, (deref aes).encryptBlockHardware(block))
                chain        = result[0] ^ mask
                words[index] = result[1]
            }

            step = Decrypt ? step - 1 : step + 1
        }
    }

    #static if Decrypt
    {
        deref saved = packed[0]
        Crypto.secureClear(Swag.makeSlice(ref packed, 1))
    }
    else
    {
        deref saved = chain
        Crypto.secureClear(Swag.makeSlice(ref chain, 1))
    }
}

private func aesKeyWrapWrapCore(aes: *Aes, initialA: [AesKeyWrapIntegritySize] u8, output: [..] u8) fail
{
    let blockCount = (output.count - AesKeyWrapIntegritySize) / 8
    var a = initialA
    Swag.memcpy(output.buffer, ref a[0], 8)
    if (deref aes).usesHardwareRounds()
    {
        aesKeyWrapRoundsHardware!{false}(aes, ref a, output[8 until])
        Swag.memcpy(output.buffer, ref a[0], 8)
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
            Swag.memcpy(ref block[0], ref a[0], 8)
            Swag.memcpy(ref block[8], output.buffer + 8 + index * 8, 8)
            try (deref aes).encryptBlock(block, encrypted)
            let roundNumber = blockCount * round + index + 1
            aesKeyWrapWriteRound(roundNumber, ref block[0])
            for byte in 8
            {
                a[byte] = encrypted[byte] ^ block[byte]
            }

            Swag.memcpy(output.buffer + 8 + index * 8, ref encrypted[8], 8)
            Crypto.secureClear(block)
            Crypto.secureClear(encrypted)
            index += 1
        }

        round += 1
    }

    Swag.memcpy(output.buffer, ref a[0], 8)
    Crypto.secureClear(a)
}

private func aesKeyWrapUnwrapCore(aes: *Aes, input: [..] const u8, a: *[AesKeyWrapIntegritySize] u8, output: [..] u8) fail
{
    let blockCount = output.count / 8
    Swag.memcpy(ref (deref a)[0], input.buffer, 8)
    Swag.memcpy(output.buffer, input.buffer + 8, output.count)
    if (deref aes).usesHardwareRounds()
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

            aesKeyWrapWriteRound(roundNumber, ref block[0])
            for byte in 8
            {
                block[byte] ^= (deref a)[byte]
            }

            Swag.memcpy(ref block[8], output.buffer + index * 8, 8)
            try (deref aes).decryptBlock(block, decrypted)
            Swag.memcpy(ref (deref a)[0], ref decrypted[0], 8)
            Swag.memcpy(output.buffer + index * 8, ref decrypted[8], 8)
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
    Swag.memcpy(wrapped.buffer + AesKeyWrapIntegritySize, keyData.buffer, keyData.count)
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

    Swag.memcpy(keyData.buffer, ref temporary[0], keyData.count)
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
    Swag.memcpy(ref initialA[0], ref AesKeyWrapPaddedIvPrefix[0], 4)
    aesKeyWrapWriteLength(cast(u32, keyData.count), ref initialA[4])

    if paddedLength == 8
    {
        var block: [16] u8
        Swag.memcpy(ref block[0], ref initialA[0], 8)
        defer Crypto.secureClear(block)
        Swag.memcpy(ref block[8], keyData.buffer, keyData.count)
        try aes.encryptBlock(block, wrapped)
    }
    else
    {
        let data = wrapped.buffer + AesKeyWrapIntegritySize
        Swag.memcpy(data, keyData.buffer, keyData.count)
        if paddedLength > keyData.count
        {
            Memory.set(data + keyData.count, 0_u8, paddedLength - keyData.count)
        }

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
        Swag.memcpy(ref a[0], ref block[0], 8)
        Swag.memcpy(ref temporary[0], ref block[8], 8)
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

    let messageLength = aesKeyWrapReadLength(ref a[4])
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

    Swag.memcpy(keyData.buffer, ref temporary[0], messageLength)
    return messageLength
}
