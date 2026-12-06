#global if #command == Swag.CompilerCommand.Test
#global private

func aesGcmHexDigit(value: u8)->u8
{
    if value >= '0' and value <= '9'
    {
        return value - '0'
    }

    return (value - 'a') + 10
}

func aesGcmHexBytes(text: string)->Array!{u8}
{
    var result: #returntype
    result.reserve(text.count / 2)
    var index = 0_u64
    while index + 1 < text.count
    {
        result.add(cast(u8, (aesGcmHexDigit(text[index]) << 4) | aesGcmHexDigit(text[index + 1])))
        index += 2
    }

    return result
}

#test
{
    // Carry-less GHASH agrees with the portable multiply across a chained sequence of blocks.
    if not Swag.hasCpuFeature(.CarrylessMultiply)
    {
        return
    }

    var hashKey:     [16] u8
    var scalarState: [16] u8
    for index in 16
    {
        hashKey[index]     = cast(u8, (index * 29 + 3) & 0xFF)
        scalarState[index] = cast(u8, (index * 13 + 7) & 0xFF)
    }

    var clmulState = scalarState
    for blockIndex in 32
    {
        var block: [16] u8
        for index in 16
        {
            block[index] = cast(u8, (blockIndex * 31 + index * 17 + 5) & 0xFF)
        }

        Crypto.aesGcmGhashBlockScalar(ref scalarState, hashKey, ref block[0])
        Crypto.aesGcmGhashBlockClmul(ref clmulState, hashKey, ref block[0])
    }

    Swag.require(Crypto.constantTimeEqual(scalarState, clmulState))
}

#test
{
    // NIST SP 800-38D, Test Case 1: empty plaintext and associated data.
    var key:   [16] u8
    var nonce: [12] u8
    var tag:   [16] u8
    var empty: Array!{u8}
    let expected = aesGcmHexBytes("58e2fccefa7e3061367f1d57a4e7455a")
    expect Crypto.aesGcmEncrypt(key, nonce, "", "", empty.toSlice(), tag)
    Swag.require(Crypto.constantTimeEqual(tag, expected.toSlice()))
}

#test
{
    // NIST SP 800-38D empty-message vectors cover the other supported AES key sizes.
    var nonce: [12] u8
    var tag:   [16] u8
    var empty: Array!{u8}
    let expected192 = aesGcmHexBytes("cd33b28ac773f74ba00ed1f312572435")
    let expected256 = aesGcmHexBytes("530f8afbc74536b9a963b4f1c4cb738b")
    let key192      = aesGcmHexBytes("000000000000000000000000000000000000000000000000")
    let key256      = aesGcmHexBytes("0000000000000000000000000000000000000000000000000000000000000000")
    expect Crypto.aesGcmEncrypt(key192.toSlice(), nonce, "", "", empty.toSlice(), tag)
    Swag.require(Crypto.constantTimeEqual(tag, expected192.toSlice()))
    expect Crypto.aesGcmEncrypt(key256.toSlice(), nonce, "", "", empty.toSlice(), tag)
    Swag.require(Crypto.constantTimeEqual(tag, expected256.toSlice()))
}

#test
{
    // NIST SP 800-38D, Test Case 2: one zero block with the all-zero AES-128 key and nonce.
    var key:        [16] u8
    var nonce:      [12] u8
    var plaintext:  [16] u8
    var ciphertext: [16] u8
    var tag:        [16] u8
    let expectedCiphertext = aesGcmHexBytes("0388dace60b6a392f328c2b971b2fe78")
    let expectedTag        = aesGcmHexBytes("ab6e47d42cec13bdf53a67b21257bddf")
    expect Crypto.aesGcmEncrypt(key, nonce, "", plaintext, ciphertext, tag)
    Swag.require(Crypto.constantTimeEqual(ciphertext, expectedCiphertext.toSlice()))
    Swag.require(Crypto.constantTimeEqual(tag, expectedTag.toSlice()))

    var decrypted: [16] u8
    expect Crypto.aesGcmDecrypt(key, nonce, "", ciphertext, tag, decrypted)
    Swag.require(Crypto.constantTimeEqual(decrypted, plaintext))
}

#test
{
    // Exact in-place encryption and decryption preserve the 16-byte NIST result.
    var key:   [16] u8
    var nonce: [12] u8
    var block: [16] u8
    var tag:   [16] u8
    let expectedCiphertext = aesGcmHexBytes("0388dace60b6a392f328c2b971b2fe78")
    expect Crypto.aesGcmEncrypt(key, nonce, "", block, block, tag)
    Swag.require(Crypto.constantTimeEqual(block, expectedCiphertext.toSlice()))
    expect Crypto.aesGcmDecrypt(key, nonce, "", block, tag, block)
    var zeroBlock: [16] u8
    Swag.require(Crypto.constantTimeEqual(block, zeroBlock))
}

