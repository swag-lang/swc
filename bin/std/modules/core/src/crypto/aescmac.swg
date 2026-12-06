#global public
#global namespace Crypto
#global #[Swag.Safety(.Overflow, false)]

using Math.Simd

// AES-CMAC tag size in bytes.
public const AesCmacTagSize = 16

// Stores an AES-CMAC result as a full 128-bit tag.
alias AesCmacTag = [AesCmacTagSize] u8

// Computes AES-CMAC incrementally using an opaque key schedule and chaining state.
#[Swag.NoCopy, Swag.Opaque]
struct AesCmac
{
    aes:         Aes
    subKey1:     [AesBlockSize] u8
    subKey2:     [AesBlockSize] u8
    state:       [AesBlockSize] u8
    buffer:      [AesBlockSize] u8
    bufferCount: u64
    initialized: bool
}

impl AesCmac
{
    // Creates an initialized AES-CMAC sequence for a 16, 24, or 32-byte AES key.
    func create(key: [..] const u8)->AesCmac fail
    {
        var result: #returntype
        try result.reset(key)
        return result
    }

    // Replaces previous state and starts a new sequence for `key`.
    mtd reset(key: [..] const u8) fail
    {
        .clear()
        try .aes.reset(key)

        #static if not #safety(Swag.SafetyWhat.ValueBorrow)
        {
            if .aes.usesHardwareRounds()
            {
                .seedSubKeyHardware()
                aesDoubleBigEndianBlock(ref .subKey1)
                .subKey2 = .subKey1
                aesDoubleBigEndianBlock(ref .subKey2)
                .initialized = true
                return
            }
        }

        var zero:  [AesBlockSize] u8
        var value: [AesBlockSize] u8
        try .aes.encryptBlock(zero, value)
        aesDoubleBigEndianBlock(ref value)
        .subKey1 = value
        aesDoubleBigEndianBlock(ref value)
        .subKey2     = value
        .initialized = true
        Crypto.secureClear(value)
    }

    #[Swag.NoInline]
    private mtd seedSubKeyHardware()
    {
        store(ref .subKey1[0], .aes.encryptBlockHardware(Swag.vecSplat(0_u8)))
    }

    // Includes `data` in the running message authentication code.
    mtd update(data: [..] const u8) fail
    {
        Swag.assert(.initialized, "AES-CMAC needs an initialized sequence")
        if .aes.usesHardwareRounds() and data.count > AesBlockSize - .bufferCount
        {
            .updateHardware(data)
            return
        }

        var offset = 0_u64
        while offset < data.count
        {
            if .bufferCount == AesBlockSize
            {
                try .processBufferedBlock()
            }

            let count = Math.min(AesBlockSize - .bufferCount, data.count - offset)
            Swag.memcpy(ref .buffer[.bufferCount], data.buffer + offset, count)
            .bufferCount += count
            offset       += count
        }
    }

    // Finalizes the message, returns its 128-bit tag, and clears the keyed state.
    //
    // Call [[reset]] before reusing this value.
    mtd finalize()->AesCmacTag fail
    {
        let result = try .finishTag()
        .clear()
        return result
    }

    internal mtd finalizeKeepingKey()->AesCmacTag fail
    {
        let result = try .finishTag()
        .clearMessage()
        return result
    }

    internal mtd appendAndFinishKeepingKey(data: [..] const u8)->AesCmacTag fail
    {
        Swag.assert(.initialized, "AES-CMAC needs an initialized sequence")
        if .bufferCount == 0 and data.count <= AesBlockSize
        {
            if data.count
            {
                Swag.memcpy(ref .buffer[0], data.buffer, data.count)
            }

            .bufferCount = data.count
            let result = try .finishTag()
            .clearMessage()
            return result
        }

        try .update(data)
        return try .finalizeKeepingKey()
    }