#test
{
    // NIST SP 800-38D, Test Case 3 exercises partial final blocks and authenticated data.
    let key                = aesGcmHexBytes("feffe9928665731c6d6a8f9467308308")
    let nonce              = aesGcmHexBytes("cafebabefacedbaddecaf888")
    var aad                = aesGcmHexBytes("feedfacedeadbeeffeedfacedeadbeefabaddad2")
    let plaintext          = aesGcmHexBytes("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39")
    let expectedCiphertext = aesGcmHexBytes("42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091")
    let expectedTag        = aesGcmHexBytes("5bc94fbc3221a5db94fae95ae7121a47")
    var ciphertext: Array!{u8}
    ciphertext.resize(plaintext.count)
    var tag: [16] u8
    expect Crypto.aesGcmEncrypt(key.toSlice(), nonce.toSlice(), aad.toSlice(), plaintext.toSlice(), ciphertext.toSlice(), tag)
    Swag.require(Crypto.constantTimeEqual(ciphertext.toSlice(), expectedCiphertext.toSlice()))
    Swag.require(Crypto.constantTimeEqual(tag, expectedTag.toSlice()))

    var decrypted: Array!{u8}
    decrypted.resize(plaintext.count)
    expect Crypto.aesGcmDecrypt(key.toSlice(), nonce.toSlice(), aad.toSlice(), ciphertext.toSlice(), tag, decrypted.toSlice())
    Swag.require(Crypto.constantTimeEqual(decrypted.toSlice(), plaintext.toSlice()))

    var destination: Array!{u8}
    destination.resize(plaintext.count)
    Swag.memset(ref destination[0], 0xA5, destination.count)
    aad[0] ^= 1
    var error: Swag.Error
    discard catch Crypto.aesGcmDecrypt(key.toSlice(), nonce.toSlice(), aad.toSlice(), ciphertext.toSlice(), tag, destination.toSlice()) into error
    Swag.require(error.value() is Errors.BadParameterError)
    for byte in destination.toSlice()
    {
        Swag.require(byte == 0xA5)
    }
}

#test
{
    var key:         [16] u8
    var nonce:       [12] u8
    var ciphertext:  [16] u8
    var tag:         [16] u8
    var destination: [16] u8
    Swag.memset(ref destination[0], 0xA5, destination.count)
    var error: Swag.Error
    discard catch Crypto.aesGcmDecrypt(key, nonce, "", ciphertext, tag, destination) into error
    Swag.require(error.value() is Errors.BadParameterError)
    for byte in destination
    {
        Swag.require(byte == 0xA5)
    }

    var shortNonce: [11] u8
    var empty:      Array!{u8}
    var sizeError:  Swag.Error
    discard catch Crypto.aesGcmEncrypt(key, shortNonce, "", "", empty.toSlice(), tag) into sizeError
    Swag.require(sizeError.value() is Errors.BadParameterError)
}

#test
{
    // Large AES-GCM records use independent counter batches for parallel CTR processing.
    Swag.setWorkerCount(4)
    var key:       [16] u8
    var nonce:     [Crypto.AesGcmNonceSize] u8
    var plaintext: Array!{u8}
    plaintext.resize(65 * 1024 + 19)
    for index in plaintext.count
    {
        plaintext[index] = cast(u8, (index * 29 + 7) & 0xFF)
    }

    var ciphertext: Array!{u8}
    ciphertext.resize(plaintext.count)
    var tag: [Crypto.AesGcmTagSize] u8
    expect Crypto.aesGcmEncrypt(key, nonce, "parallel AAD", plaintext.toSlice(), ciphertext.toSlice(), tag)

    var decrypted: Array!{u8}
    decrypted.resize(plaintext.count)
    expect Crypto.aesGcmDecrypt(key, nonce, "parallel AAD", ciphertext.toSlice(), tag, decrypted.toSlice())
    Swag.require(Crypto.constantTimeEqual(decrypted.toSlice(), plaintext.toSlice()))
}

#test
{
    // OpenSSL EVP for an unaligned AES-256-GCM record and AAD spanning complete groups and tails.
    var key:       [32] u8
    var nonce:     [12] u8
    var aadBytes:  [135] u8
    var textBytes: [147] u8
    let aad     = aadBytes[1 until 134]
    let message = textBytes[1 until 146]
    for index in key.count
    {
        key[index] = cast(u8, index)
    }

    for index in nonce.count
    {
        nonce[index] = cast(u8, 0x30 + index)
    }

    for index in aad.count
    {
        aad[index] = cast(u8, (index * 17 + 11) & 0xFF)
    }

    for index in message.count
    {
        message[index] = cast(u8, (index * 29 + 7) & 0xFF)
    }

    let plaintext = textBytes

    let expectedTag = aesGcmHexBytes("983a075befb90a3d32e4f3e97a165225")
    var tag: [16] u8
    expect Crypto.aesGcmEncrypt(key, nonce, aad, message, message, tag)
    Swag.require(Crypto.constantTimeEqual(tag, expectedTag.toSlice()))
    Swag.require(textBytes[0] == 0 and textBytes[146] == 0)

    let ciphertext = textBytes
    tag[0] ^= 1
    var error: Swag.Error
    discard catch Crypto.aesGcmDecrypt(key, nonce, aad, message, tag, message) into error
    Swag.require(error.value() is Errors.BadParameterError)
    Swag.require(Crypto.constantTimeEqual(textBytes, ciphertext))

    tag[0] ^= 1
    expect Crypto.aesGcmDecrypt(key, nonce, aad, message, tag, message)
    Swag.require(Crypto.constantTimeEqual(textBytes, plaintext))
}

#test
{
    // Both the associated data and ciphertext cross the sixteen-block GHASH path.
    const Key   = "0123456789abcdefghijklmnopqrstuv"
    const Nonce = "0123456789ab"
    var aad:     [3089] u8
    var payload: [8193] u8
    for index in aad.count
    {
        aad[index] = cast(u8, (index * 29 + 7) & 0xFF)
    }

    for index in payload.count
    {
        payload[index] = cast(u8, (index * 73 + 11) & 0xFF)
    }

    // Independently computed with OpenSSL 4.1.0.
    let expectedTag = aesGcmHexBytes("d89ee607471cf6690b2b509edcb4f05a")
    var tag: [16] u8
    expect Crypto.aesGcmEncrypt(Key, Nonce, aad, payload, payload, tag)
    Swag.require(Crypto.constantTimeEqual(tag, expectedTag.toSlice()))

    let ciphertext = payload
    aad[3069] ^= 1
    var error: Swag.Error
    discard catch Crypto.aesGcmDecrypt(Key, Nonce, aad, payload, tag, payload) into error
    Swag.require(error.value() is Errors.BadParameterError)
    Swag.require(Crypto.constantTimeEqual(payload, ciphertext))

    aad[3069] ^= 1
    expect Crypto.aesGcmDecrypt(Key, Nonce, aad, payload, tag, payload)
    for index in payload.count
    {
        Swag.require(payload[index] == cast(u8, (index * 73 + 11) & 0xFF))
    }
}

#test
{
    // OpenSSL 4.1.0, with grouped GHASH for both AAD and in-place ciphertext.
    const Key   = "0123456789abcdefghijklmnopqrstuv"
    const Nonce = "0123456789ab"
    var aad, buffer: Array!{u8}
    aad.resize(16385)
    buffer.resize(33043)
    let payload = buffer.toSlice()[1 until buffer.count - 1]
    buffer[0] = 0xA5
    buffer[buffer.count - 1] = 0x5A
    for index in aad.count
    {
        aad[index] = cast(u8, (index * 29 + 7) & 0xFF)
    }

    for index in payload.count
    {
        payload[index] = cast(u8, (index * 73 + 11) & 0xFF)
    }

    let expectedTag = aesGcmHexBytes("09d520dfdb5b40ebe637248970d70393")
    var tag: [Crypto.AesGcmTagSize] u8
    expect Crypto.aesGcmEncrypt(Key, Nonce, aad.toSlice(), payload, payload, tag)
    Swag.require(Crypto.constantTimeEqual(tag, expectedTag.toSlice()))
    Swag.require(buffer[0] == 0xA5 and buffer[buffer.count - 1] == 0x5A)

    var ciphertext: Array!{u8}
    ciphertext.resize(payload.count)
    Swag.memcpy(ciphertext.toSlice().buffer, payload.buffer, payload.count)
    tag[0] ^= 1
    var error: Swag.Error
    discard catch Crypto.aesGcmDecrypt(Key, Nonce, aad.toSlice(), payload, tag, payload) into error
    Swag.require(error.value() is Errors.BadParameterError)
    Swag.require(Crypto.constantTimeEqual(payload, ciphertext.toSlice()))

    tag[0] ^= 1
    expect Crypto.aesGcmDecrypt(Key, Nonce, aad.toSlice(), payload, tag, payload)
    for index in payload.count
    {
        Swag.require(payload[index] == cast(u8, (index * 73 + 11) & 0xFF))
    }

    Swag.require(buffer[0] == 0xA5 and buffer[buffer.count - 1] == 0x5A)
}