    private mtd finishTag()->AesCmacTag fail
    {
        Swag.assert(.initialized, "AES-CMAC needs an initialized sequence")
        #static if not #safety(Swag.SafetyWhat.ValueBorrow)
        {
            if .aes.usesHardwareRounds()
            {
                var tag: AesCmacTag
                if .bufferCount == AesBlockSize
                {
                    .finishTagHardware(ref .buffer, ref .subKey1, ref tag)
                }
                else
                {
                    var padded: [AesBlockSize] u8
                    if .bufferCount
                    {
                        Swag.memcpy(ref padded[0], ref .buffer[0], .bufferCount)
                    }

                    padded[.bufferCount] = 0x80
                    .finishTagHardware(ref padded, ref .subKey2, ref tag)
                    Crypto.secureClear(padded)
                }

                return tag
            }
        }

        var finalBlock: [AesBlockSize] u8
        if .bufferCount == AesBlockSize
        {
            for index in AesBlockSize
            {
                finalBlock[index] = .buffer[index] ^ .subKey1[index]
            }
        }
        else
        {
            if .bufferCount
            {
                Swag.memcpy(ref finalBlock[0], ref .buffer[0], .bufferCount)
            }

            finalBlock[.bufferCount] = 0x80
            for index in AesBlockSize
            {
                finalBlock[index] ^= .subKey2[index]
            }
        }

        for index in AesBlockSize
        {
            finalBlock[index] ^= .state[index]
        }

        var result: #returntype
        try .aes.encryptBlock(finalBlock, result)
        Crypto.secureClear(finalBlock)
        return result
    }

    #[Swag.NoInline]
    private mtd finishTagHardware(block, subKey: *const ([AesBlockSize] u8), tag: *AesCmacTag)
    {
        let input = load(ref (deref block)[0]) ^ load(ref (deref subKey)[0]) ^ load(ref .state[0])
        store(ref (deref tag)[0], .aes.encryptBlockHardware(input))
    }

    // Clears the expanded key, subkeys, and buffered message state.
    mtd clear()
    {
        .aes.clear()
        Crypto.secureClear(.subKey1)
        Crypto.secureClear(.subKey2)
        .clearMessage()
        .initialized = false
    }

    private mtd clearMessage()
    {
        Crypto.secureClear(.state)
        Crypto.secureClear(.buffer)
        .bufferCount = 0
    }

    // Clears keyed state when this value leaves scope.
    mtd opDrop()
    {
        .clear()
    }

    // Computes AES-CMAC for `data` in one operation.
    func compute(key, data: [..] const u8)->AesCmacTag fail
    {
        var cmac = try AesCmac.create(key)
        if data.count <= AesBlockSize
        {
            if data.count
            {
                Swag.memcpy(ref cmac.buffer[0], data.buffer, data.count)
            }

            cmac.bufferCount = data.count
            let result = try cmac.finishTag()
            cmac.clear()
            return result
        }

        try cmac.update(data)
        return try cmac.finalize()
    }

    private mtd updateHardware(data: [..] const u8)
    {
        #static if #safety(Swag.SafetyWhat.ValueBorrow)
        {
            var offset = 0_u64
            var chained: [1] U8x16 = [load(ref .state[0])]
            if .bufferCount
            {
                offset = AesBlockSize - .bufferCount
                if offset
                {
                    Swag.memcpy(ref .buffer[.bufferCount], data.buffer, offset)
                }

                chained[0] = .aes.encryptBlockHardware(chained[0] ^ load(ref .buffer[0]))
                Crypto.secureClear(.buffer)
            }

            // CMAC needs the last block for its final complete-or-padded distinction.
            let fullBlockBytes = (data.count - offset - 1) & ~15_u64
            for block in fullBlockBytes / AesBlockSize
            {
                chained[0] = .aes.encryptBlockHardware(chained[0] ^ load(data.buffer + offset + block * AesBlockSize))
            }

            offset += fullBlockBytes
            store(ref .state[0], chained[0])
            Crypto.secureClear(chained)
            .bufferCount = data.count - offset
            Swag.memcpy(ref .buffer[0], data.buffer + offset, .bufferCount)
        }
        else
        {
            var offset = 0_u64
            if .bufferCount
            {
                offset = AesBlockSize - .bufferCount
                if offset
                {
                    Swag.memcpy(ref .buffer[.bufferCount], data.buffer, offset)
                }

                .aes.encryptCbcMacBlocksHardware(ref .state, ref .buffer[0], 1)
                Crypto.secureClear(.buffer)
            }

            // Preserve the last block so finalization can choose complete or padded processing.
            let fullBlockBytes = (data.count - offset - 1) & ~15_u64
            if fullBlockBytes
            {
                .aes.encryptCbcMacBlocksHardware(ref .state, data.buffer + offset, fullBlockBytes / AesBlockSize)
            }

            offset       += fullBlockBytes
            .bufferCount = data.count - offset
            Swag.memcpy(ref .buffer[0], data.buffer + offset, .bufferCount)
        }
    }

    private mtd processBufferedBlock() fail
    {
        var block: [AesBlockSize] u8
        for index in AesBlockSize
        {
            block[index] = .state[index] ^ .buffer[index]
        }

        try .aes.encryptBlock(block, .state)
        Crypto.secureClear(block)
        Crypto.secureClear(.buffer)
        .bufferCount = 0
    }
}