#[Swag.TestTag("stress")]
#test
{
    // OpenSSL 4.1.0, with in-place AES-GCM sealing across the parallel tile threshold.
    Swag.setWorkerCount(4)
    const Key   = "0123456789abcdefghijklmnopqrstuv"
    const Nonce = "0123456789ab"
    var aad, buffer: Array!{u8}
    aad.resize(3089)
    buffer.resize(4 * 1024 * 1024 + 19)
    let payload = buffer.toSlice()[1 until buffer.count - 1]
    buffer[0] = 0xA5
    buffer[buffer.count - 1] = 0x5A
    for index in aad.count
    {
        aad[index] = cast(u8, (index * 29 + 7) & 0xFF)
    }

    for index in payload.count
    {
        payload[index] = cast(u8, (index * 73 + 11) & 0xFF)
    }

    let expectedTag = aesGcmHexBytes("f7834902e9d20b2a9fe851f3e65338eb")
    var tag: [Crypto.AesGcmTagSize] u8
    expect Crypto.aesGcmEncrypt(Key, Nonce, aad.toSlice(), payload, payload, tag)
    Swag.require(Crypto.constantTimeEqual(tag, expectedTag.toSlice()))
    Swag.require(buffer[0] == 0xA5 and buffer[buffer.count - 1] == 0x5A)

    expect Crypto.aesGcmDecrypt(Key, Nonce, aad.toSlice(), payload, tag, payload)
    for index in payload.count
    {
        Swag.require(payload[index] == cast(u8, (index * 73 + 11) & 0xFF))
    }

    Swag.require(buffer[0] == 0xA5 and buffer[buffer.count - 1] == 0x5A)
}

#[Swag.TestTag("stress")]
#test
{
    // OpenSSL 4.1.0, with in-place authentication above the parallel open threshold.
    Swag.setWorkerCount(4)
    const Key   = "0123456789abcdefghijklmnopqrstuv"
    const Nonce = "0123456789ab"
    var aad, buffer: Array!{u8}
    aad.resize(3089)
    buffer.resize(16 * 1024 * 1024 + 19)
    let payload = buffer.toSlice()[1 until buffer.count - 1]
    buffer[0] = 0xA5
    buffer[buffer.count - 1] = 0x5A
    for index in aad.count
    {
        aad[index] = cast(u8, (index * 29 + 7) & 0xFF)
    }

    for index in payload.count
    {
        payload[index] = cast(u8, (index * 73 + 11) & 0xFF)
    }

    let expectedTag = aesGcmHexBytes("831cfe49ecf831c96c2593414f65b39e")
    var tag: [Crypto.AesGcmTagSize] u8
    expect Crypto.aesGcmEncrypt(Key, Nonce, aad.toSlice(), payload, payload, tag)
    Swag.require(Crypto.constantTimeEqual(tag, expectedTag.toSlice()))
    Swag.require(buffer[0] == 0xA5 and buffer[buffer.count - 1] == 0x5A)

    var ciphertext: Array!{u8}
    ciphertext.resize(payload.count)
    Swag.memcpy(ciphertext.toSlice().buffer, payload.buffer, payload.count)
    tag[0] ^= 1
    var error: Swag.Error
    discard catch Crypto.aesGcmDecrypt(Key, Nonce, aad.toSlice(), payload, tag, payload) into error
    Swag.require(error.value() is Errors.BadParameterError)
    Swag.require(Crypto.constantTimeEqual(payload, ciphertext.toSlice()))

    tag[0] ^= 1
    expect Crypto.aesGcmDecrypt(Key, Nonce, aad.toSlice(), payload, tag, payload)
    for index in payload.count
    {
        Swag.require(payload[index] == cast(u8, (index * 73 + 11) & 0xFF))
    }

    Swag.require(buffer[0] == 0xA5 and buffer[buffer.count - 1] == 0x5A)
}

#test
{
    // OpenSSL AES-192-GCM with 96-bit nonce bytes and a partial counter group.
    let key         = aesGcmHexBytes("000102030405060708090a0b0c0d0e0f1011121314151617")
    let nonce       = aesGcmHexBytes("c0c1c2c3c4c5c6c7d8d9dadb")
    let aad         = "wide counter test"
    let expectedTag = aesGcmHexBytes("6d2371f51a205275fdc664d26a44e42d")
    let expected: Hash.Sha256.Digest = [0xD1BD120B, 0xBF217991, 0x93B94A12, 0x63B551FA, 0x0627BF40, 0x9181AF45, 0xBA5589BD, 0x11B68E21]
    var storage:  [8211] u8
    storage[0]    = 0xA5
    storage[8210] = 0x5A
    let data = storage[1 until 8210]
    for index in data.count
    {
        data[index] = cast(u8, (index * 73 + 11) & 0xFF)
    }

    var tag: [Crypto.AesGcmTagSize] u8
    expect Crypto.aesGcmEncrypt(key.toSlice(), nonce.toSlice(), aad, data, data, tag)
    Swag.require(Crypto.constantTimeEqual(tag, expectedTag.toSlice()))
    Swag.require(Slice.equals(Hash.Sha256.compute(data), expected))

    tag[0] ^= 1_u8
    var error: Swag.Error
    discard catch Crypto.aesGcmDecrypt(key.toSlice(), nonce.toSlice(), aad, data, tag, data) into error
    Swag.require(error.value() is Errors.BadParameterError)
    Swag.require(Slice.equals(Hash.Sha256.compute(data), expected))

    tag[0] ^= 1_u8
    expect Crypto.aesGcmDecrypt(key.toSlice(), nonce.toSlice(), aad, data, tag, data)
    for index in data.count
    {
        Swag.require(data[index] == cast(u8, (index * 73 + 11) & 0xFF))
    }

    Swag.require(storage[0] == 0xA5 and storage[8210] == 0x5A)
}

#test
{
    // OpenSSL 3.5.7 ciphertext-plus-tag digests straddle the wide-seal cutoff.
    const Key      = "0123456789abcdefghijklmnopqrstuv"
    const Nonce    = "0123456789ab"
    const Aad      = "0123456789abcdef"
    const Lengths: [3] u64 = [127, 128, 129]
    const Expected: [3] Hash.Sha256.Digest = [
        [0x54FB2737, 0xA29515A0, 0x579636E0, 0xCA6C693D, 0xC1053676, 0x585BB7DA, 0x6F6D8A1A, 0x3B4EF9DC],
        [0x5BAF595A, 0x41AACC68, 0xCF834A95, 0xAD4D802F, 0x340BCC68, 0xF1E36889, 0x4B523FAD, 0x97FA62F5],
        [0xD0B104A1, 0x5D49150B, 0x859F0A05, 0xD3ACBEF4, 0x605D38F0, 0x909A69DD, 0xD9CC24FB, 0x0B194DC1]]

    for length, index in Lengths
    {
        var storage: [131] u8
        storage[0] = 0xA5
        storage[1 + length] = 0x5A
        let data = storage[1 until 1 + length]
        for position in data.count
        {
            data[position] = cast(u8, (position * 73 + 11) & 0xFF)
        }

        var tag: [Crypto.AesGcmTagSize] u8
        expect Crypto.aesGcmEncrypt(Key, Nonce, Aad, data, data, tag)
        var sealed: [145] u8
        Swag.memcpy(sealed.buffer, data.buffer, length)
        Swag.memcpy(sealed.buffer + length, tag.buffer, tag.count)
        let sealedBytes = sealed[until length + tag.count]
        Swag.require(Slice.equals(Hash.Sha256.compute(sealedBytes), Expected[index]))
        Swag.require(storage[0] == 0xA5 and storage[1 + length] == 0x5A)

        let ciphertextDigest = Hash.Sha256.compute(data)
        tag[0] ^= 1
        var error: Swag.Error
        discard catch Crypto.aesGcmDecrypt(Key, Nonce, Aad, data, tag, data) into error
        Swag.require(error.value() is Errors.BadParameterError)
        Swag.require(Slice.equals(Hash.Sha256.compute(data), ciphertextDigest))
        Swag.require(storage[0] == 0xA5 and storage[1 + length] == 0x5A)

        tag[0] ^= 1
        expect Crypto.aesGcmDecrypt(Key, Nonce, Aad, data, tag, data)
        for position in data.count
        {
            Swag.require(data[position] == cast(u8, (position * 73 + 11) & 0xFF))
        }
        Swag.require(storage[0] == 0xA5 and storage[1 + length] == 0x5A)
    }
}
